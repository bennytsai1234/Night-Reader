import 'dart:convert';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

/// 書源的 Cookie 罐，存在 [directory] 裡，重開 App 照樣是登入的。檔案的位置
/// 與格式同 [PersistCookieJar]，補上它在好幾個請求同時進行時的缺口：
///
/// - 還沒讀過的網站先回了 Cookie（轉址過去、一開 App 就平行抓）：先把存著的
///   讀進來再加。它會直接拿記憶體裡的整份重寫，存著的登入就沒了。
/// - 同一個網站同時讀好幾次：只讀一次檔，晚讀完的不把剛收到的蓋回舊的。
/// - 讀到寫壞的檔：那個網站當成沒登入，這次請求照樣送出。
class SourceCookieJar extends PersistCookieJar {
  SourceCookieJar(String directory) : super(storage: _CookieFiles(directory));

  Future<void>? _opened;
  final Map<String, Future<void>> _loading = {};

  /// 讀出存了哪些網站，只做一次。平行做的話，晚做完的會把這段時間剛存的
  /// 網站從清單裡拿掉。
  Future<void> _open() async {
    final opening = _opened ??= forceInit();
    try {
      await opening;
    } catch (_) {
      if (identical(_opened, opening)) _opened = null;
      rethrow;
    }
  }

  /// [uri] 這個網站存著的 Cookie 讀進記憶體；讀過的不再讀檔。
  Future<void> _load(Uri uri) async {
    await _open();
    if (hostCookies.containsKey(uri.host)) return;
    await (_loading[uri.host] ??= _readHost(uri).whenComplete(() {
      _loading.remove(uri.host);
    }));
  }

  Future<void> _readHost(Uri uri) async {
    try {
      await super.loadForRequest(uri);
    } on FileSystemException {
      // 一時讀不到，檔案還在：不當成沒登入，不然之後一存就蓋掉它。
      rethrow;
    } catch (error) {
      // 內容讀不懂，檔案已經刪掉（[deleteHostCookiesWhenLoadFailed]）。錯誤的
      // 原文帶著 Cookie 的值，只記是哪一種。
      AppLog.w('有個網站的 Cookie 檔讀不懂，當成沒登入：${error.runtimeType}');
    }
  }

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async {
    await _load(uri);
    return super.loadForRequest(uri);
  }

  @override
  Future<void> saveFromResponse(Uri uri, List<Cookie> cookies) async {
    await _load(uri);
    await super.saveFromResponse(uri, cookies);
  }

  @override
  Future<void> delete(Uri uri, [bool withDomainSharedCookie = false]) async {
    await _open();
    // 正在讀這個網站的檔：讀完才刪，不然晚到的舊登入會放回來。
    if (_loading[uri.host] case final loading?) await _settled(loading);
    await super.delete(uri, withDomainSharedCookie);
  }

  @override
  Future<void> deleteAll() async {
    await _open();
    if (_loading.isNotEmpty) {
      await Future.wait([..._loading.values.map(_settled)]);
    }
    await super.deleteAll();
  }

  /// 讀完就好，讀不到也照樣往下刪。
  static Future<void> _settled(Future<void> loading) =>
      loading.then((_) {}, onError: (_) {});
}

/// Cookie 檔。同時搜尋幾百個書源時，每個網站都會重寫「存了哪些網站」那一份：
/// 直接寫的話，幾次寫入交錯在一起，檔案就壞了，下次開 App 所有網站都變成
/// 沒登入。這裡一次只動一個檔，寫好才換上去，App 中途被關掉也留著舊的那份。
class _CookieFiles implements Storage {
  _CookieFiles(this._root);

  final String _root;
  late String _directory;
  final Lock _lock = Lock();

  /// 排著還沒開始寫的。同一個檔又要寫時換成新的內容，不多寫一次。
  final Map<String, _Write> _queued = {};

  @override
  Future<void> init(bool persistSession, bool ignoreExpires) async {
    // 資料夾名稱照 cookie_jar 4.x 的 FileStorage，已經存著的照樣讀得到。
    _directory = p.join(
      _root,
      'ie${ignoreExpires ? 1 : 0}_ps${persistSession ? 1 : 0}',
    );
    await Directory(_directory).create(recursive: true);
  }

  File _file(String key) => File(p.join(_directory, key));

  @override
  Future<String?> read(String key) => _lock.synchronized(() async {
    final file = _file(key);
    if (!await file.exists()) return null;
    return utf8.decode(await file.readAsBytes(), allowMalformed: true);
  });

  @override
  Future<void> write(String key, String value) {
    if (_queued[key] case final waiting?) {
      waiting.value = value;
      return waiting.done;
    }
    final write = _queued[key] = _Write(value);
    return write.done = _lock.synchronized(() async {
      if (identical(_queued[key], write)) _queued.remove(key);
      await Directory(_directory).create(recursive: true);
      final temp = await _file('.writing').writeAsString(write.value);
      await temp.rename(_file(key).path);
    });
  }

  @override
  Future<void> delete(String key) {
    // 這之後才寫的排在刪除後面，不併進前面那一次。
    _queued.remove(key);
    return _lock.synchronized(() async {
      final file = _file(key);
      if (await file.exists()) await file.delete();
    });
  }

  @override
  Future<void> deleteAll(List<String> keys) {
    _queued.clear();
    return _lock.synchronized(() async {
      final directory = Directory(_directory);
      if (await directory.exists()) await directory.delete(recursive: true);
    });
  }
}

class _Write {
  _Write(this.value);

  String value;
  late final Future<void> done;
}
