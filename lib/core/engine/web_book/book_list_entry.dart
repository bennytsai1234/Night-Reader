import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

typedef BookVisibilityKeys = ({String hide, String show, bool bySite});

/// 只有書單才知道一筆結果和同頁的其他書有何不同。放在書源 isolate 判斷，
/// 不在這裡丟掉書，讓讀者能放回，也不影響校驗、換源與書源除錯。
class BookListEntry extends SearchBook {
  BookListEntry({
    required super.origin,
    required super.originName,
    required super.originOrder,
    required super.type,
    required super.variable,
  }) : super(bookUrl: '', name: '');

  bool missingLink = false;
  bool suspicious = false;

  static final _promotion = RegExp(
    r'廣告|广告|立即(?:下載|下载|領取|领取|註冊|注册)|點擊(?:下載|領取)|点击(?:下载|领取)|限時優惠|限时优惠',
  );

  /// 計算識別碼留在解析書單和讀回搜尋結果的 isolate。沒有獨立連結的
  /// 不能拿整頁的網址當識別碼，否則這一頁只剩第一本能放回。
  late final BookVisibilityKeys _keys;

  static bool missing(SearchBook book) =>
      book.bookUrl.trim().isEmpty || book is BookListEntry && book.missingLink;

  static String identity(SearchBook book) => missing(book)
      ? jsonEncode([book.name, book.author ?? ''])
      : book.bookUrl.trim();

  static BookVisibilityKeys keysOf(SearchBook book) =>
      book is BookListEntry ? book._keys : _makeKeys(book);

  static BookVisibilityKeys _makeKeys(SearchBook book, {String? site}) {
    // 同一個書源的外站才一起藏。只存識別碼，不把請求參數帶進偏好。
    String id(String value) => sha256
        .convert(utf8.encode(jsonEncode([book.origin, value])))
        .toString();
    final item = id(identity(book));
    site ??= missing(book) ? '' : _host(book.bookUrl);
    final origin = _host(book.origin);
    final group = site.isNotEmpty && origin.isNotEmpty && site != origin;
    return (
      hide: group ? 'site:${id(site)}' : 'hide:$item',
      show: 'show:$item',
      bySite: group,
    );
  }

  static String _host(String url) {
    final uri = Uri.tryParse(url);
    return uri != null && (uri.scheme == 'https' || uri.scheme == 'http')
        ? uri.host
        : '';
  }

  static void classify(BookSource source, List<BookListEntry> books) {
    // 要有至少兩本、過半數的書連往同一網站，才拿來作比較。沒有主站的
    // 混合清單與逐本分流的聚合源都不猜。只比網址的主機，不比路徑與參數。
    final counts = <String, int>{};
    final hosts = <String>[];
    String? majority;
    for (final book in books) {
      final site = book.missingLink ? '' : _host(book.bookUrl);
      book._keys = _makeKeys(book, site: site);
      hosts.add(site);
      if (site.isEmpty) continue;
      final count = counts[site] = (counts[site] ?? 0) + 1;
      if (count > books.length ~/ 2) majority = site;
    }
    if (majority == null || books.length < 3 || source.isAggregateSource) {
      return;
    }
    for (final (index, book) in books.indexed) {
      final site = hosts[index];
      if (book.missingLink || (site.isNotEmpty && site != majority)) {
        book.suspicious =
            (book.author ?? '').trim().isEmpty ||
            _promotion.hasMatch(book.name);
      }
    }
  }

  // 背景搜尋按書源存，讀回時可能已經過精準搜尋篩選，不能再拿來推算整頁。
  BookListEntry.restored(
    SearchBook book, {
    required this.missingLink,
    required this.suspicious,
  }) : super(
         bookUrl: book.bookUrl,
         name: book.name,
         author: book.author,
         kind: book.kind,
         coverUrl: book.coverUrl,
         intro: book.intro,
         wordCount: book.wordCount,
         latestChapterTitle: book.latestChapterTitle,
         origin: book.origin,
         originName: book.originName,
         originOrder: book.originOrder,
         type: book.type,
         addTime: book.addTime,
         variable: book.variable,
         tocUrl: book.tocUrl,
         respondTime: book.respondTime,
       ) {
    _keys = _makeKeys(this);
  }
}
