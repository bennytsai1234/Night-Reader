import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/core/constant/prefer_key.dart';

import 'dart:async';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:audio_session/audio_session.dart';
import 'package:dio/dio.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/book_import.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/engine/web_book/audio_url_resolver.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';
import 'package:night_reader/core/playback/system_playback.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';

import '../../support/settle_io.dart';
import 'audiobook_test_doubles.dart';

import 'package:shared_preferences/shared_preferences.dart';

/// 存進度等 [gates]：有排著的閘門時，每次存進度等下一個打開。
class _GatedBookDao extends BookDao {
  _GatedBookDao(super.db);

  final List<Completer<void>> gates = [];

  @override
  Future<int?> updateProgress(
    String bookUrl,
    int chapterIndex,
    String chapterTitle,
    int pos, {
    double visualOffsetPx = 0.0,
    String? readerAnchorJson,
  }) async {
    if (gates.isNotEmpty) await gates.removeAt(0).future;
    return super.updateProgress(
      bookUrl,
      chapterIndex,
      chapterTitle,
      pos,
      visualOffsetPx: visualOffsetPx,
      readerAnchorJson: readerAnchorJson,
    );
  }
}

/// 讀一本書等 [lookups]：有排著的閘門時，下一次讀書等它打開（卡住查還原）。
class _LookupGatedBookDao extends BookDao {
  _LookupGatedBookDao(super.db);

  final List<Completer<void>> lookups = [];

  @override
  Future<Book?> getByUrl(String url) async {
    if (lookups.isNotEmpty) await lookups.removeAt(0).future;
    return super.getByUrl(url);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late BookDao bookDao;
  late BookSourceDao sourceDao;
  late FakeAudioEngine engine;
  late FakeAudioSourceService source;
  late FakeSync sync;
  late RecordingPlayback playback;
  late FakeAudioFocusSession focusSession;
  late AudioFocus focus;
  late AudiobookPlayer player;
  late Book book;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    sourceDao = BookSourceDao(db);
    final chapterDao = ChapterDao(db);
    await sourceDao.upsert(
      BookSource(
        bookSourceUrl: 'https://audio.test',
        bookSourceName: '聽書',
        bookSourceType: SourceType.audio,
      ),
    );
    book = Book(
      bookUrl: 'https://audio.test/book/1',
      origin: 'https://audio.test',
      name: '長夜將盡',
      author: '沈墨',
      type: SourceType.audio,
      chapterIndex: 2,
      charOffset: 95000,
      durChapterTitle: '第 2 集',
    );
    await bookDao.upsert(book);
    await chapterDao.insertChapters([
      BookChapter(
        url: 'https://audio.test/vol',
        title: '第一卷',
        isVolume: true,
        bookUrl: book.bookUrl,
        index: 0,
      ),
      for (var i = 1; i <= 3; i++)
        BookChapter(
          url: 'https://audio.test/ep$i',
          title: '第 $i 集',
          bookUrl: book.bookUrl,
          index: i,
        ),
    ]);
    engine = FakeAudioEngine();
    source = FakeAudioSourceService();
    sync = FakeSync();
    playback = RecordingPlayback();
    focusSession = FakeAudioFocusSession();
    focus = AudioFocus(platform: focusSession);
    player = AudiobookPlayer(
      engine: () => engine,
      bookDao: bookDao,
      chapterDao: chapterDao,
      sourceDao: sourceDao,
      sourceService: source,
      sync: sync,
      playback: playback,
      audioFocus: focus,
      random: Random(1),
    );
  });

  tearDown(() async {
    // 背景存進度做完才關資料庫。
    await pumpEventQueue();
    player.dispose();
    await db.close();
  });

  Future<Book> stored() async => (await bookDao.getByUrl(book.bookUrl))!;

  /// 預取前會查檔案，等書源真的收到查詢，不靠固定的事件輪數。
  Future<void> waitForRequest(int episode) => waitUntil(
    () => source.resolved.contains('https://audio.test/ep$episode'),
    '查詢第 $episode 集',
  );

  test('接著上次聽的那一集與毫秒開始播，帶書源的標頭', () async {
    await player.open(book);

    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(engine.opened.single.$2, const Duration(milliseconds: 95000));
    expect(engine.lastHeaders, {'Referer': 'https://audio.test/'});
    expect(player.playing, isTrue);
    expect(player.chapterIndex, 2);
    expect(sync.opened, [book.bookUrl]);
  });

  test('開好不播：停在上次的地方，不搶系統播放、不寫進度，按播放才播', () async {
    // 朗讀正在播：系統的播放通知是它的。
    final reading = OtherPlaybackOwner();
    playback.show(
      reading,
      item: const NowPlaying(
        id: 'tts',
        title: '第一章',
        bookName: '夜航',
        author: '某人',
      ),
      playing: true,
      controls: const {},
    );
    final before = await stored();

    await player.open(book, play: false);
    await pumpEventQueue();
    expect(player.phase, AudiobookPhase.paused);
    expect(player.chapterIndex, 2);
    expect(player.position.value, const Duration(milliseconds: 95000));
    expect(engine.playing, isFalse);
    expect(reading.pauses, 0);
    expect((await stored()).toJson(), before.toJson());

    await player.play();
    expect(player.playing, isTrue);
    expect(engine.position, const Duration(milliseconds: 95000));
    expect(reading.pauses, 1);
  });

  test('開好不播、什麼都沒按：切到背景或停止都不寫進度', () async {
    final binding = TestWidgetsFlutterBinding.instance;
    void go(List<AppLifecycleState> states) =>
        states.forEach(binding.handleAppLifecycleStateChanged);
    go([AppLifecycleState.resumed]);
    final before = await stored();
    await player.open(book, play: false);
    go([AppLifecycleState.inactive, AppLifecycleState.hidden]);
    await pumpEventQueue();
    expect((await stored()).toJson(), before.toJson());
    go([AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await pumpEventQueue();

    await player.stop();
    expect((await stored()).toJson(), before.toJson());
  });

  test('開好不播之後拖動或換集，進度照存', () async {
    await player.open(book, play: false);
    await player.seek(const Duration(minutes: 3));
    expect((await stored()).charOffset, 180000);
    await player.stop();

    await player.open(await stored(), play: false);
    await player.next();
    await pumpEventQueue();
    expect((await stored()).chapterIndex, 3);
  });

  test('同一本正在播時再開好不播，照樣播著', () async {
    await player.open(book);
    await player.open(book, play: false);
    await pumpEventQueue();
    expect(player.playing, isTrue);
    expect(engine.opened, hasLength(1));
  });

  test('開好不播的途中按了播放，開好就播、進度照存', () async {
    engine.openGate = Completer<void>();
    final loading = engine.nextOpen;
    final opened = player.open(book, play: false);
    await loading;
    await player.play();
    engine.openGate!.complete();
    await opened;
    await pumpEventQueue();
    expect(player.playing, isTrue);
    expect((await stored()).durChapterTime, greaterThan(0));
  });

  test('收聽進度存不進去只提醒一次，成功後再失敗才重新提醒', () async {
    final notices = <String>[];
    final subscription = player.notices.listen(notices.add);
    addTearDown(subscription.cancel);
    await player.open(book);
    await pumpEventQueue();
    for (var i = 1; i <= 2; i++) {
      await db.customStatement('PRAGMA query_only = ON');
      try {
        expect(await player.saveProgress(), isFalse, reason: '換源前不能當成已存好');
        expect(await player.saveProgress(), isFalse);
        await pumpEventQueue();
        expect(notices, hasLength(i));
        expect(notices.last, contains('收聽進度沒有存好'));
        expect(player.playing, isTrue);
      } finally {
        await db.customStatement('PRAGMA query_only = OFF');
      }
      expect(await player.saveProgress(), isTrue, reason: '恢復後可以再換源');
    }
  });

  test('開書還沒有能儲存的位置，不會擋住換源', () async {
    expect(await player.saveProgress(), isTrue);
    await player.open(book, play: false);
    expect(await player.saveProgress(), isTrue);
  });

  test('退到背景時才發生的儲存失敗，回到前景才提示', () async {
    final notices = <String>[];
    final subscription = player.notices.listen(notices.add);
    addTearDown(subscription.cancel);
    await player.open(book);
    await pumpEventQueue();
    await db.customStatement('PRAGMA query_only = ON');
    final binding = TestWidgetsFlutterBinding.instance;
    try {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await player.saveProgress();
      await pumpEventQueue();
      expect(notices, isEmpty);
    } finally {
      await db.customStatement('PRAGMA query_only = OFF');
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
    await pumpEventQueue();
    expect(notices, hasLength(1));
    expect(notices.single, contains('收聽進度沒有存好'));
  });

  test('通話中按播放不出聲，留在暫停並說明；通話結束後再按就播', () async {
    final notices = <String>[];
    final subscription = player.notices.listen(notices.add);
    await player.open(book);
    expect(engine.playing, isTrue);
    await player.pause();

    // 有聲書原本拿著焦點，來電時暫時被拿走：`audio_session` 之後按播放會
    // 直接回「給了」，不再問系統。
    focusSession.interruptionEvents.add(
      AudioInterruptionEvent(true, AudioInterruptionType.pause),
    );
    await pumpEventQueue();

    await player.play();
    await pumpEventQueue();
    expect(engine.playing, isFalse);
    expect(player.phase, AudiobookPhase.paused);
    expect(notices, [audiobookNoAudioFocusNotice]);

    focusSession.interruptionEvents.add(
      AudioInterruptionEvent(false, AudioInterruptionType.pause),
    );
    await pumpEventQueue();
    await player.play();
    expect(engine.playing, isTrue);
    expect(player.phase, AudiobookPhase.playing);
    await subscription.cancel();
  });

  /// 書源從 `https://audio.test` 搬到 [to]：資料庫裡的書源與書都已經換好
  /// （同 `BookSourceService.saveEditedSource`）。
  Future<void> moveSource(String to) async {
    await sourceDao.upsert(
      BookSource(
        bookSourceUrl: to,
        bookSourceName: '新書源',
        bookSourceType: SourceType.audio,
      ),
    );
    await bookDao.moveOrigin('https://audio.test', to, toName: '新書源');
  }

  test('編輯書源改了網址回來，播放器換上新書源，已下載的集數照新的書本資料夾找', () async {
    await player.open(book);
    await moveSource('https://audio-new.test');

    await player.reloadBookOrigin();

    expect(player.book!.origin, 'https://audio-new.test');
    expect(player.book!.originName, '新書源');
    expect(player.source!.bookSourceUrl, 'https://audio-new.test');
  });

  test('編輯書源網址沒變、規則改了回來，播放器換上新規則', () async {
    await player.open(book);
    await sourceDao.upsert(
      BookSource(
        bookSourceUrl: 'https://audio.test',
        bookSourceName: '改過的聽書',
        bookSourceType: SourceType.audio,
      ),
    );

    await player.reloadBookOrigin();

    expect(player.source!.bookSourceName, '改過的聽書');
  });

  test('別處換了這本書的書源網址：播放器換上新書源，下一集照新書源抓，系統播放資訊'
      '跟著換', () async {
    await player.open(book);
    await waitForRequest(3);
    // 開好這一集就先抓了下一集（照舊書源）。
    expect(source.resolved, [
      'https://audio.test/ep2',
      'https://audio.test/ep3',
    ]);
    await moveSource('https://audio-new.test');
    // 另一個開著這本書的頁面先收到、已經改了同一本書的網址。
    book.origin = 'https://audio-new.test';

    AppEventBus().fire(
      AppEventBus.sourceMoved,
      data: const SourceMovedEvent(
        fromUrl: 'https://audio.test',
        toUrl: 'https://audio-new.test',
      ),
    );
    await pumpEventQueue();

    expect(player.source!.bookSourceUrl, 'https://audio-new.test');
    expect(player.book!.originName, '新書源');
    expect(playback.item!.coverOrigin, 'https://audio-new.test');
    source.resolved.clear();
    source.resolvedWith.clear();
    await player.next();
    expect(source.resolved.first, 'https://audio.test/ep3', reason: '預抓的作廢');
    expect(source.resolvedWith.first, 'https://audio-new.test');
  });

  test('別的書源換了網址，播放器不動', () async {
    await player.open(book);
    final before = player.source;

    AppEventBus().fire(
      AppEventBus.sourceMoved,
      data: const SourceMovedEvent(
        fromUrl: 'https://other.test',
        toUrl: 'https://other-new.test',
      ),
    );
    await pumpEventQueue();

    expect(player.source, same(before));
  });

  test('開書還沒讀到目錄時，畫面問有沒有上一集、下一集不會出錯', () async {
    // 開書先通知畫面「載入中」，這時目錄還是空的、集數已經是上次聽的那集；
    // 資料庫在另一個 isolate，回覆前畫面會照這個狀態畫一幀播放鈕。
    final errors = <Object>[];
    player.addListener(() {
      try {
        player.hasPrevious;
        player.hasNext;
      } catch (error) {
        errors.add(error);
      }
    });

    await player.open(book);

    expect(errors, isEmpty);
    expect(player.hasPrevious, isTrue);
  });

  /// 書架上另一本有聲書，資料庫裡沒有目錄：開書要向書源抓（[source] 的
  /// `chapterList` 放行）。
  Future<Book> bookWithoutChapters() async {
    final other = book.copyWith(
      bookUrl: 'https://audio.test/book/2',
      name: '另一本',
      chapterIndex: 5,
      charOffset: 0,
    );
    await bookDao.upsert(other);
    return other;
  }

  /// [other] 的目錄：第 0 到 6 集。
  List<BookChapter> sevenEpisodes(Book other) => [
    for (var i = 0; i <= 6; i++)
      BookChapter(
        url: 'https://audio.test/b2/ep$i',
        title: '第 $i 集',
        bookUrl: other.bookUrl,
        index: i,
      ),
  ];

  /// 書架上的另一本，目錄已經抓好。
  Future<Book> bookWithOneChapter() async {
    final other = Book(
      bookUrl: 'https://audio.test/book/9',
      origin: book.origin,
      name: '別本',
      author: '沈墨',
      type: SourceType.audio,
      chapterIndex: 0,
      durChapterTitle: '第 1 集',
    );
    await bookDao.upsert(other);
    await ChapterDao(db).insertChapters([
      BookChapter(
        url: 'https://audio.test/other/ep1',
        title: '第 1 集',
        bookUrl: other.bookUrl,
        index: 0,
      ),
    ]);
    return other;
  }

  /// App 退到背景再回到前景。
  Future<void> backToForeground() async {
    TestWidgetsFlutterBinding.instance
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  PulledProgress cloudAt(int chapter, int ms, {int time = 1}) => PulledProgress(
    SyncedProgress(
      chapterIndex: chapter,
      charOffset: ms,
      chapterTitle: '第 $chapter 集',
      time: time,
    ),
    (_) async => sync.commits++,
  );

  AudiobookPlayer gatedPicker(_GatedBookDao gated) {
    final picker = AudiobookPlayer(
      engine: () => engine,
      bookDao: gated,
      chapterDao: ChapterDao(db),
      sourceDao: BookSourceDao(db),
      sourceService: source,
      sync: sync,
      playback: playback,
      random: Random(1),
    );
    addTearDown(picker.dispose);
    return picker;
  }

  test('列表循環時目錄還在抓，不算有下一集，按下一集也不出錯', () async {
    while (player.mode != AudiobookPlayMode.listLoop) {
      player.cycleMode();
    }
    final other = await bookWithoutChapters();
    source.chapterList = Completer();
    final opening = player.open(other);
    await pumpEventQueue();
    expect(player.chapters, isEmpty);

    expect(player.hasNext, isFalse);
    await player.next();

    source.chapterList!.complete(sevenEpisodes(other));
    await opening;
    expect(player.chapterIndex, 5);
  });

  test('抓不到目錄之後按播放、回到前景，都不出錯', () async {
    // 先播過一本：播放引擎已經在了，播放鍵才會走到重載這一集。
    await player.open(book);
    final other = await bookWithoutChapters();
    source.chapterList = Completer()..complete(null);
    await player.open(other);
    expect(player.error, isNotNull);
    expect(player.chapters, isEmpty);

    await player.play();

    // 另一台聽到較新的地方：沒有目錄跳不過去，不記成同步過。
    sync.pulled = cloudAt(3, 1000);
    await backToForeground();
    await pumpEventQueue();
    expect(sync.commits, 0);
  });

  test('打不開時按播放鍵或收聽圓鈕就是重試', () async {
    // 第一次開書就打不開：播放引擎還沒建起來。
    final other = await bookWithoutChapters();
    source.chapterList = Completer()..complete(null);
    await player.open(other);
    expect(player.phase, AudiobookPhase.openFailed);

    source.chapterList = Completer()..complete(sevenEpisodes(other));
    await player.toggle();
    await pumpEventQueue();

    expect(player.chapters, hasLength(7));
    expect(engine.opened.last.$1.toString(), 'https://audio.test/b2/ep5.mp3');
    expect(player.playing, isTrue);
  });

  test('開別本還在關掉上一本時按停止：停止算數，不再開', () async {
    final other = await bookWithOneChapter();
    await player.open(book);
    // 開別本先關掉上一本，卡在停聲時按了停止。
    final stopGate = engine.stopGate = Completer<void>();
    final opening = player.open(other);
    await pumpEventQueue();
    final stopped = player.stop();
    await pumpEventQueue();
    stopGate.complete();
    await opening;
    await stopped;
    await pumpEventQueue();

    expect(player.book, isNull);
    expect(player.phase, AudiobookPhase.idle);
    expect(player.playing, isFalse);
    expect(engine.opened, hasLength(1));
    expect(BooksInUse.bookUrls, isNot(contains(other.bookUrl)));
    expect(sync.closed, hasLength(sync.opened.length));
  });

  for (final (name, act) in <(String, Future<void> Function())>[
    ('一集播完接下一集', () async => engine.finish()),
    ('按了下一集', () => player.next()),
  ]) {
    test('開別本還在關掉上一本時$name：開的那本照樣開', () async {
      final other = await bookWithOneChapter();
      await player.open(book);
      final stopGate = engine.stopGate = Completer<void>();
      final opening = player.open(other);
      await pumpEventQueue();
      unawaited(act());
      await pumpEventQueue();
      stopGate.complete();
      await opening;
      await pumpEventQueue();

      expect(player.book?.bookUrl, other.bookUrl);
      expect(
        engine.opened.last.$1.toString(),
        'https://audio.test/other/ep1.mp3',
      );
      expect(player.playing, isTrue);
      await player.stop();
    });
  }

  test('播著的書算開著，停了才放掉：播的時候不自動換源（ADR 0069）', () async {
    // 開著時換了源，之後存的收聽進度寫不到換過去的那本。
    await player.open(book);
    expect(BooksInUse.bookUrls, contains(book.bookUrl));

    await player.stop();
    expect(BooksInUse.bookUrls, isNot(contains(book.bookUrl)));
  });

  /// 照還原備份的做法換掉這本書：同一筆交易裡版本號前進、寫入備份的進度。
  Future<void> restore() => db.transaction(() async {
    await bookDao.invalidateWrites(book.bookUrl);
    await bookDao.upsert(
      Book(
        bookUrl: book.bookUrl,
        origin: book.origin,
        name: book.name,
        author: book.author,
        type: SourceType.audio,
        isInBookshelf: true,
        chapterIndex: 3,
        charOffset: 40000,
        durChapterTitle: '第 3 集',
      ),
    );
  });

  /// 等 [trigger] 引起的重開開好這一集；沒有重開時最多等 5 秒，交給之後的
  /// 斷言說明。
  Future<void> reopenedBy(Future<void> Function() trigger) async {
    final reopened = engine.nextOpen;
    await trigger();
    await reopened.timeout(const Duration(seconds: 5), onTimeout: () {});
    await pumpEventQueue();
  }

  group('聽的時候還原備份', () {
    // 開著的書照資料庫的版本號判斷還是不是開書時那一本（[BooksInUse]）。
    setUp(() => getIt.registerSingleton<AppDatabase>(db));
    tearDown(() => getIt.unregister<AppDatabase>());

    test('播著時還原：照還原的進度重開接著播，之後的進度存得進去', () async {
      final released = <String>[];
      final watching = BooksInUse.released.listen(released.add);
      addTearDown(watching.cancel);
      await player.open(book);
      await restore();

      await player.followRestore();

      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(player.chapterIndex, 3);
      expect(player.playing, isTrue);
      // 重開途中這本書一直算開著：不讓自動換源趁空檔換掉（ADR 0069）。
      expect(BooksInUse.bookUrls, contains(book.bookUrl));
      expect(released, isEmpty);

      engine.advance(const Duration(seconds: 50));
      await player.pause();
      final saved = await stored();
      expect((saved.chapterIndex, saved.charOffset), (3, 50000));
    });

    test('暫停時還原：照還原的進度重開，停著不出聲', () async {
      await player.open(book);
      await player.pause();
      await restore();

      await player.followRestore();

      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(player.playing, isFalse);
      expect(player.phase, AudiobookPhase.paused);
    });

    test('最後一集播完後還原：照還原的進度重開，停著不出聲', () async {
      await player.open(book);
      await player.playChapter(3);
      engine.finish();
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.ended);
      await restore();

      await player.followRestore();

      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(player.playing, isFalse);
      expect(player.phase, AudiobookPhase.paused);
    });

    test('查還原的途中停止：停止算數，不再重開', () async {
      await player.open(book);
      await restore();
      // 停止的收尾卡在停聲，書還沒放掉時查完還原。
      final stopGate = engine.stopGate = Completer<void>();

      final following = player.followRestore();
      final stopped = player.stop();
      await pumpEventQueue();
      stopGate.complete();
      await following;
      await stopped;

      expect(player.book, isNull);
      expect(player.phase, AudiobookPhase.idle);
      expect(engine.opened, hasLength(1));
    });

    test('定時倒數中還原：重開後照剩下的時間接著倒數', () async {
      SharedPreferences.setMockInitialValues({PreferKey.ttsTimer: 15});
      var now = DateTime(2026, 12, 16, 22);
      final timed = AudiobookPlayer(
        engine: () => engine,
        bookDao: bookDao,
        chapterDao: ChapterDao(db),
        sourceDao: sourceDao,
        sourceService: source,
        sync: sync,
        playback: playback,
        audioFocus: focus,
        random: Random(1),
        now: () => now,
      );
      await timed.open(book);
      expect(timed.sleepTimer.option, SleepTimerOption.minutes15);
      now = now.add(const Duration(minutes: 5));
      await restore();

      await timed.followRestore();

      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(timed.playing, isTrue);
      expect(timed.sleepTimer.remaining, const Duration(minutes: 10));
      await timed.stop();
    });

    test('沒還原這本書：不重開，照樣播', () async {
      await player.open(book);

      await player.followRestore();

      expect(engine.opened, hasLength(1));
      expect(player.playing, isTrue);
      engine.advance(const Duration(minutes: 2));
      await player.pause();
      expect((await stored()).charOffset, 120000);
    });

    /// 查還原時讀書卡住的播放器。
    AudiobookPlayer gatedPlayer(_LookupGatedBookDao books) => AudiobookPlayer(
      engine: () => engine,
      bookDao: books,
      chapterDao: ChapterDao(db),
      sourceDao: sourceDao,
      sourceService: source,
      sync: sync,
      playback: playback,
      audioFocus: focus,
      random: Random(1),
    );

    test('查還原的途中換到下一集：照選的那集重開，之後的進度存得進去', () async {
      final books = _LookupGatedBookDao(db);
      final gated = gatedPlayer(books);
      addTearDown(gated.dispose);
      await gated.open(book);
      await restore();
      final lookup = Completer<void>();
      books.lookups.add(lookup);

      final following = gated.followRestore();
      await pumpEventQueue();
      await reopenedBy(gated.next);
      lookup.complete();
      await following;
      await pumpEventQueue();

      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
      expect(engine.opened.last.$2, Duration.zero);
      expect(gated.playing, isTrue);
      engine.advance(const Duration(seconds: 50));
      await gated.pause();
      final saved = await stored();
      expect((saved.chapterIndex, saved.charOffset), (3, 50000));
      await gated.stop();
    });

    test('查還原的途中一集播完接下一集：照還原的進度重開，之後的進度存得進去', () async {
      final books = _LookupGatedBookDao(db);
      final gated = gatedPlayer(books);
      addTearDown(gated.dispose);
      await gated.open(book, chapterIndex: 1);
      await restore();
      final lookup = Completer<void>();
      books.lookups.add(lookup);

      final following = gated.followRestore();
      await pumpEventQueue();
      // 接下一集開好後存進度才發現書被換掉，照還原的進度再開一次。
      final next = engine.nextOpen;
      engine.finish();
      await next;
      final reopened = engine.nextOpen;
      await reopened.timeout(const Duration(seconds: 5), onTimeout: () {});
      await pumpEventQueue();
      lookup.complete();
      await following;
      await pumpEventQueue();

      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(gated.playing, isTrue);
      engine.advance(const Duration(seconds: 50));
      await gated.pause();
      final saved = await stored();
      expect((saved.chapterIndex, saved.charOffset), (3, 50000));
      await gated.stop();
    });
  });

  group('存進度時發現書被換掉', () {
    setUp(() => getIt.registerSingleton<AppDatabase>(db));
    tearDown(() => getIt.unregister<AppDatabase>());

    List<BookChapter> episodes(String bookUrl, String base) => [
      BookChapter(
        url: '$base/vol',
        title: '第一卷',
        isVolume: true,
        bookUrl: bookUrl,
        index: 0,
      ),
      for (var i = 1; i <= 3; i++)
        BookChapter(
          url: '$base/ep$i',
          title: '第 $i 集',
          bookUrl: bookUrl,
          index: i,
        ),
    ];

    test('在書籍詳情換源：照換好的那本重開接著播，之後的進度存到那本', () async {
      const movedUrl = 'https://audio.test/book/2';
      await player.open(book);
      final current = await stored();
      final moved = Book(
        bookUrl: movedUrl,
        origin: book.origin,
        name: book.name,
        author: book.author,
        type: SourceType.audio,
        isInBookshelf: true,
        chapterIndex: 2,
        charOffset: 95000,
        durChapterTitle: '第 2 集',
      )..progressTime = current.progressTime;
      final chapters = episodes(movedUrl, 'https://audio.test/b2');
      await SourceSwitchService(
        service: source,
        sourceDao: sourceDao,
      ).commitSwitch(
        current,
        PreparedSourceSwitch(
          searchBook: SearchBook(
            bookUrl: movedUrl,
            name: book.name,
            author: book.author,
            origin: book.origin,
          ),
          source: (await sourceDao.getByUrl(book.origin))!,
          migratedBook: moved,
          chapters: chapters,
          targetChapterIndex: 2,
          validatedContent: 'https://audio.test/b2/ep2.mp3',
        ),
        bookDao: bookDao,
        chapterDao: ChapterDao(db),
      );

      await reopenedBy(player.saveProgress);

      expect(player.book?.bookUrl, movedUrl);
      expect(engine.opened.last.$1.toString(), 'https://audio.test/b2/ep2.mp3');
      expect(engine.opened.last.$2, const Duration(milliseconds: 95000));
      expect(player.playing, isTrue);
      engine.advance(const Duration(seconds: 120));
      await player.pause();
      final saved = (await bookDao.getByUrl(movedUrl))!;
      expect((saved.chapterIndex, saved.charOffset), (2, 120000));
    });

    /// 照書籍詳情移出書架的做法（`BookStorageService.discardBook`）刪掉書與目錄。
    Future<void> discard() async {
      final revision = await bookDao.revisionOf(book.bookUrl);
      await bookDao.writeIfCurrent(revision, () async {
        await ChapterDao(db).deleteByBook(book.bookUrl);
        await bookDao.deleteByUrl(book.bookUrl);
      });
    }

    test('移出書架又加回：照加回的那本重開接著播，之後的進度存得進去', () async {
      await player.open(book);
      await discard();
      // 書籍詳情加回書架：手上那份整筆寫回，連同目錄。
      await bookDao.saveJoinedShelf(
        Book(
          bookUrl: book.bookUrl,
          origin: book.origin,
          name: book.name,
          author: book.author,
          type: SourceType.audio,
          isInBookshelf: true,
          chapterIndex: 2,
          charOffset: 95000,
          durChapterTitle: '第 2 集',
        ),
      );
      await ChapterDao(db)
          .insertChapters(episodes(book.bookUrl, 'https://audio.test'));

      await reopenedBy(player.saveProgress);

      expect(engine.opened, hasLength(2));
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep2.mp3');
      expect(player.playing, isTrue);
      engine.advance(const Duration(seconds: 120));
      await player.pause();
      final saved = await stored();
      expect((saved.chapterIndex, saved.charOffset), (2, 120000));
    });

    test('移出書架還沒加回：不重開，照樣播', () async {
      await player.open(book);
      final opened = player.book;
      await discard();

      await player.saveProgress();
      await pumpEventQueue();

      expect(engine.opened, hasLength(1));
      expect(player.book, same(opened));
      expect(player.playing, isTrue);
    });

    test('還原後第一個動作是暫停：照還原的進度重開，停著不出聲', () async {
      await player.open(book);
      await restore();

      await reopenedBy(player.pause);

      expect(engine.opened, hasLength(2));
      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(player.playing, isFalse);
      expect(player.phase, AudiobookPhase.paused);
    });

    test('暫停還沒停下聲音時發現：照還原的進度重開，不出聲', () async {
      await player.open(book);
      await restore();
      // 按了暫停、引擎還沒停下（階段還是播著）時剛好存進度。
      final pauseGate = engine.pauseGate = Completer<void>();
      final pausing = player.pause();

      await reopenedBy(player.saveProgress);

      expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
      expect(player.playing, isFalse);
      pauseGate.complete();
      await pausing;
      expect(player.playing, isFalse);
    });

    test('還原後停止：停止算數，不重開', () async {
      await player.open(book);
      await restore();

      await player.stop();
      await pumpEventQueue();

      expect(player.book, isNull);
      expect(player.phase, AudiobookPhase.idle);
      expect(engine.opened, hasLength(1));
    });

    test('存進度發現時剛好停止（有聲書頁換好源後停播）：停著，不再開', () async {
      await player.open(book);
      await restore();
      // 停止的收尾卡在停聲：存進度發現書被換掉時正在關。
      final stopGate = engine.stopGate = Completer<void>();

      final saving = player.saveProgress();
      final stopped = player.stop();
      await saving;
      await pumpEventQueue();
      stopGate.complete();
      await stopped;
      await pumpEventQueue();

      expect(player.book, isNull);
      expect(player.phase, AudiobookPhase.idle);
      expect(player.playing, isFalse);
      expect(engine.opened, hasLength(1));
    });

    test('重開正在關掉舊的時停止（有聲書頁換好源後停播）：停止算數，不再開', () async {
      await player.open(book);
      await restore();
      // 重開先關掉舊的那本，卡在停聲時按了停止。
      final stopGate = engine.stopGate = Completer<void>();
      final following = player.followRestore();
      await pumpEventQueue();
      final stopped = player.stop();
      await pumpEventQueue();
      stopGate.complete();
      await following;
      await stopped;
      await pumpEventQueue();

      expect(player.book, isNull);
      expect(player.phase, AudiobookPhase.idle);
      expect(player.playing, isFalse);
      expect(engine.opened, hasLength(1));
      expect(BooksInUse.bookUrls, isNot(contains(book.bookUrl)));
      expect(sync.closed, hasLength(sync.opened.length));
    });

    test('重開正在關掉舊的時開了別本：開的那本算數，不再開回原本那本', () async {
      final other = Book(
        bookUrl: 'https://audio.test/book/9',
        origin: book.origin,
        name: '別本',
        author: '沈墨',
        type: SourceType.audio,
        chapterIndex: 1,
        durChapterTitle: '第 1 集',
      );
      await bookDao.upsert(other);
      await ChapterDao(db).insertChapters([
        BookChapter(
          url: 'https://audio.test/other/ep1',
          title: '第 1 集',
          bookUrl: other.bookUrl,
          index: 0,
        ),
      ]);
      await player.open(book);
      await restore();
      final stopGate = engine.stopGate = Completer<void>();
      final following = player.followRestore();
      await pumpEventQueue();
      final opening = player.open(other);
      await pumpEventQueue();
      stopGate.complete();
      await following;
      await opening;
      await pumpEventQueue();

      expect(player.book?.bookUrl, other.bookUrl);
      expect(engine.opened.map((open) => open.$1.toString()), [
        'https://audio.test/ep2.mp3',
        'https://audio.test/other/ep1.mp3',
      ]);
      expect(BooksInUse.bookUrls, isNot(contains(book.bookUrl)));
      await player.stop();
    });

    for (final (name, act) in <(String, Future<void> Function())>[
      ('一集播完接下一集', () async => engine.finish()),
      ('按了下一集', () => player.next()),
    ]) {
      test('重開正在關掉舊的時$name：照樣照還原的進度重開，之後存得進去', () async {
        await player.open(book);
        await restore();
        final stopGate = engine.stopGate = Completer<void>();
        final following = player.followRestore();
        await pumpEventQueue();
        unawaited(act());
        await pumpEventQueue();
        stopGate.complete();
        await following;
        await pumpEventQueue();

        expect(player.book, isNotNull);
        expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
        expect(engine.opened.last.$2, const Duration(milliseconds: 40000));
        expect(player.playing, isTrue);
        engine.advance(const Duration(seconds: 50));
        await player.pause();
        final saved = await stored();
        expect((saved.chapterIndex, saved.charOffset), (3, 50000));
      });
    }

    test('還原頁與存進度同時發現：只重開一次', () async {
      await player.open(book);
      await restore();

      final saving = player.saveProgress();
      await player.followRestore();
      await saving;
      await pumpEventQueue();

      expect(engine.opened, hasLength(2));
      expect(player.playing, isTrue);
    });
  });

  test('收聽時間只算出聲的時間，記在有聲書自己的名下（ADR 0055）', () async {
    var now = DateTime(2026, 11, 9, 20);
    final records = ReadRecordDao(db);
    final timed = AudiobookPlayer(
      engine: () => engine,
      bookDao: bookDao,
      chapterDao: ChapterDao(db),
      sourceDao: BookSourceDao(db),
      sourceService: source,
      sync: sync,
      playback: playback,
      random: Random(1),
      now: () => now,
      readRecordDao: records,
    );

    await timed.open(book);
    now = now.add(const Duration(seconds: 90));
    await timed.pause();
    now = now.add(const Duration(minutes: 5));
    await timed.play();
    now = now.add(const Duration(seconds: 30));
    await timed.stop();

    final days = await records.getAllDays();
    expect(days.single.bookName, book.recordName);
    expect(book.recordName, isNot(book.name));
    expect(days.single.seconds, 120);
  });

  test('載入中按了暫停，載入完不自己開始播', () async {
    source.gate = Completer<void>();
    final opening = player.open(book);
    await Future<void>.delayed(Duration.zero);
    while (source.resolved.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    await player.pause();
    source.gate!.complete();
    await opening;

    expect(player.playing, isFalse);
    expect(engine.playing, isFalse);
  });

  test('載入中按播放只記下要出聲，不讓還沒換掉的上一集出聲，載好才播', () async {
    await player.open(book);
    await pumpEventQueue();
    source.gate = Completer<void>();
    final switching = player.playChapter(1);
    await pumpEventQueue();
    await player.play();
    expect(engine.playing, isFalse);
    source.gate!.complete();
    await switching;
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
    expect(engine.playing, isTrue);

    // 開別本書、還在讀目錄時也一樣：引擎停著的是上一本。
    final other = await bookWithoutChapters();
    source.chapterList = Completer();
    final opening = player.open(other);
    await pumpEventQueue();
    await player.play();
    expect(engine.playing, isFalse);
    source.chapterList!.complete(sevenEpisodes(other));
    await opening;
    expect(engine.opened.last.$1.toString(), 'https://audio.test/b2/ep5.mp3');
    expect(engine.playing, isTrue);
  });

  // 暫停時換集不用等上一集停聲；兩次選集都卡在存進度，先存好的不能把後選的
  // 那一次當成過期丟掉。
  for (final firstDone in [true, false]) {
    test('暫停中在目錄連選兩集、${firstDone ? '先選的' : '後選的'}先存好：播的是後選的那一集', () async {
      final gated = _GatedBookDao(db);
      final picker = gatedPicker(gated);
      await picker.open(book, chapterIndex: 1);
      await picker.pause();
      final first = Completer<void>();
      final second = Completer<void>();
      gated.gates.addAll([first, second]);

      final pickB = picker.playChapter(2);
      await pumpEventQueue();
      final pickC = picker.playChapter(3);
      await pumpEventQueue();
      (firstDone ? first : second).complete();
      await pumpEventQueue();
      (firstDone ? second : first).complete();
      await Future.wait([pickB, pickC]);
      await pumpEventQueue();

      expect(picker.chapterIndex, 3);
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
    });
  }

  test('選集等存進度的途中上一集播完：不自動接下一集，載入選的那一集', () async {
    final gated = _GatedBookDao(db);
    final picker = gatedPicker(gated);
    await picker.open(book, chapterIndex: 1);
    final saving = Completer<void>();
    gated.gates.add(saving);

    final pick = picker.playChapter(3);
    await pumpEventQueue();
    engine.finish();
    await pumpEventQueue();
    saving.complete();
    await pick;
    await pumpEventQueue();

    expect(picker.chapterIndex, 3);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
  });

  test('選集等存進度時回到前景：不接另一台的進度，載入選的那一集、不記成同步過', () async {
    final gated = _GatedBookDao(db);
    final picker = gatedPicker(gated);
    await picker.open(book, chapterIndex: 1);
    await picker.pause();
    sync.pulled = cloudAt(3, 1000);
    final saving = Completer<void>();
    gated.gates.add(saving);

    final pick = picker.playChapter(2);
    await pumpEventQueue();
    await backToForeground();
    await pumpEventQueue();
    saving.complete();
    await pick;
    await pumpEventQueue();

    expect(picker.chapterIndex, 2);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(sync.commits, 0);
  });

  test('選集等存進度時系統暫停：選的那一集載好停著，不自己播', () async {
    final gated = _GatedBookDao(db);
    final picker = gatedPicker(gated);
    await picker.open(book, chapterIndex: 1);
    await picker.pause();
    final saving = Completer<void>();
    gated.gates.add(saving);

    final pick = picker.playChapter(3);
    await pumpEventQueue();
    picker.onPause();
    await pumpEventQueue();
    saving.complete();
    await pick;
    await pumpEventQueue();

    expect(picker.chapterIndex, 3);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
    expect(picker.playing, isFalse);
    expect(engine.playing, isFalse);
  });

  test('回到前景接進度的載入途中換集：沒接上，不記成同步過', () async {
    final gated = _GatedBookDao(db);
    final picker = gatedPicker(gated);
    await picker.open(book, chapterIndex: 1);
    await picker.pause();
    sync.pulled = cloudAt(3, 1000);
    source.gate = Completer<void>();
    final saving = Completer<void>();
    gated.gates.add(saving);

    await backToForeground();
    await pumpEventQueue();
    final pick = picker.playChapter(1);
    await pumpEventQueue();
    source.gate!.complete();
    await pumpEventQueue();
    saving.complete();
    await pick;
    await pumpEventQueue();

    expect(picker.chapterIndex, 1);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
    expect(sync.commits, 0);
  });

  test('開書還在等上次聽到哪時選了別集：播選的那集，這本書照樣登記為開著', () async {
    final ready = Completer<void>();
    sync.pullGate = ready;
    final opening = player.open(book);
    await pumpEventQueue();

    await player.playChapter(3);
    ready.complete();
    await opening;
    await pumpEventQueue();

    expect(player.chapterIndex, 3);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
    expect(sync.opened, [book.bookUrl]);
  });

  test('開書等雲端進度時停止，不把傳進來的舊進度蓋回資料庫', () async {
    final ready = Completer<void>();
    sync.pullGate = ready;
    final opening = player.open(book);
    await pumpEventQueue();

    await bookDao.updateProgress(book.bookUrl, 3, '第 3 集', 12345);
    await player.stop();
    ready.complete();
    await opening;

    final saved = await stored();
    expect(saved.chapterIndex, 3);
    expect(saved.charOffset, 12345);
  });

  test('按了下一集、上一集還沒停聲時停止：換集不再往下做', () async {
    await player.open(book, chapterIndex: 1);
    await pumpEventQueue();
    engine.pauseGate = Completer<void>();
    final switching = player.next();
    await pumpEventQueue();
    await player.stop();
    engine.pauseGate!.complete();
    await switching;

    expect(player.book, isNull);
    expect(engine.opened, hasLength(1));
  });

  test('按了下一集、上一集還沒停聲時開了別本：不換到別本的同一集', () async {
    await player.open(book, chapterIndex: 1);
    await pumpEventQueue();
    final other = await bookWithoutChapters();
    source.chapterList = Completer()..complete(sevenEpisodes(other));
    engine.pauseGate = Completer<void>();
    final switching = player.next();
    await pumpEventQueue();
    final opening = player.open(other);
    await pumpEventQueue();
    engine.pauseGate!.complete();
    await switching;
    await opening;
    await pumpEventQueue();

    expect(player.chapterIndex, 5);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/b2/ep5.mp3');
  });

  test('開書中按了暫停：開好不自己播', () async {
    final other = await bookWithoutChapters();
    source.chapterList = Completer();
    final opening = player.open(other);
    await pumpEventQueue();
    await player.pause();
    source.chapterList!.complete(sevenEpisodes(other));
    await opening;

    expect(player.phase, AudiobookPhase.paused);
    expect(engine.playing, isFalse);
  });

  test('按了暫停之後才報播完：接下一集但不出聲', () async {
    await player.open(book, chapterIndex: 1);
    await pumpEventQueue();
    await player.pause();
    final opening = engine.nextOpen;
    engine.finish();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(player.chapterIndex, 2);
    expect(engine.playing, isFalse);
  });

  test('回到前景先問，按了之後載入時按播放：載好就播', () async {
    await player.open(book);
    await player.pause();
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    sync.pulled = cloudAt(1, 1000);
    source.gate = Completer<void>();
    await backToForeground();
    await pumpEventQueue();
    expect(player.phase, AudiobookPhase.paused);
    expect(suggestions, hasLength(1));

    final jumping = suggestions.single.jump();
    await pumpEventQueue();
    expect(player.phase, AudiobookPhase.loading);
    await player.play();
    final opening = engine.nextOpen;
    source.gate!.complete();
    await opening.timeout(const Duration(seconds: 5));
    await jumping;
    await pumpEventQueue();

    expect(player.chapterIndex, 1);
    expect(engine.playing, isTrue);
  });

  test('換到抓不到的一集時，上一集也停聲，不會畫面停在新集、還聽著舊集', () async {
    await player.open(book);
    expect(engine.playing, isTrue);
    source.failing.add('https://audio.test/ep3');

    await player.playChapter(3);

    expect(player.error, isNotNull);
    expect(player.playing, isFalse);
    expect(engine.playing, isFalse);
  });

  test('播放途中出錯：停下、記下原因，按播放重新載入這一集', () async {
    await player.open(book);
    engine.fail(StateError('斷線'));
    await Future<void>.delayed(Duration.zero);
    expect(player.error, isNotNull);
    expect(engine.playing, isFalse);

    await player.play();
    expect(engine.opened, hasLength(2));
    expect(player.playing, isTrue);
  });

  test('從目錄點正在播的那一集：從頭播', () async {
    await player.open(book);
    engine.advance(const Duration(minutes: 2));
    await player.open(book, chapterIndex: 2);

    expect(engine.opened.last.$2, Duration.zero);
    expect(player.playing, isTrue);
  });

  test('定時記得上次選的；緩衝沒有聲音時不倒數', () async {
    SharedPreferences.setMockInitialValues({PreferKey.ttsTimer: 15});
    var now = DateTime(2026, 11, 10, 22);
    final timed = AudiobookPlayer(
      engine: () => engine,
      bookDao: bookDao,
      chapterDao: ChapterDao(db),
      sourceDao: BookSourceDao(db),
      sourceService: source,
      sync: sync,
      playback: playback,
      random: Random(1),
      now: () => now,
    );
    await timed.open(book);
    expect(timed.sleepTimer.option, SleepTimerOption.minutes15);

    engine.buffer(true);
    now = now.add(const Duration(minutes: 5));
    expect(timed.sleepTimer.remaining, const Duration(minutes: 15));
    engine.buffer(false);
    now = now.add(const Duration(minutes: 1));
    expect(timed.sleepTimer.remaining, const Duration(minutes: 14));
    await timed.stop();
  });

  group('定時快到時漸漸變小聲', () {
    late DateTime now;
    late AudiobookPlayer timed;

    /// 設過的音量（不含停妥）。
    List<double> volumes() => engine.volumeLog.nonNulls.toList();

    /// 播了 [elapsed]，引擎照常回報位置。
    void listen(Duration elapsed) {
      now = now.add(elapsed);
      engine.advance(engine.position + elapsed);
    }

    /// 播到定時剩 [left]。
    void listenUntilLeft(Duration left) =>
        listen(timed.sleepTimer.remaining! - left);

    /// 時間到：倒數接著走時已經沒有剩。
    Future<void> expire() async {
      now = now.add(timed.sleepTimer.remaining!);
      engine
        ..buffer(true)
        ..buffer(false);
      await pumpEventQueue();
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({PreferKey.ttsTimer: 15});
      now = DateTime(2026, 12, 22, 22);
      timed = AudiobookPlayer(
        engine: () => engine,
        bookDao: bookDao,
        chapterDao: ChapterDao(db),
        sourceDao: sourceDao,
        sourceService: source,
        sync: sync,
        playback: playback,
        audioFocus: focus,
        random: Random(1),
        now: () => now,
      );
      await timed.open(book);
    });

    tearDown(() async {
      await pumpEventQueue();
      timed.dispose();
    });

    test('剩 30 秒以上不動音量，最後 30 秒一路變小、不跳階', () {
      listen(const Duration(minutes: 10));
      listenUntilLeft(const Duration(seconds: 30));
      expect(volumes(), isEmpty);

      while (timed.sleepTimer.remaining! > Duration.zero) {
        listen(const Duration(milliseconds: 500));
      }
      final faded = volumes();
      expect(faded, hasLength(60));
      var last = 1.0;
      for (final volume in faded) {
        expect(last - volume, closeTo(1 / 60, 1e-9));
        last = volume;
      }
      expect(last, 0);
    });

    test('時間到先停妥，才回到原本的音量；再播是原本的音量、重新倒數', () async {
      listenUntilLeft(const Duration(seconds: 3));
      expect(engine.volume, closeTo(0.1, 1e-9));
      engine.silenceGate = Completer<void>();
      await expire();
      expect(timed.playing, isFalse);
      expect(engine.volume, 0, reason: '還沒停妥，不能變大聲');

      engine.silenceGate!.complete();
      await pumpEventQueue();
      expect(engine.volumeLog.sublist(engine.volumeLog.length - 3), [
        0,
        null,
        1,
      ]);

      await timed.play();
      expect(timed.playing, isTrue);
      expect(engine.volume, 1);
      expect(timed.sleepTimer.remaining, const Duration(minutes: 15));
    });

    test('時間到、還沒停妥就又按播放：照新的倒數，原本的音量', () async {
      listenUntilLeft(const Duration(seconds: 3));
      engine.silenceGate = Completer<void>();
      await expire();
      await timed.play();
      expect(engine.volume, 1);

      listenUntilLeft(const Duration(seconds: 15));
      engine.silenceGate!.complete();
      await pumpEventQueue();
      expect(engine.volume, 0.5, reason: '晚到的停妥不動新的倒數');
    });

    test('App 在背景、時間到了計時器還沒響：留在沒有聲音，響了照樣停', () async {
      listen(timed.sleepTimer.remaining! + const Duration(seconds: 10));
      expect(engine.volume, 0);
      expect(timed.playing, isTrue);
      listen(const Duration(seconds: 5));
      expect(volumes(), [0]);

      await expire();
      expect(timed.playing, isFalse);
      expect(engine.volumeLog, [0, null, 1]);
    });

    test('朗讀的定時快到時不動有聲書的音量', () async {
      await timed.pause();
      final reading = SleepTimer(onExpired: () {}, now: () => now);
      addTearDown(reading.dispose);
      await reading.load();
      reading.sync(active: true, running: true);
      now = now.add(const Duration(minutes: 14, seconds: 50));
      reading.sync(active: true, running: false);
      expect(reading.remaining, const Duration(seconds: 10));

      await timed.play();
      expect(engine.volume, 1);
      expect(volumes(), isEmpty);
    });

    test('最後 30 秒內換定時或關掉定時，馬上回到原本的音量', () async {
      listenUntilLeft(const Duration(seconds: 15));
      expect(engine.volume, 0.5);
      var choosing = timed.sleepTimer.choose(SleepTimerOption.minutes30);
      expect(engine.volume, 1);
      await choosing;

      listenUntilLeft(const Duration(seconds: 6));
      expect(engine.volume, 0.2);
      choosing = timed.sleepTimer.choose(SleepTimerOption.off);
      expect(engine.volume, 1);
      await choosing;
      listen(const Duration(minutes: 5));
      expect(engine.volume, 1);
      expect(timed.playing, isTrue);
    });

    test('最後 30 秒內暫停、緩衝時音量停住，再播從剩下的時間接著變小', () async {
      listenUntilLeft(const Duration(seconds: 15));
      await timed.pause();
      now = now.add(const Duration(minutes: 5));
      await timed.play();
      expect(engine.volume, 0.5);

      engine.buffer(true);
      now = now.add(const Duration(minutes: 5));
      engine.advance(engine.position);
      expect(engine.volume, 0.5);
      engine.buffer(false);
      expect(engine.volume, 0.5);

      listen(const Duration(seconds: 6));
      expect(engine.volume, closeTo(0.3, 1e-9));
      expect(volumes(), isNot(contains(1)));
    });

    test('最後 30 秒內自動接下一集、換集：照剩下的時間接著變小', () async {
      await timed.playChapter(1);
      listenUntilLeft(const Duration(seconds: 15));
      final opened = engine.nextOpen;
      engine.finish();
      await opened;
      await pumpEventQueue();
      expect(timed.chapterIndex, 2);
      expect(timed.playing, isTrue);
      expect(engine.volume, 0.5);

      listen(const Duration(seconds: 6));
      await timed.next();
      expect(timed.chapterIndex, 3);
      expect(timed.playing, isTrue);
      listen(const Duration(seconds: 6));
      expect(engine.volume, closeTo(0.1, 1e-9));
      expect(volumes(), isNot(contains(1)));
    });

    test('變小聲途中停止：停妥才還原，再開的書是原本的音量', () async {
      listenUntilLeft(const Duration(seconds: 15));
      engine.stopGate = Completer<void>();
      final stopping = timed.stop();
      await pumpEventQueue();
      expect(engine.volume, 0.5);
      engine.stopGate!.complete();
      await stopping;
      expect(engine.volume, 1);

      await timed.open(await stored());
      expect(timed.playing, isTrue);
      expect(engine.volume, 1);
      expect(timed.sleepTimer.remaining, const Duration(minutes: 15));
    });

    test('變小聲途中開別本：新的一本是原本的音量', () async {
      final other = Book(
        bookUrl: 'https://audio.test/book/2',
        origin: 'https://audio.test',
        name: '夜航',
        type: SourceType.audio,
      );
      await bookDao.upsert(other);
      await ChapterDao(db).insertChapters([
        BookChapter(
          url: 'https://audio.test/other1',
          title: '第 1 集',
          bookUrl: other.bookUrl,
          index: 0,
        ),
      ]);
      listenUntilLeft(const Duration(seconds: 15));
      await timed.open(other);

      expect(timed.book!.bookUrl, other.bookUrl);
      expect(timed.playing, isTrue);
      expect(engine.volume, 1);
    });

    test('定時最短 1 分鐘：前 30 秒是原本的音量', () async {
      await timed.sleepTimer.setCustomMinutes(0);
      await timed.sleepTimer.choose(SleepTimerOption.custom);
      listen(const Duration(seconds: 30));
      expect(volumes(), isEmpty);
      listen(const Duration(seconds: 15));
      expect(engine.volume, 0.5);
    });

    test('設不了音量：照樣播，時間到照樣停；設得了時回到原本的音量', () async {
      engine.failVolume = true;
      listenUntilLeft(const Duration(seconds: 15));
      await pumpEventQueue();
      expect(timed.playing, isTrue);
      expect(timed.error, isNull);

      engine.failVolume = false;
      listen(const Duration(seconds: 9));
      expect(engine.volume, 0.2);
      engine.failVolume = true;
      await expire();
      expect(timed.playing, isFalse);
      expect(engine.playing, isFalse);

      engine.failVolume = false;
      await timed.play();
      expect(engine.volume, 1);
    });

    test('沒在變小聲時不設音量，系統壓低的聲音不被蓋掉', () async {
      focusSession.interruptionEvents.add(
        AudioInterruptionEvent(true, AudioInterruptionType.duck),
      );
      await pumpEventQueue();
      listen(const Duration(minutes: 1));
      await timed.pause();
      await timed.play();
      await timed.next();
      focusSession.interruptionEvents.add(
        AudioInterruptionEvent(false, AudioInterruptionType.duck),
      );
      await pumpEventQueue();
      listen(const Duration(minutes: 1));

      expect(timed.playing, isTrue);
      expect(volumes(), isEmpty);
    });
  });

  test('暫停時把位置以毫秒存進閱讀進度', () async {
    await player.open(book);
    engine.advance(const Duration(minutes: 3, seconds: 7));
    await player.pause();

    final saved = await stored();
    expect(saved.chapterIndex, 2);
    expect(saved.durChapterTitle, '第 2 集');
    expect(saved.charOffset, 187000);
  });

  test('聽的時候檢查更新在前面插了一集：存的是這一集在新目錄的序號，重開接回同一集', () async {
    await player.open(book);
    // 書架檢查更新換上新目錄：第 1 集前面多了番外，第 2 集變成序號 3。
    await ChapterDao(db).replaceByBook(book.bookUrl, [
      BookChapter(
        url: 'https://audio.test/vol',
        title: '第一卷',
        isVolume: true,
        bookUrl: book.bookUrl,
        index: 0,
      ),
      BookChapter(
        url: 'https://audio.test/extra',
        title: '番外',
        bookUrl: book.bookUrl,
        index: 1,
      ),
      for (var i = 1; i <= 3; i++)
        BookChapter(
          url: 'https://audio.test/ep$i',
          title: '第 $i 集',
          bookUrl: book.bookUrl,
          index: i + 1,
        ),
    ]);
    engine.advance(const Duration(seconds: 30));
    await player.pause();

    final saved = await stored();
    expect(saved.chapterIndex, 3);
    expect(saved.durChapterTitle, '第 2 集');
    expect(saved.charOffset, 30000);

    await player.stop();
    await player.open(book);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(engine.opened.last.$2, const Duration(seconds: 30));
  });

  test('聽的時候檢查更新換了這一集的網址：存的是換目錄記下的新網址在新目錄的序號', () async {
    addTearDown(MovedChapters.clear);
    await player.open(book);
    // 書架檢查更新換上新目錄：第 1 集前面多了番外，每一集都換了網址，
    // 第 2 集變成序號 3。
    await ChapterDao(db).replaceByBook(book.bookUrl, [
      BookChapter(
        url: 'https://audio.test/vol',
        title: '第一卷',
        isVolume: true,
        bookUrl: book.bookUrl,
        index: 0,
      ),
      BookChapter(
        url: 'https://audio.test/extra',
        title: '番外',
        bookUrl: book.bookUrl,
        index: 1,
      ),
      for (var i = 1; i <= 3; i++)
        BookChapter(
          url: 'https://audio.test/v2/ep$i',
          title: '第 $i 集',
          bookUrl: book.bookUrl,
          index: i + 1,
        ),
    ]);
    MovedChapters.record(book.bookUrl, {
      for (var i = 1; i <= 3; i++)
        'https://audio.test/ep$i': 'https://audio.test/v2/ep$i',
    });
    engine.advance(const Duration(seconds: 30));
    await player.pause();

    final saved = await stored();
    expect(saved.chapterIndex, 3);
    expect(saved.durChapterTitle, '第 2 集');
  });

  test('聽的時候檢查更新換了這一集的網址與集數、只留集名：照集名存成新序號', () async {
    addTearDown(MovedChapters.clear);
    // 開書時的目錄：每一集都有集名。
    await ChapterDao(db).replaceByBook(book.bookUrl, [
      BookChapter(
        url: 'https://audio.test/vol',
        title: '第一卷',
        isVolume: true,
        bookUrl: book.bookUrl,
        index: 0,
      ),
      for (final (i, title) in const [
        '第 1 集 開端',
        '第 2 集 風起',
        '第 3 集 雲湧',
      ].indexed)
        BookChapter(
          url: 'https://audio.test/ep${i + 1}',
          title: title,
          bookUrl: book.bookUrl,
          index: i + 1,
        ),
    ]);
    // 接著上次聽到的第 2 集、第 95 秒開書。
    await bookDao.updateProgress(book.bookUrl, 2, '第 2 集 風起', 95000);
    await player.open(book.copyWith());
    // 檢查更新換上新目錄：第 1 集前面多了番外，第 2 集換了網址、只回來
    // 集名（換目錄時沒認出同一集，對應裡沒有它）。
    await ChapterDao(db).replaceByBook(book.bookUrl, [
      BookChapter(
        url: 'https://audio.test/vol',
        title: '第一卷',
        isVolume: true,
        bookUrl: book.bookUrl,
        index: 0,
      ),
      BookChapter(
        url: 'https://audio.test/extra',
        title: '番外',
        bookUrl: book.bookUrl,
        index: 1,
      ),
      for (final (i, title) in const ['第 1 集', '第 2 集', '第 3 集'].indexed)
        BookChapter(
          url: i == 1
              ? 'https://audio.test/v2/ep${i + 1}'
              : 'https://audio.test/ep${i + 1}',
          title: title,
          bookUrl: book.bookUrl,
          index: i + 2,
        ),
    ]);
    // 換目錄時沒認出換了網址的那一集，對應是空的。
    MovedChapters.record(book.bookUrl, const {});
    engine.advance(const Duration(seconds: 30));
    await player.pause();

    final saved = await stored();
    expect(saved.chapterIndex, 3);
    expect(saved.durChapterTitle, '第 2 集 風起');
    expect(saved.charOffset, 30000);
  });

  test('一集播完接著播下一集，最後一集播完停在結尾', () async {
    await player.open(book);
    final opening = engine.nextOpen;
    engine.finish();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(player.chapterIndex, 3);
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
    expect(engine.opened.last.$2, Duration.zero);
    expect(player.playing, isTrue);

    engine.finish();
    await pumpEventQueue();
    expect(player.chapterIndex, 3);
    expect(engine.opened, hasLength(2));
    expect(player.playing, isFalse);

    // 再按播放：從這一集開頭重播。
    await player.play();
    expect(engine.opened.last.$2, Duration.zero);
    expect(player.playing, isTrue);
  });

  test('最後一集播完後拖回去再按播放：從拖到的地方接著播', () async {
    await player.open(book, chapterIndex: 3);
    engine.finish();
    await pumpEventQueue();
    expect(player.phase, AudiobookPhase.ended);

    await player.seek(const Duration(minutes: 5));
    expect(player.phase, AudiobookPhase.paused);
    await player.play();

    expect(engine.opened, hasLength(1));
    expect(engine.position, const Duration(minutes: 5));
    expect(player.playing, isTrue);
  });

  test('最後一集播完後拖回去、引擎還沒拖好就按播放：不從開頭重播', () async {
    await player.open(book, chapterIndex: 3);
    engine.finish();
    await pumpEventQueue();
    engine.seekGate = Completer<void>();
    final seeking = player.seek(const Duration(minutes: 5));
    await pumpEventQueue();
    final playing = player.play();
    engine.seekGate!.complete();
    await seeking;
    await playing;

    expect(engine.opened, hasLength(1));
    expect(engine.position, const Duration(minutes: 5));
    expect(player.playing, isTrue);
  });

  test('換集抓網址時拖動不算數：不把拖到的位置記到新的一集', () async {
    await player.open(book);
    await pumpEventQueue();
    source.gate = Completer<void>();
    final switching = player.playChapter(1);
    await pumpEventQueue();
    player.onSeek(const Duration(minutes: 7));
    await pumpEventQueue();
    source.gate!.complete();
    await switching;
    await pumpEventQueue();

    expect(player.position.value, Duration.zero);
    expect((await stored()).chapterIndex, 1);
    expect((await stored()).charOffset, 0);
  });

  test('付費的集跳過，不問書源；後面都是付費的就停在結尾（ADR 0057）', () async {
    await ChapterDao(db).insertChapters([
      BookChapter(
        url: 'https://audio.test/ep3',
        title: '第 3 集',
        bookUrl: book.bookUrl,
        index: 3,
        isVip: true,
      ),
    ]);
    await player.open(book);
    engine.finish();
    await pumpEventQueue();

    expect(player.chapterIndex, 2);
    expect(engine.opened, hasLength(1));
    expect(player.playing, isFalse);
  });

  test('單集循環播完從頭再播同一集', () async {
    await player.open(book);
    player.cycleMode();
    expect(player.mode, AudiobookPlayMode.singleLoop);
    engine.advance(const Duration(minutes: 20));
    engine.finish();
    await pumpEventQueue();

    expect(player.chapterIndex, 2);
    expect(engine.position, Duration.zero);
    expect(player.playing, isTrue);
  });

  test('單集循環播完、還沒重播前按了暫停：不再出聲', () async {
    await player.open(book);
    player.cycleMode();
    expect(player.mode, AudiobookPlayMode.singleLoop);
    engine.finish();
    await player.pause();
    await pumpEventQueue();

    expect(engine.playing, isFalse);
    expect(player.playing, isFalse);
  });

  test('隨機播放只剩這一集時播完、還沒重播前按了暫停：不再出聲', () async {
    await ChapterDao(db).insertChapters([
      for (final i in [1, 3])
        BookChapter(
          url: 'https://audio.test/ep$i',
          title: '第 $i 集',
          bookUrl: book.bookUrl,
          index: i,
          isVip: true,
        ),
    ]);
    await player.open(book);
    while (player.mode != AudiobookPlayMode.shuffle) {
      player.cycleMode();
    }
    engine.finish();
    await player.pause();
    await pumpEventQueue();

    expect(engine.playing, isFalse);
    expect(player.playing, isFalse);
  });

  test('列表循環在最後一集之後回到第一集，跳過分卷標題', () async {
    await player.open(book, chapterIndex: 3);
    player
      ..cycleMode()
      ..cycleMode()
      ..cycleMode();
    expect(player.mode, AudiobookPlayMode.listLoop);
    engine.finish();
    await pumpEventQueue();

    expect(player.chapterIndex, 1);
  });

  test('上一集停在第一集；分卷標題不當成一集', () async {
    await player.open(book, chapterIndex: 1);
    await player.previous();
    expect(player.chapterIndex, 1);
    await player.next();
    expect(player.chapterIndex, 2);
    await player.previous();
    expect(player.chapterIndex, 1);
  });

  test('倒退與快轉不超出這一集的頭尾', () async {
    await player.open(book, chapterIndex: 1);
    await player.skipBy(-AudiobookPlayer.skipStep);
    expect(engine.position, Duration.zero);
    engine.advance(const Duration(minutes: 19, seconds: 55));
    await player.skipBy(AudiobookPlayer.skipStep);
    expect(engine.position, const Duration(minutes: 20));
  });

  test('先解析好下一集，換集時不再問書源', () async {
    await player.open(book, chapterIndex: 1);
    await waitForRequest(2);
    expect(source.resolved, [
      'https://audio.test/ep1',
      'https://audio.test/ep2',
    ]);

    await player.next();
    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(source.resolved.where((url) => url.endsWith('/ep2')), hasLength(1));
    await waitForRequest(3);
    expect(source.resolved, [
      'https://audio.test/ep1',
      'https://audio.test/ep2',
      'https://audio.test/ep3',
    ]);
  });

  group('下一集預取', () {
    Future<Uri> download(int index) async {
      final chapter = (await db.chapterDao.getByBook(book.bookUrl))[index];
      final file = await BookChapterFiles.save(
        book,
        chapter,
        '.m4a',
        (partial) => partial.writeAsBytes([1, 2, 3]),
      );
      // 途中可能換書源，清理時仍要刪建立的那個檔案。
      addTearDown(file.delete);
      return file.uri;
    }

    for (final play in [false, true]) {
      test('三集都已下載，開書${play ? '就播' : '先暫停'}和換集都不問書源', () async {
        final first = await download(1);
        final second = await download(2);
        await download(3);
        await player.open(book, chapterIndex: 1, play: play);
        await pumpEventQueue();
        expect(engine.opened.single.$1, first);
        expect(source.resolved, isEmpty);
        await player.next();
        await pumpEventQueue();
        expect(engine.opened.last.$1, second);
        expect(source.resolved, isEmpty);
      });
    }

    /// 本集在本機，只有下一集需要向書源查詢。
    Future<Completer<void>> holdNext() async {
      await download(2);
      final gate = source.gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      await player.open(book);
      await waitForRequest(3);
      expect(source.resolved, ['https://audio.test/ep3']);
      source.gate = null;
      return gate;
    }

    test('查到一半按下一集，共用這次查詢與標頭', () async {
      final gate = await holdNext();
      final switching = player.next();
      await waitUntil(() => player.loading, '載入下一集');
      gate.complete();
      await switching;
      expect(source.resolved, ['https://audio.test/ep3']);
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
      expect(engine.lastHeaders, {'Referer': 'https://audio.test/'});
      expect(player.playing, isTrue);
    });

    test('連續選到還在查的同一集，前一次換集作廢但查詢不中斷', () async {
      final gate = await holdNext();
      final first = player.next();
      await waitUntil(() => player.chapterIndex == 3, '載入第三集');
      final second = player.playChapter(3);
      await pumpEventQueue();
      expect(source.audioTokens.single?.isCancelled, isFalse);
      gate.complete();
      await Future.wait([first, second]);
      expect(source.resolved, ['https://audio.test/ep3']);
      expect(engine.opened, hasLength(2));
      expect(player.chapterIndex, 3);
      expect(player.playing, isTrue);
    });

    test('下一集的檔案還在寫入，照常準備線上播放', () async {
      await download(2);
      final chapter = (await db.chapterDao.getByBook(book.bookUrl))[3];
      final file = await BookChapterFiles.save(book, chapter, '.mp3', (
        partial,
      ) async {
        await partial.writeAsBytes([1, 2]);
        await player.open(book);
        await waitForRequest(3);
        expect(source.resolved, ['https://audio.test/ep3']);
      });
      addTearDown(file.delete);
      await player.next();
      expect(engine.opened.last.$1, file.uri);
    });

    test('預取期間下載好了，切集改播本機檔、取消查詢', () async {
      final gate = await holdNext();
      final saved = await download(3);
      await player.next();
      expect(source.audioTokens.single?.isCancelled, isTrue);
      gate.complete();
      await pumpEventQueue();
      expect(engine.opened.last.$1, saved);
      expect(player.request!.url, saved.toString());
    });

    test('本集還沒開好時下一集下載完成，開好就不用查', () async {
      final gate = engine.openGate = Completer<void>();
      final first = engine.nextOpen;
      final opening = player.open(book);
      await first;
      await download(3);
      gate.complete();
      await opening;
      await pumpEventQueue();
      expect(source.resolved, ['https://audio.test/ep2']);
    });

    test('停止時取消預取，遲到的結果不能讓播放器再出聲', () async {
      final gate = await holdNext();
      await player.stop();
      expect(source.audioTokens.single?.isCancelled, isTrue);
      await ReadingFetches.instance.idle().timeout(const Duration(seconds: 1));
      gate.complete();
      await pumpEventQueue();
      expect(player.book, isNull);
      expect(engine.opened, hasLength(1));
      expect(engine.playing, isFalse);
      expect(playback.item, isNull);
    });

    test('換書時取消預取，舊回覆不會蓋掉新書', () async {
      final gate = await holdNext();
      final other = await bookWithOneChapter();
      await player.open(other);
      expect(source.audioTokens.first?.isCancelled, isTrue);
      gate.complete();
      await pumpEventQueue();
      expect(player.book, other);
      expect(player.request!.url, 'https://audio.test/other/ep1.mp3');
      expect(engine.opened, hasLength(2));
    });

    test('下一集還在查就改選別集，只播最後選的那集', () async {
      final gate = await holdNext();
      final switching = player.next();
      await waitUntil(() => player.chapterIndex == 3, '載入第三集');
      await player.playChapter(1);
      expect(source.audioTokens.first?.isCancelled, isTrue);
      gate.complete();
      await switching;
      expect(player.chapterIndex, 1);
      expect(player.request!.url, 'https://audio.test/ep1.mp3');
      expect(engine.opened, hasLength(2));
      expect(player.error, isNull);
    });

    test('換了書源，尚未完成的舊預取作廢', () async {
      final gate = await holdNext();
      await moveSource('https://audio-new.test');
      await player.reloadBookOrigin();
      expect(source.audioTokens.single?.isCancelled, isTrue);
      gate.complete();
      await player.next();
      expect(source.resolvedWith, [
        'https://audio.test',
        'https://audio-new.test',
      ]);
      expect(player.playing, isTrue);
    });

    test('還在查本集時停止，取消查詢也讓背景搜尋繼續', () async {
      final gate = source.gate = Completer<void>();
      final opening = player.open(book);
      await waitUntil(() => source.resolved.isNotEmpty, '開始查詢');
      await player.stop();
      try {
        expect(source.audioTokens.single?.isCancelled, isTrue);
        await ReadingFetches.instance.idle().timeout(
          const Duration(seconds: 1),
        );
      } finally {
        gate.complete();
        await opening;
      }
      expect(player.book, isNull);
      expect(engine.opened, isEmpty);
    });

    test('預取失敗不打斷本集，換集時才重試一次', () async {
      final gate = await holdNext();
      gate.completeError(StateError('預取失敗'));
      await ReadingFetches.instance.idle();
      expect(player.error, isNull);
      expect(player.playing, isTrue);
      await player.next();
      expect(source.resolved, List.filled(2, 'https://audio.test/ep3'));
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
      expect(player.playing, isTrue);
    });

    test('預取網址過期，補抓的網址也打不開就停下', () async {
      final gate = await holdNext();
      gate.complete();
      await ReadingFetches.instance.idle();
      engine.failingOpens.add('https://audio.test/ep3.mp3');
      await player.next();
      expect(source.resolved, List.filled(2, 'https://audio.test/ep3'));
      expect(engine.opened, hasLength(3));
      expect(player.phase, AudiobookPhase.failed);
    });

    test('正文直接給網址時也要理會取消，不再處理舊網址', () async {
      final chapter = BookChapter(url: 'http://127.0.0.1/ep2.mp3');
      final token = CancelToken()..cancel();
      await expectLater(
        AudioUrlResolver.resolve(
          (await sourceDao.getByUrl(book.origin))!,
          book,
          chapter,
          cancelToken: token,
        ),
        throwsA(same(token.cancelError)),
      );
    });
  });

  test('停止後存好進度、交還同步，書不再是正在播', () async {
    await player.open(book);
    engine.advance(const Duration(seconds: 42));
    await player.stop();

    expect(player.book, isNull);
    expect(sync.closed, [book.bookUrl]);
    expect((await stored()).charOffset, 42000);
  });

  test('倍速套用到之後的每一集', () async {
    await player.open(book, chapterIndex: 1);
    await player.setSpeed(1.5);
    await player.next();
    expect(engine.lastSpeed, 1.5);
  });

  test('開書讀目錄、換集抓網址時都算載入中，載好就不是', () async {
    final other = await bookWithoutChapters();
    source.chapterList = Completer();
    final opening = player.open(other);
    await pumpEventQueue();
    expect(player.loading, isTrue);
    expect(player.playing, isFalse);
    source.chapterList!.complete(sevenEpisodes(other));
    await opening;
    await pumpEventQueue();
    expect(player.loading, isFalse);
    expect(player.playing, isTrue);

    // 換到沒預先解析的那一集，抓網址要等書源。
    source.gate = Completer<void>();
    final switching = player.playChapter(1);
    await pumpEventQueue();
    expect(player.loading, isTrue);
    expect(player.playing, isFalse);
    source.gate!.complete();
    await switching;
    expect(player.loading, isFalse);
    expect(player.playing, isTrue);
  });

  test('緩衝時播放鍵轉圈、系統播放資訊寫等資料，不算出聲', () async {
    await player.open(book);
    expect(playback.buffering, isFalse);

    engine.buffer(true);
    expect(player.loading, isTrue);
    expect(player.playing, isTrue);
    expect(playback.buffering, isTrue);
    expect(playback.playing, isTrue);

    engine.buffer(false);
    expect(player.loading, isFalse);
    expect(playback.buffering, isFalse);
  });

  test('換集抓網址時，系統播放資訊停在上一集、播著但在等資料；載好換成新的一集', () async {
    await player.open(book);
    await pumpEventQueue();
    source.gate = Completer<void>();
    final switching = player.playChapter(1);
    await pumpEventQueue();
    expect(playback.item?.title, '第 2 集');
    expect(playback.playing, isTrue);
    expect(playback.buffering, isTrue);

    source.gate!.complete();
    await switching;
    expect(playback.item?.title, '第 1 集');
    expect(playback.playing, isTrue);
    expect(playback.buffering, isFalse);
  });

  test('最後一集播完、換集失敗時，系統播放資訊是暫停', () async {
    await player.open(book, chapterIndex: 3);
    engine.finish();
    await pumpEventQueue();
    expect(playback.item?.title, '第 3 集');
    expect(playback.playing, isFalse);

    source.failing.add('https://audio.test/ep1');
    await player.playChapter(1);
    expect(player.error, isNotNull);
    expect(playback.playing, isFalse);
  });

  test('抓網址時引擎送來上一集的錯：不算這一集的，照樣載好播', () async {
    await player.open(book);
    await pumpEventQueue();
    source.gate = Completer<void>();
    final switching = player.playChapter(1);
    await pumpEventQueue();
    engine.fail(StateError('斷線'));
    expect(player.error, isNull);
    source.gate!.complete();
    await switching;

    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
    expect(player.playing, isTrue);
    expect(player.error, isNull);
  });

  test('回到前景時暫停中：另一台聽到別集，先問，按了才跳過去停著、記成同步過', () async {
    await player.open(book);
    await player.pause();
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    sync.pulled = cloudAt(3, 1000);
    await backToForeground();
    await pumpEventQueue();

    expect(suggestions, hasLength(1));
    expect(suggestions.single.message, '另一台聽到：第 3 集', reason: '寫雲端那一筆要跳去的那一集');
    expect(player.chapterIndex, 2, reason: '正文已經在畫面上，先問');
    expect(sync.commits, 0);

    final opening = engine.nextOpen;
    await suggestions.single.jump();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(player.chapterIndex, 3);
    expect(player.position.value, const Duration(milliseconds: 1000));
    expect(engine.opened.last.$2, const Duration(milliseconds: 1000));
    expect(player.playing, isFalse);
    expect(engine.playing, isFalse);
    expect(sync.commits, 1);
  });

  test('回到前景時暫停中：另一台在同一集只差 3 秒，問了按了才跳到那一毫秒', () async {
    await player.open(book);
    await player.pause();
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    sync.pulled = cloudAt(2, 98000);
    await backToForeground();
    await pumpEventQueue();

    expect(suggestions, hasLength(1));
    expect(engine.opened.last.$2, const Duration(milliseconds: 95000));

    final opening = engine.nextOpen;
    await suggestions.single.jump();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(engine.opened.last.$2, const Duration(milliseconds: 98000));
    expect(player.position.value, const Duration(milliseconds: 98000));
    expect(sync.commits, 1);
  });

  test('回到前景時暫停中：位置完全一樣不重載、不出提示，照樣記成同步過', () async {
    await player.open(book);
    await player.pause();
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    final opens = engine.opened.length;
    sync.pulled = cloudAt(2, 95000);
    await backToForeground();
    await pumpEventQueue();

    expect(suggestions, isEmpty);
    expect(engine.opened.length, opens);
    expect(sync.commits, 1);
  });

  test('接過另一台的進度後，位置移動的時間不比那一筆早', () async {
    await player.open(book);
    await player.pause();
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    final ahead = DateTime.now().millisecondsSinceEpoch + 3600000;
    sync.pulled = cloudAt(3, 1000, time: ahead);
    await backToForeground();
    await pumpEventQueue();

    final opening = engine.nextOpen;
    await suggestions.single.jump();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(sync.commits, 1);
    expect((await stored()).progressTime, ahead);
    expect(player.book!.progressTime, ahead);
  });

  test('回到前景接進度時那一集播不出來：不記成同步過', () async {
    await player.open(book);
    await player.pause();
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    engine.failingOpens.add('https://audio.test/ep3.mp3');
    sync.pulled = cloudAt(3, 1000);
    await backToForeground();
    await pumpEventQueue();

    final opening = engine.nextOpen;
    await suggestions.single.jump();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(player.phase, AudiobookPhase.failed);
    expect(player.chapterIndex, 3, reason: '換到那一集才發現播不出來');
    expect(sync.commits, 0);
  });

  test('接著上次聽的地方開書時抓雲端進度：等得到就從另一台聽到的地方開', () async {
    sync.pulled = PulledProgress(
      const SyncedProgress(
        chapterIndex: 3,
        charOffset: 1000,
        chapterTitle: '第 3 集',
        time: 1,
      ),
      (_) async => sync.commits++,
      applyStored: () async {
        await bookDao.applySyncedProgress(
          book.bookUrl,
          chapterIndex: 3,
          chapterTitle: '第 3 集',
          charOffset: 1000,
          time: 1,
        );
        return ProgressSync.recordOf(await stored());
      },
    );
    await player.open(book);
    await pumpEventQueue();

    expect(sync.opened, [book.bookUrl]);
    expect(sync.pulls, 1);
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep3.mp3');
    expect(engine.opened.single.$2, const Duration(milliseconds: 1000));
    expect(sync.commits, 1);
  });

  test('從目錄點某一集開書：不抓雲端進度', () async {
    await player.open(book, chapterIndex: 1);
    expect(sync.pulls, 0);
  });

  test('播放器頁一打開就先抓雲端進度，開書時沿用同一次', () async {
    final gate = Completer<void>();
    sync.pullGate = gate;
    player.prefetchProgress(book);
    expect(sync.pulls, 1, reason: '點書當下就開始抓，不等換頁動畫');

    final opening = player.open(book);
    await pumpEventQueue();
    expect(sync.pulls, 1, reason: '開書沿用同一次抓取，不再另發');

    gate.complete();
    await opening;
    await pumpEventQueue();
  });

  test('開書時雲端進度晚到：先照這台的位置播，先問，按了才換過去、照樣播著', () async {
    final gate = Completer<void>();
    sync
      ..pullGate = gate
      ..pulled = cloudAt(3, 1000);
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    await player.open(book);
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(player.playing, isTrue);

    gate.complete();
    await pumpEventQueue();

    expect(suggestions, hasLength(1));
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(sync.commits, 0);

    final opening = engine.nextOpen;
    await suggestions.single.jump();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
    expect(engine.opened.last.$2, const Duration(milliseconds: 1000));
    expect(player.playing, isTrue);
    expect(sync.commits, 1);
  });

  test('提示出現之後按過暫停，再按「跳過去」不換集、不記成同步過', () async {
    final gate = Completer<void>();
    sync
      ..pullGate = gate
      ..pulled = cloudAt(3, 1000);
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    await player.open(book);
    gate.complete();
    await pumpEventQueue();
    expect(suggestions, hasLength(1));

    await player.pause();
    final opened = engine.opened.length;
    await suggestions.single.jump();
    await pumpEventQueue();

    expect(engine.opened, hasLength(opened), reason: '讀者按過別的，照讀者的');
    expect(player.chapterIndex, isNot(3));
    expect(sync.commits, 0);
  });

  test('開書時雲端進度晚到、這台播著已經過了那裡：不出提示、不倒回去', () async {
    final gate = Completer<void>();
    sync
      ..pullGate = gate
      ..pulled = cloudAt(1, 1000);
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    await player.open(book);
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(player.playing, isTrue);

    gate.complete();
    await pumpEventQueue();

    expect(suggestions, isEmpty);
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(sync.commits, 0);
  });

  test('開書時雲端進度晚到、這之前按過暫停：不出提示，照這台的', () async {
    final gate = Completer<void>();
    sync
      ..pullGate = gate
      ..pulled = cloudAt(3, 1000);
    final suggestions = <AudiobookProgressSuggestion>[];
    final subscription = player.progressSuggestions.listen(suggestions.add);
    addTearDown(subscription.cancel);
    await player.open(book);
    await player.pause();
    gate.complete();
    await pumpEventQueue();

    expect(suggestions, isEmpty);
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(sync.commits, 0);
  });

  test('播放器頁沒開著：回到前景抓到較新的進度照原本直接換過去，不提示', () async {
    await player.open(book);
    await player.pause();
    sync.pulled = cloudAt(3, 1000);
    final opening = engine.nextOpen;
    await backToForeground();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(player.chapterIndex, 3);
    expect(player.position.value, const Duration(milliseconds: 1000));
    expect(player.playing, isFalse);
    expect(sync.commits, 1);
  });

  test('開書時雲端進度晚到、播放器頁沒開著：照原本直接換過去、照樣播著', () async {
    final gate = Completer<void>();
    sync
      ..pullGate = gate
      ..pulled = cloudAt(3, 1000);
    await player.open(book);
    expect(engine.opened.single.$1.toString(), 'https://audio.test/ep2.mp3');
    expect(player.playing, isTrue);

    final opening = engine.nextOpen;
    gate.complete();
    await opening.timeout(const Duration(seconds: 5));
    await pumpEventQueue();

    expect(engine.opened.last.$1.toString(), 'https://audio.test/ep3.mp3');
    expect(engine.opened.last.$2, const Duration(milliseconds: 1000));
    expect(player.playing, isTrue);
    expect(sync.commits, 1);
  });

  test('播著時每 60 秒送一次進度，暫停時存好馬上送', () async {
    var now = DateTime(2026, 11, 26, 20);
    final timed = AudiobookPlayer(
      engine: () => engine,
      bookDao: bookDao,
      chapterDao: ChapterDao(db),
      sourceDao: BookSourceDao(db),
      sourceService: source,
      sync: sync,
      playback: playback,
      audioFocus: focus,
      random: Random(1),
      now: () => now,
    );
    addTearDown(timed.dispose);
    await timed.open(book);
    await pumpEventQueue();
    final before = sync.progressFirstRequests;
    expect(sync.hideUploaders, contains(timed));

    for (var second = 5; second <= 125; second += 5) {
      now = now.add(const Duration(seconds: 5));
      engine.advance(Duration(milliseconds: 95000 + second * 1000));
      await pumpEventQueue();
    }
    expect(sync.progressFirstRequests - before, 2, reason: '60 秒、120 秒各一次');

    await timed.pause();
    expect(sync.progressFirstRequests - before, 3);

    await timed.stop();
    expect(sync.hideUploaders, isNot(contains(timed)));
  });

  test('回到前景接進度的途中按播放重載失敗的那一集：照按的播，不接另一台', () async {
    await player.open(book);
    engine.fail(StateError('斷線'));
    await pumpEventQueue();
    expect(player.phase, AudiobookPhase.failed);

    sync
      ..pulled = cloudAt(3, 1000)
      ..pullGate = Completer<void>();
    await backToForeground();
    await pumpEventQueue();

    // 重載要等書源給網址；這段時間另一台的進度回來了。
    source.gate = Completer<void>();
    final reloading = player.play();
    await pumpEventQueue();
    sync.pullGate!.complete();
    await pumpEventQueue();
    source.gate!.complete();
    await reloading;
    await pumpEventQueue();

    expect(player.chapterIndex, 2);
    expect(player.playing, isTrue);
    expect(sync.commits, 0);
  });

  test('回到前景接進度的途中按播放、還在等系統接手：照按的播，不接另一台', () async {
    await player.open(book);
    await player.pause();
    sync
      ..pulled = cloudAt(3, 1000)
      ..pullGate = Completer<void>();
    await backToForeground();
    await pumpEventQueue();

    playback.startGate = Completer<void>();
    final playing = player.play();
    await pumpEventQueue();
    sync.pullGate!.complete();
    await pumpEventQueue();
    playback.startGate!.complete();
    await playing;
    await pumpEventQueue();

    expect(player.chapterIndex, 2);
    expect(player.playing, isTrue);
    expect(sync.commits, 0);
  });

  test('系統一直不建好播放工作階段：等一下就照樣出聲', () async {
    playback.startGate = Completer<void>();

    // 收下最多等多久的那個計時器，由測試讓它到期，不真的等。
    void Function()? expire;
    runZoned(
      () => unawaited(player.open(book, chapterIndex: 2)),
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, duration, callback) {
          if (duration != SystemPlayback.launchWait) {
            return parent.createTimer(zone, duration, callback);
          }
          expire = callback;
          return parent.createTimer(zone, duration, () {});
        },
      ),
    );
    for (var i = 0; i < 100 && expire == null; i++) {
      await pumpEventQueue();
    }
    expect(expire, isNotNull);
    expect(engine.playing, isFalse, reason: '還在等系統');
    expire!();
    await pumpEventQueue();

    expect(engine.playing, isTrue);
    expect(player.playing, isTrue);
  });

  group('系統播放資訊', () {
    test('開始播就接手：原本在播的暫停，交出集名、副標、總長與五顆按鈕', () async {
      final other = OtherPlaybackOwner();
      playback.show(
        other,
        item: const NowPlaying(
          id: 'tts',
          title: '第一章',
          bookName: '小說',
          author: '',
        ),
        playing: true,
        controls: const {},
      );

      await player.open(book, chapterIndex: 2);

      expect(other.pauses, 1);
      expect(playback.item?.title, '第 2 集');
      expect(playback.item?.subtitle, '${book.name} · ${book.author}');
      expect(playback.item?.duration, const Duration(minutes: 20));
      // 沒有封面時通知畫有聲書的預設封面。
      expect(playback.item?.kind, BookSourceKind.audio);
      expect(playback.playing, isTrue);
      expect(playback.controls, {
        PlaybackControl.skipToPrevious,
        PlaybackControl.rewind,
        PlaybackControl.fastForward,
        PlaybackControl.skipToNext,
        PlaybackControl.seek,
      });
    });

    test('第一集沒有上一集，最後一集沒有下一集（列表循環才有）', () async {
      await player.open(book, chapterIndex: 1);
      expect(
        playback.controls,
        isNot(contains(PlaybackControl.skipToPrevious)),
      );

      await player.playChapter(3);
      expect(playback.controls, isNot(contains(PlaybackControl.skipToNext)));

      while (player.mode != AudiobookPlayMode.listLoop) {
        player.cycleMode();
      }
      expect(playback.controls, contains(PlaybackControl.skipToNext));
    });

    test('系統的倒退、快轉與拖動照播放器的跳法，暫停時交出停的位置', () async {
      await player.open(book, chapterIndex: 1);
      engine.advance(const Duration(minutes: 1));

      player.onRewind();
      await pumpEventQueue();
      expect(engine.position, const Duration(seconds: 50));
      player.onFastForward();
      await pumpEventQueue();
      expect(engine.position, const Duration(minutes: 1));
      player.onSeek(const Duration(minutes: 5));
      await pumpEventQueue();
      expect(engine.position, const Duration(minutes: 5));

      player.onPause();
      await pumpEventQueue();
      expect(playback.playing, isFalse);
      expect(playback.position, const Duration(minutes: 5));
    });

    test('停止就收掉系統播放資訊', () async {
      await player.open(book);
      player.onStop();
      await pumpEventQueue();
      expect(player.book, isNull);
      expect(playback.item, isNull);
    });
  });

  group('停久了再播', () {
    const stopped = Duration(minutes: 5);
    const rewound = Duration(minutes: 4, seconds: 50);
    late DateTime clock;

    AudiobookPlayer newPlayer() => AudiobookPlayer(
      engine: () => engine,
      bookDao: bookDao,
      chapterDao: ChapterDao(db),
      sourceDao: sourceDao,
      sourceService: source,
      sync: sync,
      playback: playback,
      audioFocus: focus,
      now: () => clock,
    );

    setUp(() {
      clock = DateTime(2026, 12, 1, 22);
      player.dispose();
      player = newPlayer();
    });

    /// 開書聽到 [at] 之後暫停。
    Future<void> listenTo([Duration at = stopped]) async {
      await player.open(book);
      engine.advance(at);
      await player.pause();
    }

    /// 關掉 App，過了 [away] 再開 App，還沒開書。
    Future<void> restartAfter(Duration away) async {
      await player.stop();
      await pumpEventQueue();
      player.dispose();
      engine = FakeAudioEngine();
      clock = clock.add(away);
      player = newPlayer();
    }

    /// 關掉 App，過了 [away] 再開同一本。
    Future<void> reopenAfter(Duration away) async {
      await restartAfter(away);
      await player.open(await stored());
      await pumpEventQueue();
    }

    /// 正從前 10 秒重聽。那一段不算新進度：存的還是 [before]，重聽到一半
    /// 暫停也是；聽過原本停的地方才往前記。
    Future<void> expectReplaying(Book before) async {
      expect(engine.playing, isTrue);
      expect(engine.position, rewound);
      expect(player.position.value, rewound);

      engine.advance(rewound + const Duration(seconds: 5));
      await player.pause();
      await pumpEventQueue();
      final replaying = await stored();
      expect(replaying.charOffset, stopped.inMilliseconds);
      expect(replaying.progressTime, before.progressTime);

      await player.play();
      engine.advance(stopped + const Duration(seconds: 1));
      await player.pause();
      await pumpEventQueue();
      expect(
        (await stored()).charOffset,
        (stopped + const Duration(seconds: 1)).inMilliseconds,
      );
    }

    test('剛好 10 分鐘不退，超過才退 10 秒', () async {
      await listenTo();
      clock = clock.add(AudiobookPlayer.rewindAfter);
      await player.play();
      expect(engine.playing, isTrue);
      expect(engine.position, stopped);

      await player.pause();
      clock = clock.add(const Duration(milliseconds: 1));
      await player.play();
      expect(engine.playing, isTrue);
      expect(engine.position, rewound);
      expect(player.position.value, rewound);
    });

    test('隔天重開：從停的地方前 10 秒開始播', () async {
      await listenTo();
      await reopenAfter(const Duration(days: 1));

      expect(engine.opened.single.$2, rewound);
      expect(engine.playing, isTrue);
      expect(player.position.value, rewound);
    });

    test('重開但沒超過 10 分鐘：從停的地方接著播', () async {
      await listenTo();
      await reopenAfter(const Duration(minutes: 9));

      expect(engine.opened.single.$2, stopped);
    });

    test('隔天從桌面捷徑打開：停在原處，按播放才退 10 秒，不算新進度', () async {
      await listenTo();
      await restartAfter(const Duration(days: 1));
      final before = await stored();
      await player.open(await stored(), play: false);
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.paused);
      expect(player.position.value, stopped);
      expect((await stored()).toJson(), before.toJson());

      await player.play();
      await expectReplaying(before);
    });

    test('隔天從桌面捷徑打開，載入途中就按播放：一樣退 10 秒，不算新進度', () async {
      await listenTo();
      await restartAfter(const Duration(days: 1));
      final before = await stored();
      engine.openGate = Completer<void>();
      final loading = engine.nextOpen;
      final opened = player.open(await stored(), play: false);
      await loading;
      await player.play();
      expect(engine.playing, isFalse);
      engine.openGate!.complete();
      await opened;
      await pumpEventQueue();
      await expectReplaying(before);
    });

    test('停在這一集開頭 10 秒內：從這一集開頭播，不回上一集', () async {
      await listenTo(const Duration(seconds: 7));
      clock = clock.add(const Duration(hours: 1));
      await player.play();

      expect(player.chapterIndex, 2);
      expect(engine.position, Duration.zero);
    });

    test('使用者自己拖過進度：不退，重開後也不退', () async {
      await listenTo();
      const dragged = Duration(minutes: 8);
      await player.seek(dragged);
      clock = clock.add(const Duration(hours: 1));
      await player.play();
      expect(engine.position, dragged);

      await player.pause();
      await reopenAfter(const Duration(days: 1));
      expect(engine.opened.single.$2, dragged);
    });

    test('關著的時候進度換成別台的：不退', () async {
      await listenTo();
      await player.stop();
      await bookDao.applySyncedProgress(
        book.bookUrl,
        chapterIndex: 2,
        chapterTitle: '第 2 集',
        charOffset: const Duration(minutes: 9).inMilliseconds,
        time: clock.millisecondsSinceEpoch,
      );
      await reopenAfter(const Duration(days: 1));

      expect(engine.opened.single.$2, const Duration(minutes: 9));
    });

    test('別台做的備份還原到這台：停的時間是別台的，不退', () async {
      await listenTo();
      await player.stop();
      // 別台的備份：書連同錨點一起帶過來，只屬於那台的設定不帶。
      final backup = Book.fromJson((await stored()).toJson());
      final prefs = await SharedPreferences.getInstance();
      for (final key in BackupService.deviceOnlyKeys) {
        await prefs.remove(key);
      }
      final toc = await ChapterDao(db).getByBook(book.bookUrl);
      await bookDao.deleteByUrl(book.bookUrl);
      await bookDao.importBook(backup, keepShelfBook: false, toc: toc);
      await reopenAfter(const Duration(days: 1));

      expect(engine.opened.single.$2, stopped);
    });

    test('開著時跳到別台聽到的地方：之後再播不退', () async {
      await listenTo();
      sync.pulled = PulledProgress(
        const SyncedProgress(
          chapterIndex: 3,
          charOffset: 60000,
          chapterTitle: '第 3 集',
          time: 5,
        ),
        (_) async {},
      );
      TestWidgetsFlutterBinding.instance
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      final jumped = engine.nextOpen;
      TestWidgetsFlutterBinding.instance
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await jumped;
      await pumpEventQueue();
      expect(player.chapterIndex, 3);

      clock = clock.add(const Duration(hours: 1));
      await player.play();
      expect(engine.position, const Duration(minutes: 1));
    });

    test('來電或焦點被拿走，結束後自己接回去：多久都不退', () async {
      await player.open(book);
      engine.advance(stopped);
      // 引擎（just_audio）自己停、自己接，不經過播放鍵。
      await engine.pause();
      expect(player.phase, AudiobookPhase.paused);
      clock = clock.add(const Duration(minutes: 30));
      await engine.play();

      expect(player.playing, isTrue);
      expect(engine.position, stopped);
    });

    test('通話中按播放沒出聲：不退；真的播了才退，只退一次', () async {
      await listenTo();
      clock = clock.add(const Duration(hours: 1));
      focusSession.interruptionEvents.add(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await pumpEventQueue();
      await player.play();
      await player.play();
      expect(engine.playing, isFalse);
      expect(player.position.value, stopped);

      focusSession.interruptionEvents.add(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await pumpEventQueue();
      await player.play();
      expect(engine.position, rewound);
      await player.pause();
      await player.play();
      expect(engine.position, rewound);
    });

    test('載入中又按播放：只退一次', () async {
      await listenTo();
      await player.stop();
      clock = clock.add(const Duration(days: 1));
      final gate = engine.openGate = Completer<void>();
      final loading = engine.nextOpen;
      final opening = player.open(await stored());
      await loading;
      await player.play();
      await player.play();
      gate.complete();
      await opening;

      expect(engine.opened.last.$2, rewound);
      expect(player.position.value, rewound);
      expect(engine.playing, isTrue);
    });

    test('換到別集：從頭播，不受上一集停多久影響', () async {
      await listenTo();
      clock = clock.add(const Duration(hours: 1));
      await player.next();

      expect(player.chapterIndex, 3);
      expect(engine.opened.last.$2, Duration.zero);
    });

    test('時鐘被調回過去：不退', () async {
      await listenTo();
      clock = clock.subtract(const Duration(days: 1));
      await player.play();

      expect(engine.position, stopped);
    });

    test('倒退的途中按了暫停：不出聲', () async {
      await listenTo();
      clock = clock.add(const Duration(hours: 1));
      final gate = engine.seekGate = Completer<void>();
      final playing = player.play();
      await pumpEventQueue();
      await player.pause();
      gate.complete();
      await playing;

      expect(engine.playing, isFalse);
      expect(player.phase, AudiobookPhase.paused);
    });

    test('倒退後立即退出：存下與要同步的都還是停的地方，移動時間不變', () async {
      await listenTo();
      final before = await stored();
      await reopenAfter(const Duration(days: 1));
      engine.advance(rewound + const Duration(seconds: 3));
      await player.stop();

      final after = await stored();
      expect(after.charOffset, stopped.inMilliseconds);
      expect(after.progressTime, before.progressTime);
      expect(
        ProgressSync.fingerprintOf(ProgressSync.recordOf(after)),
        ProgressSync.fingerprintOf(ProgressSync.recordOf(before)),
      );

      // 這次才剛停：馬上再開不再退；隔天再開是另一次停止，照樣退。
      await reopenAfter(const Duration(minutes: 1));
      expect(engine.opened.single.$2, stopped);
      await reopenAfter(const Duration(days: 1));
      expect(engine.opened.single.$2, rewound);
    });

    test('聽過原本停的地方之後，照常存新的進度', () async {
      await listenTo();
      await reopenAfter(const Duration(days: 1));
      const later = Duration(minutes: 5, seconds: 2);
      engine.advance(later);
      await player.pause();

      expect((await stored()).charOffset, later.inMilliseconds);
    });

    test('重聽途中自己再倒退：照拖到的地方存', () async {
      await listenTo();
      await reopenAfter(const Duration(days: 1));
      await player.skipBy(-AudiobookPlayer.skipStep);

      const at = Duration(minutes: 4, seconds: 40);
      expect((await stored()).charOffset, at.inMilliseconds);
    });

    test('重聽途中出錯，按播放重載：進度仍是停的地方', () async {
      await listenTo();
      await reopenAfter(const Duration(days: 1));
      engine
        ..advance(rewound + const Duration(seconds: 3))
        ..fail(StateError('斷線'));
      await player.play();
      await pumpEventQueue();

      expect(engine.opened.last.$2, stopped);
      expect((await stored()).charOffset, stopped.inMilliseconds);
    });

    test('重聽途中別台的進度晚到、還在停的地方之前：不換過去', () async {
      await listenTo();
      await player.stop();
      clock = clock.add(const Duration(days: 1));
      sync
        ..pulled = PulledProgress(
          SyncedProgress(
            chapterIndex: 2,
            charOffset: (stopped - const Duration(seconds: 4)).inMilliseconds,
            chapterTitle: '第 2 集',
            time: 5,
          ),
          (_) async => sync.commits++,
        )
        ..pullGate = Completer<void>();
      await player.open(await stored());
      expect(player.position.value, rewound);
      final opens = engine.opened.length;
      sync.pullGate!.complete();
      await pumpEventQueue();

      expect(engine.opened, hasLength(opens));
      expect(sync.commits, 0);
      expect(player.position.value, rewound);
    });
  });

  group('倍速記住上次的', () {
    AudiobookPlayer newPlayer() => AudiobookPlayer(
      engine: () => engine,
      bookDao: bookDao,
      chapterDao: ChapterDao(db),
      sourceDao: sourceDao,
      sourceService: source,
      sync: sync,
      playback: playback,
      audioFocus: focus,
    );

    /// 偏好裡存著 [saved] 時重開 App。
    Future<void> restart([double? saved]) async {
      if (saved != null) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setDouble(PreferKey.audiobookSpeed, saved);
      }
      player.dispose();
      engine = FakeAudioEngine();
      player = newPlayer();
      await pumpEventQueue();
    }

    test('重開 App 後照上次選的播，畫面上的數字一致', () async {
      expect(player.speed, 1);
      await player.setSpeed(1.5);
      await restart();

      expect(player.speed, 1.5);
      await player.open(book);
      expect(engine.lastSpeed, 1.5);
    });

    test('存的值超出範圍：照範圍的頭尾', () async {
      await restart(9);
      expect(player.speed, AudiobookPlayer.maxSpeed);
      await restart(0.1);
      expect(player.speed, AudiobookPlayer.minSpeed);
    });

    test('同步帶來另一台選的倍速：正在播的馬上換', () async {
      expect(SettingsSync.keys, contains(PreferKey.audiobookSpeed));
      await player.open(book);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(PreferKey.audiobookSpeed, 2);
      SettingsSync.applied.value++;
      await pumpEventQueue();

      expect(player.speed, 2);
      expect(engine.lastSpeed, 2);
    });
  });

  group('失敗、中斷與重按', () {
    /// 等到 [done]：載入要讀檔案系統，花的時間不固定。
    Future<void> until(bool Function() done) async {
      final clock = Stopwatch()..start();
      while (!done() && clock.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    }

    test('換到抓不到的一集後，引擎還裝著上一集：它回報的位置不算這一集的，重試從這一集開頭播', () async {
      await player.open(book);
      await pumpEventQueue();
      engine.advance(const Duration(minutes: 10));
      source.failing.add('https://audio.test/ep1');
      await player.playChapter(1);
      expect(player.phase, AudiobookPhase.failed);

      // 上一集停著，緩衝好的長度變了，引擎照樣回報上一集停的位置。
      engine.advance(const Duration(minutes: 10));
      expect(player.position.value, Duration.zero);

      source.failing.clear();
      await player.play();
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
      expect(engine.opened.last.$2, Duration.zero);
    });

    test('換到抓不到的一集後，上一集晚到的錯不蓋掉這一集的原因', () async {
      await player.open(book);
      await pumpEventQueue();
      source.failing.add('https://audio.test/ep1');
      await player.playChapter(1);
      final reason = player.error;
      expect(reason, isNotNull);

      engine.fail(const FormatException('上一集的錯'));
      expect(player.error, reason);
    });

    test('上一集還在等資料時換到抓不到的一集：播放鍵不再轉圈', () async {
      await player.open(book);
      await pumpEventQueue();
      engine.buffer(true);
      source.failing.add('https://audio.test/ep1');
      await player.playChapter(1);

      expect(player.phase, AudiobookPhase.failed);
      expect(player.loading, isFalse);
    });

    test('通話中換集、載入途中通話結束：引擎接回去的上一集不出聲，載好播選的那一集', () async {
      await player.open(book);
      await pumpEventQueue();
      // 引擎（just_audio）被來電打斷時自己停、結束時自己接。
      await engine.pause();
      source.gate = Completer<void>();
      final switching = player.playChapter(1);
      await pumpEventQueue();
      expect(player.phase, AudiobookPhase.loading);
      await engine.play();
      await pumpEventQueue();
      expect(engine.playing, isFalse);

      source.gate!.complete();
      await switching;
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
      expect(player.playing, isTrue);
    });

    test('通話中換到抓不到的一集：通話結束後，引擎接回去的上一集不出聲', () async {
      await player.open(book);
      await pumpEventQueue();
      await engine.pause();
      source.failing.add('https://audio.test/ep1');
      await player.playChapter(1);
      expect(player.phase, AudiobookPhase.failed);

      await engine.play();
      await pumpEventQueue();
      expect(engine.playing, isFalse);
      expect(player.phase, AudiobookPhase.failed);
    });

    test('選集等存進度時上一集出錯：選的那一集照樣載好播', () async {
      final gated = _GatedBookDao(db);
      final own = gatedPicker(gated);
      await own.open(book);
      await pumpEventQueue();
      final gate = Completer<void>();
      gated.gates.add(gate);
      final switching = own.playChapter(1);
      await pumpEventQueue();
      engine.fail(StateError('斷線'));
      gate.complete();
      await switching;

      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
      expect(own.playing, isTrue);
      expect(own.error, isNull);
    });

    for (final (name, stopAt) in <(String, Future<void> Function())>[
      ('這一集播不出來', () async => engine.fail(StateError('斷線'))),
      ('播完', () async => engine.finish()),
    ]) {
      test('$name時選了別集、等存進度時又按播放：播選的那一集，之後播完照樣接下一集', () async {
        final gated = _GatedBookDao(db);
        final own = gatedPicker(gated);
        await own.open(book, chapterIndex: 3);
        await pumpEventQueue();
        await stopAt();
        await pumpEventQueue();
        final gate = Completer<void>();
        gated.gates.add(gate);
        final switching = own.playChapter(1);
        await pumpEventQueue();
        final playing = own.play();
        await pumpEventQueue();
        gate.complete();
        await switching;
        await playing;
        await pumpEventQueue();
        expect(own.chapterIndex, 1);
        expect(own.playing, isTrue);

        final next = engine.nextOpen;
        engine.finish();
        await next.timeout(const Duration(seconds: 5));
        await pumpEventQueue();
        expect(own.chapterIndex, 2);
      });
    }

    test('暫停中選了別集、等存進度時又按播放：上一集不出聲', () async {
      final gated = _GatedBookDao(db);
      final own = gatedPicker(gated);
      await own.open(book);
      await own.pause();
      await pumpEventQueue();
      final gate = Completer<void>();
      gated.gates.add(gate);
      final switching = own.playChapter(1);
      await pumpEventQueue();
      await own.play();
      await pumpEventQueue();
      expect(engine.playing, isFalse);
      gate.complete();
      await switching;
      expect(engine.opened.last.$1.toString(), 'https://audio.test/ep1.mp3');
      expect(own.playing, isTrue);
    });

    for (final (name, act) in <(String, Future<void> Function())>[
      ('一集播完', () async => engine.finish()),
      ('按了下一集', () => player.next()),
      ('按了播放', () => player.play()),
    ]) {
      test('停止還在收尾時$name：停止算數，不再出聲', () async {
        await player.open(book);
        await pumpEventQueue();
        if (name == '按了播放') await player.pause();
        final stopGate = engine.stopGate = Completer<void>();
        final stopped = player.stop();
        await pumpEventQueue();
        unawaited(act());
        await pumpEventQueue();
        stopGate.complete();
        await stopped;
        await pumpEventQueue();
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(player.book, isNull);
        expect(player.phase, AudiobookPhase.idle);
        expect(engine.playing, isFalse);
        expect(engine.opened, hasLength(1));
      });
    }

    test('停止還在收尾時又開同一本：照樣開好接著播', () async {
      await player.open(book);
      await pumpEventQueue();
      final stopGate = engine.stopGate = Completer<void>();
      final stopped = player.stop();
      await pumpEventQueue();
      final opening = player.open(book);
      await pumpEventQueue();
      stopGate.complete();
      await stopped;
      await opening;

      expect(player.isCurrent(book), isTrue);
      expect(player.playing, isTrue);
    });

    test('停止還沒停妥就開別本：先按的停止晚完成，不把後開的那本收掉', () async {
      final other = await bookWithoutChapters();
      source.chapterList = Completer();
      await player.open(book);
      await pumpEventQueue();
      // 引擎停過一次，第二次停立刻回來，比第一次先完成。
      final stopGate = engine.stopGate = Completer<void>();
      final stopped = player.stop();
      await pumpEventQueue();
      engine.stopGate = null;
      final opening = player.open(other);
      await pumpEventQueue();
      stopGate.complete();
      await stopped;
      await pumpEventQueue();
      source.chapterList!.complete(sevenEpisodes(other));
      await opening;

      expect(player.book?.bookUrl, other.bookUrl);
      expect(player.playing, isTrue);
    });

    test('開書還在抓目錄時從目錄點了某一集：開好播點的那一集', () async {
      final other = await bookWithoutChapters();
      source.chapterList = Completer();
      final opening = player.open(other, play: false);
      await pumpEventQueue();
      await player.open(other, chapterIndex: 2);
      source.chapterList!.complete(sevenEpisodes(other));
      await opening;

      expect(
        engine.opened.single.$1.toString(),
        'https://audio.test/b2/ep2.mp3',
      );
      expect(player.playing, isTrue);
    });

    test('從目錄點某一集開書沒開成，按播放鍵重試：播點的那一集', () async {
      final other = await bookWithoutChapters();
      source.chapterList = Completer()..complete(null);
      await player.open(other, chapterIndex: 2);
      expect(player.phase, AudiobookPhase.openFailed);
      source.chapterList = Completer()..complete(sevenEpisodes(other));
      await player.play();

      expect(
        engine.opened.single.$1.toString(),
        'https://audio.test/b2/ep2.mp3',
      );
    });

    test('預先解析好的網址過期了：重新向書源要一次，照樣接著播下一集', () async {
      await player.open(book);
      await waitForRequest(3);
      expect(source.resolved.last, 'https://audio.test/ep3');
      final asked = source.resolved.length;
      engine.failNextOpen = true;
      engine.finish();
      await until(() => engine.opened.length == 3);
      await pumpEventQueue();

      expect(source.resolved.skip(asked), contains('https://audio.test/ep3'));
      expect(player.chapterIndex, 3);
      expect(player.playing, isTrue);
      expect(player.error, isNull);
    });

    test('拔耳機停下後雲端進度才晚到、播放器頁沒開著：換過去也停著，不自己出聲', () async {
      final gate = Completer<void>();
      sync
        ..pullGate = gate
        ..pulled = cloudAt(3, 1000);
      await player.open(book);
      // 引擎（just_audio）拔耳機時自己停。
      await engine.pause();
      expect(player.phase, AudiobookPhase.paused);

      final opening = engine.nextOpen;
      gate.complete();
      await opening.timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      expect(player.chapterIndex, 3);
      expect(engine.playing, isFalse);
      expect(player.phase, AudiobookPhase.paused);
    });

    test('接晚到的雲端進度、上一集還沒停聲時按了暫停：換過去也停著', () async {
      final gate = Completer<void>();
      sync
        ..pullGate = gate
        ..pulled = cloudAt(3, 1000);
      await player.open(book);
      await pumpEventQueue();
      final pauseGate = engine.pauseGate = Completer<void>();
      final opening = engine.nextOpen;
      gate.complete();
      await pumpEventQueue();
      final paused = player.pause();
      await pumpEventQueue();
      pauseGate.complete();
      await paused;
      await opening.timeout(const Duration(seconds: 5));
      await pumpEventQueue();

      expect(engine.playing, isFalse);
      expect(player.phase, AudiobookPhase.paused);
    });

    test('有聲書還在開時開始朗讀：開好後停著，不把朗讀搶停', () async {
      final other = OtherPlaybackOwner();
      source.gate = Completer<void>();
      final opening = player.open(book);
      await until(() => player.phase == AudiobookPhase.loading);
      expect(player.phase, AudiobookPhase.loading);
      playback.show(
        other,
        item: const NowPlaying(
          id: 'tts#1',
          title: '第一章',
          bookName: '別本',
          author: '',
        ),
        playing: true,
        controls: const {},
      );
      source.gate!.complete();
      await opening;
      await pumpEventQueue();

      expect(other.pauses, 0);
      expect(player.phase, AudiobookPhase.paused);
      expect(engine.playing, isFalse);
    });

    test('有聲書打不開之後開始朗讀：不再當成還在載入去暫停它', () async {
      final broken = await bookWithoutChapters();
      source.chapterList = Completer()..complete(null);
      await player.open(broken);
      expect(player.phase, AudiobookPhase.openFailed);
      final presses = player.interactions;
      playback.show(
        OtherPlaybackOwner(),
        item: const NowPlaying(
          id: 'tts#1',
          title: '第一章',
          bookName: '別本',
          author: '',
        ),
        playing: true,
        controls: const {},
      );
      expect(player.interactions, presses);
    });

    test('同步或還原帶來別的定時：下次開書照新的倒數', () async {
      SharedPreferences.setMockInitialValues({PreferKey.ttsTimer: 15});
      await player.open(book);
      expect(player.sleepTimer.option, SleepTimerOption.minutes15);
      await player.stop();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(PreferKey.ttsTimer, 60);
      await player.open(book);

      expect(player.sleepTimer.option, SleepTimerOption.minutes60);
    });
  });

  test('音訊網址取正文第一個非空行，去掉縮排', () {
    expect(
      AudioUrlResolver.firstUrl('\n　　https://a.test/1.mp3\n　　x'),
      'https://a.test/1.mp3',
    );
    expect(AudioUrlResolver.firstUrl('  \n'), '');
  });
}
