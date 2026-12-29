import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// Dio 取消下載時先交回錯誤，刪暫存檔在後面自己做完，有多晚看當時的硬碟。
/// 這裡把那次刪除固定拖到 [cleanUp]：呼叫的人說不要刪（`deleteOnError`）
/// 就不刪，和 Dio 一樣。
class LateCleanupDio extends DioForNative {
  LateCleanupDio(HttpClientAdapter adapter) {
    httpClientAdapter = adapter;
  }

  final _late = <File>[];

  /// 前面取消的下載這時才刪檔。
  void cleanUp() {
    for (final file in _late) {
      if (file.existsSync()) file.deleteSync();
    }
    _late.clear();
  }

  @override
  Future<Response> download(
    String urlPath,
    dynamic savePath, {
    ProgressCallback? onReceiveProgress,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    bool deleteOnError = true,
    FileAccessMode fileAccessMode = FileAccessMode.write,
    String lengthHeader = Headers.contentLengthHeader,
    Object? data,
    Options? options,
  }) async {
    try {
      return await super.download(
        urlPath,
        savePath,
        onReceiveProgress: onReceiveProgress,
        queryParameters: queryParameters,
        cancelToken: cancelToken,
        deleteOnError: false,
        fileAccessMode: fileAccessMode,
        lengthHeader: lengthHeader,
        data: data,
        options: options,
      );
    } catch (_) {
      if (deleteOnError) _late.add(File(savePath as String));
      rethrow;
    }
  }
}
