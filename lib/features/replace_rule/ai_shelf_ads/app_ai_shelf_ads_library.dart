import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Variable;
import 'package:night_reader/core/database/tables/app_tables.dart'
    show ReadConfigConverter;
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_library.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';

/// 可以抽查的書與沒有書時的原因。
typedef AiShelfAdsShelf = ({List<Book> books, AiShelfAdsEmpty? empty});

enum AiShelfAdsEmpty {
  /// 書架上沒有小說。
  noNovel,

  /// 小說都關了替換規則，存了規則也不會套用。
  rulesOff,

  /// 有小說，但沒有一章存在手機裡。
  noContent,
}

/// 手機裡的書架：只讀已經存好的正文，不連書源網站、不下載。漫畫與有聲書沒有
/// 文字，關了替換規則的書存了規則也不會套用，都不抽。
class AppAiShelfAdsLibrary implements AiShelfAdsLibrary {
  AppAiShelfAdsLibrary({
    BookDao? books,
    ChapterDao? chapters,
    ReaderChapterContentDao? contents,
    ReplaceRuleDao? rules,
    BookSourceDao? sources,
    this.timeLimit = const Duration(seconds: 40),
    this.textLimit = 4000000,
  }) : _books = books ?? getIt<BookDao>(),
       _chapters = chapters ?? getIt<ChapterDao>(),
       _contents = contents ?? getIt<ReaderChapterContentDao>(),
       _rules = rules ?? getIt<ReplaceRuleDao>(),
       _sources = sources ?? getIt<BookSourceDao>();

  final BookDao _books;
  final ChapterDao _chapters;
  final ReaderChapterContentDao _contents;
  final ReplaceRuleDao _rules;
  final BookSourceDao _sources;

  /// 讀正文最多花多久、合計最多幾個字（UTF-16 單位）：到了就用已經讀到的。
  final Duration timeLimit;
  final int textLimit;

  // 章節的條件與 chapterIsDownloadable 一致。兩個查詢都用同一份條件，避免每本
  // 各取一份完整目錄及所有正文網址。真正讀正文前再核對一次。
  static final _stored =
      '''
    FROM reader_chapter_contents AS r
    JOIN chapters AS c ON c.bookUrl = r.bookUrl AND c.url = r.chapterUrl
    WHERE r.status = ? AND ${ReaderChapterContentDao.hasText('r.content')}
      AND c.url != '' AND NOT c.isVolume AND (NOT c.isVip OR c.isPay)
  ''';

  /// 書架上有已存正文的小說，最近讀過的在前。不搬簡介、封面和書源變數。
  Future<AiShelfAdsShelf> shelf() async {
    final rows = await _books
        .customSelect(
          '''
      SELECT b.bookUrl, b.origin, b.originName, b.name, b.type, b.readConfig,
        EXISTS(SELECT 1 $_stored
          AND r.bookUrl = b.bookUrl AND r.origin = coalesce(b.origin, '')) AS stored
      FROM books AS b WHERE b.isInBookshelf
      ORDER BY b.durChapterTime DESC
    ''',
          variables: [Variable.withInt(ReaderChapterContentStatus.ready.code)],
        )
        .get();
    var empty = AiShelfAdsEmpty.noNovel;
    final books = <Book>[];
    for (final row in rows) {
      final type = row.read<int>('type');
      if (BookSourceKind.ofBookType(type) != BookSourceKind.novel) continue;
      if (empty == AiShelfAdsEmpty.noNovel) empty = AiShelfAdsEmpty.rulesOff;
      final book = Book(
        bookUrl: row.read<String>('bookUrl'),
        origin: row.readNullable<String>('origin') ?? '',
        originName: row.readNullable<String>('originName') ?? '',
        name: row.read<String>('name'),
        type: type,
        isInBookshelf: true,
        readConfig: const ReadConfigConverter().fromSql(
          row.readNullable<String>('readConfig'),
        ),
      );
      if (!book.getUseReplaceRule()) continue;
      empty = AiShelfAdsEmpty.noContent;
      if (row.read<int>('stored') == 1) books.add(book);
    }
    return (books: books, empty: books.isEmpty ? empty : null);
  }

  /// 等距取樣放在資料庫，只傳回入選的章節。
  Future<List<({String url, int index, String title})>> _sample(
    Book book,
  ) async {
    const last = aiShelfAdsChaptersPerBook - 1;
    final rows = await _chapters
        .customSelect(
          '''
      WITH available AS (
        SELECT c.url, c."index", c.title,
          row_number() OVER (ORDER BY c."index", c.url) - 1 AS pos,
          count(*) OVER () - 1 AS last
        $_stored AND r.origin = ? AND r.bookUrl = ?
      )
      SELECT url, "index", title FROM available
      WHERE last <= $last OR pos IN (${[for (var i = 0; i <= last; i++) '$i * last / $last'].join(',')})
      ORDER BY pos
    ''',
          variables: [
            Variable.withInt(ReaderChapterContentStatus.ready.code),
            Variable.withString(book.origin),
            Variable.withString(book.bookUrl),
          ],
        )
        .get();
    return [
      for (final row in rows)
        (
          url: row.read<String>('url'),
          index: row.read<int>('index'),
          title: row.read<String>('title'),
        ),
    ];
  }

  @override
  Future<List<AiShelfAdsBook>> pick(
    List<String> bookUrls,
    CancelToken cancelToken,
  ) async {
    _check(cancelToken);
    final shelf = (await this.shelf()).books;
    _check(cancelToken);
    final wanted = bookUrls.toSet();
    final keyed = wanted.any(AiShelfAdsBook.isKey);
    final picked = <AiShelfAdsBook>[];
    for (final book in _acrossSources([
      for (final book in shelf)
        if (wanted.isEmpty ||
            wanted.contains(book.bookUrl) ||
            (keyed && wanted.contains(AiShelfAdsBook.keyOf(book.bookUrl))))
          book,
    ])) {
      _check(cancelToken);
      if (picked.length >= aiShelfAdsMaxBooks) break;
      final chapters = await _sample(book);
      _check(cancelToken);
      if (chapters.isEmpty) continue;
      final source = book.isLocal ? null : await _sources.getByUrl(book.origin);
      picked.add(
        AiShelfAdsBook(
          bookUrl: book.bookUrl,
          origin: book.origin,
          name: book.name,
          sourceName: book.isLocal
              ? '本地書'
              : source?.bookSourceName ?? book.originName,
          isLocal: book.isLocal,
          chapters: chapters,
        ),
      );
    }
    return picked;
  }

  /// 每個書源輪流出一本：廣告多半是書源那個網站加的，抽到的書源越多越好。
  static Iterable<Book> _acrossSources(List<Book> books) sync* {
    final bySource = <String, List<Book>>{};
    for (final book in books) {
      (bySource[book.isLocal ? '' : book.origin] ??= []).add(book);
    }
    final most = bySource.values.fold(0, (n, list) => math.max(n, list.length));
    for (var i = 0; i < most; i++) {
      for (final list in bySource.values) {
        if (i < list.length) yield list[i];
      }
    }
  }

  /// 只在接續時查這台裝置上的網址。保留抽樣的原順序，沒有了不拿別本遞補。
  Future<Map<String, String>> _shelfUrls() async {
    final rows = await _books
        .customSelect('SELECT bookUrl FROM books WHERE isInBookshelf')
        .get();
    return {
      for (final row in rows)
        AiShelfAdsBook.keyOf(row.read<String>('bookUrl')): row.read<String>(
          'bookUrl',
        ),
    };
  }

  @override
  Future<AiShelfAdsSample> read(
    List<AiShelfAdsBook> books,
    CancelToken cancelToken, {
    int? chineseConvertType,
    void Function(int done, int total)? onProgress,
  }) async {
    final convertType = chineseConvertType ?? ChineseDisplay.mode.value;
    final clock = Stopwatch()..start();
    final total = books.fold(0, (sum, book) => sum + book.chapters.length);
    final chapters = <AiShelfAdsChapter>[];
    final secrets = <String>{};
    final seenSources = <String>{};
    final sourceNames = <String, String>{};
    final resolved = [...books];
    final urls = books.any((book) => book.isReference)
        ? await _shelfUrls()
        : const <String, String>{};
    var skippedJsRules = false;
    var length = 0;
    // 編號照挑好的順序，讀不到的也佔一號：接著做時同一章還是同一號。
    var number = 0;
    for (final (at, picked) in books.indexed) {
      _check(cancelToken);
      if (clock.elapsed > timeLimit || length >= textLimit) break;
      final url = picked.isReference ? urls[picked.bookUrl] : picked.bookUrl;
      final book = url == null ? null : await _books.getByUrl(url);
      String identity(String text) =>
          picked.isReference ? AiShelfAdsBook.keyOf(text) : text;
      _check(cancelToken);
      if (book == null ||
          !book.isInBookshelf ||
          book.bookKind != BookSourceKind.novel ||
          identity(book.origin) != picked.origin ||
          identity(book.name) != picked.name ||
          book.isLocal != picked.isLocal ||
          !book.getUseReplaceRule()) {
        number += picked.chapters.length;
        continue;
      }
      if (!book.isLocal && seenSources.add(book.origin)) {
        final source = await _sources.getByUrl(book.origin);
        if (source != null) {
          sourceNames[book.origin] = source.bookSourceName;
          secrets.addAll(await aiRepairSecretsOf(source));
        }
      }
      final matched = [...picked.chapters];
      if (picked.isReference) {
        resolved[at] = AiShelfAdsBook(
          bookUrl: book.bookUrl,
          origin: book.origin,
          name: book.name,
          sourceName: book.isLocal
              ? '本地書'
              : sourceNames[book.origin] ?? book.originName,
          isLocal: book.isLocal,
          chapters: matched,
        );
      }
      final enabled = await _rules.getEnabledForBook(book.name, book.origin);
      // 只走本機讀取：替換用的 JavaScript 可能發請求（同選字找規則）。
      var rules = [
        for (final rule in enabled)
          if (!rule.isRegex || !rule.replacement.startsWith('@js:')) rule,
      ];
      skippedJsRules |= rules.length != enabled.length;
      Map<String, String>? moved;
      for (final (i, item) in picked.chapters.indexed) {
        number++;
        onProgress?.call(number, total);
        _check(cancelToken);
        if (clock.elapsed > timeLimit || length >= textLimit) break;
        var chapter = picked.isReference
            ? await _chapters.getChapter(book.bookUrl, item.index)
            : await _chapters.getByUrl(book.bookUrl, item.url);
        if (picked.isReference &&
            (chapter == null || identity(chapter.url) != item.url)) {
          // 目錄反轉或插入了前章，章號可能改變。只有這時才查整本的網址。
          moved ??= {
            for (final url in await _chapters.urlsByBook(book.bookUrl))
              identity(url): url,
          };
          final url = moved[item.url];
          if (url == null) continue;
          chapter = await _chapters.getByUrl(book.bookUrl, url);
        }
        if (chapter == null || !chapterIsDownloadable(chapter)) continue;
        if (picked.isReference) {
          if (identity(chapter.url) != item.url ||
              identity(chapter.title) != item.title) {
            continue;
          }
          matched[i] = (
            url: chapter.url,
            index: chapter.index,
            title: chapter.title,
          );
        }
        final remaining = textLimit - length;
        // 未分章的本地書可能是一整本。多取一字辨認超長章，不截一半試套。
        final raw = await _contents.contentPrefix(
          ReaderChapterContentStore.contentKeyFor(book: book, chapter: chapter),
          remaining + 1,
        );
        _check(cancelToken);
        if (raw == null || raw.length > remaining || raw.trim().isEmpty) {
          continue;
        }
        final stage = await ReaderContentTransformer.ruleStageParagraphs(
          book: book,
          chapter: chapter,
          rawContent: raw,
          enabledRules: rules,
          chineseConvertType: convertType,
          includeSelectionAlignment: false,
          onRuleTimedOut: (expired) => rules = [
            for (final rule in rules)
              if (!_sameRule(rule, expired)) rule,
          ],
        );
        _check(cancelToken);
        if (stage.text.length > remaining || stage.text.trim().isEmpty) {
          continue;
        }
        length += stage.text.length;
        chapters.add((
          number: number,
          book: at,
          index: matched[i].index,
          title: matched[i].title,
          text: stage.text,
        ));
      }
    }
    return AiShelfAdsSample(
      books: resolved,
      chapters: chapters,
      secrets: secrets,
      skippedJsRules: skippedJsRules,
      chineseConvertType: convertType,
    );
  }

  static bool _sameRule(ReplaceRule a, ReplaceRule b) => b.id != 0
      ? a.id == b.id
      : a.pattern == b.pattern && a.replacement == b.replacement;

  static void _check(CancelToken token) {
    if (token.cancelError case final error?) throw error;
  }
}
