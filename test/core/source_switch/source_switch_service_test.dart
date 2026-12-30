import 'dart:async';
import 'dart:io';

import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/engine/web_book/audio_url_resolver.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/storage/reader_chapter_content_storage.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/source_switch/source_switch_operation_lease.dart';

class _RecordingSourceSwitchLease implements SourceSwitchOperationLease {
  _RecordingSourceSwitchLease(this.bookUrl);

  final String bookUrl;
  bool retiredInTransaction = false;
  bool committedCalled = false;
  bool rolledBackCalled = false;

  @override
  Future<void> retireInTransaction(AppDatabase db) async {
    retiredInTransaction = true;
    await DownloadDao(db).deleteByUrl(bookUrl);
  }

  @override
  void committed() {
    committedCalled = true;
  }

  @override
  void rolledBack() {
    rolledBackCalled = true;
  }
}

class _FakeBookSourceService extends BookSourceService {
  _FakeBookSourceService({
    required this.chapters,
    this.content = '這是一段足夠長的章節正文內容，用來通過可讀性檢查。',
    this.throwOnChapterList = false,
  });

  final List<BookChapter> chapters;
  final String content;
  final bool throwOnChapterList;
  int contentCalls = 0;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    return book;
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async {
    if (throwOnChapterList) return const <BookChapter>[];
    return chapters;
  }

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    contentCalls++;
    return content;
  }

  @override
  Future<AudioRequest> getAudioRequest(
    BookSource source,
    Book book,
    BookChapter chapter, {
    CancelToken? cancelToken,
  }) async => AudioRequest(
    url: 'https://cdn.test/${chapter.index}.mp3',
    headers: const {},
  );

  /// 插圖都連不上：每張都還沒抓到、也還不能確定抓不到。
  @override
  Future<int> fetchIllustrations(
    BookSource source,
    Book book,
    String content, {
    required String dir,
    bool retryMissing = true,
    bool externalContent = false,
    CancelToken? cancelToken,
  }) async => '<img'.allMatches(content).length;
}

/// 自動換源用的網站：每個書源的目錄照 [tocs]（書源網址 → 章名），搜到的
/// 書是 [listed]（書名、作者）、類別照書源（同真的搜尋解析）；過濾照搜尋
/// 傳進來的。[unreadable] 的正文抓不到，[searchErrors] 的搜尋丟出那個錯誤。
class _SitesBookSourceService extends BookSourceService {
  _SitesBookSourceService(
    this.tocs, {
    this.unreadable = const {},
    this.incomplete = const {},
    this.searchErrors = const {},
    this.listed = ('測試書', '作者'),
    this.detailed = const {},
    this.content = '這是一段足夠長的章節正文內容，用來通過可讀性檢查。',
  });

  final Map<String, List<String>> tocs;
  final Set<String> unreadable;
  final Set<String> incomplete;
  final Map<String, Object> searchErrors;
  final (String, String) listed;

  /// 詳情頁把書改成的書名與作者（書源寫了 canReName）。
  final Map<String, (String, String)> detailed;
  final String content;
  final List<String> searched = [];
  final List<String> contentFetched = [];

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async {
    final origin = source.bookSourceUrl;
    searched.add(origin);
    if (searchErrors[origin] case final error?) throw error;
    final (name, author) = listed;
    if (!tocs.containsKey(origin) || !(filter?.call(name, author) ?? true)) {
      return const [];
    }
    return [
      _candidate(origin)
        ..name = name
        ..author = author
        ..type = source.bookSourceType,
    ];
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    if (detailed[source.bookSourceUrl] case (final name, final author)?) {
      book
        ..name = name
        ..author = author;
    }
    return book;
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async {
    if (requireComplete && incomplete.contains(source.bookSourceUrl)) {
      throw SourceException('目錄分頁失敗', sourceUrl: source.bookSourceUrl);
    }
    return [
      for (final (i, title) in tocs[source.bookSourceUrl]!.indexed)
        BookChapter(
          url: '${book.bookUrl}/c$i',
          title: title,
          bookUrl: book.bookUrl,
          index: i,
        ),
    ];
  }

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    contentFetched.add(source.bookSourceUrl);
    return unreadable.contains(source.bookSourceUrl) ? '' : content;
  }
}

/// 熱門書：目錄整份留著會超過上限，排後面的輪到時要重抓。[changed] 是那個
/// 書源重抓時換成的章數，[renamed] 是換成的書名、作者。
class _BigSites extends _SitesBookSourceService {
  _BigSites({
    required Map<String, int> counts,
    this.changed = const {},
    this.renamed = const {},
    super.unreadable,
  }) : super({
         for (final MapEntry(:key, :value) in counts.entries)
           key: _titles(value),
       });

  final Map<String, int> changed;
  final Map<String, (String, String)> renamed;
  final Map<String, int> fetches = {};

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    final url = source.bookSourceUrl;
    final again = (fetches[url] = (fetches[url] ?? 0) + 1) > 1;
    if (!again) return book;
    if (changed[url] case final count?) tocs[url] = _titles(count);
    if (renamed[url] case (final name, final author)?) {
      book
        ..name = name
        ..author = author;
    }
    return book;
  }
}

/// 第 1 到 [count] 章的章名。
List<String> _titles(int count) => [for (var i = 1; i <= count; i++) '第$i章'];

class _EnabledBookSourceDao extends Fake implements BookSourceDao {
  _EnabledBookSourceDao(this.sources);

  final List<BookSource> sources;

  @override
  Future<List<BookSource>> readEnabled({
    required bool Function(BookSource source) wanted,
    bool Function()? stopped,
  }) async {
    // 和正式書源管理一樣，同一順位保留加入的先後。
    final ordered = sources.indexed.toList()
      ..sort((a, b) {
        final byOrder = a.$2.customOrder.compareTo(b.$2.customOrder);
        return byOrder == 0 ? a.$1.compareTo(b.$1) : byOrder;
      });
    return [
      for (final (_, source) in ordered)
        if (source.enabled && wanted(source)) source,
    ];
  }

  @override
  Future<BookSource?> getByUrl(String url) async {
    for (final source in sources) {
      if (source.bookSourceUrl == url) return source;
    }
    return null;
  }
}

Matcher _switchFails(String message) => throwsA(
  isA<SourceException>().having((e) => e.message, 'message', message),
);

BookSource _source(String url, String name) {
  return BookSource(bookSourceUrl: url, bookSourceName: name);
}

SearchBook _candidate(String origin) {
  return SearchBook(
    bookUrl: '$origin/book/1',
    name: '測試書',
    author: '作者',
    origin: origin,
    originName: '新源',
    tocUrl: '$origin/toc/1',
  );
}

Book _currentBook({
  int chapterIndex = 5,
  String? durChapterTitle = '第6章',
  int totalChapterNum = 100,
}) {
  return Book(
    bookUrl: 'old-origin/book/1',
    origin: 'old-origin',
    originName: '舊源',
    name: '測試書',
    author: '作者',
    chapterIndex: chapterIndex,
    durChapterTitle: durChapterTitle,
    totalChapterNum: totalChapterNum,
    isInBookshelf: true,
  );
}

List<BookChapter> _chapters(String bookUrl, int count) {
  return List<BookChapter>.generate(
    count,
    (i) => BookChapter(
      url: '$bookUrl/c$i',
      title: '第${i + 1}章',
      bookUrl: bookUrl,
      index: i,
    ),
  );
}

Future<void> _seedOldContent(AppDatabase db, Book oldBook) async {
  final chapterUrl = '${oldBook.bookUrl}/cached/0';
  await db.readerChapterContentDao.saveContent(
    contentKey: ReaderChapterContentDao.contentKey(
      origin: oldBook.origin,
      bookUrl: oldBook.bookUrl,
      chapterUrl: chapterUrl,
    ),
    origin: oldBook.origin,
    bookUrl: oldBook.bookUrl,
    chapterUrl: chapterUrl,
    chapterIndex: 0,
    content: '舊來源已下載的完整正文內容',
    updatedAt: 1,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SourceSwitchService.prepareAutomaticSwitch（ADR 0069）', () {
    SourceSwitchService switcher(
      _SitesBookSourceService sites,
      List<BookSource> sources,
    ) => SourceSwitchService(
      service: sites,
      sourceDao: _EnabledBookSourceDao(sources),
    );

    BookSource ordered(String url, int order, {String? group}) =>
        _source(url, url)
          ..customOrder = order
          ..bookSourceGroup = group;

    test('缺頁的書源即使對得上章名、章數更多，也只能換到完整目錄', () async {
      final sites = _SitesBookSourceService(
        {'a': _titles(12), 'b': _titles(8)},
        incomplete: {'a'},
      );
      final prepared = await switcher(sites, [
        ordered('a', 0),
        ordered('b', 1),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
      expect(prepared?.source.bookSourceUrl, 'b');
      expect(sites.contentFetched, ['b']);
      final none = await switcher(sites, [
        ordered('a', 0),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
      expect(none, isNull);
    });

    test('讀到的那一章章名對不上的不換：手動換源會照位置換算，自動換源沒人看', () async {
      final sites = _SitesBookSourceService({
        'a': [for (var i = 1; i <= 30; i++) '第$i話'],
        'b': _titles(8),
      });
      final prepared = await switcher(sites, [
        ordered('a', 0),
        ordered('b', 1),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');

      expect(prepared?.source.bookSourceUrl, 'b');
      expect(prepared?.targetChapter.title, '第6章');
      expect(sites.contentFetched, ['b'], reason: '對不上的不抓正文');

      final none = await switcher(_SitesBookSourceService({'a': _titles(5)}), [
        ordered('a', 0),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
      expect(none, isNull);
    });

    test('章名繁簡、空白不同也算對得上', () async {
      ChineseUtils.initializeFromDictionaryData(['', '', '', '歸\t归\n來\t来\n']);
      final prepared =
          await switcher(
            _SitesBookSourceService({
              'a': ['第一章 序', '第二章　归来'],
            }),
            [ordered('a', 0)],
          ).prepareAutomaticSwitch(
            _currentBook(chapterIndex: 1, durChapterTitle: '第二章 歸來'),
            chapterTitle: '第二章 歸來',
          );

      expect(prepared?.targetChapterIndex, 1);
    });

    test('書名、作者照手動換源的比法：全形、空白、繁簡不同也是同一本，'
        '作者不同不是', () async {
      final same = await switcher(
        _SitesBookSourceService({'a': _titles(10)}, listed: ('測試書 ', '作　者')),
        [ordered('a', 0)],
      ).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
      expect(same?.source.bookSourceUrl, 'a');

      final other = await switcher(
        _SitesBookSourceService({'a': _titles(10)}, listed: ('測試書', '別人')),
        [ordered('a', 0)],
      ).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
      expect(other, isNull);
    });

    test('詳情頁說是另一本書的不換：書名或作者換掉都算，改挑下一個', () async {
      for (final other in [
        ('另一本書', '別人'),
        ('測試書', '別人'),
        ('測試書外傳', '作者'),
        ('《測試書》續集', '作者'),
        ('', '作者'),
      ]) {
        final prepared = await switcher(
          _SitesBookSourceService(
            {'a': _titles(12), 'b': _titles(10)},
            detailed: {'a': other},
          ),
          [ordered('a', 1), ordered('b', 2)],
        ).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
        expect(prepared?.source.bookSourceUrl, 'b', reason: '$other');
      }
    });

    group('目錄太多、輪到時才重抓的候選', () {
      // 甲、乙章數最多、留在手上，但正文都抓不到；丙、丁只記了章數。
      Future<(PreparedSourceSwitch?, _BigSites)> pick({
        Map<String, int> changed = const {},
        Map<String, (String, String)> renamed = const {},
        Set<String> unreadable = const {'a', 'b'},
      }) async {
        final sites = _BigSites(
          counts: {'a': 11004, 'b': 11003, 'c': 11002, 'd': 11001},
          changed: changed,
          renamed: renamed,
          unreadable: unreadable,
        );
        final prepared = await switcher(sites, [
          for (final (i, url) in ['a', 'b', 'c', 'd'].indexed) ordered(url, i),
        ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
        return (prepared, sites);
      }

      test('沒變的照原本的排名換', () async {
        final (prepared, sites) = await pick();
        expect(prepared?.source.bookSourceUrl, 'c');
        expect(prepared?.chapters, hasLength(11002));
        expect(sites.contentFetched, ['a', 'b', 'c']);
        expect(sites.fetches, {'a': 1, 'b': 1, 'c': 2, 'd': 1});
      });

      test('重抓後變成另一本的跳過', () async {
        final (prepared, sites) = await pick(renamed: {'c': ('另一本書', '別人')});
        expect(prepared?.source.bookSourceUrl, 'd');
        expect(prepared?.migratedBook.name, '測試書');
        expect(sites.contentFetched, ['a', 'b', 'd']);
      });

      test('重抓後只剩 10 章的照新章數重新排', () async {
        final (prepared, sites) = await pick(changed: {'c': 10});
        expect(prepared?.source.bookSourceUrl, 'd');
        expect(prepared?.chapters, hasLength(11001));
        expect(sites.contentFetched, ['a', 'b', 'd']);
      });

      test('章數變少本身不是不換的理由，也不再抓第三次', () async {
        final (prepared, sites) = await pick(
          changed: {'c': 10},
          unreadable: {'a', 'b', 'd'},
        );
        expect(prepared?.source.bookSourceUrl, 'c');
        expect(prepared?.chapters, hasLength(10));
        expect(sites.contentFetched, ['a', 'b', 'd', 'c']);
        expect(sites.fetches, {'a': 1, 'b': 1, 'c': 2, 'd': 2});
      });
    });

    test('詳情頁的書名、作者只是多了網站字樣或寫法不同，還是同一本', () async {
      for (final same in [
        ('《測試書》最新章節', '張三'),
        ('測試書(全文閱讀)', '作者：張三'),
        ('測試書 最新章節列表', '張三（著）'),
        ('　測 試 書　', '張三'),
        ('測試書', ' 張三 著'),
        ('測試書', '作者：張三 著'),
      ]) {
        final prepared =
            await switcher(
              _SitesBookSourceService(
                {'a': _titles(12), 'b': _titles(10)},
                listed: ('測試書', '張三'),
                detailed: {'a': same},
              ),
              [ordered('a', 1), ordered('b', 2)],
            ).prepareAutomaticSwitch(
              _currentBook()..author = '張三',
              chapterTitle: '第6章',
            );
        expect(prepared?.source.bookSourceUrl, 'a', reason: '$same');
      }
    });

    test('自動換源比對完整作者，不能只對上一部分或把沒作者的書換成有作者的', () async {
      for (final (mine, detail) in [
        ('作者甲、作者乙', '作者甲'),
        ('', '作者'),
        ('張三', '張三／李四'),
        ('川谷', '川谷南'),
      ]) {
        final prepared =
            await switcher(
              _SitesBookSourceService(
                {'a': _titles(12)},
                listed: ('測試書', mine),
                detailed: {'a': ('測試書', detail)},
              ),
              [ordered('a', 1)],
            ).prepareAutomaticSwitch(
              _currentBook()..author = mine,
              chapterTitle: '第6章',
            );
        expect(prepared, isNull, reason: '$mine / $detail');
      }
    });

    test('漫畫書換到漫畫書源，正文是圖也算抓到', () async {
      final pictures = [
        for (var i = 1; i <= 3; i++) '<img src="https://img.test/$i.jpg">',
      ].join('\n');
      final prepared = await switcher(
        _SitesBookSourceService({
          'novel': _titles(20),
          'comic': _titles(10),
        }, content: pictures),
        [ordered('novel', 0), ordered('comic', 1)..bookSourceType = 2],
      ).prepareAutomaticSwitch(_currentBook()..type = 2, chapterTitle: '第6章');

      expect(prepared?.source.bookSourceUrl, 'comic');
      expect(prepared?.migratedBook.bookKind, BookSourceKind.comic);
    });

    test('幾個都合格時挑目錄章數最多的，一樣多照書源排序', () async {
      final sites = _SitesBookSourceService({
        'a': _titles(10),
        'b': _titles(20),
        'c': _titles(20),
      });
      final prepared = await switcher(sites, [
        ordered('a', 0),
        ordered('c', 2),
        ordered('b', 1),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');

      expect(prepared?.source.bookSourceUrl, 'b');
      expect(sites.contentFetched, ['b']);
    });

    test('章數最多的正文抓不到時換下一個', () async {
      final sites = _SitesBookSourceService(
        {'a': _titles(10), 'b': _titles(20)},
        unreadable: {'b'},
      );
      final prepared = await switcher(sites, [
        ordered('a', 0),
        ordered('b', 1),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');

      expect(prepared?.source.bookSourceUrl, 'a');
      expect(sites.contentFetched, ['b', 'a']);
    });

    test('只找啟用、同一類、沒有狀態標記與「AI 修不好」的書源', () async {
      final sites = _SitesBookSourceService({
        for (final url in ['ok', 'flagged', 'paid', 'unfixable', 'login'])
          url: _titles(10),
        'comic': _titles(10),
        'off': _titles(10),
      });
      final sources = [
        ordered('ok', 0),
        ordered('flagged', 1, group: '異常,正文失效'),
        ordered('paid', 2, group: '付費'),
        ordered('unfixable', 3, group: 'AI 修不好'),
        ordered('login', 4, group: '需要登入'),
        ordered('comic', 5)..bookSourceType = 2,
        ordered('off', 6)..enabled = false,
        ordered('old-origin', 7),
      ];
      final prepared = await switcher(
        sites,
        sources,
      ).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');

      expect(prepared?.source.bookSourceUrl, 'ok');
      expect(sites.searched, ['ok']);
    });

    test('某個書源出錯只跳過它，連沒預期的錯也是：背景沒人看，不讓整本書放棄', () async {
      for (final error in [
        SourceException('搜尋不可用', sourceUrl: 'a'),
        StateError('search invariant broke'),
      ]) {
        final prepared = await switcher(
          _SitesBookSourceService(
            {'a': _titles(20), 'b': _titles(10)},
            searchErrors: {'a': error},
          ),
          [ordered('a', 0), ordered('b', 1)],
        ).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');
        expect(prepared?.source.bookSourceUrl, 'b', reason: '$error');
      }
    });

    test('聚合源不當候選（ADR 0056 照 Legado 只用同一類）', () async {
      final sites = _SitesBookSourceService({
        'aggregate': _titles(20),
        'plain': _titles(10),
      });
      final aggregate = ordered('aggregate', 0)
        ..ruleBookInfo = BookInfoRule(name: '@js:book.type = 32; result');
      final prepared = await switcher(sites, [
        aggregate,
        ordered('plain', 1),
      ]).prepareAutomaticSwitch(_currentBook(), chapterTitle: '第6章');

      expect(aggregate.isAggregateSource, isTrue);
      expect(prepared?.source.bookSourceUrl, 'plain');
      expect(sites.searched, ['plain']);
    });

    test('改照最新的書寫回：搜的時候改了分組、封面也留著；讀到的那一章變了'
        '就要重新準備', () async {
      final service = switcher(_SitesBookSourceService({'a': _titles(10)}), [
        ordered('a', 0),
      ]);
      final book = _currentBook();
      final prepared = (await service.prepareAutomaticSwitch(
        book,
        chapterTitle: '第6章',
      ))!;
      final latest = book.copyWith(group: 4, customCoverUrl: 'cover.jpg');

      final rebased = service.rebase(prepared, latest)!;
      expect(rebased.migratedBook.group, 4);
      expect(rebased.migratedBook.customCoverUrl, 'cover.jpg');
      expect(rebased.migratedBook.origin, 'a');
      expect(rebased.targetChapterIndex, 5);

      expect(
        service.rebase(
          prepared,
          book.copyWith(chapterIndex: 7, durChapterTitle: '第8章'),
        ),
        isNull,
      );
    });

    test('準備到一半另一台切了反轉目錄：準備好的目錄照最新的開關翻過來再對章，'
        '存下的目錄方向和開關一致', () async {
      final service = switcher(_SitesBookSourceService({'a': _titles(10)}), [
        ordered('a', 0),
      ]);
      final book = _currentBook();
      final prepared = (await service.prepareAutomaticSwitch(
        book,
        chapterTitle: '第6章',
      ))!;
      expect(prepared.chapters.first.title, '第1章');
      final latest = book.copyWith()..readConfig = ReadConfig(reverseToc: true);

      final rebased = service.rebase(prepared, latest)!;
      expect(rebased.migratedBook.readConfig!.reverseToc, isTrue);
      expect(rebased.chapters.first.title, '第10章');
      expect([
        for (final chapter in rebased.chapters) chapter.index,
      ], List.generate(10, (i) => i));
      expect(rebased.targetChapterIndex, 4);
      expect(rebased.targetChapter.title, '第6章');
      expect(rebased.migratedBook.chapterIndex, 4);

      // 再切回來：照樣翻回書源給的順序。
      final back = service.rebase(
        rebased,
        book.copyWith()..readConfig = ReadConfig(),
      )!;
      expect(back.migratedBook.readConfig!.reverseToc, isFalse);
      expect(back.chapters.first.title, '第1章');
      expect(back.targetChapterIndex, 5);
    });

    test('取消時不換也不丟錯誤', () async {
      final cancel = CancelToken()..cancel();
      final sites = _SitesBookSourceService({'a': _titles(10)});
      final prepared = await switcher(sites, [ordered('a', 0)])
          .prepareAutomaticSwitch(
            _currentBook(),
            chapterTitle: '第6章',
            cancelToken: cancel,
          );

      expect(prepared, isNull);
      expect(sites.searched, isEmpty);
    });
  });

  group('SourceSwitchService.prepareSwitch', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      await db.bookSourceDao.upsert(_source('new-origin', '新源'));
    });

    tearDown(() async {
      await db.close();
    });

    test('手動換源重抓目錄時有一頁失敗就不換', () async {
      final sites = _SitesBookSourceService(
        {'new-origin': _titles(10)},
        incomplete: {'new-origin'},
      );
      final service = SourceSwitchService(
        service: sites,
        sourceDao: db.bookSourceDao,
      );
      await expectLater(
        service.prepareSwitch(_currentBook(), _candidate('new-origin')),
        _switchFails('目錄分頁失敗'),
      );
      expect(sites.contentFetched, isEmpty);
    });

    test('清單交回同網址另一個作者的目錄，換源要重抓所選書籍', () async {
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 3),
        ),
        sourceDao: db.bookSourceDao,
      );
      final other = SourceToc(
        candidate.toBook()..author = '別人',
        _chapters(candidate.bookUrl, 2),
      );
      final prepared = await service.prepareSwitch(
        _currentBook(chapterIndex: 1, durChapterTitle: '第2章'),
        candidate,
        toc: other,
      );
      expect(prepared.migratedBook.author, candidate.author);
      expect(prepared.chapters, hasLength(3));
    });

    test('重新抓到的詳情仍是另一位作者，保留原書也不抓正文', () async {
      final sites = _SitesBookSourceService(
        {'new-origin': _titles(10)},
        detailed: {'new-origin': ('測試書', '另一位')},
      );
      final service = SourceSwitchService(
        service: sites,
        sourceDao: db.bookSourceDao,
      );
      await expectLater(
        service.prepareSwitch(_currentBook(), _candidate('new-origin')),
        _switchFails('目錄與選取的書籍不符'),
      );
      expect(sites.contentFetched, isEmpty);
    });

    test('換源清單抓好的目錄交進來就不再抓一次', () async {
      final candidate = _candidate('new-origin');
      final sourceService = _FakeBookSourceService(
        chapters: _chapters(candidate.bookUrl, 3),
        throwOnChapterList: true,
      );
      final service = SourceSwitchService(
        service: sourceService,
        sourceDao: db.bookSourceDao,
      );
      final toc = SourceToc(
        candidate.toBook(),
        _chapters(candidate.bookUrl, 3),
      );

      final prepared = await service.prepareSwitch(
        _currentBook(chapterIndex: 1, durChapterTitle: '第2章'),
        candidate,
        toc: toc,
      );

      expect(prepared.targetChapter.title, '第2章');
      expect(prepared.chapters, hasLength(3));
      expect(sourceService.contentCalls, 1);
      // 清單留著的那份不改：換不成再點一次要用原本的。
      expect(identical(prepared.chapters.first, toc.chapters.first), isFalse);
    });

    test('這本書反轉了目錄：新書源的目錄也照翻，讀到的那一章照章名對過去'
        '（同 Legado 帶著閱讀設定）', () async {
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 10),
        ),
        sourceDao: db.bookSourceDao,
      );
      final reversed = _currentBook(chapterIndex: 7, durChapterTitle: '第3章')
        ..readConfig = ReadConfig(reverseToc: true);

      final prepared = await service.prepareSwitch(reversed, candidate);

      expect(prepared.chapters.first.title, '第10章');
      expect([
        for (final chapter in prepared.chapters) chapter.index,
      ], List.generate(10, (i) => i));
      expect(prepared.targetChapter.title, '第3章');
      expect(prepared.targetChapterIndex, 7);
      expect(prepared.migratedBook.readConfig!.reverseToc, isTrue);
    });

    test('按標題對齊到目標章節索引', () async {
      final candidate = _candidate('new-origin');
      final chapters = _chapters(candidate.bookUrl, 100);
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters),
        sourceDao: db.bookSourceDao,
      );

      final resolution = await service.prepareSwitch(
        _currentBook(chapterIndex: 5, durChapterTitle: '第6章'),
        candidate,
        targetChapterIndex: 5,
        targetChapterTitle: '第6章',
      );

      expect(resolution.targetChapterIndex, 5);
      expect(resolution.chapters.length, 100);
      expect(resolution.migratedBook.origin, 'new-origin');
      expect(resolution.validatedContent, isNotEmpty);
    });

    test('有聲書照取音訊網址驗證、不跑文字正文，對到同一集接著同一秒（ADR 0055）', () async {
      final candidate = SearchBook(
        bookUrl: 'new-origin/book/1',
        name: '測試書',
        author: '作者',
        origin: 'new-origin',
        originName: '新源',
        tocUrl: 'new-origin/toc/1',
        type: 1,
      );
      final chapters = _chapters(candidate.bookUrl, 10);
      final fake = _FakeBookSourceService(chapters: chapters, content: '');
      final service = SourceSwitchService(
        service: fake,
        sourceDao: db.bookSourceDao,
      );
      final listening = _currentBook()
        ..type = 1
        ..charOffset = 95000;

      final resolution = await service.prepareSwitch(
        listening,
        candidate,
        targetChapterIndex: 5,
        targetChapterTitle: '第6章',
      );

      expect(fake.contentCalls, 0);
      expect(resolution.validatedContent, startsWith('http'));
      expect(resolution.migratedBook.charOffset, 95000);
    });

    test('新源章節數較少時 clamp 不越界', () async {
      final candidate = _candidate('new-origin');
      final chapters = _chapters(candidate.bookUrl, 10);
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters),
        sourceDao: db.bookSourceDao,
      );

      final resolution = await service.prepareSwitch(
        _currentBook(
          chapterIndex: 50,
          durChapterTitle: '不存在的章節',
          totalChapterNum: 100,
        ),
        candidate,
        targetChapterIndex: 50,
        targetChapterTitle: '不存在的章節',
      );

      expect(resolution.targetChapterIndex, inInclusiveRange(0, 9));
    });

    test('目標章節內容不可讀時回報 source unavailable', () async {
      final candidate = _candidate('new-origin');
      final chapters = _chapters(candidate.bookUrl, 100);
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters, content: '加載章節失敗'),
        sourceDao: db.bookSourceDao,
      );

      await expectLater(
        service.prepareSwitch(
          _currentBook(),
          candidate,
          targetChapterIndex: 5,
          targetChapterTitle: '第6章',
        ),
        throwsA(
          isA<SourceException>().having(
            (e) => e.message,
            'message',
            '目標章節內容不可讀',
          ),
        ),
      );
    });

    test('新源沒有目錄時回報 source unavailable', () async {
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: const <BookChapter>[],
          throwOnChapterList: true,
        ),
        sourceDao: db.bookSourceDao,
      );

      await expectLater(
        service.prepareSwitch(_currentBook(), candidate, targetChapterIndex: 5),
        throwsA(
          isA<SourceException>().having(
            (e) => e.message,
            'message',
            '新來源沒有可用目錄',
          ),
        ),
      );
    });

    test('找不到對應書源時回報 source unavailable', () async {
      final candidate = _candidate('missing-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: _chapters('x', 3)),
        sourceDao: db.bookSourceDao,
      );

      await expectLater(
        service.prepareSwitch(_currentBook(), candidate),
        throwsA(
          isA<SourceException>().having((e) => e.message, 'message', '找不到對應書源'),
        ),
      );
    });
  });

  group('SourceSwitchService.commitSwitch', () {
    late AppDatabase db;

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      await db.bookSourceDao.upsert(_source('new-origin', '新源'));
    });

    tearDown(() async {
      await db.close();
    });

    test('換源後作者寫法不同，知道了也跟著搬，舊身分不殘留', () async {
      final old = _currentBook();
      await db.bookDao.upsert(old);
      await db.readBookPrintDao.acknowledge(old.name, old.author);
      final candidate = _candidate('new-origin')..author = '作者 著';
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 100),
        ),
        sourceDao: db.bookSourceDao,
      );
      final prepared = await service.prepareSwitch(old, candidate);
      await service.commitSwitch(
        old,
        prepared,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );
      final moved = (await db.readBookPrintDao.getAll()).single;
      expect(moved.bookAuthor, candidate.author);
      expect(moved.acknowledged, isTrue);
    });

    test('換源準備好後移出又加回同網址的書，不能套用舊換源', () async {
      final old = _currentBook();
      await db.bookDao.upsert(old);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 100),
        ),
        sourceDao: db.bookSourceDao,
      );
      final prepared = await service.prepareSwitch(old, candidate);
      await db.bookDao.deleteByUrl(old.bookUrl);
      await db.bookDao.upsert(old);
      await expectLater(
        service.commitSwitch(old, prepared, bookDao: db.bookDao),
        _switchFails('書籍已變更，請重新換源'),
      );
      expect(await db.bookDao.getByUrl(old.bookUrl), isNotNull);
      expect(await db.bookDao.getByUrl(candidate.bookUrl), isNull);
    });

    test('自動換源等待時書被移出又加回，不換也不丟錯誤', () async {
      final old = _currentBook();
      await db.bookDao.upsert(old);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 100),
        ),
        sourceDao: db.bookSourceDao,
      );
      final prepared = await service.prepareSwitch(old, candidate);
      await db.bookDao.deleteByUrl(old.bookUrl);
      await db.bookDao.upsert(old);
      final switched = await service.commitSwitch(
        old,
        prepared,
        bookDao: db.bookDao,
        refresh: () async => (book: old, prepared: prepared),
      );
      expect(switched, isFalse);
      expect(await db.bookDao.getByUrl(old.bookUrl), isNotNull);
      expect(await db.bookDao.getByUrl(candidate.bookUrl), isNull);
    });

    test('換到的書源已有同一本在書架上，告訴讀者，兩本都留著', () async {
      final old = _currentBook();
      await db.bookDao.upsert(old);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 100),
        ),
        sourceDao: db.bookSourceDao,
      );
      await db.bookDao.upsert(
        Book(
          bookUrl: candidate.bookUrl,
          origin: candidate.origin,
          originName: '新源',
          name: '測試書',
          author: '作者',
          chapterIndex: 8,
          charOffset: 36,
          isInBookshelf: true,
        ),
      );
      final prepared = await service.prepareSwitch(old, candidate);
      await expectLater(
        service.commitSwitch(old, prepared, bookDao: db.bookDao),
        _switchFails('這個書源的同一本書已在書架上'),
      );
      expect(await db.bookDao.getByUrl(old.bookUrl), isNotNull);
      final target = (await db.bookDao.getByUrl(candidate.bookUrl))!;
      expect((target.chapterIndex, target.charOffset), (8, 36));
    });

    test('自動換源時目標已有同一本在書架上，不換也不丟錯誤', () async {
      final old = _currentBook();
      await db.bookDao.upsert(old);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 100),
        ),
        sourceDao: db.bookSourceDao,
      );
      final prepared = await service.prepareSwitch(old, candidate);
      await db.bookDao.upsert(
        prepared.migratedBook.copyWith(
          isInBookshelf: true,
          chapterIndex: 8,
          charOffset: 36,
        ),
      );
      final switched = await service.commitSwitch(
        old,
        prepared,
        bookDao: db.bookDao,
        refresh: () async => (book: old, prepared: prepared),
      );
      expect(switched, isFalse);
      expect(await db.bookDao.getByUrl(old.bookUrl), isNotNull);
      final target = (await db.bookDao.getByUrl(candidate.bookUrl))!;
      expect((target.chapterIndex, target.charOffset), (8, 36));
    });

    for (final action in ['刪書', '同網址重加', '更新進度', '先存好新封面']) {
      test('換源搬封面時$action，保留最新資料', () async {
        final old = _currentBook()
          ..customCoverUrl = 'https://cover.example/1.jpg';
        await db.bookDao.upsert(old);
        await db.chapterDao.insertChapters(_chapters(old.bookUrl, 100));
        final candidate = _candidate('new-origin');
        final url = candidate.bookUrl;
        final began = Completer<void>();
        final finish = Completer<void>();
        final service = SourceSwitchService(
          service: _FakeBookSourceService(chapters: _chapters(url, 100)),
          sourceDao: db.bookSourceDao,
          assetRetirer: (previous, next) async {
            began.complete();
            await finish.future;
            next.customCoverLocalPath = 'moved.jpg';
          },
        );
        final prepared = await service.prepareSwitch(old, candidate);
        final commit = service.commitSwitch(old, prepared, bookDao: db.bookDao);
        await began.future;
        expect((await db.bookDao.getByUrl(url))!.chapterIndex, 5);
        if (action == '先存好新封面') {
          await db.bookDao.saveStoredCover(
            prepared.migratedBook.copyWith(customCoverLocalPath: 'fresh.jpg'),
          );
        } else if (action != '更新進度') {
          await db.bookDao.deleteByUrl(url);
          if (action == '同網址重加') {
            await db.bookDao.upsert(
              prepared.migratedBook.copyWith(name: '新加入'),
            );
          }
        } else {
          await db.bookDao.updateProgress(url, 8, '第9章', 36);
        }
        final during = await db.bookDao.getByUrl(url);
        finish.complete();
        expect(await commit, isTrue);
        final after = await db.bookDao.getByUrl(url);
        if (action == '先存好新封面') {
          expect(after!.customCoverLocalPath, 'fresh.jpg');
        } else if (action == '同網址重加') {
          expect(after!.name, '新加入');
          expect(after.customCoverLocalPath, isNull);
        } else if (action == '刪書') {
          expect(during, isNull);
          expect(after, isNull);
        } else {
          expect((during!.chapterIndex, during.charOffset), (8, 36));
          expect((after!.chapterIndex, after.charOffset), (8, 36));
          expect(after.customCoverLocalPath, 'moved.jpg');
        }
      });
    }

    test('等待換源時目標已加入書架，不蓋掉另一本的進度', () async {
      final old = _currentBook();
      await db.bookDao.upsert(old);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 100),
        ),
        sourceDao: db.bookSourceDao,
      );
      final prepared = await service.prepareSwitch(old, candidate);
      await db.bookDao.upsert(
        prepared.migratedBook.copyWith(
          isInBookshelf: true,
          chapterIndex: 8,
          charOffset: 36,
        ),
      );
      await expectLater(
        service.commitSwitch(old, prepared, bookDao: db.bookDao),
        _switchFails('這個書源的同一本書已在書架上'),
      );
      expect(await db.bookDao.getByUrl(old.bookUrl), isNotNull);
      final target = (await db.bookDao.getByUrl(candidate.bookUrl))!;
      expect((target.chapterIndex, target.charOffset), (8, 36));
    });

    // 重試也換不成，所以書剛好也被改過時，第一次就說明是已在書架上。
    for (final changed in ['這本書', '書架上那本']) {
      for (final auto in [false, true]) {
        test('${auto ? '自動' : '手動'}換源時目標已在書架上、$changed也被改過，'
            '${auto ? '不換也不丟錯誤' : '第一次就說明已在書架上'}', () async {
          final old = _currentBook();
          await db.bookDao.upsert(old);
          final candidate = _candidate('new-origin');
          final service = SourceSwitchService(
            service: _FakeBookSourceService(
              chapters: _chapters(candidate.bookUrl, 100),
            ),
            sourceDao: db.bookSourceDao,
          );
          final prepared = await service.prepareSwitch(old, candidate);
          final onShelf = prepared.migratedBook.copyWith(
            isInBookshelf: true,
            chapterIndex: 8,
            charOffset: 36,
          );
          await db.bookDao.upsert(onShelf);
          // 移出又加回：版本號跟著變。
          final moved = changed == '這本書' ? old : onShelf;
          await db.bookDao.deleteByUrl(moved.bookUrl);
          await db.bookDao.upsert(moved);
          final commit = service.commitSwitch(
            old,
            prepared,
            bookDao: db.bookDao,
            refresh: auto ? () async => (book: old, prepared: prepared) : null,
          );
          if (auto) {
            expect(await commit, isFalse);
          } else {
            await expectLater(commit, _switchFails('這個書源的同一本書已在書架上'));
          }
          expect(await db.bookDao.getByUrl(old.bookUrl), isNotNull);
          final target = (await db.bookDao.getByUrl(candidate.bookUrl))!;
          expect((target.chapterIndex, target.charOffset), (8, 36));
        });
      }
    }

    test('遷移到不同 bookUrl 時原子寫入目標正文並刪除舊來源資料', () async {
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
      await _seedOldContent(db, oldBook);

      final candidate = _candidate('new-origin');
      final chapters = _chapters(candidate.bookUrl, 100);
      final sourceService = _FakeBookSourceService(chapters: chapters);
      final service = SourceSwitchService(
        service: sourceService,
        sourceDao: db.bookSourceDao,
      );

      final resolution = await service.prepareSwitch(
        oldBook,
        candidate,
        targetChapterIndex: 5,
        targetChapterTitle: '第6章',
      );

      final switched = AppEventBus()
          .onName(AppEventBus.bookSwitched)
          .map((event) => event.data as BookSwitchedEvent)
          .first;
      await service.commitSwitch(
        oldBook,
        resolution,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

      // 從別頁開的閱讀器換源時，那一頁（例如書籍詳情）靠它找到新的書。
      final event = await switched;
      expect(event.fromBookUrl, oldBook.bookUrl);
      expect(event.toBookUrl, resolution.migratedBook.bookUrl);
      expect(await db.bookDao.getByUrl(oldBook.bookUrl), isNull);
      expect(await db.chapterDao.getByBook(oldBook.bookUrl), isEmpty);
      expect(
        await db.readerChapterContentDao.getEntriesByBookUrls(<String>[
          oldBook.bookUrl,
        ]),
        isEmpty,
      );

      final migrated = await db.bookDao.getByUrl(
        resolution.migratedBook.bookUrl,
      );
      expect(migrated, isNotNull);
      expect(migrated!.origin, 'new-origin');
      expect(migrated.isInBookshelf, isTrue);
      final newChapters = await db.chapterDao.getByBook(
        resolution.migratedBook.bookUrl,
      );
      expect(newChapters.length, 100);

      final targetChapter = newChapters[resolution.targetChapterIndex];
      final targetEntry = await db.readerChapterContentDao.getEntry(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: migrated.origin,
          bookUrl: migrated.bookUrl,
          chapterUrl: targetChapter.url,
        ),
      );
      expect(targetEntry, isNotNull);
      expect(targetEntry!.isReady, isTrue);
      expect(targetEntry.content, resolution.validatedContent);

      final storage = ReaderChapterContentStorage.withMaterializer(
        book: migrated,
        contentStore: ReaderChapterContentStore(
          chapterDao: db.chapterDao,
          contentDao: db.readerChapterContentDao,
        ),
        sourceDao: db.bookSourceDao,
        service: sourceService,
      );
      final prepared = await storage.read(
        chapterIndex: resolution.targetChapterIndex,
        chapter: targetChapter,
      );
      expect(prepared.isReady, isTrue);
      expect(prepared.content, resolution.validatedContent);
      expect(
        sourceService.contentCalls,
        1,
        reason: 'handoff 後 Reader 必須直接命中已驗證正文，不得第二次抓網路',
      );
    });

    test('書籤與標註跟著搬到新書源：對到新目錄裡同名的那一章，章內位置照舊', () async {
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 100));
      final bookmarks = BookmarkDao(db);
      final saved = await bookmarks.add(
        Bookmark(
          id: 0,
          bookName: oldBook.name,
          bookAuthor: oldBook.author,
          chapterIndex: 5,
          chapterTitle: '第6章',
          charOffset: 42,
          excerpt: '燈下的字句',
        ),
      );
      final other = await bookmarks.add(
        Bookmark(id: 0, bookName: '別本書', chapterIndex: 5, chapterTitle: '第6章'),
      );
      final highlights = HighlightDao(db);
      final painted = await highlights.add(
        Highlight(
          id: 0,
          bookName: oldBook.name,
          bookAuthor: oldBook.author,
          chapterIndex: 5,
          chapterTitle: '第6章',
          charOffset: 30,
          quote: '燈下',
          color: HighlightColor.green,
        ),
      );

      // 新書源多一個楔子，第6章往後挪一格。
      final candidate = _candidate('new-origin');
      final chapters = [
        BookChapter(
          url: '${candidate.bookUrl}/prologue',
          title: '楔子',
          bookUrl: candidate.bookUrl,
          index: 0,
        ),
        for (final chapter in _chapters(candidate.bookUrl, 100))
          chapter.copyWith(index: chapter.index + 1),
      ];
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters),
        sourceDao: db.bookSourceDao,
      );
      final resolution = await service.prepareSwitch(oldBook, candidate);
      await service.commitSwitch(
        oldBook,
        resolution,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

      final moved = {for (final b in await bookmarks.getAll()) b.id: b};
      expect(moved[saved.id]!.chapterIndex, 6);
      expect(moved[saved.id]!.chapterTitle, '第6章');
      expect(moved[saved.id]!.charOffset, 42);
      expect(moved[other.id]!.chapterIndex, 5, reason: '別本書的書籤不動');
      final movedHighlight = (await highlights.getAll()).single;
      expect(movedHighlight.id, painted.id);
      expect(movedHighlight.chapterIndex, 6, reason: '標註也跟著搬');
      expect(movedHighlight.charOffset, 30);
      expect(movedHighlight.color, HighlightColor.green);
    });

    test('反轉了的書換源：書籤與標註照記下的方向對到新目錄裡同一個番外，'
        '記下新書的方向（ADR 0085）', () async {
      // 兩本都反轉了；書源原本的順序是「番外、第一章、第二章、第三章、番外」。
      const reversedTitles = ['番外', '第三章', '第二章', '第一章', '番外'];
      final newChapters = [
        for (final (i, title) in reversedTitles.indexed)
          BookChapter(url: 'new/$i', title: title, bookUrl: 'new', index: i),
      ];
      final bookmarks = BookmarkDao(db);
      final highlights = HighlightDao(db);
      // 沒反轉時記在後面的番外（書源順序第 4 章，反轉後是第 0 章）。
      await bookmarks.upsertAll([
        Bookmark(
          id: 1,
          bookName: '書',
          chapterIndex: 4,
          chapterTitle: '番外',
          tocReversed: false,
        ),
        // 沒記方向：當成和舊書一樣（反轉後的第 4 章）。
        Bookmark(id: 2, bookName: '書', chapterIndex: 4, chapterTitle: '番外'),
      ]);
      await highlights.upsertAll([
        Highlight(
          id: 3,
          bookName: '書',
          chapterIndex: 4,
          chapterTitle: '番外',
          quote: '字',
          tocReversed: false,
        ),
      ]);

      for (final move in [bookmarks.moveToSource, highlights.moveToSource]) {
        await move(
          fromName: '書',
          fromAuthor: '',
          toName: '書',
          toAuthor: '',
          oldTotalCount: 5,
          fromReversed: true,
          toReversed: true,
          chapters: newChapters,
        );
      }

      final moved = {for (final b in await bookmarks.getAll()) b.id: b};
      expect((moved[1]!.chapterIndex, moved[1]!.tocReversed), (0, true));
      expect((moved[2]!.chapterIndex, moved[2]!.tocReversed), (4, true));
      final highlight = (await highlights.getAll()).single;
      expect((highlight.chapterIndex, highlight.tocReversed), (0, true));
    });

    test('換源時那一章的插圖暫時連不上，留記號給書架自動下載補抓', () async {
      final root = await Directory.systemTemp.createTemp('switch_images');
      addTearDown(() => root.delete(recursive: true));
      AppStoragePaths.useRoots((
        documents: root.path,
        support: root.path,
        temporary: root.path,
      ));
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 10),
          content: '這是一段足夠長的章節正文內容。\n<img src="https://a.test/1.jpg">\n後文也夠長。',
        ),
        sourceDao: db.bookSourceDao,
      );

      final resolution = await service.prepareSwitch(
        oldBook,
        candidate,
        targetChapterIndex: 5,
        targetChapterTitle: '第6章',
      );
      await service.commitSwitch(
        oldBook,
        resolution,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

      final migrated = (await db.bookDao.getByUrl(candidate.bookUrl))!;
      expect(await BookIllustrationStorage.isUnfetched(migrated), isTrue);
    });

    test('漫畫換源：目標那一話只有圖也能換，不寫進正文快取（ADR 0052）', () async {
      final oldBook = _currentBook()..type = 2;
      await db.bookDao.upsert(oldBook);
      final candidate = _candidate('new-origin')..type = 2;
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 10),
          content: '<img src="https://a.test/1.jpg"><img src="https://a.test/2.jpg">',
        ),
        sourceDao: db.bookSourceDao,
      );

      final resolution = await service.prepareSwitch(
        oldBook,
        candidate,
        targetChapterIndex: 5,
        targetChapterTitle: '第6章',
      );
      await service.commitSwitch(
        oldBook,
        resolution,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

      final migrated = await db.bookDao.getByUrl(candidate.bookUrl);
      expect(migrated?.bookKind, BookSourceKind.comic);
      expect(
        await db.readerChapterContentDao.getEntriesByBookUrls([
          candidate.bookUrl,
        ]),
        isEmpty,
      );
    });

    test('operation owner 在 commit transaction 內退休，成功後才 finalize', () async {
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
      await db.downloadDao.upsert(
        DownloadTask(
          bookUrl: oldBook.bookUrl,
          bookName: oldBook.name,
          status: DownloadTask.statusWaiting,
        ),
      );

      final lease = _RecordingSourceSwitchLease(oldBook.bookUrl);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 4),
        ),
        sourceDao: db.bookSourceDao,
        operationQuiescer: (_) async => lease,
      );
      final prepared = await service.prepareSwitch(oldBook, candidate);

      await service.commitSwitch(
        oldBook,
        prepared,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

      expect(lease.retiredInTransaction, isTrue);
      expect(lease.committedCalled, isTrue);
      expect(lease.rolledBackCalled, isFalse);
      expect(
        (await db.downloadDao.getAll()).where(
          (task) => task.bookUrl == oldBook.bookUrl,
        ),
        isEmpty,
      );
    });

    // 舊書源的正文換源時刪掉了，只剩新書源讀到的那一章：書架上的書照新書源
    // 整本重抓（ADR 0008、0069）。手動換源（書籍詳情、閱讀器）與自動換源都
    // 經 commitSwitch，在這裡排一次。
    for (final (name, shelf, expected) in [
      ('書架上的書換好照新書源整本重抓', true, ['new-origin/book/1']),
      ('不在書架上的書（只是打開來看）不排下載', false, <String>[]),
    ]) {
      test(name, () async {
        final oldBook = _currentBook()..isInBookshelf = shelf;
        await db.bookDao.upsert(oldBook);
        await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
        final downloads = <String>[];
        final candidate = _candidate('new-origin');
        final service = SourceSwitchService(
          service: _FakeBookSourceService(
            chapters: _chapters(candidate.bookUrl, 4),
          ),
          sourceDao: db.bookSourceDao,
          keepShelfDownloaded: (bookUrl) async => downloads.add(bookUrl),
        );
        final prepared = await service.prepareSwitch(oldBook, candidate);

        await service.commitSwitch(
          oldBook,
          prepared,
          bookDao: db.bookDao,
          chapterDao: db.chapterDao,
        );

        expect(downloads, expected);
      });
    }

    test('PreparedSourceSwitch 不接受不可讀正文', () {
      final migratedBook = _currentBook().copyWith(
        bookUrl: 'new-origin/book/1',
        origin: 'new-origin',
        originName: '新源',
      );
      final chapters = _chapters(migratedBook.bookUrl, 3);

      expect(
        () => PreparedSourceSwitch(
          searchBook: _candidate('new-origin'),
          source: _source('new-origin', '新源'),
          migratedBook: migratedBook,
          chapters: chapters,
          targetChapterIndex: 1,
          validatedContent: '加載章節失敗',
        ),
        throwsArgumentError,
      );
    });

    test('bookUrl 相同但 origin 改變時清除舊 source identity 正文', () async {
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
      await _seedOldContent(db, oldBook);

      final candidate = SearchBook(
        bookUrl: oldBook.bookUrl,
        name: oldBook.name,
        author: oldBook.author,
        origin: 'new-origin',
        originName: '新源',
        tocUrl: 'new-origin/toc/1',
      );
      final chapters = _chapters(oldBook.bookUrl, 3);
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters),
        sourceDao: db.bookSourceDao,
      );
      final resolution = await service.prepareSwitch(
        oldBook,
        candidate,
        targetChapterIndex: 1,
        targetChapterTitle: '第2章',
      );

      await service.commitSwitch(
        oldBook,
        resolution,
        bookDao: db.bookDao,
        chapterDao: db.chapterDao,
      );

      final migrated = await db.bookDao.getByUrl(oldBook.bookUrl);
      expect(migrated, isNotNull);
      expect(migrated!.origin, 'new-origin');
      final entries = await db.readerChapterContentDao.getEntriesByBookUrls(
        <String>[oldBook.bookUrl],
      );
      expect(entries, hasLength(1));
      expect(entries.single.origin, 'new-origin');
      expect(entries.single.chapterUrl, chapters[1].url);
      expect(entries.single.content, resolution.validatedContent);
    });

    test('commit 失敗時 operation retirement 一起回滾', () async {
      final oldBook = _currentBook(
        chapterIndex: 1,
        durChapterTitle: '第2章',
        totalChapterNum: 3,
      );
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
      await db.downloadDao.upsert(
        DownloadTask(
          bookUrl: oldBook.bookUrl,
          bookName: oldBook.name,
          status: DownloadTask.statusWaiting,
        ),
      );

      final lease = _RecordingSourceSwitchLease(oldBook.bookUrl);
      final candidate = _candidate('new-origin');
      final service = SourceSwitchService(
        service: _FakeBookSourceService(
          chapters: _chapters(candidate.bookUrl, 4),
        ),
        sourceDao: db.bookSourceDao,
        operationQuiescer: (_) async => lease,
      );
      final prepared = await service.prepareSwitch(oldBook, candidate);

      await db.customStatement('''
        CREATE TRIGGER fail_source_switch_handoff
        BEFORE INSERT ON reader_chapter_contents
        WHEN NEW.origin = 'new-origin'
        BEGIN
          SELECT RAISE(ABORT, 'forced rollback after handoff staging');
        END;
      ''');

      await expectLater(
        service.commitSwitch(
          oldBook,
          prepared,
          bookDao: db.bookDao,
          chapterDao: db.chapterDao,
        ),
        throwsA(anything),
      );

      expect(lease.retiredInTransaction, isTrue);
      expect(lease.committedCalled, isFalse);
      expect(lease.rolledBackCalled, isTrue);
      expect(
        (await db.downloadDao.getAll()).where(
          (task) => task.bookUrl == oldBook.bookUrl,
        ),
        hasLength(1),
      );
    });

    test('目標正文 handoff 寫入失敗時整個 commit 回滾', () async {
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
      await _seedOldContent(db, oldBook);

      final candidate = _candidate('new-origin');
      final chapters = _chapters(candidate.bookUrl, 4);
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters),
        sourceDao: db.bookSourceDao,
      );
      final resolution = await service.prepareSwitch(
        oldBook,
        candidate,
        targetChapterIndex: 1,
        targetChapterTitle: '第2章',
      );

      await db.customStatement('''
        CREATE TRIGGER fail_source_switch_handoff_content
        BEFORE INSERT ON reader_chapter_contents
        WHEN NEW.origin = 'new-origin'
        BEGIN
          SELECT RAISE(ABORT, 'forced handoff content failure');
        END;
      ''');

      await expectLater(
        service.commitSwitch(
          oldBook,
          resolution,
          bookDao: db.bookDao,
          chapterDao: db.chapterDao,
        ),
        throwsA(anything),
      );

      expect(
        await db.bookDao.revisionOf(oldBook.bookUrl),
        resolution.fromRevision,
      );
      expect(
        await db.bookDao.revisionOf(candidate.bookUrl),
        resolution.toRevision,
      );
      expect(await db.bookDao.getByUrl(oldBook.bookUrl), isNotNull);
      expect(await db.chapterDao.getByBook(oldBook.bookUrl), hasLength(3));
      expect(
        await db.readerChapterContentDao.getEntriesByBookUrls(<String>[
          oldBook.bookUrl,
        ]),
        hasLength(1),
      );
      expect(await db.bookDao.getByUrl(candidate.bookUrl), isNull);
      expect(await db.chapterDao.getByBook(candidate.bookUrl), isEmpty);
      expect(
        await db.readerChapterContentDao.getEntriesByBookUrls(<String>[
          candidate.bookUrl,
        ]),
        isEmpty,
      );
    });

    test('新來源資料寫入失敗時 transaction 回滾並完整保留舊資料', () async {
      final oldBook = _currentBook();
      await db.bookDao.upsert(oldBook);
      await db.chapterDao.insertChapters(_chapters(oldBook.bookUrl, 3));
      await _seedOldContent(db, oldBook);

      final candidate = _candidate('new-origin');
      final chapters = _chapters(candidate.bookUrl, 4);
      final service = SourceSwitchService(
        service: _FakeBookSourceService(chapters: chapters),
        sourceDao: db.bookSourceDao,
      );
      final resolution = await service.prepareSwitch(
        oldBook,
        candidate,
        targetChapterIndex: 1,
        targetChapterTitle: '第2章',
      );

      await db.customStatement('''
        CREATE TRIGGER fail_new_source_chapters
        BEFORE INSERT ON chapters
        WHEN NEW.bookUrl = '${candidate.bookUrl}'
        BEGIN
          SELECT RAISE(ABORT, 'forced source switch failure');
        END;
      ''');

      await expectLater(
        service.commitSwitch(
          oldBook,
          resolution,
          bookDao: db.bookDao,
          chapterDao: db.chapterDao,
        ),
        throwsA(anything),
      );

      expect(await db.bookDao.getByUrl(oldBook.bookUrl), isNotNull);
      expect(await db.chapterDao.getByBook(oldBook.bookUrl), hasLength(3));
      expect(
        await db.readerChapterContentDao.getEntriesByBookUrls(<String>[
          oldBook.bookUrl,
        ]),
        hasLength(1),
      );
      expect(await db.bookDao.getByUrl(candidate.bookUrl), isNull);
      expect(await db.chapterDao.getByBook(candidate.bookUrl), isEmpty);
      expect(
        await db.readerChapterContentDao.getEntriesByBookUrls(<String>[
          candidate.bookUrl,
        ]),
        isEmpty,
      );
    });
  });
}
