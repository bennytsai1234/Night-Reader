/// 書源存在快取（`CacheManager`）裡、只有夜讀自己讀寫的資料：登入資訊、
/// 登入標頭、書源變數、規則變數（`BaseSource`）與 jsLib 的網址片段。這些鍵
/// 和規則 JS 的 `cache.*` 分開放，一個書源的程式讀不到、也改不了別的書源的
/// 這些資料；書源程式用 `cache.put` 存的任意鍵（`v_token`、`userInfo_x`）照
/// 常讀寫（ADR 0089）。
///
/// 備份與同步對外照舊用 Legado 的鍵名（`userInfo_<書源>`、`v_<書源>_<名稱>`
/// 這些）：[exportKey]、[importKey] 互相換算，舊版的備份照樣還原得回來。
abstract final class SourceCacheKeys {
  /// 書源的資料存的鍵以這段開頭。開頭的控制字元不會出現在 Legado 書源的
  /// 鍵裡；規則 JS 真的給了這種鍵也換到 [_escaped] 底下（[ofJs]）。
  static const String _protected = '\u0001source:';

  /// 規則 JS 給的、以控制字元 `\u0001` 開頭的鍵存在這段底下。
  static const String _escaped = '\u0001js:';

  /// Legado 鍵名 [legacyKey] 存的鍵。
  static String protect(String legacyKey) => '$_protected$legacyKey';

  /// 規則 JS `cache.*` 的鍵 [key] 存的鍵：永遠不落在書源的資料那邊。
  static String ofJs(String key) =>
      key.startsWith('\u0001') ? '$_escaped$key' : key;

  /// 備份與同步帶出去的鍵（Legado 鍵名）；看起來像書源的資料、其實是規則
  /// JS 自己存的鍵不帶（null）：還原時會被當成書源的資料
  /// （[importKey]），等於讓一個書源替別的書源寫登入資料。
  static String? exportKey(String stored) {
    if (stored.startsWith(_protected)) {
      return stored.substring(_protected.length);
    }
    final key = stored.startsWith(_escaped)
        ? stored.substring(_escaped.length)
        : stored;
    return isLegacyProtected(key) ? null : key;
  }

  /// 備份或同步帶進來的鍵 [key]（Legado 鍵名）存的鍵。[sourceKeys] 是這台
  /// 已有的書源，網址不是 `http://` 這類寫法的書源的規則變數靠它認出。
  static String importKey(
    String key, {
    Iterable<String> sourceKeys = const [],
  }) =>
      isLegacyProtected(key, sourceKeys: sourceKeys) ? protect(key) : ofJs(key);

  /// 存的鍵 [stored] 是登入資訊、登入標頭或書源變數：值不給 AI 看
  /// （`noteSecrets`，ADR 0054）。
  static bool holdsLogin(String stored) =>
      stored.startsWith(_protected) &&
      _wholeKeyPrefixes.any(
        (prefix) => stored.startsWith(prefix, _protected.length),
      );

  static const List<String> _wholeKeyPrefixes = [
    'userInfo_',
    'loginHeader_',
    'sourceVariable_',
  ];

  static final RegExp _jsLib = RegExp(r'^jsLib_[0-9a-f]{32}$');

  /// 書源的身分看起來像網址（`https://…`）或 AI 修書源的草稿（`draft:…`）。
  static final RegExp _urlLikeIdentity = RegExp(
    r'^(?:draft:|[A-Za-z][A-Za-z0-9+.\-]*://)',
  );

  /// Legado 鍵名 [key] 是書源的資料：登入資訊、登入標頭、書源變數
  /// （`userInfo_<書源>` 這些）要書源那段像網址或等於 [sourceKeys] 之一；
  /// 規則變數（`v_<書源>_<名稱>`）要書源那段像網址或以 [sourceKeys] 之一
  /// 開頭。書源程式自己存的 `userInfo_x`、`v_token` 這類不算。
  static bool isLegacyProtected(
    String key, {
    Iterable<String> sourceKeys = const [],
  }) {
    for (final prefix in _wholeKeyPrefixes) {
      if (key.length > prefix.length && key.startsWith(prefix)) {
        final source = key.substring(prefix.length);
        return _urlLikeIdentity.hasMatch(source) || sourceKeys.contains(source);
      }
    }
    if (_jsLib.hasMatch(key)) return true;
    if (!key.startsWith('v_')) return false;
    final rest = key.substring(2);
    if (_urlLikeIdentity.hasMatch(rest)) return true;
    return sourceKeys.any(
      (source) => source.isNotEmpty && rest.startsWith('${source}_'),
    );
  }
}
