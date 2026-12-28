/// 「a=1; b=2」轉成 Map，同 Legado `CookieStore.cookieToMap`：沒有 `=`
/// 的項目與空值略過。
Map<String, String> parseCookieHeader(String cookie) {
  final cookieMap = <String, String>{};
  if (cookie.trim().isEmpty) return cookieMap;

  for (final pair in cookie.split(';')) {
    final eq = pair.indexOf('=');
    if (eq < 0) continue;
    final key = pair.substring(0, eq).trim();
    final value = pair.substring(eq + 1).trim();
    if (value.isNotEmpty) cookieMap[key] = value;
  }
  return cookieMap;
}
