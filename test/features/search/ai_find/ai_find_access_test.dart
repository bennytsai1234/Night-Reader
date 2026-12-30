import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_progress.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/search/ai_find/app_ai_find_library.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/pending_searches.dart';

const _old = 'https://old.example';
const _new = 'https://new.example';

AiReply _call(String name, [Map<String, Object?> arguments = const {}]) =>
    AiReply(
      content: '',
      toolCalls: [
        AiToolCall(id: name, name: name, arguments: jsonEncode(arguments)),
      ],
      usage: (prompt: 1, cached: 0, completion: 1, reasoning: 0),
    );

final _done = _call('submit', {'books': <Object>[], 'summary': '完成'});

/// 記下實際收到的每次查詢；[after] 在交回結果前改資料，模擬讀者中途的操作。
class _Site extends BookSourceService {
  final hits = <String>[];
  final searchedNames = <String>[];
  Future<void> Function(String step)? after;

  Future<void> _hit(String step) async {
    hits.add(step);
    await after?.call(step);
  }

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async {
    await _hit('詳情');
    return book.copyWith(wordCount: '三萬字', intro: '${book.name}的簡介');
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
    await _hit('目錄');
    return [
      BookChapter(
        bookUrl: book.bookUrl,
        url: '${book.bookUrl}/1',
        title: '${book.name}第一章',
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
    await _hit('正文');
    return '${chapter.title}的正文';
  }

  @override
  Future<List<SearchBook>> preciseSearch(
    BookSource source,
    String name,
    String author, {
    CancelToken? cancelToken,
  }) async {
    searchedNames.add(name);
    return const [];
  }
}

/// AI 找書什麼時候可以向書源查：輪到送出時才算數的搜尋範圍、整站能不能
/// 閱讀，以及讀者自己的書（ADR 0057、0060）。書源與 AI 都是記憶體裡的。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory logs;
  late PendingSearches searches;
  late _Site site;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await NetworkService().init(ephemeral: true);
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    logs = Directory.systemTemp.createTempSync('ai-find-access');
    searches = PendingSearches();
    site = _Site();
  });

  tearDown(() async {
    await searches.wait();
    await db.close();
    await getIt.reset();
    logs.deleteSync(recursive: true);
  });

  SearchBook card(
    String origin, {
    String name = '夏天',
    String author = '作者',
    int type = SourceType.book,
  }) => SearchBook(
    bookUrl: '$origin/1',
    name: name,
    author: author,
    origin: origin,
    originName: origin,
    type: type,
  );

  AppAiFindLibrary library(SearchScope scope, {SearchBookLoader? loader}) =>
      AppAiFindLibrary(
        scope: scope,
        service: site,
        searchLoader: loader,
        onSearchSettled: searches.track,
      );

  AiRepairLog log() =>
      AiRepairLog.find(description: '合成測試', directory: () async => logs);

  /// 紀錄寫完才讓測試收掉暫存資料夾。
  void closeLater(AiFindSession session) => addTearDown(() async {
    session.dispose();
    await session.log.file();
  });

  final changes = <String, Future<void> Function(BookSource)?>{
    '沒有變動': null,
    '移出分組': (s) => db.bookSourceDao.upsert(s..bookSourceGroup = '別組'),
    '刪除': (s) => db.bookSourceDao.deleteByUrl(s.bookSourceUrl),
    '停用': (s) => db.bookSourceDao.upsert(s..enabled = false),
    '改成漫畫': (s) =>
        db.bookSourceDao.upsert(s..bookSourceType = SourceType.image),
  };
  for (final MapEntry(key: name, value: change) in changes.entries) {
    test('搜尋排隊時書源$name，輪到時照當下的書源決定問不問', () async {
      final count = await SearchModel.threadCount();
      final sources = [
        for (var i = 0; i <= count; i++)
          BookSource(
            bookSourceName: '站$i',
            bookSourceUrl: 'https://site$i.example',
            bookSourceGroup: '選取組',
            customOrder: i,
          ),
      ];
      await db.bookSourceDao.upsertAll(sources);
      final last = sources.last;
      final full = Completer<void>();
      final release = Completer<void>();
      final asked = <String>[];
      final find = library(
        SearchScope.fromGroups(['選取組']),
        loader: (source, keyword, {cancelToken, page = 1}) async {
          asked.add('${source.bookSourceName} $keyword');
          if (asked.length == count) full.complete();
          await release.future;
          return const [];
        },
      );
      final searching = find.search('夏天', BookSourceKind.novel, CancelToken());
      await full.future;
      expect(asked, isNot(contains('${last.bookSourceName} 夏天')));
      await change?.call(last);
      release.complete();
      final result = await searching;

      final kept = change == null;
      expect(asked.contains('${last.bookSourceName} 夏天'), kept);
      expect(result.sources, kept ? count + 1 : count, reason: '沒問的不算送過');
      expect(result.failed, 0, reason: '不是書源出錯');
      if (await db.bookSourceDao.getByUrl(last.bookSourceUrl) case final now?) {
        expect(
          now.respondTime == last.respondTime,
          !kept,
          reason: '沒問的不能記成回應很快',
        );
      }
    });
  }

  for (final step in ['開始前', '詳情', '目錄']) {
    test('指定單站，$step之後整站改成不能閱讀，後面都不再查', () async {
      final source = BookSource(bookSourceName: '原站', bookSourceUrl: _old);
      await db.bookSourceDao.upsert(source);
      Future<void> deny() =>
          db.bookSourceDao.upsert(source..bookSourceGroup = paidSourceGroupTag);
      if (step == '開始前') await deny();
      site.after = (now) async {
        if (now == step) await deny();
      };
      await expectLater(
        library(SearchScope.fromSource(source))
            .chapter(card(_old), 1, CancelToken()),
        throwsA(isA<AiFindUnreadable>()),
      );
      expect(site.hits, [if (step != '開始前') '詳情', if (step == '目錄') '目錄']);
    });
  }

  test('同一個網址的另一本書，不沿用前一本的詳情與目錄', () async {
    await db.bookSourceDao.upsert(BookSource(bookSourceUrl: _old));
    final find = library(SearchScope());
    for (final name in ['夏天', '冬天']) {
      final chapter = await find.chapter(
        card(_old, name: name),
        1,
        CancelToken(),
      );
      expect(chapter.text, '$name第一章的正文');
    }
    expect((await find.detail(card(_old), CancelToken())).intro, '夏天的簡介');
    expect(site.hits, ['詳情', '目錄', '正文', '詳情', '目錄', '正文']);
  });

  test('同一個網址、書名和作者都不同的書，各有自己的編號', () async {
    await db.bookSourceDao.upsert(BookSource(bookSourceUrl: _old));
    final books = {
      '夏天': card(_old)..intro = '短',
      '冬天': card(_old, name: '冬天', author: '別人')..intro = '另一本較長的簡介',
    };
    final seen = <String>[];
    var asked = 0;
    final session = AiFindSession(
      description: '找書',
      depth: AiFindDepth.quick,
      library: library(
        SearchScope(),
        loader: (source, keyword, {cancelToken, page = 1}) async => [
          ?books[keyword],
        ],
      ),
      log: log(),
      ask: (messages, _) async {
        seen.add(messages.last.content);
        return switch (++asked) {
          1 => _call('search', {'keyword': '夏天'}),
          2 => _call('search', {'keyword': '冬天'}),
          _ => _done,
        };
      },
    );
    closeLater(session);
    await session.start();
    expect(seen[1], allOf(contains('b1｜夏天'), contains('簡介：短')));
    expect(seen[2], allOf(contains('b2｜冬天'), isNot(contains('b1'))));
  });

  group('讀者自己的書', () {
    late BookSource origin;

    Future<void> seed(String mode) async {
      origin = BookSource(
        bookSourceName: '舊書站',
        bookSourceUrl: _old,
        enabled: !['關閉搜尋', '移出書架但讀過'].contains(mode),
        bookSourceGroup: mode == '搜尋失效' ? searchBrokenSourceGroupTag : '其他組',
      );
      await db.bookSourceDao.upsertAll([
        origin,
        BookSource(
          bookSourceName: '新書站',
          bookSourceUrl: _new,
          bookSourceGroup: '已選',
        ),
      ]);
      await db.bookDao.upsert(
        Book(
          bookUrl: '$_old/1',
          name: '夏天',
          author: '作者',
          origin: _old,
          isInBookshelf: mode != '移出書架但讀過',
        ),
      );
      if (mode == '移出書架但讀過') {
        await db.readRecordDao.upsert(
          ReadRecord(bookName: '夏天', deviceId: 'a', readTime: 1200),
        );
      }
    }

    SearchScope scopeOf(String mode) =>
        mode == '在別的分組' ? SearchScope.fromGroups(['已選']) : SearchScope();

    /// 看過書架後服務中斷，用存檔和全新的書庫接著看那本的詳情與第一章；
    /// 交回接續後 AI 收到的兩份結果。
    Future<List<String>> resume(
      String mode, {
      Future<void> Function()? between,
    }) async {
      final saved = <String>[];
      var asked = 0;
      final first = AiFindSession(
        description: '照書架推薦',
        scope: scopeOf(mode).toString(),
        library: library(scopeOf(mode)),
        depth: AiFindDepth.quick,
        log: log(),
        ask: (_, _) async => ++asked == 1
            ? _call('shelf')
            : throw const AiServiceException('合成中斷'),
      )..onCheckpoint = ((progress) => saved.add(progress.text));
      closeLater(first);
      await first.start();
      expect(first.isPaused, isTrue);
      await between?.call();
      final results = <String>[];
      var round = 0;
      final again = AiFindSession.restore(
        AiFindProgress.parse(saved.last),
        library: (scope) => library(SearchScope(scope)),
        log: log(),
        ask: (messages, _) async {
          if (round > 0) results.add(messages.last.content);
          return switch (++round) {
            1 => _call('detail', {'book': 'b1'}),
            2 => _call('read', {'book': 'b1', 'chapter': 1}),
            _ => _done,
          };
        },
      );
      closeLater(again);
      await again.start();
      expect(again.outcome, isNotNull);
      return results;
    }

    for (final mode in ['關閉搜尋', '搜尋失效', '移出書架但讀過', '在別的分組']) {
      test('$mode，接續後仍讀得到原站的原書，不拿書名去別站查', () async {
        await seed(mode);
        final results = await resume(mode);
        expect(results.first, contains('夏天的簡介'));
        expect(results.last, contains('夏天第一章的正文'));
        expect(site.hits, ['詳情', '目錄', '正文']);
        expect(site.searchedNames, isEmpty);
      });
    }

    final replaced = <String, Future<void> Function()>{
      '整站改成不能閱讀': () =>
          db.bookSourceDao.upsert(origin..bookSourceGroup = paidSourceGroupTag),
      '書源刪除': () => db.bookSourceDao.deleteByUrl(_old),
      '書從資料庫刪除': () => db.bookDao.deleteByUrl('$_old/1'),
      '移出書架又沒有閱讀紀錄': () async => db.bookDao.upsert(
        (await db.bookDao.getByUrl('$_old/1'))!..isInBookshelf = false,
      ),
      '同名書換到另一個網址': () async {
        final book = (await db.bookDao.getByUrl('$_old/1'))!;
        await db.bookDao.deleteByUrl(book.bookUrl);
        await db.bookDao.upsert(book.copyWith(bookUrl: '$_old/2'));
      },
      '同網址改屬別的書源': () async => db.bookDao.upsert(
        (await db.bookDao.getByUrl('$_old/1'))!.copyWith(origin: _new),
      ),
      '同網址變成另一本書': () async => db.bookDao.upsert(
        (await db.bookDao.getByUrl('$_old/1'))!.copyWith(name: '冬天'),
      ),
      '同名同網址但作者不同': () async => db.bookDao.upsert(
        (await db.bookDao.getByUrl('$_old/1'))!.copyWith(author: '別人'),
      ),
      '同名同網址但類別不同': () async => db.bookDao.upsert(
        (await db.bookDao.getByUrl('$_old/1'))!
            .copyWith(type: SourceType.image),
      ),
    };
    for (final MapEntry(key: name, value: change) in replaced.entries) {
      test('接續前$name，舊書號不能再讀', () async {
        await seed('關閉搜尋');
        final results = await resume('關閉搜尋', between: change);
        expect(results.first, contains('抓不到'));
        expect(results.last, contains('讀不到'));
        expect(site.hits, isEmpty);
        expect(site.searchedNames, isEmpty);
      });
    }

    test('移出書架後書架上另有同名書，閱讀紀錄不能替舊的那本放行', () async {
      await seed('移出書架但讀過');
      await db.bookDao.upsert(
        Book(
          bookUrl: '$_new/1',
          name: '夏天',
          author: '作者',
          origin: _new,
          isInBookshelf: true,
        ),
      );
      await expectLater(
        library(SearchScope()).detail(card(_old), CancelToken()),
        throwsA(isA<AiFindUnreadable>()),
      );
      expect(site.hits, isEmpty);
    });
  });
}
