import 'dart:convert';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/interceptors/lenient_cookie_manager.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/utils/network_utils.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

/// 書源的 Cookie 罐，存在 [directory] 裡，重開 App 照樣是登入的。檔案的位置
/// 與格式同 [PersistCookieJar]，補上它在好幾個請求同時進行時的缺口：
///
/// - 還沒讀過的網站先回了 Cookie（轉址過去、一開 App 就平行抓）：先把存著的
///   讀進來再加。它會直接拿記憶體裡的整份重寫，存著的登入就沒了。
/// - 同一個網站同時讀好幾次：只讀一次檔，晚讀完的不把剛收到的蓋回舊的。
/// - 讀到寫壞的檔：那個網站當成沒登入，這次請求照樣送出。
/// - 從檔案讀進來的：和剛收到的一樣，[hostCookies] 逐條讀得到。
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
      // `cookie_jar` 把讀進來的 Cookie 放在宣告成別種型別的 Map 裡，只有它
      // 自己讀得了；換成和剛收到的一樣，[hostCookies] 才讀得到值。
      if (hostCookies[uri.host] case final loaded?) {
        hostCookies[uri.host] = {
          for (final MapEntry(key: path, value: byName)
              in loaded.cast<String, Map<String, dynamic>>().entries)
            path: Map<String, SerializableCookie>.from(byName),
        };
      }
    } on FileSystemException {
      // 一時讀不到，檔案還在：不當成沒登入，不然之後一存就蓋掉它。
      rethrow;
    } catch (error) {
      // 內容讀不懂，檔案已經刪掉（[deleteHostCookiesWhenLoadFailed]）。錯誤的
      // 原文帶著 Cookie 的值，只記是哪一種。
      AppLog.w('有個網站的 Cookie 檔讀不懂，當成沒登入：${error.runtimeType}');
    }
  }

  /// [sites] 這些網域與它們的子網域存著的 Cookie 全部讀進記憶體
  /// （[hostCookies]）：這次開 App 還沒連過的子網域也在內。有一個讀不到時
  /// 其他的照樣讀完，再丟出它的錯誤。
  Future<void> loadSites(Set<String> sites) async {
    await _open();
    await Future.wait([
      for (final host in await _savedHosts())
        if (sites.any((site) => _inSite(host, site)))
          _load(Uri(scheme: 'https', host: host)),
    ]);
  }

  /// 有 AI 工作在收要遮的秘密時（[watchSecrets]），連到 [uri] 就把那個網站
  /// 存著的全部記進去（ADR 0054）。讀不到只記下來，請求照樣送出。
  Future<void> _noteSite(Uri uri) async {
    final site = NetworkUtils.getSubDomain('$uri');
    try {
      await loadSites({site});
    } catch (error) {
      AppLog.w('有個網站的 Cookie 讀不完整，沒辦法全部遮掉：${error.runtimeType}');
    }
    noteSecrets(siteCookieValues(this, site));
  }

  /// 檔案裡存了哪些網站：`cookie_jar` 的清單，它沒有給別人讀。寫壞的清單在
  /// [_open] 時已經刪掉。
  Future<List<String>> _savedHosts() async {
    final index = await storage.read('.index');
    if (index == null || index.isEmpty) return const [];
    return (json.decode(index) as List).cast<String>();
  }

  @override
  Future<List<Cookie>> loadForRequest(Uri uri) async {
    await _load(uri);
    if (watchingSecrets) await _noteSite(uri);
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

bool _inSite(String host, String site) =>
    host == site || host.endsWith('.$site');

/// [jar] 的記憶體裡 [site] 這個網域與它的子網域，每個路徑的 Cookie 值。
Iterable<String> siteCookieValues(DefaultCookieJar jar, String site) sync* {
  for (final cookies in [jar.hostCookies, jar.domainCookies]) {
    for (final MapEntry(key: domain, value: paths) in cookies.entries) {
      if (!_inSite(domain, site)) continue;
      for (final path in paths.values) {
        for (final saved in path.values) {
          yield cookieValueForRequest(saved.cookie);
        }
      }
    }
  }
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
