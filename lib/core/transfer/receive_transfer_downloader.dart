import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;

import 'receive_transfer_protocol.dart';

typedef ReceiveTransferProgress = void Function(int received, int total);

/// 下載完成、通過大小與 SHA-256 校驗的暫存檔；[workDir] 用完要整個刪掉。
class ReceiveTransferDownload {
  const ReceiveTransferDownload({
    required this.file,
    required this.fileName,
    required this.extension,
    required this.workDir,
    required this.size,
    required this.sha256,
  });

  final File file;
  final String fileName;
  final String extension;
  final Directory workDir;
  final int size;
  final String sha256;

  Future<void> cleanup() async {
    try {
      if (await workDir.exists()) await workDir.delete(recursive: true);
    } on FileSystemException {
      // 暫存區清不掉就留給系統，不影響接收結果。
    }
  }
}

/// 從 PC 的 `/api/transfer/<token>` 串流下載到暫存檔，邊下載邊算 SHA-256。
class ReceiveTransferDownloader {
  ReceiveTransferDownloader({
    Dio? dio,
    Future<Directory> Function()? temporaryDir,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 15),
               sendTimeout: const Duration(seconds: 15),
               receiveTimeout: const Duration(seconds: 30),
               followRedirects: false,
             ),
           ),
       _temporaryDir = temporaryDir ?? AppStoragePaths.temporaryDir;

  final Dio _dio;
  final Future<Directory> Function() _temporaryDir;
  final Random _random = Random();

  /// 下載並驗證 [request]；失敗時清除暫存檔並丟
  /// [ReceiveTransferException]。
  Future<ReceiveTransferDownload> download(
    ReceiveTransferRequest request, {
    ReceiveTransferProgress? onProgress,
    CancelToken? cancelToken,
  }) async {
    final root = await _temporaryDir();
    final workDir = await Directory(
      p.join(
        root.path,
        'night_reader_receive_${DateTime.now().microsecondsSinceEpoch}_'
        '${_random.nextInt(1 << 32).toRadixString(16)}',
      ),
    ).create(recursive: true);

    try {
      return await _downloadInto(
        request,
        workDir,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } on ReceiveTransferException {
      await _deleteQuietly(workDir);
      rethrow;
    } catch (error) {
      await _deleteQuietly(workDir);
      if (cancelToken?.isCancelled ?? false) {
        throw const ReceiveTransferException(
          ReceiveTransferErrorKind.cancelled,
        );
      }
      if (error is DioException) {
        throw await _mapDioException(error);
      }
      if (error is SocketException ||
          error is HttpException ||
          error is TimeoutException) {
        throw const ReceiveTransferException(ReceiveTransferErrorKind.network);
      }
      throw ReceiveTransferException(
        ReceiveTransferErrorKind.network,
        detail: error.toString(),
      );
    }
  }

  Future<ReceiveTransferDownload> _downloadInto(
    ReceiveTransferRequest request,
    Directory workDir, {
    ReceiveTransferProgress? onProgress,
    CancelToken? cancelToken,
  }) async {
    final Response<ResponseBody> response;
    try {
      response = await _dio.get<ResponseBody>(
        request.downloadUrl.toString(),
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          followRedirects: false,
          receiveTimeout: const Duration(seconds: 30),
          headers: const {'Accept': '*/*'},
          validateStatus: (status) => status != null && status == 200,
        ),
      );
    } on DioException catch (error) {
      throw await _mapDioException(error);
    }

    final body = response.data;
    if (body == null) {
      throw const ReceiveTransferException(ReceiveTransferErrorKind.server);
    }

    var bodyListened = false;
    try {
      final contentLength = int.tryParse(
        response.headers.value(Headers.contentLengthHeader)?.trim() ?? '',
      );
      if (contentLength != null && contentLength != request.size) {
        throw ReceiveTransferException(
          ReceiveTransferErrorKind.sizeMismatch,
          detail: 'Content-Length=$contentLength, expected=${request.size}',
        );
      }

      final rawDisposition = response.headers.value('content-disposition');
      final fileName = parseContentDispositionFilename(rawDisposition);
      if (fileName == null) {
        throw const ReceiveTransferException(
          ReceiveTransferErrorKind.unsupportedFormat,
          detail: 'missing content-disposition filename',
        );
      }
      final extension = receivedFileExtension(fileName);
      if (!isAllowedReceivedExtension(extension)) {
        throw ReceiveTransferException(
          ReceiveTransferErrorKind.unsupportedFormat,
          detail: extension,
        );
      }

      final part = File(p.join(workDir.path, '$fileName.part'));
      final target = File(p.join(workDir.path, fileName));
      final sink = part.openWrite();
      final digestSink = _DigestSink();
      final hasher = sha256.startChunkedConversion(digestSink);
      var received = 0;
      var lastReported = 0;
      var lastReportedAt = 0;
      try {
        bodyListened = true;
        await for (final chunk in body.stream) {
          if (cancelToken?.isCancelled ?? false) {
            throw const ReceiveTransferException(
              ReceiveTransferErrorKind.cancelled,
            );
          }
          final bytes = chunk;
          received += bytes.length;
          if (received > request.size) {
            throw const ReceiveTransferException(
              ReceiveTransferErrorKind.sizeMismatch,
            );
          }
          hasher.add(bytes);
          sink.add(bytes);
          final now = DateTime.now().millisecondsSinceEpoch;
          if (received == request.size ||
              received - lastReported >= 256 * 1024 ||
              now - lastReportedAt >= 100) {
            lastReported = received;
            lastReportedAt = now;
            onProgress?.call(received, request.size);
          }
        }
        await sink.flush();
        await sink.close();
        hasher.close();
      } catch (_) {
        try {
          await sink.close();
        } catch (_) {}
        rethrow;
      }

      if (received != request.size) {
        throw ReceiveTransferException(
          ReceiveTransferErrorKind.sizeMismatch,
          detail: 'received=$received, expected=${request.size}',
        );
      }
      final digest = digestSink.value.toString();
      if (digest != request.sha256) {
        throw ReceiveTransferException(
          ReceiveTransferErrorKind.checksumMismatch,
          detail: 'actual=$digest, expected=${request.sha256}',
        );
      }

      await part.rename(target.path);
      onProgress?.call(request.size, request.size);
      return ReceiveTransferDownload(
        file: target,
        fileName: fileName,
        extension: extension,
        workDir: workDir,
        size: request.size,
        sha256: digest,
      );
    } catch (_) {
      if (!bodyListened) {
        final subscription = body.stream.listen(null, onError: (_) {});
        unawaited(subscription.cancel());
      }
      rethrow;
    }
  }

  Future<ReceiveTransferException> _mapDioException(DioException error) async {
    if (error.type == DioExceptionType.cancel) {
      return const ReceiveTransferException(ReceiveTransferErrorKind.cancelled);
    }
    final response = error.response;
    if (response == null) {
      return const ReceiveTransferException(ReceiveTransferErrorKind.network);
    }
    final status = response.statusCode ?? 0;
    final code = await _readErrorCode(response);
    return switch (status) {
      404 => const ReceiveTransferException(ReceiveTransferErrorKind.notFound),
      410 => ReceiveTransferException(
        code == 'token_used'
            ? ReceiveTransferErrorKind.tokenUsed
            : ReceiveTransferErrorKind.tokenExpired,
        statusCode: status,
        detail: code,
      ),
      413 => const ReceiveTransferException(ReceiveTransferErrorKind.tooLarge),
      415 => const ReceiveTransferException(
        ReceiveTransferErrorKind.unsupportedFormat,
      ),
      409 => ReceiveTransferException(
        ReceiveTransferErrorKind.server,
        statusCode: status,
        detail: code ?? 'not_uploadable',
      ),
      416 => const ReceiveTransferException(
        ReceiveTransferErrorKind.server,
        statusCode: 416,
      ),
      _ => ReceiveTransferException(
        ReceiveTransferErrorKind.server,
        statusCode: status,
        detail: code,
      ),
    };
  }

  Future<String?> _readErrorCode(Response<dynamic> response) async {
    final data = response.data;
    if (data is Map) {
      final code = data['code'];
      return code?.toString();
    }
    if (data is! ResponseBody) return null;
    final bytes = BytesBuilder(copy: false);
    try {
      await for (final chunk in data.stream) {
        if (bytes.length + chunk.length > 4096) break;
        bytes.add(chunk);
      }
    } catch (_) {
      return null;
    }
    if (bytes.isEmpty) return null;
    try {
      final decoded = jsonDecode(
        utf8.decode(bytes.takeBytes(), allowMalformed: true),
      );
      if (decoded is Map) return decoded['code']?.toString();
    } catch (_) {}
    return null;
  }

  static Future<void> _deleteQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // ignore
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;
  Digest get value => _value!;

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}
