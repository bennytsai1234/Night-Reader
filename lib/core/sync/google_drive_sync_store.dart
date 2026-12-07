import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'google_drive_auth.dart';
import 'sync_limits.dart';
import 'sync_store.dart';

/// 放在使用者 Google 雲端硬碟的同步空間：App 專屬的隱藏資料夾
/// （`appDataFolder`），使用者在雲端硬碟裡看不到，也只有夜讀讀得到
/// （ADR 0039）。用 Drive REST v3。
///
/// Drive v3 沒有「版本不同就不寫」：寫之前再查一次版本，和讀的時候不同就當
/// 成被別台搶先（[SyncConflict]）。查完到寫入落地之間別台寫的會被蓋掉，
/// 要等被蓋掉的那台再同步一次才合併回去（`decideSync` 的「雲端被蓋掉」，
/// ADR 0039）。
class GoogleDriveSyncStore implements SyncStore {
  GoogleDriveSyncStore({
    required this._auth,
    required this._account,
    Dio? dio,
    this.maxDataFileBytes = SyncLimits.maxDataFileBytes,
    this.transferIdle = syncTransferIdle,
    this.maxReadRetries = 2,
    Future<void> Function(Duration)? waitBeforeRetry,
  }) : _waitBeforeRetry =
           waitBeforeRetry ?? ((duration) => Future<void>.delayed(duration)),
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 15),
               sendTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(seconds: 30),
             ),
           );

  final GoogleDriveAuth _auth;

  /// 同步空間記的 Google 帳號；每次都取這個帳號的授權。
  final String _account;

  /// 一種同步資料檔讀進記憶體的上限；測試換成小數字。
  final int maxDataFileBytes;

  /// 傳原檔時兩段內容之間多久沒有動靜就算逾時；測試換成短的。
  final Duration transferIdle;

  final Dio _dio;

  /// 讀取遇到暫時性限流或伺服器錯誤時，額外嘗試的次數。
  /// 僅重試 GET：不重送可能造成重複建立檔案的寫入操作。
  final int maxReadRetries;
  final Future<void> Function(Duration) _waitBeforeRetry;
  final Random _jitter = Random();

  static const String _api = 'https://www.googleapis.com/drive/v3/files';
  static const String _upload =
      'https://www.googleapis.com/upload/drive/v3/files';

  @override
  Future<void> check() async {
    final response = await _send(
      _api,
      'GET',
      query: {
        'spaces': 'appDataFolder',
        'pageSize': '1',
        'fields': 'files(id)',
      },
    );
    _ensureOk(response);
  }

  /// 同名的檔：最早建的那個。兩台第一次同時寫入會各建一個，之後都讀寫
  /// 最早的那個；另一個裡的紀錄這台的上次同步紀錄看得出雲端沒有，下次再送。
  /// 雲端硬碟可能回一頁空的、附上下一頁，要翻到有檔或沒有下一頁才算沒有。
  Future<({String id, String version, int? size})?> _find(String name) async {
    String? pageToken;
    do {
      final response = await _send(
        _api,
        'GET',
        query: {
          'spaces': 'appDataFolder',
          'q': "name = '${name.replaceAll("'", r"\'")}' and trashed = false",
          'orderBy': 'createdTime',
          'fields': 'nextPageToken,files(id,version,size)',
          'pageToken': ?pageToken,
        },
      );
      _ensureOk(response);
      final json = jsonDecode(utf8.decode(response.data ?? Uint8List(0)));
      if (json is! Map) return null;
      final files = json['files'];
      if (files is List && files.isNotEmpty) {
        final first = files.first;
        if (first is! Map || first['id'] is! String) return null;
        return (
          id: first['id'] as String,
          version: '${first['version']}',
          size: switch (first['size']) {
            final int size => size,
            final String size => int.tryParse(size),
            _ => null,
          },
        );
      }
      final next = json['nextPageToken'];
      pageToken = next is String && next.isNotEmpty ? next : null;
    } while (pageToken != null);
    return null;
  }

  @override
  Future<SyncFile?> read(String name) async {
    final file = await _find(name);
    if (file == null) return null;
    if (file.size case final size? when size > maxDataFileBytes) {
      throw SyncStoreException.file(SyncLimits.dataFileTooLargeMessage);
    }
    final response = await _sendStream(
      '$_api/${file.id}',
      'GET',
      query: {'alt': 'media'},
    );
    if (response.statusCode == 404) {
      _cancel(response, SyncTransferStop.skipped);
      return null;
    }
    await _ensureOkStream(response);
    return SyncFile(
      utf8.decode(
        await _readLimited(
          response,
          maxDataFileBytes,
          SyncLimits.dataFileTooLargeMessage,
        ),
        allowMalformed: true,
      ),
      version: file.version,
    );
  }

  @override
  Future<String?> version(String name) async => (await _find(name))?.version;

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async {
    final current = await _find(name);
    if (ifAbsent && current != null) throw const SyncConflict();
    if (ifVersion != null && current?.version != ifVersion) {
      throw const SyncConflict();
    }
    final bytes = utf8.encode(content);
    if (current != null) {
      final response = await _send(
        '$_upload/${current.id}',
        'PATCH',
        query: {'uploadType': 'media'},
        headers: {Headers.contentTypeHeader: 'application/json'},
        data: bytes,
      );
      _ensureOk(response);
      return;
    }
    const boundary = 'night_reader_sync_boundary';
    final body = BytesBuilder()
      ..add(
        utf8.encode(
          '--$boundary\r\n'
          'Content-Type: application/json; charset=UTF-8\r\n\r\n'
          '${jsonEncode({
            'name': name,
            'parents': ['appDataFolder'],
          })}\r\n'
          '--$boundary\r\n'
          'Content-Type: application/json\r\n\r\n',
        ),
      )
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--'));
    final response = await _send(
      _upload,
      'POST',
      query: {'uploadType': 'multipart'},
      headers: {
        Headers.contentTypeHeader: 'multipart/related; boundary=$boundary',
      },
      data: body.takeBytes(),
    );
    _ensureOk(response);
  }

  @override
  Future<bool> download(
    String name,
    String path, {
    required int maxBytes,
    required String tooLarge,
    Future<void>? cancel,
  }) async {
    final file = await _find(name);
    if (file == null) return false;
    if (file.size case final size? when size > maxBytes) {
      throw SyncStoreException.file(tooLarge);
    }
    final response = await _sendStream(
      '$_api/${file.id}',
      'GET',
      query: {'alt': 'media'},
      transfer: true,
      cancel: cancel,
    );
    if (response.statusCode == 404) {
      _cancel(response, SyncTransferStop.skipped);
      return false;
    }
    await _ensureOkStream(response);
    Never fail() {
      _cancel(response, SyncTransferStop.tooLarge);
      throw SyncStoreException.file(tooLarge);
    }

    if (_declaredLength(response) > maxBytes) fail();
    try {
      await saveSyncDownload(
        (response.data?.stream ?? const Stream<Uint8List>.empty()).timeout(
          transferIdle,
        ),
        path,
        maxBytes: maxBytes,
        tooLarge: fail,
      );
    } on TimeoutException {
      _cancel(response, SyncTransferStop.idle);
      throw const SyncStoreException('連線逾時，稍後再試');
    } on DioException catch (error) {
      throw _failure(error);
    }
    return true;
  }

  /// 原檔常超過 5 MB，而 Drive 一次送完的上傳（[write] 用的 multipart、
  /// media）只收 5 MB 以內，所以用可續傳上傳：先開一個上傳工作，再把整個檔
  /// 邊讀邊送到它給的網址。
  @override
  Future<void> upload(String name, String path, {Future<void>? cancel}) async {
    final length = await File(path).length();
    final current = await _find(name);
    final start = await _send(
      current == null ? _upload : '$_upload/${current.id}',
      current == null ? 'POST' : 'PATCH',
      query: {'uploadType': 'resumable'},
      headers: {
        Headers.contentTypeHeader: 'application/json; charset=UTF-8',
        'X-Upload-Content-Type': 'application/octet-stream',
        'X-Upload-Content-Length': '$length',
      },
      data: utf8.encode(
        jsonEncode({
          if (current == null) ...{
            'name': name,
            'parents': ['appDataFolder'],
          },
        }),
      ),
    );
    _ensureOk(start);
    final location = start.headers.value('location');
    if (location == null || location.isEmpty) {
      throw const SyncStoreException.file('Google 雲端硬碟沒有給上傳的網址');
    }
    final response = await _send(
      location,
      'PUT',
      headers: {
        Headers.contentTypeHeader: 'application/octet-stream',
        Headers.contentLengthHeader: '$length',
      },
      data: SyncUploadFile(path, idle: transferIdle),
      transfer: true,
      cancel: cancel,
    );
    _ensureOk(response);
  }

  /// 同名的檔都刪掉（兩台第一次同時寫入會各建一個，[_find]），刪到查不到
  /// 為止；刪不完就算這個檔失敗，下次再刪。
  @override
  Future<void> delete(String name) async {
    for (var i = 0; i < 20; i++) {
      final file = await _find(name);
      if (file == null) return;
      final response = await _send('$_api/${file.id}', 'DELETE');
      // 404：剛被別台刪掉，再查一次還有沒有別的同名檔。
      if (response.statusCode != 404) _ensureOk(response);
    }
    throw const SyncStoreException.file('Google 雲端硬碟裡的同名檔刪不完，稍後再試');
  }

  /// 讀一份同步資料檔的串流：先看 Content-Length，沒有或還不夠時邊收邊
  /// 計數，超過 [limit] 就停止下載。超限丟 [SyncStoreException.file]，只算
  /// 這一份失敗。
  static Future<Uint8List> _readLimited(
    Response<ResponseBody> response,
    int limit,
    String tooLarge,
  ) async {
    if (_declaredLength(response) > limit) {
      _cancel(response, SyncTransferStop.tooLarge);
      throw SyncStoreException.file(tooLarge);
    }
    final builder = BytesBuilder(copy: false);
    var received = 0;
    try {
      await for (final chunk
          in response.data?.stream ?? const Stream<Uint8List>.empty()) {
        received += chunk.length;
        if (received > limit) {
          _cancel(response, SyncTransferStop.tooLarge);
          throw SyncStoreException.file(tooLarge);
        }
        builder.add(chunk);
      }
    } on DioException catch (error) {
      throw _failure(error);
    }
    return builder.takeBytes();
  }

  static int _declaredLength(Response<ResponseBody> response) =>
      int.tryParse(response.headers.value(Headers.contentLengthHeader) ?? '') ??
      -1;

  /// 停止還在收的這一份；超限或確定不讀（404、錯誤狀態）時呼叫。
  static void _cancel(Response<ResponseBody> response, SyncTransferStop why) =>
      response.requestOptions.cancelToken?.cancel(why);

  /// 這一份請求自己的斷線開關：[cancel] 完成（使用者按了取消）時斷線。
  static CancelToken _tokenFor(Future<void>? cancel) {
    final token = CancelToken();
    cancel?.then((_) => token.cancel(SyncTransferStop.cancelled));
    return token;
  }

  /// 傳原檔（[transfer]）時一本可能幾百 MB：送出不限整段時間，改由
  /// [SyncUploadFile] 限兩段之間的閒置（[transferIdle]）；等伺服器回傳標頭
  /// （含大檔送完後伺服器處理）給 [syncTransferResponseTimeout]，下載內文的
  /// 閒置另在 [download] 外包 `Stream.timeout`。
  static Options _options(
    String method,
    String token,
    Map<String, Object?> headers,
    ResponseType type, {
    required bool transfer,
  }) => Options(
    method: method,
    headers: {'Authorization': 'Bearer $token', ...headers},
    responseType: type,
    validateStatus: (_) => true,
    sendTimeout: transfer ? Duration.zero : null,
    receiveTimeout: transfer ? syncTransferResponseTimeout : null,
  );

  /// 連線失敗換成給使用者看的原因；使用者按了取消的換成 [SyncCancelled]。
  static Exception _failure(DioException error) {
    if (error.type == DioExceptionType.cancel) {
      return switch (error.error) {
        SyncTransferStop.cancelled => const SyncCancelled(),
        SyncTransferStop.idle => const SyncStoreException('連線逾時，稍後再試'),
        _ => const SyncStoreException('連不上 Google 雲端硬碟，檢查網路'),
      };
    }
    return SyncStoreException(switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => '連線逾時，稍後再試',
      _ => '連不上 Google 雲端硬碟，檢查網路',
    });
  }

  /// 讀取請求遇到的是一時的限流或伺服器錯誤，值得稍等再試。
  static bool _transient(int status, Object? body) =>
      status == 429 || status >= 500 || (status == 403 && _rateLimited(body));

  /// 對確定可安全重送的讀取請求做有限次重試；等待加上隨機延遲，避免同時受限流的
  /// 裝置一起重送。
  Future<T> _retryRead<T>(
    Future<T> Function() attempt, {
    Future<void>? cancel,
  }) async {
    for (var retries = 0; ; retries++) {
      try {
        return await attempt();
      } on _DriveTransientFailure catch (error) {
        if (retries >= maxReadRetries) {
          _ensureOkStatus(error.status, error.body);
          rethrow;
        }
        final delay = Duration(
          milliseconds: (1000 << retries) + _jitter.nextInt(250),
        );
        if (cancel == null) {
          await _waitBeforeRetry(delay);
        } else {
          await Future.any<void>([
            _waitBeforeRetry(delay),
            cancel.then<void>((_) => throw const SyncCancelled()),
          ]);
        }
      }
    }
  }

  /// 帶上授權、用串流下載；401 同 [_send]，丟掉舊 token 再送一次。
  Future<Response<ResponseBody>> _sendStream(
    String url,
    String method, {
    Map<String, String> query = const {},
    Map<String, Object?> headers = const {},
    bool transfer = false,
    Future<void>? cancel,
  }) async {
    Future<Response<ResponseBody>> request() async {
      final token = await _auth.token(_account);
      try {
        return await _dio.request<ResponseBody>(
          url,
          cancelToken: _tokenFor(cancel),
          queryParameters: query,
          options: _options(
            method,
            token,
            headers,
            ResponseType.stream,
            transfer: transfer,
          ),
        );
      } on DioException catch (error) {
        throw _failure(error);
      }
    }

    Future<Response<ResponseBody>> attempt() async {
      var response = await request();
      if (response.statusCode == 401) {
        _cancel(response, SyncTransferStop.skipped);
        await _forget(response);
        response = await request();
      }
      final status = response.statusCode ?? 0;
      if (method == 'GET' && status == 403) {
        // 串流的 403 必須讀取原因才能分辨限流與權限不足。
        final body = await _peek(response);
        _cancel(response, SyncTransferStop.skipped);
        if (_rateLimited(body)) throw _DriveTransientFailure(status, body);
        _ensureOkStatus(status, body);
      }
      if (method == 'GET' && (status == 429 || status >= 500)) {
        _cancel(response, SyncTransferStop.skipped);
        throw _DriveTransientFailure(status);
      }
      return response;
    }

    return method == 'GET' ? _retryRead(attempt, cancel: cancel) : attempt();
  }

  /// 帶上授權送出；Google 說 token 失效（401）就丟掉、重取一次再送。[data]
  /// 是 [SyncUploadFile] 時每送一次都從頭讀一次。
  Future<Response<Uint8List>> _send(
    String url,
    String method, {
    Map<String, String> query = const {},
    Map<String, Object?> headers = const {},
    Object? data,
    bool transfer = false,
    Future<void>? cancel,
  }) async {
    Future<Response<Uint8List>> request() async {
      final token = await _auth.token(_account);
      final cancelToken = _tokenFor(cancel);
      final upload = data is SyncUploadFile
          ? data.open(() => cancelToken.cancel(SyncTransferStop.idle))
          : null;
      try {
        return await _dio.request<Uint8List>(
          url,
          data: upload?.stream ?? data,
          cancelToken: cancelToken,
          queryParameters: query,
          options: _options(
            method,
            token,
            headers,
            ResponseType.bytes,
            transfer: transfer,
          ),
        );
      } on DioException catch (error) {
        throw _failure(error);
      } finally {
        await upload?.close();
      }
    }

    Future<Response<Uint8List>> attempt() async {
      var response = await request();
      if (response.statusCode == 401) {
        await _forget(response);
        response = await request();
      }
      final status = response.statusCode ?? 0;
      if (method == 'GET' && _transient(status, response.data)) {
        throw _DriveTransientFailure(status, response.data);
      }
      return response;
    }

    return method == 'GET' ? _retryRead(attempt, cancel: cancel) : attempt();
  }

  /// 丟掉這次請求用的 token，下次重取。
  Future<void> _forget(Response<Object?> response) async {
    final stale = response.requestOptions.headers['Authorization'];
    if (stale is String && stale.startsWith('Bearer ')) {
      await _auth.forget(stale.substring(7));
    }
  }

  static void _ensureOk(Response<Object?> response) =>
      _ensureOkStatus(response.statusCode ?? 0, response.data);

  /// 串流回應的錯誤：限流的 403 要讀一點錯誤內容才認得出來（[Response.data]
  /// 是 [ResponseBody]，不先收下來就看不到原因）。
  static Future<void> _ensureOkStream(Response<ResponseBody> response) async {
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) return;
    Uint8List? data;
    if (status == 403) data = await _peek(response);
    _cancel(response, SyncTransferStop.skipped);
    _ensureOkStatus(status, data);
  }

  /// 錯誤內容的前 64 KB；超過就停，不把一個超大的錯誤頁收進記憶體。
  static Future<Uint8List> _peek(Response<ResponseBody> response) async {
    final builder = BytesBuilder(copy: false);
    const limit = 64 * 1024;
    try {
      await for (final chunk
          in response.data?.stream ?? const Stream<Uint8List>.empty()) {
        if (builder.length + chunk.length <= limit) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, limit - builder.length));
          break;
        }
      }
    } on DioException {
      // 讀不到錯誤內容就照狀態碼判斷。
    }
    return builder.takeBytes();
  }

  static void _ensureOkStatus(int status, Object? data) {
    if (status >= 200 && status < 300) return;
    // 整個空間都用不了的才中止整輪：授權失效（401）、被限流（429，或 403
    // 帶著限流的原因）、伺服器故障（5xx）。其他（403 拒絕存取這份檔、404
    // 這類）只算這一份檔案的事，其他檔案照常同步（#205）。
    if (status == 401) {
      throw const SyncStoreException('Google 帳號的授權失效了，到「同步空間」重新登入');
    }
    if (status == 429 || (status == 403 && _rateLimited(data))) {
      throw SyncStoreException('Google 雲端硬碟要求放慢速度（HTTP $status），稍後再試');
    }
    if (status >= 500) {
      throw SyncStoreException('Google 雲端硬碟暫時無法使用（HTTP $status），稍後再試');
    }
    if (status == 403) {
      throw const SyncStoreException.file('Google 雲端硬碟拒絕存取（HTTP 403），稍後再試');
    }
    throw SyncStoreException.file('Google 雲端硬碟回應錯誤（HTTP $status）');
  }

  /// Google 限流時回 403，錯誤內容的原因是 `userRateLimitExceeded`、
  /// `rateLimitExceeded`（新格式寫成 `RATE_LIMIT_EXCEEDED`）。
  static bool _rateLimited(Object? data) {
    final text = switch (data) {
      final Uint8List bytes => utf8.decode(bytes, allowMalformed: true),
      final String text => text,
      _ => '',
    }.toLowerCase();
    return text.contains('ratelimitexceeded') ||
        text.contains('rate_limit_exceeded');
  }
}

/// HTTP 已有明確暫時性回應；只用於安全重送的讀取請求。
class _DriveTransientFailure implements Exception {
  const _DriveTransientFailure(this.status, [this.body]);

  final int status;
  final Object? body;
}
