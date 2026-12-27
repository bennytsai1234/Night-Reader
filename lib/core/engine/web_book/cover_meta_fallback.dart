import 'package:html_unescape/html_unescape.dart';

import '../../utils/network_utils.dart';

final _unescape = HtmlUnescape();

const _metaCoverKeys = {
  'og:image',
  'og:image:url',
  'og:image:secure_url',
  'twitter:image',
  'twitter:image:src',
  'image',
  'thumbnail',
  'thumbnailurl',
  'cover',
  'book:cover',
  'itemprop:image',
};

const _coverAttributeHints = [
  'cover',
  '封面',
  'bookimg',
  'book-img',
  'poster',
  'thumbnail',
  'thumb',
];

/// 書源規則沒解析到封面時，從詳情頁 HTML 的 meta/link/img 再撈一次。
/// 只接受 resolve 後是 http(s) 的網址；找不到回 null。
String? extractCoverUrlFromHtml(String? html, String baseUrl) {
  final text = html?.trim() ?? '';
  if (text.isEmpty) return null;

  for (final match in RegExp(
    r'<meta\b[^>]*>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(text)) {
    final attrs = _attributes(match.group(0)!);
    final key = (attrs['property'] ?? attrs['name'] ?? attrs['itemprop'] ?? '')
        .trim()
        .toLowerCase();
    if (!_metaCoverKeys.contains(key)) continue;
    final resolved = _resolve(attrs['content'], baseUrl);
    if (resolved != null) return resolved;
  }

  for (final match in RegExp(
    r'<link\b[^>]*>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(text)) {
    final attrs = _attributes(match.group(0)!);
    final rel = (attrs['rel'] ?? '').trim().toLowerCase();
    if (!rel.split(RegExp(r'\s+')).contains('image_src') &&
        !rel.contains('apple-touch-icon')) {
      continue;
    }
    final resolved = _resolve(attrs['href'], baseUrl);
    if (resolved != null) return resolved;
  }

  for (final match in RegExp(
    r'<img\b[^>]*>',
    caseSensitive: false,
    dotAll: true,
  ).allMatches(text)) {
    final attrs = _attributes(match.group(0)!);
    final haystack = [
      attrs['class'] ?? '',
      attrs['id'] ?? '',
      attrs['alt'] ?? '',
      attrs['src'] ?? '',
    ].join(' ').toLowerCase();
    if (!_coverAttributeHints.any(haystack.contains)) continue;
    final resolved =
        _resolve(attrs['data-src'], baseUrl) ??
        _resolve(attrs['data-original'], baseUrl) ??
        _resolve(attrs['src'], baseUrl);
    if (resolved != null) return resolved;
  }
  return null;
}

Map<String, String> _attributes(String tag) {
  final attrs = <String, String>{};
  final pattern = RegExp(
    r'''([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))''',
    dotAll: true,
  );
  for (final match in pattern.allMatches(tag)) {
    final value = match.group(2) ?? match.group(3) ?? match.group(4) ?? '';
    attrs[match.group(1)!.toLowerCase()] = _unescape.convert(value).trim();
  }
  return attrs;
}

String? _resolve(String? raw, String baseUrl) {
  final value = raw?.trim() ?? '';
  if (value.isEmpty) return null;
  if (value.toLowerCase().startsWith('data:')) return null;
  final resolved = NetworkUtils.getAbsoluteURL(baseUrl, value).trim();
  final lower = resolved.toLowerCase();
  if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
    return null;
  }
  return resolved;
}
