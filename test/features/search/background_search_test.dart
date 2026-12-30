import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/features/search/background_search.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/background_jobs.dart';

class _FakePlatform implements BackgroundWorkPlatform {
  final List<BackgroundWorkStatus> shown = [];

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    shown.add(status);
    return true;
  }

  @override
  Future<void> hide() async {}

  @override
  set onAction(void Function(String action)? handler) {}
}

/// 存搜尋紀錄要等 [gate]：新的一次搜尋停在開始前那段空檔。
class _GatedKeywordDao extends SearchKeywordDao {
  _GatedKeywordDao(super.db);

  Completer<void> gate = Completer<void>();

  @override
  Future<void> saveKeyword(String word) async {
    await gate.future;
    return super.saveKeyword(word);
  }
}

class _GatedSourceDao extends BookSourceDao {
  _GatedSourceDao(super.db);

  final reading = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<List<BookSource>> getEnabledPart() async {
    if (!reading.isCompleted) reading.complete();
    await gate.future;
    return super.getEnabledPart();
  }
}

/// 向書源搜尋的那一步：每個書源送出時記下，等測試決定回什麼；取消時照
/// Dio 丟出取消。
class _Loader {
  /// 這些書源不理會取消（網站卡住、規則跑不完），要測試回了才回。
  final Set<String> ignoresCancel = {};
  final List<String> sent = [];
  final List<String> cancelled = [];
  final Map<String, Completer<List<SearchBook>>> _pending = {};

  Future<List<SearchBook>> call(
    BookSource source,
    String key, {
    CancelToken? cancelToken,
    int page = 1,
  }) {
    final name = source.bookSourceName;
    sent.add(name);
    final completer = Completer<List<SearchBook>>();
    _pending[name] = completer;
    cancelToken?.whenCancel.then((error) {
      cancelled.add(name);
      if (ignoresCancel.contains(name)) return;
      if (!completer.isCompleted) completer.completeError(error);
    });
    return completer.future;
  }

  /// [name] 這個書源回一本「[name]書」（[empty] 時回零本）。
  void answer(String name, {bool empty = false}) {
    _pending.remove(name)!.complete([
      if (!empty)
        SearchBook(
          bookUrl: 'https://$name.example/book',
          name: '$name書',
          author: '作者',
          origin: 'https://$name.example',
          originName: name,
        ),
    ]);
  }

  void fail(String name) =>
      _pending.remove(name)!.completeError(StateError('網站壞了'));
}

/// 等到 [done]（第一次搜尋要等繁簡字典載入）。
Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await settle();
  }
}

/// 讓搜尋與結果檔的寫入往前跑完（寫檔要真的等一下）。
Future<void> settle() async {
  await pumpEventQueue();
  await Future<void>.delayed(const Duration(milliseconds: 30));
  await pumpEventQueue();
}

void main() {
  late AppDatabase db;
  late Directory dir;
  late _FakePlatform platform;
  late BackgroundWork work;

  BackgroundSearches searches([_Loader? loader, ReadingFetches? fetches]) =>
      BackgroundSearches(
        work: work,
        directory: () async => dir,
        loader: loader?.call,
        readingFetches: fetches ?? ReadingFetches(),
      );

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    getIt
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<SearchBookDao>(SearchBookDao(db))
      ..registerSingleton<SearchKeywordDao>(SearchKeywordDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db));
    await getIt<BookSourceDao>().upsertAll([
      for (final (i, name) in ['甲', '乙', '丙'].indexed)
        BookSource(
          bookSourceUrl: 'https://$name.example',
          bookSourceName: name,
          customOrder: i,
        ),
    ]);
    dir = Directory.systemTemp.createTempSync('background-search');
    platform = _FakePlatform();
    work = BackgroundWork(platform: platform);
  });

  tearDown(() async {
    await settle();
    await db.close();
    await GetIt.instance.reset();
    dir.deleteSync(recursive: true);
  });

  Future<SearchProvider> page(
    BackgroundSearches searches,
    _Loader loader, {
    bool resume = false,
  }) async {
    final provider = SearchProvider(
      entrance: Future<void>.value(),
      searchLoader: loader.call,
      backgroundSearches: searches,
      resumeBackground: resume,
    );
    await provider.ready;
    return provider;
  }

  List<String> names(SearchProvider provider) =>
      provider.results.map((book) => book.name).toList();

  test('a search moved to the background finishes after its page closes, '
      'and a blank search page shows the same results', () async {
    final background = searches();
    final loader = _Loader();
    final first = await page(background, loader);
    unawaited(first.search('night'));
    await until(() => loader.sent.length == 3);
    expect(loader.sent, ['甲', '乙', '丙']);
    loader.answer('甲');
    await settle();

    expect(first.canMoveToBackground, isTrue);
    first.moveToBackground();
    expect(first.canMoveToBackground, isFalse);
    expect(work.isBusy, isTrue);
    first.dispose();

    loader
      ..answer('乙', empty: true)
      ..answer('丙');
    final run = background.current!;
    await until(() => run.isFinished);
    expect(run.isFinished, isTrue);
    expect(work.isBusy, isFalse);
    expect(platform.shown.first.title, '搜尋書籍 · night');

    final again = await page(background, loader, resume: true);
    expect(again.lastSearchKey, 'night');
    expect(again.isSearching, isFalse);
    expect(names(again), unorderedEquals(['甲書', '丙書']));
    // 搜過的書源不重送。
    expect(loader.sent, ['甲', '乙', '丙']);

    // 看過、離開搜尋頁之後就收掉，下次打開是空白的。
    again.dispose();
    await until(() => background.current == null);
    expect(background.current, isNull);
    final blank = await page(background, loader, resume: true);
    addTearDown(blank.dispose);
    expect(blank.lastSearchKey, isEmpty);
  });

  test('a search left on its page stops when the page closes', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.dispose();
    await until(() => background.current == null);
    expect(background.current, isNull);
    expect(work.isBusy, isFalse);
  });

  test('a paused search is read back after the app restarts and resumes '
      'only the sources it had not finished', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    loader.answer('甲');
    loader.fail('乙');
    await settle();
    provider.moveToBackground();
    provider.pauseBackground();
    await until(() => background.current?.isPaused ?? false);
    expect(background.current!.isPaused, isTrue);
    expect(work.isBusy, isFalse);
    provider.dispose();

    // 夜讀被收掉、重新打開。
    final loader2 = _Loader();
    final restarted = searches(loader2);
    await restarted.restore();
    final run = restarted.current!;
    expect(run.isPaused, isTrue);

    final reopened = await page(restarted, loader2, resume: true);
    addTearDown(reopened.dispose);
    await settle();
    expect(reopened.lastSearchKey, 'night');
    expect(names(reopened), ['甲書']);
    expect(reopened.completedSources, 2);
    expect(reopened.totalSources, 3);
    expect(reopened.failedSources, 1);
    expect(reopened.stage, SearchStage.paused);

    await reopened.resumeBackground();
    await settle();
    expect(loader2.sent, ['丙']);
    loader2.answer('丙');
    await until(() => run.isFinished);
    expect(run.isFinished, isTrue);
    expect(names(reopened), unorderedEquals(['甲書', '丙書']));
    expect(reopened.completedSources, 3);
    expect(reopened.sourceFailures.single.source.bookSourceName, '乙');
  });

  group('while a full page covers the search page', () {
    late BackgroundSearches background;
    late _Loader loader;
    late SearchProvider provider;
    late int listUpdates;
    late int progressUpdates;

    /// 三個書源都送出，甲回來了，這時點進一本書。
    Future<void> coverAfterFirst({bool inBackground = true}) async {
      background = searches();
      loader = _Loader();
      provider = await page(background, loader);
      unawaited(provider.search('night'));
      await until(() => loader.sent.length == 3);
      loader.answer('甲');
      await until(() => provider.results.isNotEmpty);
      if (inBackground) provider.moveToBackground();
      await settle();
      provider.pauseSearch();
      listUpdates = progressUpdates = 0;
      provider
        ..addListener(() => listUpdates++)
        ..progressUpdates.addListener(() => progressUpdates++);
    }

    void expectUntouched() {
      expect(names(provider), ['甲書']);
      expect(provider.completedSources, 1);
      expect(provider.failedSources, 0);
      expect(provider.sourceFailures, isEmpty);
      expect(provider.stage.unfinished, isTrue);
      expect((listUpdates, progressUpdates), (0, 0));
    }

    test('the last batch, a failure and the finish wait together and show '
        'in one update', () async {
      await coverAfterFirst();
      loader
        ..answer('乙')
        ..fail('丙');
      final run = background.current!;
      await until(() => run.isFinished);
      // 返回動畫開始：先接著送書源，畫面還不動。
      provider.resumeSearch();
      await settle();
      expectUntouched();

      provider.showCollectedResults();
      expect(names(provider), unorderedEquals(['甲書', '乙書']));
      expect(provider.completedSources, 3);
      expect(provider.failedSources, 1);
      expect(provider.sourceFailures.single.source.bookSourceName, '丙');
      expect(provider.stage, SearchStage.idle);
      expect((listUpdates, progressUpdates), (1, 1));
      await settle();
      expect(listUpdates, 1);
      provider.dispose();
    });

    test('pausing from the notification waits too', () async {
      await coverAfterFirst();
      final run = background.current!;
      loader.answer('乙');
      await until(() => run.search.completed == 2);
      run.pauseNow();
      await until(() => run.isPaused);
      expectUntouched();
      provider.showCollectedResults();
      expect(provider.stage, SearchStage.paused);
      expect(names(provider), unorderedEquals(['甲書', '乙書']));
      expect(listUpdates, 1);
      provider.dispose();
    });

    test('books hidden and put back meanwhile wait too', () async {
      await coverAfterFirst(inBackground: false);
      final card = provider.originalOf(provider.results.single);
      await HiddenBooks.current.hide(card);
      expectUntouched();
      provider.showCollectedResults();
      expect(provider.results, isEmpty);
      expect(provider.hidden.map((book) => book.name), ['甲書']);
      provider.pauseSearch();
      await HiddenBooks.current.restore(card);
      expect(provider.results, isEmpty);
      provider.showCollectedResults();
      expect(names(provider), ['甲書']);
      provider.dispose();
    });

    test('a search that finishes there has not been looked at', () async {
      await coverAfterFirst();
      loader
        ..answer('乙')
        ..answer('丙');
      final run = background.current!;
      await until(() => run.isFinished);
      // 整疊頁面一次關掉，沒有回到搜尋頁。
      provider.dispose();
      await settle();
      expect(background.resumable, same(run));

      final reopened = await page(background, loader, resume: true);
      await settle();
      expect(names(reopened), hasLength(3));
      reopened.dispose();
      await until(() => background.current == null);
      expect(background.current, isNull);
    });
  });

  test('a finished search not yet looked at survives a restart', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    provider.dispose();
    for (final name in ['甲', '乙', '丙']) {
      loader.answer(name);
    }
    await settle();

    await until(() => background.current!.isFinished);
    final restarted = searches();
    await restarted.restore();
    expect(restarted.current!.isFinished, isTrue);
    final reopened = await page(restarted, _Loader(), resume: true);
    addTearDown(reopened.dispose);
    await settle();
    expect(names(reopened), hasLength(3));
    expect(reopened.stage, isNot(SearchStage.paused));
  });

  test('ending a background search keeps what it found', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    loader.answer('甲');
    await settle();
    provider.moveToBackground();
    provider.stopSearch();
    await until(() => background.current!.isFinished);
    expect(background.current!.isFinished, isTrue);
    expect(names(provider), ['甲書']);
    expect(provider.isSearching, isFalse);
  });

  test('a new search on a resumed page ends the background one', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    provider.dispose();

    final reopened = await page(background, loader, resume: true);
    addTearDown(reopened.dispose);
    unawaited(reopened.search('other'));
    await until(() => background.current == null);
    expect(background.current, isNull);
    expect(dir.listSync(recursive: true).whereType<File>(), isEmpty);
    expect(reopened.lastSearchKey, 'other');
    expect(reopened.canMoveToBackground, isTrue);
  });

  test('another background job greys out moving to the background', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    work.begin(
      IdleBackgroundJob(),
      const BackgroundWorkStatus(title: '校驗書源', text: ''),
    );
    expect(provider.canMoveToBackground, isFalse);
    provider.moveToBackground();
    expect(background.current, isNull);
  });

  test('a background search sends its next source only after the reader '
      'has its chapter', () async {
    await GetIt.instance<SharedPreferences>().setInt(PreferKey.threadCount, 1);
    final fetches = ReadingFetches();
    final background = searches(null, fetches);
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    expect(loader.sent, ['甲']);
    provider.moveToBackground();

    final chapter = Completer<String>();
    final reading = fetches.track(() => chapter.future);
    loader.answer('甲');
    await settle();
    expect(loader.sent, ['甲']);

    chapter.complete('正文');
    await reading;
    await settle();
    expect(loader.sent, ['甲', '乙']);
  });

  test('pausing while it waits for the reader settles at once', () async {
    await GetIt.instance<SharedPreferences>().setInt(PreferKey.threadCount, 1);
    final fetches = ReadingFetches();
    final background = searches(null, fetches);
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    final chapter = Completer<String>();
    unawaited(fetches.track(() => chapter.future));
    loader.answer('甲');
    await settle();

    provider.pauseBackground();
    await until(() => background.current!.isPaused);
    expect(background.current!.isPaused, isTrue);
    expect(loader.sent, ['甲']);
    chapter.complete('正文');
  });

  test('a search paused before it has sent anything sends nothing until it '
      'resumes', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    // 還在存搜尋紀錄就放到背景、按暫停。
    unawaited(provider.search('night'));
    provider.moveToBackground();
    provider.pauseBackground();
    await until(() => background.current!.isPaused);
    await settle();
    expect(loader.sent, isEmpty);

    await provider.resumeBackground();
    await until(() => loader.sent.length == 3);
    expect(loader.sent, ['甲', '乙', '丙']);
  });

  test('pausing before source selection survives two restarts', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    provider.moveToBackground();
    provider.pauseBackground();
    await until(() => background.current!.isPaused);
    provider.dispose();
    expect(loader.sent, isEmpty);

    final restarted = searches(loader);
    await restarted.restore();
    expect(restarted.current?.isPaused, isTrue);
    final again = await page(restarted, loader, resume: true);
    expect(again.lastSearchKey, 'night');
    expect(loader.sent, isEmpty);
    await again.resumeBackground();
    await until(() => loader.sent.length == 3);
    loader.answer('甲');
    await until(() => again.completedSources == 1);
    again.pauseBackground();
    await until(() => restarted.current!.isPaused);
    again.dispose();

    final last = searches();
    await last.restore();
    final reopened = await page(last, _Loader(), resume: true);
    addTearDown(reopened.dispose);
    expect(reopened.totalSources, 3);
    expect(reopened.completedSources, 1);
    expect(names(reopened), ['甲書']);
  });

  for (final denyFirst in [true, false]) {
    test('resuming after a rejected ${denyFirst ? 'header' : 'result'} '
        'saves the entire search again', () async {
      var reject = denyFirst;
      var denied = false;
      final background = BackgroundSearches(
        work: work,
        directory: () async {
          if (reject) {
            denied = true;
            throw const FileSystemException('寫入被拒');
          }
          return dir;
        },
        readingFetches: ReadingFetches(),
      );
      final loader = _Loader();
      final provider = await page(background, loader);
      unawaited(provider.search('night'));
      await until(() => loader.sent.length == 3);
      provider.moveToBackground();
      if (!reject) {
        await until(() => dir.listSync().whereType<File>().isNotEmpty);
        await settle();
        reject = true;
      }
      loader
        ..answer('甲')
        ..fail('乙');
      await until(() => provider.completedSources == 2 && denied);
      provider.pauseBackground();
      await until(() => background.current!.isPaused);
      expect(denied, isTrue);
      expect(work.isBusy, isFalse);
      expect(names(provider), ['甲書']);
      if (!denyFirst) {
        // 只寫成第一行：後續的失敗不能破壞最後一次能接回的進度。
        final previous = searches();
        await previous.restore();
        expect(previous.current?.isPaused, isTrue);
        expect(previous.current?.search.completed, 0);
      }

      reject = false;
      await provider.resumeBackground();
      await until(() => loader.sent.length == 4);
      expect(loader.sent, ['甲', '乙', '丙', '丙']);
      provider.dispose();
      loader.answer('丙', empty: true);
      await until(() => background.current!.isFinished);

      final restarted = searches();
      await restarted.restore();
      expect(restarted.current?.isFinished, isTrue);
      final reopened = await page(restarted, _Loader(), resume: true);
      addTearDown(reopened.dispose);
      expect(names(reopened), ['甲書']);
      expect(reopened.completedSources, 3);
      expect(reopened.sourceFailures.single.source.bookSourceName, '乙');
    });
  }

  test('abandoning blocks a late write while another page still shows '
      'the results', () async {
    final hold = Completer<Directory>();
    final background = BackgroundSearches(
      work: work,
      directory: () => hold.future,
      readingFetches: ReadingFetches(),
    );
    final loader = _Loader();
    final first = await page(background, loader);
    unawaited(first.search('night'));
    await until(() => loader.sent.length == 3);
    loader.answer('甲');
    await until(() => first.completedSources == 1);
    first.moveToBackground();
    final second = await page(background, _Loader(), resume: true);
    addTearDown(second.dispose);
    final run = background.current!;
    unawaited(second.search('other'));
    hold.complete(dir);
    await until(() => run.isFinished);
    expect(run.isFinished, isTrue);
    expect(names(first), ['甲書']);
    expect(dir.listSync(), isEmpty);
    first.dispose();
    await until(() => background.current == null);
    expect(background.current, isNull);
    expect(dir.listSync(), isEmpty);
  });

  test('leaving for a new search while resuming cannot revive the previous '
      'search when the enabled sources arrive', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    provider.moveToBackground();
    provider.pauseBackground();
    final run = background.current!;
    await until(() => run.isPaused);

    final sources = _GatedSourceDao(db);
    GetIt.instance
      ..unregister<BookSourceDao>()
      ..registerSingleton<BookSourceDao>(sources);
    final resuming = provider.resumeBackground();
    await sources.reading.future;
    unawaited(provider.search('other'));
    await until(() => dir.listSync().isEmpty);
    expect(dir.listSync(), isEmpty);
    sources.gate.complete();
    await resuming;
    await until(() => background.current == null && loader.sent.length == 6);
    expect(background.current, isNull);
    expect(provider.lastSearchKey, 'other');
    expect(loader.sent, hasLength(6));
    expect(dir.listSync(), isEmpty);
  });

  test('ending while it is still pausing ends it', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    provider.pauseBackground();
    provider.stopSearch();
    await until(() => background.current!.isFinished);
    expect(background.current!.isFinished, isTrue);
    expect(provider.stage, isNot(SearchStage.paused));
  });

  test('ending while the pause waits for the results file ends it', () async {
    final hold = Completer<void>();
    var holding = false;
    final background = BackgroundSearches(
      work: work,
      directory: () async {
        if (holding) await hold.future;
        return dir;
      },
      readingFetches: ReadingFetches(),
    );
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    await settle();
    // 一個書源回來了，它那一行卡在寫檔：暫停停好之前要等它。
    holding = true;
    loader.answer(loader.sent.first);
    await settle();
    provider.pauseBackground();
    final run = background.current!;
    // 搜尋本身停下了（不再送書源），背景那件還在等結果檔寫完。
    await run.search.running;
    await settle();
    expect(loader.cancelled, isNotEmpty);
    expect(run.phase, WorkPhase.pausing, reason: '還在等結果檔寫完');
    expect(run.isPaused, isFalse);

    provider.stopSearch();
    hold.complete();
    await until(() => !run.isRunning);
    expect(run.isFinished, isTrue, reason: '結束蓋過暫停');
    expect(run.isPaused, isFalse);
  });

  test('pausing after every source came back, while the results file is '
      'still being written, does not pause it', () async {
    final hold = Completer<void>();
    var holding = false;
    final background = BackgroundSearches(
      work: work,
      directory: () async {
        if (holding) await hold.future;
        return dir;
      },
      readingFetches: ReadingFetches(),
    );
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    provider.moveToBackground();
    await settle();
    // 最後幾行卡在寫檔：搜尋本身已經搜完，背景那件還在收尾。
    holding = true;
    for (final name in ['甲', '乙', '丙']) {
      loader.answer(name);
    }
    final run = background.current!;
    await run.search.running;
    await settle();
    expect(provider.isSearching, isFalse);

    provider.pauseBackground();
    expect(run.phase, WorkPhase.running, reason: '搜完了，沒有東西可暫停');
    expect(platform.shown.last.text, isNot('正在暫停…'));
    hold.complete();
    await until(() => !run.isRunning);
    expect(run.isFinished, isTrue);
  });

  test('pausing keeps a source that has just come back', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    loader.answer('甲');
    // 還沒到合併結果的 100 ms 就暫停。
    await pumpEventQueue();
    provider.pauseBackground();
    await until(() => background.current!.isPaused);
    expect(names(provider), ['甲書']);
  });

  test(
    'a page closed before its results showed does not count as seen',
    () async {
      final background = searches();
      final loader = _Loader();
      final provider = await page(background, loader);
      unawaited(provider.search('night'));
      await until(() => loader.sent.isNotEmpty);
      provider.moveToBackground();
      provider.dispose();
      for (final name in ['甲', '乙', '丙']) {
        loader.answer(name);
      }
      await until(() => background.current!.isFinished);

      // 換頁還沒播完就返回。
      final sliding = SearchProvider(
        entrance: Completer<void>().future,
        searchLoader: loader.call,
        backgroundSearches: background,
        resumeBackground: true,
      );
      sliding.dispose();
      await settle();
      expect(background.current, isNotNull);
      expect(background.resumable, isNotNull);
    },
  );

  test('two pages on one background search: a new search on one leaves the '
      'other showing its results', () async {
    final background = searches();
    final loader = _Loader();
    final first = await page(background, loader);
    unawaited(first.search('night'));
    await until(() => loader.sent.isNotEmpty);
    loader.answer('甲');
    await settle();
    first.moveToBackground();
    final second = await page(background, loader, resume: true);
    addTearDown(second.dispose);

    unawaited(second.search('other'));
    await settle();
    expect(names(first), ['甲書']);
    expect(background.current, isNotNull);
    first.dispose();
    await until(() => background.current == null);
    expect(background.current, isNull);
  });

  test('a resumed page keeps the kind that search was made in', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    provider.moveToBackground();
    provider.dispose();
    for (final name in ['甲', '乙', '丙']) {
      loader.answer(name);
    }
    await until(() => background.current!.isFinished);
    final resumed = await page(background, loader, resume: true);
    addTearDown(resumed.dispose);
    expect(resumed.kind, BookSourceKind.novel);
    expect(names(resumed), hasLength(3));
  });

  group('changing the conditions on a resumed page searches with the new '
      'ones', () {
    final comic = BookSource(
      bookSourceUrl: 'https://丁.example',
      bookSourceName: '丁',
      bookSourceType: SourceType.image,
      customOrder: 3,
    );

    /// 搜小說、放到背景、搜完，再從沒帶關鍵字的入口接回。
    Future<(SearchProvider, _Loader)> resumed() async {
      await GetIt.instance<BookSourceDao>().upsert(comic);
      final background = searches();
      final loader = _Loader();
      final provider = await page(background, loader);
      unawaited(provider.search('night'));
      await until(() => loader.sent.length == 3);
      provider.moveToBackground();
      provider.dispose();
      for (final name in ['甲', '乙', '丙']) {
        loader.answer(name);
      }
      await until(() => background.current!.isFinished);
      final reopened = await page(background, loader, resume: true);
      addTearDown(reopened.dispose);
      expect(reopened.kind, BookSourceKind.novel);
      loader.sent.clear();
      return (reopened, loader);
    }

    test('another kind', () async {
      final (provider, loader) = await resumed();
      provider.setKind(BookSourceKind.comic);
      expect(provider.kind, BookSourceKind.comic);
      await until(() => loader.sent.isNotEmpty);
      expect(loader.sent, ['丁']);
      expect(provider.kind, BookSourceKind.comic);
    });

    test('one source of another kind', () async {
      final (provider, loader) = await resumed();
      await provider.updateSearchScope(SearchScope.fromSource(comic));
      await until(() => loader.sent.isNotEmpty);
      expect(loader.sent, ['丁']);
      expect(provider.kind, BookSourceKind.comic);
    });
  });

  test('retrying failed sources after a background search is an ordinary '
      'search', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    provider.moveToBackground();
    provider.dispose();
    loader
      ..answer('甲')
      ..fail('乙')
      ..answer('丙');
    await until(() => background.current!.isFinished);

    final resumed = await page(background, loader, resume: true);
    addTearDown(resumed.dispose);
    unawaited(resumed.retryFailedSources());
    await until(() => background.current == null);
    expect(background.current, isNull);
    await until(() => loader.sent.length == 4);
    expect(loader.sent.last, '乙');
    expect(names(resumed), unorderedEquals(['甲書', '丙書']));
    expect(resumed.stage, SearchStage.searching);
  });

  Future<void> disable(String name) async {
    final dao = GetIt.instance<BookSourceDao>();
    final source = (await dao.getByUrl('https://$name.example'))!;
    await dao.upsert(source..enabled = false);
  }

  Future<void> changeKinds() => db.bookSourceDao.upsertAll([
    for (final name in ['乙', '丙'])
      BookSource(
        bookSourceUrl: 'https://$name.example',
        bookSourceName: name,
        bookSourceType: SourceType.image,
        jsLib: name == '丙' ? 'function m(){ book.type = 64; }' : null,
      ),
  ]);

  test('單一類別搜尋重試時只送仍能搜原類別的失敗書源', () async {
    final loader = _Loader();
    final provider = await page(searches(), loader);
    addTearDown(provider.dispose);
    final first = provider.search('night');
    await until(() => loader.sent.length == 3);
    loader
      ..answer('甲')
      ..fail('乙')
      ..fail('丙');
    await first;
    expect(provider.failedSources, 2);

    await changeKinds();
    loader.sent.clear();
    final retry = provider.retryFailedSources();
    await until(() => loader.sent.isNotEmpty);
    expect(loader.sent, ['丙']);
    loader.answer('丙');
    await retry;
    expect(provider.sourceFailures, isEmpty);
    expect(names(provider), unorderedEquals(['甲書', '丙書']));
  });

  for (final chosen in [true, false]) {
    test('單一類別搜尋在選定書源${chosen ? '後' : '前'}暫停，重開後仍照原類別繼續', () async {
      final background = searches();
      final loader = _Loader();
      final provider = await page(background, loader);
      unawaited(provider.search('night'));
      if (chosen) {
        await until(() => loader.sent.length == 3);
        loader.answer('甲');
        await until(() => provider.completedSources == 1);
      }
      provider.moveToBackground();
      provider.pauseBackground();
      await until(() => background.current!.isPaused);
      provider.dispose();

      await changeKinds();
      final next = _Loader();
      final restarted = searches(next);
      await restarted.restore();
      final reopened = await page(restarted, next, resume: true);
      addTearDown(reopened.dispose);
      await reopened.resumeBackground();
      await until(() => next.sent.isNotEmpty);
      expect(next.sent, unorderedEquals([if (!chosen) '甲', '丙']));
      for (final name in next.sent) {
        next.answer(name);
      }
      await until(() => restarted.current!.isFinished);
      expect(reopened.completedSources, chosen ? 3 : 2);
      expect(names(reopened), unorderedEquals(['甲書', '丙書']));
    });
  }

  test('retrying keeps showing what that search found after its kind lost '
      'its other sources', () async {
    final dao = GetIt.instance<BookSourceDao>();
    await dao.upsertAll([
      // 漫畫類的聚合源：搜小說時也送（ADR 0056）。
      BookSource(
        bookSourceUrl: 'https://乙.example',
        bookSourceName: '乙',
        bookSourceType: SourceType.image,
        jsLib: 'function m(){ book.type = 64; }',
        customOrder: 1,
      ),
      BookSource(
        bookSourceUrl: 'https://戊.example',
        bookSourceName: '戊',
        bookSourceType: SourceType.audio,
        customOrder: 4,
      ),
    ]);
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    expect(loader.sent, ['甲', '乙', '丙']);
    provider.moveToBackground();
    provider.dispose();
    loader
      ..answer('甲')
      ..fail('乙')
      ..answer('丙');
    await until(() => background.current!.isFinished);
    await disable('甲');
    await disable('丙');

    final resumed = await page(background, loader, resume: true);
    addTearDown(resumed.dispose);
    expect(names(resumed), unorderedEquals(['甲書', '丙書']));
    unawaited(resumed.retryFailedSources());
    await until(() => loader.sent.length == 4);
    expect(loader.sent.last, '乙');
    expect(resumed.kind, BookSourceKind.novel);
    expect(names(resumed), unorderedEquals(['甲書', '丙書']));
  });

  test('a new search stops the one before it while it is still saving its '
      'keyword', () async {
    final keywords = _GatedKeywordDao(db);
    GetIt.instance
      ..unregister<SearchKeywordDao>()
      ..registerSingleton<SearchKeywordDao>(keywords);
    final loader = _Loader();
    final provider = await page(searches(), loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    keywords.gate.complete();
    await until(() => loader.sent.length == 3);

    keywords.gate = Completer<void>();
    unawaited(provider.search('other'));
    await settle();
    // 舊的那次已經取消：之後才回來的結果與範圍進不到新的這次。
    expect(loader.cancelled, ['甲', '乙', '丙']);
    keywords.gate.complete();
    await until(() => loader.sent.length == 6);
  });

  test('ending a search while it saves its keyword sends nothing', () async {
    final keywords = _GatedKeywordDao(db);
    GetIt.instance
      ..unregister<SearchKeywordDao>()
      ..registerSingleton<SearchKeywordDao>(keywords);
    final loader = _Loader();
    final provider = await page(searches(), loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    expect(provider.isSearching, isTrue);
    provider.stopSearch();
    expect(provider.isSearching, isFalse);
    keywords.gate.complete();
    await settle();
    expect(loader.sent, isEmpty);
    expect(provider.isSearching, isFalse);
  });

  test('retrying keeps the number of sources the whole search asked', () async {
    final loader = _Loader();
    final provider = await page(searches(), loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    loader
      ..answer('甲')
      ..fail('乙')
      ..answer('丙');
    await until(() => !provider.isSearching);
    expect(provider.failedSources, 1);
    expect(provider.searchedSourceCount, 3);

    // 讀好重試得了的書源、引擎還沒開始（等繁簡字典）時就是搜尋中：不在這
    // 段空檔先閃回結果工具列與頁首「搜尋」。
    final seen = <bool>[];
    void record() => seen.add(provider.isSearching);
    provider.addListener(record);
    unawaited(provider.retryFailedSources());
    await until(() => loader.sent.length == 4);
    provider.removeListener(record);
    expect(seen, isNotEmpty);
    expect(seen, everyElement(isTrue));
    expect(provider.isSearching, isTrue);
    expect(provider.searchedSourceCount, 3);
    loader.fail('乙');
    await until(() => !provider.isSearching);
    expect(provider.failedSources, 1);
    expect(provider.searchedSourceCount, 3);
  });

  test('a new search started while a retry has not come back counts its own '
      'sources', () async {
    final loader = _Loader();
    final provider = await page(searches(), loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    loader
      ..answer('甲')
      ..fail('乙')
      ..answer('丙');
    await until(() => !provider.isSearching);
    expect(provider.searchedSourceCount, 3);

    // 重試的乙卡住、不理會取消，這時改搜甲一個書源。
    loader.ignoresCancel.add('乙');
    unawaited(provider.retryFailedSources());
    await until(() => loader.sent.length == 4);
    final source = (await GetIt.instance<BookSourceDao>().getByUrl(
      'https://甲.example',
    ))!;
    unawaited(provider.searchInSource(source, 'other'));
    await until(() => loader.sent.length == 5);
    loader.fail('甲');
    await until(() => !provider.isSearching);
    expect(provider.failedSources, 1);
    expect(provider.searchedSourceCount, 1);
  });

  test('a search whose failed sources were all disabled since leaves nothing '
      'to retry', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    provider.moveToBackground();
    loader
      ..answer('甲')
      ..fail('乙')
      ..answer('丙');
    await until(() => background.current!.isFinished);
    await disable('乙');

    await provider.retryFailedSources();
    expect(provider.sourceFailures, isEmpty);
    expect(loader.sent, hasLength(3));
    // 沒有書源可重試：背景那件不收掉。
    expect(background.current, isNotNull);
    provider.dispose();
  });

  test('a retry moved to the background keeps the failures of sources '
      'disabled since out of its results file', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    loader
      ..answer('甲')
      ..fail('乙')
      ..fail('丙');
    await until(() => !provider.isSearching);
    await disable('乙');
    unawaited(provider.retryFailedSources());
    await until(() => loader.sent.length == 4);
    expect(loader.sent.last, '丙');
    provider.moveToBackground();
    provider.dispose();
    loader.answer('丙');
    await until(() => background.current!.isFinished);

    final restarted = searches();
    await restarted.restore();
    final reopened = await page(restarted, _Loader(), resume: true);
    addTearDown(reopened.dispose);
    await settle();
    expect(names(reopened), unorderedEquals(['甲書', '丙書']));
    expect(reopened.sourceFailures, isEmpty);
  });

  test('retrying skips failed sources disabled since', () async {
    final loader = _Loader();
    final provider = await page(searches(), loader);
    addTearDown(provider.dispose);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    loader
      ..answer('甲')
      ..fail('乙')
      ..fail('丙');
    await until(() => !provider.isSearching);
    await disable('乙');
    loader.sent.clear();

    unawaited(provider.retryFailedSources());
    await until(() => loader.sent.isNotEmpty);
    await settle();
    expect(loader.sent, ['丙']);
  });

  group('a group with nothing left to search', () {
    Future<void> group(String name, String group) async {
      final dao = GetIt.instance<BookSourceDao>();
      final source = (await dao.getByUrl('https://$name.example'))!;
      await dao.upsert(source..bookSourceGroup = group);
    }

    test('searches everything and says so', () async {
      await group('甲', '甲組');
      final loader = _Loader();
      final provider = await page(searches(), loader);
      addTearDown(provider.dispose);
      await provider.updateSearchScope(SearchScope('甲組'));
      await disable('甲');

      unawaited(provider.search('night'));
      await until(() => loader.sent.length == 2);
      expect(loader.sent, ['乙', '丙']);
      expect(provider.searchScope.isAll, isTrue);

      // 頁首寫的是全部：分組又有書源了，下一次照樣搜全部（同 Legado 改掉範圍）。
      final dao = GetIt.instance<BookSourceDao>();
      await dao.upsert(
        (await dao.getByUrl('https://甲.example'))!..enabled = true,
      );
      loader.sent.clear();
      unawaited(provider.search('other'));
      await until(() => loader.sent.length == 3);
      expect(loader.sent, unorderedEquals(['甲', '乙', '丙']));
      expect(provider.searchScope.isAll, isTrue);
    });

    test('is dropped from the groups searched', () async {
      await group('甲', '甲組');
      await group('乙', '乙組');
      final loader = _Loader();
      final provider = await page(searches(), loader);
      addTearDown(provider.dispose);
      await provider.updateSearchScope(SearchScope('甲組,乙組'));
      await disable('甲');

      unawaited(provider.search('night'));
      await until(() => loader.sent.isNotEmpty);
      await settle();
      expect(loader.sent, ['乙']);
      expect(provider.searchScope.toString(), '乙組');
    });
  });

  test('a results file cut off mid-line is read back up to the last whole '
      'line and stays readable after resuming', () async {
    final background = searches();
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.isNotEmpty);
    loader.answer('甲');
    await settle();
    provider.moveToBackground();
    provider.pauseBackground();
    await until(() => background.current!.isPaused);
    provider.dispose();
    // 寫到一半被收掉：最後一行切在中文字中間。
    final file = dir.listSync().whereType<File>().single;
    final half = utf8.encode('{"url":"https://乙.example","name":"乙');
    file.writeAsBytesSync(
      half.sublist(0, half.length - 1),
      mode: FileMode.append,
    );

    final loader2 = _Loader();
    final restarted = searches(loader2);
    await restarted.restore();
    final reopened = await page(restarted, loader2, resume: true);
    expect(reopened.stage, SearchStage.paused);
    expect(names(reopened), ['甲書']);
    await reopened.resumeBackground();
    await until(() => loader2.sent.length == 2);
    // 沒看到做完就離開：下次開 App 還要讀得回來。
    reopened.dispose();
    loader2
      ..answer('乙')
      ..answer('丙');
    await until(() => restarted.current!.isFinished);

    final again = searches();
    await again.restore();
    expect(again.current!.isFinished, isTrue);
    final last = await page(again, _Loader(), resume: true);
    addTearDown(last.dispose);
    expect(names(last), unorderedEquals(['甲書', '乙書', '丙書']));
  });

  test('a damaged new file falls back to the last readable search without '
      'removing unrelated files', () async {
    final older = File('${dir.path}/100.jsonl');
    final damaged = File('${dir.path}/200.jsonl');
    final interrupted = File('${dir.path}/100.jsonl.tmp');
    final unrelated = File('${dir.path}/other.jsonl');
    const header =
        '{"version":1,"key":"night","kind":"novel","byKind":true,'
        '"scope":"","precision":false,"sources":["a","b","c"]}\n';
    older.writeAsStringSync(
      '$header{"url":"a","name":"甲","failure":"未完成"}\n'
      '{"url":"a","books":[{"name":"甲書","origin":"a","bookUrl":"a/1"}]}\n'
      '{"url":"b","books":[]}\n'
      '{"url":"b","name":"乙","failure":"無法讀取"}\n'
      '{"end":true}\n',
    );
    damaged.writeAsStringSync('{"version":1,"key":"oth');
    interrupted.writeAsStringSync('$header{"url":"c","books":[');
    unrelated.writeAsStringSync('{"unrelated":true}\n');

    final restarted = searches();
    await restarted.restore();
    expect(restarted.current?.isFinished, isTrue);
    final reopened = await page(restarted, _Loader(), resume: true);
    expect(names(reopened), ['甲書']);
    expect(reopened.completedSources, 2);
    expect(reopened.sourceFailures.single.message, '無法讀取');
    expect(older.existsSync(), isTrue);
    expect(damaged.existsSync(), isFalse);
    expect(interrupted.existsSync(), isFalse);
    expect(unrelated.readAsStringSync(), '{"unrelated":true}\n');
    reopened.dispose();
    await until(() => !older.existsSync());
    expect(older.existsSync(), isFalse);
    expect(unrelated.existsSync(), isTrue);
  });

  for (final closed in [false, true]) {
    test('a late startup restore respects the newer search '
        '(seen and closed: $closed)', () async {
      final old = File('${dir.path}/100.jsonl');
      old.writeAsStringSync(
        '{"version":1,"key":"previous","kind":"novel","byKind":true,'
        '"scope":"","precision":false,"sources":["a"]}\n',
      );
      final gate = Completer<Directory>();
      var starting = true;
      final background = BackgroundSearches(
        work: work,
        directory: () async {
          if (!starting) return dir;
          starting = false;
          return gate.future;
        },
        readingFetches: ReadingFetches(),
      );
      final restoring = background.restore();
      final loader = _Loader();
      final provider = await page(background, loader);
      unawaited(provider.search('night'));
      await until(() => loader.sent.length == 3);
      provider.moveToBackground();
      loader
        ..answer('甲')
        ..answer('乙')
        ..answer('丙');
      await until(() => background.current!.isFinished);
      expect(names(provider), hasLength(3));
      if (closed) {
        provider.dispose();
        await until(
          () => background.current == null && dir.listSync().length == 1,
        );
      }
      gate.complete(dir);
      await restoring;
      expect(old.existsSync(), isFalse);
      if (closed) {
        expect(background.current, isNull);
        expect(dir.listSync(), isEmpty);
      } else {
        expect(background.current?.search.key, 'night');
        final restarted = searches();
        await restarted.restore();
        expect(restarted.current?.search.key, 'night');
        expect(restarted.current?.search.completed, 3);
        provider.dispose();
      }
    });
  }

  test('a failed last write can be retried after closing and reopening '
      'the page without repeating the search', () async {
    var reject = false;
    final background = BackgroundSearches(
      work: work,
      directory: () async {
        if (reject) throw const FileSystemException('寫入被拒');
        return dir;
      },
      readingFetches: ReadingFetches(),
    );
    final loader = _Loader();
    final provider = await page(background, loader);
    unawaited(provider.search('night'));
    await until(() => loader.sent.length == 3);
    loader.answer('甲');
    await until(() => provider.completedSources == 1);
    provider.moveToBackground();
    provider.pauseBackground();
    final run = background.current!;
    await until(() => run.isPaused);
    expect(provider.backgroundSaveFailed, isFalse);
    provider.dispose();

    reject = true;
    await run.end();
    expect(run.isFinished, isTrue);
    final again = await page(background, loader, resume: true);
    expect(again.backgroundSaveFailed, isTrue);
    expect(names(again), ['甲書']);
    reject = false;
    await again.retryBackgroundSave();
    expect(again.backgroundSaveFailed, isFalse);
    expect(loader.sent, hasLength(3));
    final restarted = searches();
    await restarted.restore();
    expect(restarted.current?.isFinished, isTrue);
    expect(restarted.current?.search.searched.values.single.single.name, '甲書');
    again.dispose();
  });

  test(
    'closing a seen search during a retry cannot put it back on disk',
    () async {
      final gate = Completer<void>();
      var retrying = false;
      var reject = true;
      final background = BackgroundSearches(
        work: work,
        directory: () async {
          if (reject) throw const FileSystemException('寫入被拒');
          retrying = true;
          await gate.future;
          return dir;
        },
        readingFetches: ReadingFetches(),
      );
      final loader = _Loader();
      final provider = await page(background, loader);
      unawaited(provider.search('night'));
      await until(() => loader.sent.length == 3);
      provider.moveToBackground();
      final run = background.current!;
      loader
        ..answer('甲')
        ..answer('乙')
        ..answer('丙');
      await until(() => run.isFinished);
      expect(provider.backgroundSaveFailed, isTrue);
      reject = false;
      final retry = provider.retryBackgroundSave();
      await until(() => retrying);
      expect(retrying, isTrue);
      provider.dispose();
      await until(() => run.isDisposed);
      expect(run.isDisposed, isTrue);
      gate.complete();
      await retry;
      await settle();
      expect(dir.listSync(), isEmpty);
      final restarted = searches();
      await restarted.restore();
      expect(restarted.current, isNull);
    },
  );
}
