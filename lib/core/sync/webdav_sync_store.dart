import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'sync_limits.dart';
import 'sync_store.dart';
import 'sync_http.dart';

/// 放在 WebDAV（堅果雲、Nextcloud、NAS）的同步空間，同 Legado：使用者填網址、
/// 帳號、密碼，同步檔放在那個網址底下的 [folder] 資料夾。
class WebDavSyncStore implements SyncStore {
  WebDavSyncStore({
    required String url,
    required String user,
    required String password,
    Dio? dio,
    this.maxDataFileBytes = SyncLimits.maxDataFileBytes,
    this.transferIdle = syncTransferIdle,
  }) : _root = _withSlash(url.trim()),
       _auth = 'Basic ${base64.encode(utf8.encode('$user:$password'))}',
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 15),
               sendTimeout: const Duration(seconds: 30),
               receiveTimeout: const Duration(seconds: 30),
             ),
           );

  static const String folder = 'NightReader/';

  /// 一種同步資料檔讀進記憶體的上限；測試換成小數字。
  @override
  final int maxDataFileBytes;

  /// 傳原檔時兩段內容之間多久沒有動靜就算逾時；測試換成短的。
  final Duration transferIdle;

  /// 上次讀到或寫上去的 [dailySyncFileName]，與問「還是這一版嗎」要送的
  /// （`If-None-Match`）。
  ({SyncFile file, String unless})? _kept;

  final String _root;
  final String _auth;
  final Dio _dio;

  static String _withSlash(String url) => url.endsWith('/') ? url : '$url/';

  String get _folderUrl => '$_root$folder';

  String _fileUrl(String name) => '$_folderUrl${Uri.encodeComponent(name)}';

  @override
  Future<void> check() async {
    final uri = Uri.tryParse(_root);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw const SyncStoreException('網址不對，要以 https:// 開頭');
    }
    final response = await _send(_root, 'PROPFIND', headers: {'Depth': '0'});
    if (response.statusCode == 404) {
      throw const SyncStoreException('這個網址找不到 WebDAV');
    }
    _ensureOk(response, probe: true);
    await _makeFolder();
  }

  @override
  Future<SyncFile?> read(String name) async {
    final kept = name == dailySyncFileName ? _kept : null;
    final response = await _sendStream(
      _fileUrl(name),
      'GET',
      headers: {'If-None-Match': ?kept?.unless},
    );
    if (response.statusCode == 404) {
      stopTransfer(response, SyncTransferStop.skipped);
      return null;
    }
    if (kept != null && response.statusCode == HttpStatus.notModified) {
      stopTransfer(response, SyncTransferStop.skipped);
      return kept.file;
    }
    _ensureOkStream(response);
    final bytes = await readLimited(
      response,
      maxDataFileBytes,
      SyncLimits.dataFileTooLargeMessage,
      failure: _failure,
    );
    return _keep(
      name,
      utf8.decode(bytes, allowMalformed: true),
      response.headers.value('etag'),
    );
  }

  /// [etag] 是伺服器給的原文。壓縮過的多了 `-gzip`（[_strongEtag]），有沒有
  /// 加的兩種都問，哪一種寫法的伺服器都認得出沒變。
  SyncFile _keep(String name, String content, String? etag) {
    final file = SyncFile(content, version: _strongEtag(etag));
    if (name == dailySyncFileName) {
      _kept = switch (file.version) {
        final version? => (
          file: file,
          unless: version == etag ? version : '$version, $etag',
        ),
        null => null,
      };
    }
    return file;
  }

  @override
  Future<String?> version(String name) async {
    final response = await _send(_fileUrl(name), 'HEAD');
    if (response.statusCode == 404) return null;
    _ensureOk(response);
    return _strongEtag(response.headers.value('etag'));
  }

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async {
    SyncLimits.checkDataFile(content, maxDataFileBytes);
    final bytes = utf8.encode(content);
    final response = await _put(
      name,
      bytes,
      headers: {
        Headers.contentTypeHeader: 'application/json; charset=utf-8',
        'If-Match': ?ifVersion,
        if (ifAbsent) 'If-None-Match': '*',
      },
    );
    if (response.statusCode == 412) throw const SyncConflict();
    _ensureOk(response);
    // 伺服器照原樣存下才會在寫入的回應給 ETag（RFC 9110 9.3.4）；沒給就等
    // 下次讀的時候再記。
    _keep(name, content, response.headers.value('etag'));
  }

  @override
  Future<void> upload(String name, String path, {Future<void>? cancel}) async {
    final length = await File(path).length();
    final response = await _put(
      name,
      SyncUploadFile(path, idle: transferIdle),
      headers: {
        Headers.contentTypeHeader: 'application/octet-stream',
        Headers.contentLengthHeader: '$length',
      },
      transfer: true,
      cancel: cancel,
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
    final response = await _sendStream(
      _fileUrl(name),
      'GET',
      transfer: true,
      cancel: cancel,
    );
    if (response.statusCode == 404) {
      stopTransfer(response, SyncTransferStop.skipped);
      return false;
    }
    _ensureOkStream(response);
    Never fail() {
      stopTransfer(response, SyncTransferStop.tooLarge);
      throw SyncStoreException.file(tooLarge);
    }

    if (declaredLength(response) > maxBytes) fail();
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
      stopTransfer(response, SyncTransferStop.idle);
      throw const SyncStoreException('連線逾時，稍後再試');
    } on DioException catch (error) {
      throw _failure(error);
    }
    return true;
  }

  @override
  Future<void> delete(String name) async {
    final response = await _send(_fileUrl(name), 'DELETE');
    if (response.statusCode == 404) return;
    _ensureOk(response);
  }

  /// 資料夾還沒建（第一次同步、或被使用者刪掉）時 WebDAV 回 409 或 404，
  /// 建好再寫一次。
  Future<Response<Uint8List>> _put(
    String name,
    Object data, {
    required Map<String, Object?> headers,
    bool transfer = false,
    Future<void>? cancel,
  }) async {
    Future<Response<Uint8List>> put() => _send(
      _fileUrl(name),
      'PUT',
      headers: headers,
      data: data,
      transfer: transfer,
      cancel: cancel,
    );
    var response = await put();
    if (response.statusCode == 409 || response.statusCode == 404) {
      await _makeFolder();
      response = await put();
    }
    return response;
  }

  Future<void> _makeFolder() async {
    final response = await _send(_folderUrl, 'MKCOL');
    // 405：資料夾已經在了。
    if (response.statusCode == 405) return;
    _ensureOk(response);
  }

  /// 串流回應不是成功狀態時先取消，不讓回應內容繼續收。
  static void _ensureOkStream(Response<ResponseBody> response) {
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) return;
    stopTransfer(response, SyncTransferStop.skipped);
    _ensureOk(response);
  }

  /// 傳原檔（[transfer]）時一本可能幾百 MB：送出不限整段時間，改由
  /// [SyncUploadFile] 限兩段之間的閒置（[transferIdle]）；等伺服器回傳標頭
  /// （含大檔送完後伺服器處理）給 [syncTransferResponseTimeout]，下載內文的
  /// 閒置另在 [download] 外包 `Stream.timeout`。
  static Options _options(
    String method,
    Map<String, Object?> headers,
    ResponseType type, {
    required bool transfer,
  }) => Options(
    method: method,
    headers: headers,
    responseType: type,
    validateStatus: (_) => true,
    followRedirects: false,
    sendTimeout: transfer ? Duration.zero : null,
    receiveTimeout: transfer ? syncTransferResponseTimeout : null,
  );

  Future<Response<ResponseBody>> _sendStream(
    String url,
    String method, {
    Map<String, Object?> headers = const {},
    bool transfer = false,
    Future<void>? cancel,
  }) async {
    try {
      return await _dio.request<ResponseBody>(
        url,
        cancelToken: transferToken(cancel),
        options: _options(
          method,
          {'Authorization': _auth, ...headers},
          ResponseType.stream,
          transfer: transfer,
        ),
      );
    } on DioException catch (error) {
      throw _failure(error);
    }
  }

  /// [data] 是 [SyncUploadFile] 時每送一次（含重試）都從頭讀一次。
  Future<Response<Uint8List>> _send(
    String url,
    String method, {
    Map<String, Object?> headers = const {},
    Object? data,
    bool transfer = false,
    Future<void>? cancel,
  }) async {
    final token = transferToken(cancel);
    final upload = data is SyncUploadFile
        ? data.open(() => token.cancel(SyncTransferStop.idle))
        : null;
    try {
      return await _dio.request<Uint8List>(
        url,
        data: upload?.stream ?? data,
        cancelToken: token,
        options: _options(
          method,
          {'Authorization': _auth, ...headers},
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

  /// 連線失敗換成給使用者看的原因；使用者按了取消的換成 [SyncCancelled]。
  static Exception _failure(DioException error) {
    if (error.type == DioExceptionType.cancel) {
      return switch (error.error) {
        SyncTransferStop.cancelled => const SyncCancelled(),
        SyncTransferStop.idle => const SyncStoreException('連線逾時，稍後再試'),
        _ => const SyncStoreException('連不上同步空間，檢查網址與網路'),
      };
    }
    return SyncStoreException(switch (error.type) {
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.receiveTimeout => '連線逾時，稍後再試',
      DioExceptionType.badCertificate => '同步空間的憑證有問題',
      _ => '連不上同步空間，檢查網址與網路',
    });
  }

  /// 401 是帳號密碼不對，整個空間都用不了。403 在試連根目錄時也當成帳號密碼
  /// 不對（[probe]）；讀寫某一份檔案時只是這一份被拒絕，其他檔案照常同步。
  static void _ensureOk(Response<Object?> response, {bool probe = false}) {
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) return;
    if (status == 401 || (probe && status == 403)) {
      throw const SyncStoreException('帳號或密碼不對');
    }
    // 被限流（429）、伺服器故障（5xx）是整個空間暫時用不了，後面的檔也
    // 一樣，同 Google 雲端硬碟。
    if (status == 429 || status >= 500) {
      throw SyncStoreException('同步空間暫時無法使用（HTTP $status），稍後再試');
    }
    if (status == 403) {
      throw const SyncStoreException.file('同步空間拒絕存取這份檔案（HTTP 403）');
    }
    throw SyncStoreException.file('同步空間回應錯誤（HTTP $status）');
  }

  /// 只用強 ETag 做寫入前的比對：弱 ETag（`W/` 開頭）在 If-Match 裡一律
  /// 不相符，帶了就永遠寫不進去。
  ///
  /// Apache 壓縮回應時在 ETag 後面加 `-gzip`（`"abc-gzip"`，舊版加在引號
  /// 外面），寫入時卻只認原本的：照原樣帶回去，每次都被當成別台搶先寫了，
  /// 重讀、重寫好幾次，最後不比版本硬寫。去掉才對得上。
  static String? _strongEtag(String? etag) {
    if (etag == null || etag.isEmpty || etag.startsWith('W/')) return null;
    final plain = etag.replaceFirst(RegExp(r'-gzip(?="?$)'), '');
    // 不是引號包住的不合規定，送回去也比不了。
    return plain.length > 2 && plain.startsWith('"') && plain.endsWith('"')
        ? plain
        : etag;
  }
}
