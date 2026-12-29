import 'dart:convert';

import '../book/book.dart';

import 'package:night_reader/core/models/source/rule_data_interface.dart';
import 'package:night_reader/core/models/source/book_source_kind.dart';
import 'package:night_reader/core/models/book/book_help.dart';
import 'package:night_reader/core/utils/string_utils.dart';

import '../json_read.dart';

/// 一張封面圖：網址與給它的書源。圖一律照給它的書源抓（標頭、Cookie、
/// 解密），書源不同的同一個網址是兩張圖。
typedef CoverRef = ({String url, String origin});

/// SearchBook - 搜尋結果模型
/// (原 Android data/entities/SearchBook.kt)
class SearchBook with StoredRuleVariables {
  String bookUrl; // 書籍 URL
  String name; // 書名
  String? author; // 作者
  String? kind; // 分類
  String? coverUrl; // 封面 URL
  String? intro; // 簡介
  String? wordCount; // 字數
  String? latestChapterTitle; // 最新章節
  String origin; // 書源 URL
  String? originName; // 書源名稱
  int originOrder; // 書源排序
  int type; // 書源類型
  int addTime; // 添加時間
  @override
  String? variable; // 暫存變數
  String? tocUrl; // 目錄 URL
  int respondTime; // 回應時間

  // --- Transient Properties (Not persisted, Android parity) ---
  String? infoHtml;
  String? tocHtml;

  /// 搜尋合併卡的身分（類別前綴＋正規化書名＋作者），建立合併卡時由搜尋
  /// 分組填入；原始結果為 null。不存檔。
  String? groupIdentity;

  /// [coverUrl] 是別的書源補的時，那個書源的網址；null 是這本書自己的書源。
  /// 不存檔。
  String? coverOrigin;

  /// 合併卡能用的封面，代表來源的在前；原始結果是空的。不存檔。
  List<CoverRef> covers = const [];

  /// 這本書現在的封面與給它的書源；沒有封面是 null。
  CoverRef? get cover => switch (filledOrNull(coverUrl)) {
    final url? => (url: url.trim(), origin: coverOrigin ?? origin),
    null => null,
  };

  set cover(CoverRef? value) {
    coverUrl = value?.url;
    coverOrigin = value == null || value.origin == origin ? null : value.origin;
  }

  /// 這本書自己的書源給的封面網址；封面是別的書源補的時沒有。寫進資料庫、
  /// 紀錄與備份的只有它：那些地方只記一個書源，補來的網址寫進去就會照錯的
  /// 書源抓。
  String? get _ownCoverUrl => coverOrigin == null ? coverUrl : null;

  /// 這本書是小說、漫畫還是有聲（同 `Book.bookKind`，ADR 0053）。
  BookSourceKind get bookKind => BookSourceKind.ofBookType(type);

  late final Set<String> origins = {origin};
  late final Map<String, String> _originNames = {
    if (originName != null && originName!.isNotEmpty) origin: originName!,
  };

  void addOrigin(String o, {String? name}) {
    origins.add(o);
    if (name != null && name.isNotEmpty) {
      _originNames[o] = name;
    }
  }

  List<String> get sourceLabels =>
      origins.map((originUrl) => _originNames[originUrl] ?? originUrl).toList();

  /// 從同一群組（同名 + 同作者 / 安置後的缺作者）建立一張「合併卡」。
  ///
  /// 僅用於呈現層：書架儲存模型仍是「每源獨立」，此方法不會改動傳入的原始
  /// [SearchBook]（[origins] 為 `late final`，於原物件上呼叫 [addOrigin] 會
  /// 永久污染，故這裡複製出全新的 representative 物件再累計 origins）。
  ///
  /// representative 決定點進去、加入書架預設的來源（[origin]）與卡片上的
  /// 最新章節，見 [_pickRepresentative]。它缺的封面、分類與字數從群組裡
  /// 其他來源補上；簡介取群組裡最長的那份：代表來源的簡介常只有「...」或
  /// 一兩個字，同一本在別的書源有完整的（2026-11-18，AI 找書照簡介篩書）。
  static SearchBook aggregate(List<SearchBook> group) {
    if (group.isEmpty) {
      throw ArgumentError.value(group, 'group', 'aggregate 需要非空群組');
    }
    final representative = _pickRepresentative(group);
    final card = representative._cloneForCard();
    final covers = <CoverRef>{
      for (final book in [representative, ...group])
        if (book.covers.isEmpty) ?book.cover else ...book.covers,
    };
    card.covers = covers.toList();
    card.cover = covers.firstOrNull;
    for (final book in group) {
      card.addOrigin(book.origin, name: book.originName);
      // 缺作者的來源被選成代表時，作者也從其他來源補：卡片的身分（書名＋
      // 作者，見 searchResultIdentity）跟著分組，不會因為換代表就變成另一本。
      card.author = filledOrNull(card.author) ?? book.author;
      if ((book.intro ?? '').trim().length > (card.intro ?? '').trim().length) {
        card.intro = book.intro;
      }
      card.kind = filledOrNull(card.kind) ?? book.kind;
      card.wordCount = filledOrNull(card.wordCount) ?? book.wordCount;
    }
    return card;
  }

  /// 最新章節最新的來源（章節編號較大；讀不出編號的排在後面）；一樣新時
  /// 取這次搜尋回得最快的，再一樣就照書源順序。
  static SearchBook _pickRepresentative(List<SearchBook> group) {
    int compare(SearchBook a, SearchBook b) {
      final byChapter = (b._latestChapterNumber ?? -1).compareTo(
        a._latestChapterNumber ?? -1,
      );
      if (byChapter != 0) return byChapter;
      final bySpeed = a._searchSpeed.compareTo(b._searchSpeed);
      if (bySpeed != 0) return bySpeed;
      return a.originOrder.compareTo(b.originOrder);
    }

    return group.reduce((best, book) => compare(book, best) < 0 ? book : best);
  }

  /// 這次搜尋這個來源花的毫秒數；沒量到（0）排在最後。
  int get _searchSpeed => respondTime > 0 ? respondTime : 1 << 31;

  static final _chapterNumberPattern = RegExp(
    r'第\s*([0-9０-９〇零一二三四五六七八九十百千万萬两兩壹贰貳叁參肆伍陆陸柒捌玖拾佰仟亿億]+)\s*[章節节回話话集篇]',
  );

  /// 最新章節標題裡「第 N 章」的 N；讀不出來時為 null。
  /// 搜尋每回來一個書源就重新挑一次代表，每次比較都要讀章節編號；依章名
  /// 記下結果，章名換掉才重算。
  int? get _latestChapterNumber {
    final title = latestChapterTitle;
    if (!identical(title, _chapterNumberTitle) || !_chapterNumberRead) {
      _chapterNumberTitle = title;
      _chapterNumberRead = true;
      final match = _chapterNumberPattern.firstMatch(title ?? '');
      final number = match == null
          ? 0
          : StringUtils.stringToInt(match.group(1));
      _chapterNumber = number > 0 ? number : null;
    }
    return _chapterNumber;
  }

  String? _chapterNumberTitle;
  bool _chapterNumberRead = false;
  int? _chapterNumber;

  /// 複製出一張全新的呈現卡，origins 重置為只含自身來源。
  SearchBook _cloneForCard() {
    return SearchBook(
      bookUrl: bookUrl,
      name: name,
      author: author,
      kind: kind,
      coverUrl: coverUrl,
      intro: intro,
      wordCount: wordCount,
      latestChapterTitle: latestChapterTitle,
      origin: origin,
      originName: originName,
      originOrder: originOrder,
      type: type,
      addTime: addTime,
      variable: variable,
      tocUrl: tocUrl,
      respondTime: respondTime,
      infoHtml: infoHtml,
      tocHtml: tocHtml,
    );
  }

  // 核心業務方法
  String getRealAuthor() => BookHelp.formatBookAuthor(author ?? '');

  @override
  Map<String, String> get variableMap {
    if (variable == null || variable!.isEmpty) return {};
    try {
      final decoded = jsonDecode(variable!);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return {};
  }

  SearchBook({
    required this.bookUrl,
    required this.name,
    this.author,
    this.kind,
    this.coverUrl,
    this.intro,
    this.wordCount,
    this.latestChapterTitle,
    required this.origin,
    this.originName,
    this.originOrder = 0,
    this.type = 0,
    this.addTime = 0,
    this.variable,
    this.tocUrl,
    this.respondTime = 0,
    this.infoHtml,
    this.tocHtml,
  });

  /// 舊找書紀錄只有代表書源，沒記下封面是哪個書源給的。沿用原來的
  /// 備份和同步內容，但不把這個網址帶進畫面、詳情或書架。
  String? _unpairedCover;

  factory SearchBook.fromFindRecord(Map<String, dynamic> json) {
    final book = SearchBook.fromJson(json);
    book._unpairedCover = book.coverUrl;
    book.coverUrl = null;
    return book;
  }

  Map<String, dynamic> toFindRecord() {
    final json = toJson();
    if (coverUrl == null && _unpairedCover != null) {
      json['coverUrl'] = _unpairedCover;
    }
    return json;
  }

  factory SearchBook.fromJson(Map<String, dynamic> json) {
    return SearchBook(
      bookUrl: json['bookUrl'] ?? '',
      name: json['name'] ?? '',
      author: json['author'],
      kind: json['kind'],
      coverUrl: json['coverUrl'],
      intro: json['intro'],
      wordCount: json['wordCount'],
      latestChapterTitle: json['latestChapterTitle'],
      origin: json['origin'] ?? '',
      originName: json['originName'],
      originOrder: json['originOrder'] ?? 0,
      type: json['type'] ?? 0,
      addTime: json['addTime'] ?? 0,
      variable: json['variable'],
      tocUrl: json['tocUrl'],
      respondTime: json['respondTime'] ?? 0,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'bookUrl': bookUrl,
      'name': name,
      'author': author,
      'kind': kind,
      'coverUrl': _ownCoverUrl,
      'intro': intro,
      'wordCount': wordCount,
      'latestChapterTitle': latestChapterTitle,
      'origin': origin,
      'originName': originName,
      'originOrder': originOrder,
      'type': type,
      'addTime': addTime,
      'variable': variable,
      'tocUrl': tocUrl,
      'respondTime': respondTime,
    };
  }

  Book toBook() {
    final book = Book(
      bookUrl: bookUrl,
      tocUrl: tocUrl ?? '',
      origin: origin,
      originName: originName ?? '',
      name: name,
      author: author ?? '',
      kind: kind,
      coverUrl: _ownCoverUrl,
      intro: intro,
      latestChapterTitle: latestChapterTitle,
      wordCount: wordCount,
      type: type,
      originOrder: originOrder,
      variable: variable,
    );
    book.infoHtml = infoHtml;
    book.tocHtml = tocHtml;
    return book;
  }
}

class AggregatedSearchBook {
  final dynamic book; // Can be Book or SearchBook
  final List<String> sources;

  AggregatedSearchBook({required this.book, required this.sources});
}
