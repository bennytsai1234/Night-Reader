import 'dart:convert';

import 'package:drift/drift.dart';

import '../../models/search/ai_find_record.dart';
import '../../models/book/book.dart';
import '../../models/reading/bookmark.dart';
import '../../models/book/book_chapter.dart';
import '../../models/reading/chapter_trace.dart';
import '../../models/reading/highlight.dart';
import '../../models/reading/return_place.dart';
import '../../models/reading/text_ranges.dart';
import '../../models/replace_rule.dart';
import '../../models/source/book_source.dart';
import '../../models/book/book_group.dart';
import '../../models/cookie.dart';
import '../../models/reading/read_book_print.dart';
import '../../models/reading/read_record.dart';
import '../../models/cache.dart';
import '../../models/search/search_book.dart';
import '../../models/download_task.dart';
import '../../models/search/search_keyword.dart';

// ─────────────────── TypeConverters ───────────────────

/// null String? → non-null String (empty string fallback)
class EmptyStringConverter extends TypeConverter<String, String?> {
  const EmptyStringConverter();
  @override
  String fromSql(String? fromDb) => fromDb ?? '';
  @override
  String? toSql(String value) => value.isEmpty ? null : value;
}

/// 正文裡的幾段字 ↔ [TextRanges.encode]
class TextRangesConverter extends TypeConverter<TextRanges, String> {
  const TextRangesConverter();
  @override
  TextRanges fromSql(String fromDb) => TextRanges.decode(fromDb);
  @override
  String toSql(TextRanges value) => value.encode();
}

/// ReadConfig? ↔ JSON String?
class ReadConfigConverter extends TypeConverter<ReadConfig?, String?> {
  const ReadConfigConverter();
  @override
  ReadConfig? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return ReadConfig.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(ReadConfig? value) {
    if (value == null) return null;
    return jsonEncode(value.toJson());
  }
}

/// SearchRule? ↔ JSON String?
class SearchRuleConverter extends TypeConverter<SearchRule?, String?> {
  const SearchRuleConverter();
  @override
  SearchRule? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return SearchRule.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(SearchRule? value) =>
      value == null ? null : jsonEncode(value.toJson());
}

/// ExploreRule? ↔ JSON String?
class ExploreRuleConverter extends TypeConverter<ExploreRule?, String?> {
  const ExploreRuleConverter();
  @override
  ExploreRule? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return ExploreRule.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(ExploreRule? value) =>
      value == null ? null : jsonEncode(value.toJson());
}

/// BookInfoRule? ↔ JSON String?
class BookInfoRuleConverter extends TypeConverter<BookInfoRule?, String?> {
  const BookInfoRuleConverter();
  @override
  BookInfoRule? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return BookInfoRule.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(BookInfoRule? value) =>
      value == null ? null : jsonEncode(value.toJson());
}

/// TocRule? ↔ JSON String?
class TocRuleConverter extends TypeConverter<TocRule?, String?> {
  const TocRuleConverter();
  @override
  TocRule? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return TocRule.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(TocRule? value) =>
      value == null ? null : jsonEncode(value.toJson());
}

/// ContentRule? ↔ JSON String?
class ContentRuleConverter extends TypeConverter<ContentRule?, String?> {
  const ContentRuleConverter();
  @override
  ContentRule? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return ContentRule.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(ContentRule? value) =>
      value == null ? null : jsonEncode(value.toJson());
}

/// ReviewRule? ↔ JSON String?
class ReviewRuleConverter extends TypeConverter<ReviewRule?, String?> {
  const ReviewRuleConverter();
  @override
  ReviewRule? fromSql(String? fromDb) {
    if (fromDb == null) return null;
    try {
      return ReviewRule.fromJson(jsonDecode(fromDb) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }

  @override
  String? toSql(ReviewRule? value) =>
      value == null ? null : jsonEncode(value.toJson());
}

// ─────────────────── Tables ───────────────────

// ───────────── Books ─────────────
@UseRowClass(Book, generateInsertable: true)
class Books extends Table {
  TextColumn get bookUrl => text().named('bookUrl')();
  TextColumn get tocUrl =>
      text().named('tocUrl').nullable().map(const EmptyStringConverter())();
  TextColumn get origin =>
      text().nullable().map(const EmptyStringConverter())();
  TextColumn get originName =>
      text().named('originName').nullable().map(const EmptyStringConverter())();
  TextColumn get name => text()();
  TextColumn get author =>
      text().nullable().map(const EmptyStringConverter())();
  TextColumn get kind => text().nullable()();
  TextColumn get customTag => text().named('customTag').nullable()();
  TextColumn get coverUrl => text().named('coverUrl').nullable()();
  TextColumn get coverLocalPath => text().named('coverLocalPath').nullable()();
  TextColumn get customCoverUrl => text().named('customCoverUrl').nullable()();
  TextColumn get customCoverLocalPath =>
      text().named('customCoverLocalPath').nullable()();
  TextColumn get intro => text().nullable()();
  TextColumn get customIntro => text().named('customIntro').nullable()();
  TextColumn get charset => text().nullable()();
  IntColumn get type =>
      integer().named('type').withDefault(const Constant(0))();
  IntColumn get group =>
      integer().named('group').withDefault(const Constant(0))();
  TextColumn get latestChapterTitle =>
      text().named('latestChapterTitle').nullable()();
  IntColumn get latestChapterTime =>
      integer().named('latestChapterTime').withDefault(const Constant(0))();
  IntColumn get lastCheckTime =>
      integer().named('lastCheckTime').withDefault(const Constant(0))();
  IntColumn get lastCheckCount =>
      integer().named('lastCheckCount').withDefault(const Constant(0))();
  IntColumn get totalChapterNum =>
      integer().named('totalChapterNum').withDefault(const Constant(0))();
  TextColumn get durChapterTitle =>
      text().named('durChapterTitle').nullable()();
  IntColumn get chapterIndex =>
      integer().named('chapterIndex').withDefault(const Constant(0))();
  IntColumn get charOffset =>
      integer().named('charOffset').withDefault(const Constant(0))();
  RealColumn get visualOffsetPx =>
      real().named('visualOffsetPx').withDefault(const Constant(0.0))();
  TextColumn get readerAnchorJson =>
      text().named('readerAnchorJson').nullable()();
  IntColumn get durChapterTime =>
      integer().named('durChapterTime').withDefault(const Constant(0))();
  IntColumn get progressTime =>
      integer().named('progressTime').withDefault(const Constant(0))();
  TextColumn get wordCount => text().named('wordCount').nullable()();
  BoolColumn get canUpdate =>
      boolean().named('canUpdate').withDefault(const Constant(true))();
  IntColumn get order =>
      integer().named('order').withDefault(const Constant(0))();
  IntColumn get originOrder =>
      integer().named('originOrder').withDefault(const Constant(0))();
  TextColumn get variable => text().nullable()();
  TextColumn get readConfig =>
      text().named('readConfig').nullable().map(const ReadConfigConverter())();
  IntColumn get syncTime =>
      integer().named('syncTime').withDefault(const Constant(0))();
  BoolColumn get isInBookshelf =>
      boolean().named('isInBookshelf').withDefault(const Constant(false))();
  TextColumn get fileFingerprint =>
      text().named('fileFingerprint').nullable()();

  @override
  Set<Column> get primaryKey => {bookUrl};
}

// ───────────── Chapters ─────────────
@UseRowClass(BookChapter, generateInsertable: true)
class Chapters extends Table {
  TextColumn get url => text()();
  TextColumn get title => text()();
  BoolColumn get isVolume =>
      boolean().named('isVolume').withDefault(const Constant(false))();
  TextColumn get baseUrl =>
      text().named('baseUrl').nullable().map(const EmptyStringConverter())();
  TextColumn get bookUrl => text().named('bookUrl')();
  IntColumn get index => integer().named('index')();
  BoolColumn get isVip =>
      boolean().named('isVip').withDefault(const Constant(false))();
  BoolColumn get isPay =>
      boolean().named('isPay').withDefault(const Constant(false))();
  TextColumn get resourceUrl => text().named('resourceUrl').nullable()();
  TextColumn get tag => text().nullable()();
  TextColumn get wordCount => text().named('wordCount').nullable()();
  IntColumn get start => integer().nullable()();
  IntColumn get end => integer().named('end').nullable()();
  TextColumn get startFragmentId =>
      text().named('startFragmentId').nullable()();
  TextColumn get endFragmentId => text().named('endFragmentId').nullable()();
  TextColumn get variable => text().nullable()();

  /// 章節網址只在一本書裡唯一：沒有連結的分卷由章名與序號補網址
  /// （`第一卷0`），不同書的同名分卷會補出同一個網址。
  @override
  Set<Column> get primaryKey => {bookUrl, url};
}

// ───────────── Reader chapter content store ─────────────
class ReaderChapterContents extends Table {
  TextColumn get contentKey => text().named('contentKey')();
  TextColumn get origin => text()();
  TextColumn get bookUrl => text().named('bookUrl')();
  TextColumn get chapterUrl => text().named('chapterUrl')();
  IntColumn get chapterIndex => integer().named('chapterIndex')();
  TextColumn get content => text().nullable()();
  IntColumn get status =>
      integer().named('status').withDefault(const Constant(1))();
  TextColumn get failureMessage => text().named('failureMessage').nullable()();
  IntColumn get updatedAt => integer().named('updatedAt')();

  @override
  Set<Column> get primaryKey => {contentKey};
}

// ───────────── BookSources ─────────────
@UseRowClass(BookSource, generateInsertable: true)
class BookSources extends Table {
  TextColumn get bookSourceUrl => text().named('bookSourceUrl')();
  TextColumn get bookSourceName => text().named('bookSourceName')();
  IntColumn get bookSourceType =>
      integer().named('bookSourceType').withDefault(const Constant(0))();
  TextColumn get bookSourceGroup =>
      text().named('bookSourceGroup').nullable()();
  TextColumn get bookSourceComment =>
      text().named('bookSourceComment').nullable()();
  TextColumn get loginUrl => text().named('loginUrl').nullable()();
  TextColumn get loginUi => text().named('loginUi').nullable()();
  TextColumn get loginCheckJs => text().named('loginCheckJs').nullable()();
  TextColumn get coverDecodeJs => text().named('coverDecodeJs').nullable()();
  TextColumn get bookUrlPattern => text().named('bookUrlPattern').nullable()();
  TextColumn get header => text().nullable()();
  TextColumn get variableComment =>
      text().named('variableComment').nullable()();
  IntColumn get customOrder =>
      integer().named('customOrder').withDefault(const Constant(0))();
  IntColumn get weight => integer().withDefault(const Constant(0))();
  BoolColumn get enabled => boolean().withDefault(const Constant(true))();
  BoolColumn get enabledExplore =>
      boolean().named('enabledExplore').withDefault(const Constant(true))();
  BoolColumn get enabledCookieJar =>
      boolean().named('enabledCookieJar').withDefault(const Constant(true))();
  IntColumn get lastUpdateTime =>
      integer().named('lastUpdateTime').withDefault(const Constant(0))();
  IntColumn get respondTime =>
      integer().named('respondTime').withDefault(const Constant(180000))();
  IntColumn get lastCheckTime =>
      integer().named('lastCheckTime').withDefault(const Constant(0))();
  TextColumn get jsLib => text().named('jsLib').nullable()();
  TextColumn get concurrentRate => text().named('concurrentRate').nullable()();
  TextColumn get exploreUrl => text().named('exploreUrl').nullable()();
  TextColumn get exploreScreen => text().named('exploreScreen').nullable()();
  TextColumn get searchUrl => text().named('searchUrl').nullable()();
  TextColumn get ruleSearch =>
      text().named('ruleSearch').nullable().map(const SearchRuleConverter())();
  TextColumn get ruleExplore => text()
      .named('ruleExplore')
      .nullable()
      .map(const ExploreRuleConverter())();
  TextColumn get ruleBookInfo => text()
      .named('ruleBookInfo')
      .nullable()
      .map(const BookInfoRuleConverter())();
  TextColumn get ruleToc =>
      text().named('ruleToc').nullable().map(const TocRuleConverter())();
  TextColumn get ruleContent => text()
      .named('ruleContent')
      .nullable()
      .map(const ContentRuleConverter())();
  TextColumn get ruleReview =>
      text().named('ruleReview').nullable().map(const ReviewRuleConverter())();

  @override
  Set<Column> get primaryKey => {bookSourceUrl};
}

// ───────────── BookGroups ─────────────
@UseRowClass(BookGroup, generateInsertable: true)
class BookGroups extends Table {
  IntColumn get groupId => integer().named('groupId')();
  TextColumn get groupName => text().named('groupName')();
  IntColumn get order =>
      integer().named('order').withDefault(const Constant(0))();
  BoolColumn get show => boolean().withDefault(const Constant(true))();
  TextColumn get coverPath => text().named('coverPath').nullable()();
  BoolColumn get enableRefresh =>
      boolean().named('enableRefresh').withDefault(const Constant(true))();
  IntColumn get bookSort =>
      integer().named('bookSort').withDefault(const Constant(0))();
  TextColumn get syncId => text().named('syncId').nullable()();

  @override
  Set<Column> get primaryKey => {groupId};
}

// ───────────── SearchHistory ─────────────
@DataClassName('SearchHistoryRow')
class SearchHistoryTable extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get keyword => text()();
  IntColumn get searchTime => integer().named('searchTime')();
}

// ───────────── ReplaceRules ─────────────
@UseRowClass(ReplaceRule, generateInsertable: true)
class ReplaceRules extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text().nullable().map(const EmptyStringConverter())();
  TextColumn get pattern => text()();
  TextColumn get replacement =>
      text().nullable().map(const EmptyStringConverter())();
  TextColumn get scope => text().nullable()();
  BoolColumn get scopeTitle =>
      boolean().named('scopeTitle').withDefault(const Constant(false))();
  BoolColumn get scopeContent =>
      boolean().named('scopeContent').withDefault(const Constant(true))();
  TextColumn get excludeScope => text().named('excludeScope').nullable()();
  BoolColumn get isEnabled =>
      boolean().named('isEnabled').withDefault(const Constant(true))();
  BoolColumn get isRegex =>
      boolean().named('isRegex').withDefault(const Constant(true))();
  IntColumn get timeoutMillisecond =>
      integer().named('timeoutMillisecond').withDefault(const Constant(3000))();
  TextColumn get group => text().named('group').nullable()();
  IntColumn get order =>
      integer().named('order').withDefault(const Constant(0))();
}

// ───────────── Bookmarks ─────────────
/// 書籤（[Bookmark]）。編號由建立時間加隨機數配（`BookmarkDao.newId`），
/// 不自動配號：兩台各自新增的不撞號。
@UseRowClass(Bookmark, generateInsertable: true)
class Bookmarks extends Table {
  IntColumn get id => integer()();
  TextColumn get bookName => text().named('bookName')();
  TextColumn get bookAuthor =>
      text().named('bookAuthor').withDefault(const Constant(''))();
  IntColumn get chapterIndex =>
      integer().named('chapterIndex').withDefault(const Constant(0))();
  TextColumn get chapterTitle =>
      text().named('chapterTitle').withDefault(const Constant(''))();
  IntColumn get charOffset =>
      integer().named('charOffset').withDefault(const Constant(0))();
  TextColumn get anchor => text().nullable()();
  TextColumn get excerpt => text().withDefault(const Constant(''))();

  /// 記下章節序號時目錄是不是反轉的（schema 22，ADR 0085）；null 是沒記。
  BoolColumn get tocReversed => boolean().named('tocReversed').nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ───────────── Highlights ─────────────
/// 標註（[Highlight]）。編號的配法同書籤（`BookmarkDao.newId`）。
@UseRowClass(Highlight, generateInsertable: true)
class Highlights extends Table {
  IntColumn get id => integer()();
  TextColumn get bookName => text().named('bookName')();
  TextColumn get bookAuthor =>
      text().named('bookAuthor').withDefault(const Constant(''))();
  IntColumn get chapterIndex =>
      integer().named('chapterIndex').withDefault(const Constant(0))();
  TextColumn get chapterTitle =>
      text().named('chapterTitle').withDefault(const Constant(''))();
  IntColumn get charOffset =>
      integer().named('charOffset').withDefault(const Constant(0))();
  TextColumn get anchor => text().nullable()();
  TextColumn get quote => text().withDefault(const Constant(''))();
  TextColumn get color => textEnum<HighlightColor>().withDefault(
    Constant(HighlightColor.amber.name),
  )();
  TextColumn get style => textEnum<HighlightStyle>().withDefault(
    Constant(HighlightStyle.fill.name),
  )();

  /// 備忘（schema 12 加的）。
  TextColumn get note => text().withDefault(const Constant(''))();

  /// 同書籤的 tocReversed（schema 22）。
  BoolColumn get tocReversed => boolean().named('tocReversed').nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

// ───────────── ChapterTraces ─────────────
/// 看過、聽過的地方（[ChapterTrace]，ADR 0105）。照書名加作者記，書移出
/// 書架後留著。同一章的正文換過就多一筆。
@UseRowClass(ChapterTrace, generateInsertable: true)
class ChapterTraces extends Table {
  TextColumn get bookName => text().named('bookName')();
  TextColumn get bookAuthor =>
      text().named('bookAuthor').withDefault(const Constant(''))();
  TextColumn get chapterUrl => text().named('chapterUrl')();
  TextColumn get textId => text().named('textId')();
  TextColumn get chapterTitle =>
      text().named('chapterTitle').withDefault(const Constant(''))();
  IntColumn get chapterIndex =>
      integer().named('chapterIndex').withDefault(const Constant(0))();
  IntColumn get textLength =>
      integer().named('textLength').withDefault(const Constant(0))();
  TextColumn get seen =>
      text().map(const TextRangesConverter()).withDefault(const Constant(''))();
  TextColumn get heard =>
      text().map(const TextRangesConverter()).withDefault(const Constant(''))();
  TextColumn get before =>
      text().map(const TextRangesConverter()).withDefault(const Constant(''))();
  TextColumn get paragraphs => text().withDefault(const Constant(''))();
  IntColumn get updatedAt =>
      integer().named('updatedAt').withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {bookName, bookAuthor, chapterUrl, textId};

  @override
  bool get withoutRowId => true;
}

// ───────────── ReturnPlaces ─────────────
/// 跳走之前在讀的地方（[ReturnPlace]，ADR 0105），一本書一筆。只屬於這台
/// 手機，不進備份也不同步。
@UseRowClass(ReturnPlace, generateInsertable: true)
class ReturnPlaces extends Table {
  TextColumn get bookName => text().named('bookName')();
  TextColumn get bookAuthor =>
      text().named('bookAuthor').withDefault(const Constant(''))();
  TextColumn get chapterUrl => text().named('chapterUrl')();
  TextColumn get chapterTitle =>
      text().named('chapterTitle').withDefault(const Constant(''))();
  IntColumn get chapterIndex =>
      integer().named('chapterIndex').withDefault(const Constant(0))();
  IntColumn get charOffset =>
      integer().named('charOffset').withDefault(const Constant(0))();
  TextColumn get anchor => text().nullable()();
  IntColumn get readMillis =>
      integer().named('readMillis').withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {bookName, bookAuthor};
}

// ───────────── Cookies ─────────────
@UseRowClass(Cookie, generateInsertable: true)
class Cookies extends Table {
  TextColumn get url => text()();
  TextColumn get cookie => text()();

  @override
  Set<Column> get primaryKey => {url};
}

// ───────────── ReadRecords ─────────────
@UseRowClass(ReadRecord, generateInsertable: true)
class ReadRecords extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get bookName => text().named('bookName')();
  TextColumn get deviceId => text().named('deviceId')();
  IntColumn get readTime =>
      integer().named('readTime').withDefault(const Constant(0))();
  IntColumn get lastRead =>
      integer().named('lastRead').withDefault(const Constant(0))();
}

// ───────────── ReadDays ─────────────
/// 每本書每天讀了幾秒，閱讀統計的「今天／本週」用；[ReadRecords] 只有累計。
/// [day] 是裝置當地日期 `yyyy-MM-dd`，字串順序就是日期順序。
class ReadDays extends Table {
  TextColumn get bookName => text().named('bookName')();
  TextColumn get day => text()();
  IntColumn get seconds => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {bookName, day};
}

// ───────────── ReadBookPrints ─────────────
/// 讀過的小說的開頭指紋（[ReadBookPrint]，ADR 0103）。
@UseRowClass(ReadBookPrint, generateInsertable: true)
class ReadBookPrints extends Table {
  TextColumn get bookName => text().named('bookName')();
  TextColumn get bookAuthor =>
      text().named('bookAuthor').withDefault(const Constant(''))();
  BlobColumn get print => blob()();
  IntColumn get readAt =>
      integer().named('readAt').withDefault(const Constant(0))();
  BoolColumn get acknowledged => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {bookName, bookAuthor};
}

// ───────────── Cache ─────────────
@UseRowClass(Cache, generateInsertable: true)
class CacheTable extends Table {
  TextColumn get key => text().named('key')();
  TextColumn get value => text().named('value').nullable()();
  IntColumn get deadline => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {key};
}

// ───────────── SearchBooks ─────────────
@UseRowClass(SearchBook, generateInsertable: true)
class SearchBooks extends Table {
  TextColumn get bookUrl => text().named('bookUrl')();
  TextColumn get name => text()();
  TextColumn get author => text().nullable()();
  TextColumn get kind => text().nullable()();
  TextColumn get coverUrl => text().named('coverUrl').nullable()();
  TextColumn get intro => text().nullable()();
  TextColumn get wordCount => text().named('wordCount').nullable()();
  TextColumn get latestChapterTitle =>
      text().named('latestChapterTitle').nullable()();
  TextColumn get origin =>
      text().nullable().map(const EmptyStringConverter())();
  TextColumn get originName => text().named('originName').nullable()();
  IntColumn get originOrder =>
      integer().named('originOrder').withDefault(const Constant(0))();
  IntColumn get type => integer().withDefault(const Constant(0))();
  IntColumn get addTime =>
      integer().named('addTime').withDefault(const Constant(0))();
  TextColumn get variable => text().nullable()();
  TextColumn get tocUrl => text().named('tocUrl').nullable()();

  @override
  Set<Column> get primaryKey => {bookUrl};
}

// ───────────── DownloadTasks ─────────────
@UseRowClass(DownloadTask, generateInsertable: true)
class DownloadTasks extends Table {
  TextColumn get bookUrl => text().named('bookUrl')();
  TextColumn get bookName => text().named('bookName')();

  /// schema 6 起取代序號範圍；null 表示從第一章／到最後一章。
  TextColumn get startChapterUrl =>
      text().named('startChapterUrl').nullable()();
  TextColumn get endChapterUrl => text().named('endChapterUrl').nullable()();
  IntColumn get currentChapterIndex =>
      integer().named('currentChapterIndex').withDefault(const Constant(0))();
  IntColumn get totalCount =>
      integer().named('totalChapterCount').withDefault(const Constant(0))();
  IntColumn get status => integer().withDefault(const Constant(0))();
  IntColumn get successCount =>
      integer().named('successCount').withDefault(const Constant(0))();
  IntColumn get errorCount =>
      integer().named('errorCount').withDefault(const Constant(0))();
  IntColumn get lastUpdateTime =>
      integer().named('addTime').withDefault(const Constant(0))();

  /// 佇列順序；schema 4 起才有，舊資料以插入順序（rowid）初始化。
  IntColumn get sortOrder =>
      integer().named('sortOrder').withDefault(const Constant(0))();

  /// 最近一次失敗的類型、訊息與章節（佇列的「查看失敗原因」）；schema 14 起
  /// 才有，沒有失敗時是 null。
  TextColumn get lastErrorReason =>
      text().named('lastErrorReason').nullable()();
  TextColumn get lastErrorMessage =>
      text().named('lastErrorMessage').nullable()();
  IntColumn get lastErrorChapterIndex =>
      integer().named('lastErrorChapterIndex').nullable()();

  @override
  Set<Column> get primaryKey => {bookUrl};
}

// ───────────── SearchKeywords ─────────────
@UseRowClass(SearchKeyword, generateInsertable: true)
class SearchKeywords extends Table {
  TextColumn get word => text()();
  IntColumn get usage => integer().withDefault(const Constant(0))();
  IntColumn get lastUseTime =>
      integer().named('lastUseTime').withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {word};
}

// ───────────── AiFindRecords ─────────────
/// 過去的找書（[AiFindRecord]，ADR 0060）：一次找書一列，編號開始時配。
@UseRowClass(AiFindRecord, constructor: 'row', generateInsertable: true)
class AiFindRecords extends Table {
  TextColumn get id => text()();
  TextColumn get description => text()();
  TextColumn get depth => text()();
  IntColumn get createdAt => integer().named('createdAt')();
  TextColumn get outcome => textEnum<AiFindOutcome>()();
  TextColumn get failure => text().withDefault(const Constant(''))();
  TextColumn get summary => text().withDefault(const Constant(''))();

  /// 推薦的每本書卡與理由（JSON）。
  TextColumn get picksJson =>
      text().named('picks').withDefault(const Constant('[]'))();
  IntColumn get rounds => integer().withDefault(const Constant(0))();
  IntColumn get tokens => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}
