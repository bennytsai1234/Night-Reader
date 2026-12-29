import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/utils/network_utils.dart';

/// 讀者的選擇用的識別碼。[site] 是空的時候這本書不跟著整個網站一起藏。
typedef BookVisibilityKeys = ({String hide, String show, String site});

/// 一筆結果連到的網站和這個書源的關係。
enum BookSite {
  /// 書源自己的網站、換過網域後大多數書所在的網站，或聚合源。
  own,

  /// 同頁看不出是不是外站，例如只搜到一本。讀者之前藏過這個網站就照藏，
  /// 這次只藏這一筆。
  unclear,

  /// 同頁其他書在書源自己的網站，只有它連到外面。
  outside,
}

/// 只有書單才知道一筆結果和同頁的其他書有何不同。放在書源 isolate 判斷，
/// 不在這裡丟掉書，讓讀者能放回，也不影響校驗、換源與書源除錯。
class BookListEntry extends SearchBook {
  BookListEntry({
    required super.origin,
    required super.originName,
    required super.originOrder,
    required super.type,
    required super.variable,
    this.reversedList = false,
  }) : super(bookUrl: '', name: '');

  /// 書單顯示的先後與解析相反。換源挑第一筆可用結果時仍依解析順序。
  final bool reversedList;
  bool missingLink = false;
  bool suspicious = false;
  BookSite site = BookSite.unclear;

  static final _promotion = RegExp(
    '廣告|广告|推廣|推广|限時優惠|限时优惠'
    '|(?:立即|點擊|点击|馬上|马上|免費|免费|掃碼|扫码)'
    '(?:下載|下载|領取|领取|註冊|注册|安裝|安装|觀看|观看|進入|进入)'
    r'|(?:app|客戶端|客户端|安裝包|安装包)\s*(?:下載|下载)'
    r'|(?:下載|下载)\s*(?:app|客戶端|客户端|安裝包|安装包)',
    caseSensitive: false,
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
      book is BookListEntry ? book._keys : _makeKeys(book, BookSite.unclear);

  static BookVisibilityKeys _makeKeys(SearchBook book, BookSite relation) {
    // 只存識別碼，不把請求參數帶進偏好。
    String id(String value) => sha256
        .convert(utf8.encode(jsonEncode([book.origin, value])))
        .toString();
    final item = id(identity(book));
    final site = relation == BookSite.own || missing(book)
        ? ''
        : _siteOf(book.bookUrl);
    return (
      hide: 'hide:$item',
      show: 'show:$item',
      site: site.isEmpty || site == _siteOf(book.origin)
          ? ''
          : 'site:${id(site)}',
    );
  }

  /// 可註冊網域，`www.`、`m.` 這類子網域算同一個網站；不是網址時是空的。
  static String _siteOf(String url) {
    final uri = Uri.tryParse(url.trim());
    return uri != null && (uri.scheme == 'https' || uri.scheme == 'http')
        ? NetworkUtils.getSubDomain('${uri.scheme}://${uri.host}')
        : '';
  }

  /// [pageUrl] 是書單這一頁的網址。
  static void classify(
    BookSource source,
    String pageUrl,
    List<BookListEntry> books,
  ) {
    // 要有至少三筆，才拿過半數的書共同的樣子來比較。沒有主站的混合清單與
    // 逐本分流的聚合源都不猜。只比網站，不比路徑與參數。
    final sites = [
      for (final book in books) book.missingLink ? '' : _siteOf(book.bookUrl),
    ];
    bool most(int count) => books.length >= 3 && count * 2 > books.length;
    final counts = <String, int>{};
    for (final site in sites) {
      if (site.isNotEmpty) counts[site] = (counts[site] ?? 0) + 1;
    }
    final aggregate = source.isAggregateSource;
    // 轉址後的書單網址也算自己的網站：書源換過網域時書都在新的網域。
    final own = {
      _siteOf(source.bookSourceUrl),
      _siteOf(pageUrl),
      for (final MapEntry(key: site, value: count) in counts.entries)
        if (most(count)) site,
    };
    final hasOwn = sites.any((site) => site.isNotEmpty && own.contains(site));
    final hasMajority = counts.values.any(most);
    final mostLinked = most(books.where((book) => !book.missingLink).length);
    // 書源沒有作者規則時整頁都缺作者，不能當成這一筆的跡象。
    final mostAuthored = most(books.where((b) => !_lacksAuthor(b)).length);

    for (final (index, book) in books.indexed) {
      final site = sites[index];
      book.site = aggregate || own.contains(site)
          ? BookSite.own
          : site.isNotEmpty && hasOwn
          ? BookSite.outside
          : BookSite.unclear;
      book._keys = _makeKeys(book, book.site);
      final stands = book.missingLink
          ? mostLinked
          : hasMajority && book.site == BookSite.outside;
      book.suspicious =
          !aggregate &&
          stands &&
          (mostAuthored && _lacksAuthor(book) ||
              _promotion.hasMatch(book.name));
    }
  }

  static bool _lacksAuthor(SearchBook book) =>
      (book.author ?? '').trim().isEmpty;

  // 背景搜尋按書源存，讀回時可能已經過精準搜尋篩選，不能再拿來推算整頁。
  BookListEntry.restored(
    SearchBook book, {
    this.reversedList = false,
    this.missingLink = false,
    this.suspicious = false,
    this.site = BookSite.unclear,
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
    _keys = _makeKeys(this, site);
  }
}
