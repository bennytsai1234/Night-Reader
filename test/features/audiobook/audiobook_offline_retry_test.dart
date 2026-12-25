// 有聲書因為手機沒有網路打不開、播到一半斷掉：說明原因，連上後替讀者重試
// 一次；要不要接著出聲照失敗時的樣子。
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/engine/web_book/audio_url_resolver.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/device_network.dart';
import '../../support/real_work.dart';
import 'audiobook_test_doubles.dart';

const _origin = 'https://audio.test';

/// 書源：[reachable] 是 false 時連不上。
class _Service extends FakeAudioSourceService {
  bool reachable = true;

  /// 書源程式自己接住連線失敗，回空的目錄、沒有網址的正文。
  bool swallows = false;
  int tocRequests = 0;

  void _connect() {
    if (!reachable) throw unreachable(RequestOptions(path: _origin));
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
    tocRequests++;
    if (swallows && !reachable) return const [];
    _connect();
    return _chapters(book);
  }

  @override
  Future<AudioRequest> getAudioRequest(
    BookSource source,
    Book book,
    BookChapter chapter, {
    CancelToken? cancelToken,
  }) {
    if (swallows && !reachable) throw SourceException('沒有取得音訊網址');
    final request = super.getAudioRequest(source, book, chapter);
    _connect();
    return request;
  }
}

List<BookChapter> _chapters(Book book) => [
  for (var i = 0; i < 5; i++)
    BookChapter(
      url: '$_origin/ep$i',
      title: '第 ${i + 1} 集',
      bookUrl: book.bookUrl,
      index: i,
    ),
];

void main() {
  late AppDatabase db;
  late FakeAudioEngine engine;
  late _Service service;
  late AudiobookPlayer player;
  late FakeDeviceNetwork phone;
  final book = Book(
    bookUrl: '$_origin/book/1',
    origin: _origin,
    name: '長夜將盡',
    author: '沈墨',
    type: SourceType.audio,
    totalChapterNum: 5,
    isInBookshelf: true,
  );

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await waitForRealWork(
        tester,
        () => openedOrFailed(player),
        limit: const Duration(milliseconds: 25),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    required bool? online,
    required bool reachable,
    bool withToc = true,
    bool play = true,
    bool swallows = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1179, 2556)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    phone = FakeDeviceNetwork(online: online);
    db = AppDatabase.forTesting(NativeDatabase.memory());
    engine = FakeAudioEngine();
    service = _Service()
      ..reachable = reachable
      ..swallows = swallows;
    player = AudiobookPlayer(
      engine: () => engine,
      bookDao: BookDao(db),
      chapterDao: ChapterDao(db),
      sourceDao: BookSourceDao(db),
      sourceService: service,
      sync: FakeSync(),
      playback: RecordingPlayback(),
      audioFocus: AudioFocus(platform: FakeAudioFocusSession()),
    );
    await tester.runAsync(() async {
      await BookSourceDao(db).upsert(
        BookSource(
          bookSourceUrl: _origin,
          bookSourceName: '夜雨聽書',
          bookSourceType: SourceType.audio,
        ),
      );
      await BookDao(db).upsert(book);
      if (withToc) await ChapterDao(db).insertChapters(_chapters(book));
    });
    await tester.pumpWidget(
      MaterialApp(
        home: AudiobookPage(book: book, player: player, play: play),
      ),
    );
    await settle(tester);
  }

  Future<void> close(WidgetTester tester) async {
    await tester.runAsync(player.stop);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
    await tester.runAsync(db.close);
  }

  /// 播著的時候斷網，播放引擎讀不到後面的資料。
  Future<void> cutOff(WidgetTester tester) async {
    engine.advance(const Duration(minutes: 3));
    await tester.pump();
    service.reachable = false;
    await phone.change(false);
    engine.fail(StateError('Source error'));
    await settle(tester);
  }

  void to(WidgetTester tester, AppLifecycleState state) =>
      tester.binding.handleAppLifecycleStateChanged(state);

  testWidgets('打不開：說手機沒有網路，連上後重開並照原本的意思播', (tester) async {
    await open(tester, online: false, reachable: false, withToc: false);
    expect(find.text(offlineTitle), findsOneWidget);
    expect(find.text(offlineHint), findsOneWidget);
    expect(find.text('重試'), findsOneWidget);
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(player.phase, AudiobookPhase.playing);
    expect(find.text(offlineTitle), findsNothing);
    await close(tester);
  });

  for (final (name, withToc) in [('空的目錄', false), ('沒有網址', true)]) {
    testWidgets('書源接住連線失敗、只回$name：一樣說沒有網路，連上後接著播', (tester) async {
      await open(
        tester,
        online: false,
        reachable: false,
        withToc: withToc,
        swallows: true,
      );
      expect(find.text(withToc ? offlineNotice : offlineTitle), findsOneWidget);
      service.reachable = true;
      await phone.change(true);
      await settle(tester);
      expect(player.phase, AudiobookPhase.playing);
      await close(tester);
    });
  }

  testWidgets('從桌面捷徑進來不出聲的：連上後開好停著', (tester) async {
    await open(
      tester,
      online: false,
      reachable: false,
      withToc: false,
      play: false,
    );
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(player.phase, AudiobookPhase.paused);
    await close(tester);
  });

  testWidgets('連上後仍打不開：照一般失敗，之後不再自動重試', (tester) async {
    await open(tester, online: false, reachable: false, withToc: false);
    await phone.change(true);
    await settle(tester);
    expect(service.tocRequests, 2);
    expect(find.text('有聲書打不開'), findsOneWidget);
    for (final online in [false, true, false, true]) {
      await phone.change(online);
      await settle(tester);
    }
    expect(service.tocRequests, 2);
    await close(tester);
  });

  testWidgets('播到一半斷網：提示一次，連上後從停下的地方接著播', (tester) async {
    await open(tester, online: true, reachable: true);
    expect(player.playing, isTrue);
    await cutOff(tester);
    expect(player.phase, AudiobookPhase.failed);
    expect(find.text(offlineNotice), findsOneWidget);
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(player.playing, isTrue);
    expect(engine.opened.last.$2, const Duration(minutes: 3));
    await close(tester);
  });

  testWidgets('先播不出來、系統隨後才說沒有網路：提示換成說明，連上後接著播', (tester) async {
    await open(tester, online: true, reachable: true);
    service.reachable = false;
    engine.fail(StateError('Source error'));
    await tester.pump();
    await phone.change(false);
    await settle(tester);
    expect(find.text(offlineNotice), findsOneWidget);
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(player.playing, isTrue);
    await close(tester);
  });

  testWidgets('斷網後離開過 App：回來才重新載入，停著不突然出聲', (tester) async {
    await open(tester, online: true, reachable: true);
    await cutOff(tester);
    final opened = engine.opened.length;
    addTearDown(() => to(tester, AppLifecycleState.resumed));
    to(tester, AppLifecycleState.inactive);
    to(tester, AppLifecycleState.hidden);
    to(tester, AppLifecycleState.paused);
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(engine.opened, hasLength(opened), reason: '在背景不重試');
    to(tester, AppLifecycleState.hidden);
    to(tester, AppLifecycleState.inactive);
    to(tester, AppLifecycleState.resumed);
    await settle(tester);
    expect(engine.opened, hasLength(opened + 1));
    expect(player.phase, AudiobookPhase.paused);
    expect(player.position.value, const Duration(minutes: 3));
    await close(tester);
  });

  testWidgets('斷網後按過暫停：連上後載好停著', (tester) async {
    await open(tester, online: true, reachable: true);
    await cutOff(tester);
    await tester.runAsync(player.pause);
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(player.phase, AudiobookPhase.paused);
    await close(tester);
  });

  testWidgets('斷網後已經停止播放：連上後不重開', (tester) async {
    await open(tester, online: true, reachable: true);
    await cutOff(tester);
    await tester.runAsync(player.stop);
    final opened = engine.opened.length;
    service.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(player.phase, AudiobookPhase.idle);
    expect(engine.opened, hasLength(opened));
    await close(tester);
  });

  testWidgets('有網路但這一集播不出來：照舊寫原因，不自動重試', (tester) async {
    await open(tester, online: true, reachable: true);
    engine.fail(StateError('Source error'));
    await settle(tester);
    expect(player.phase, AudiobookPhase.failed);
    expect(find.text(offlineNotice), findsNothing);
    final opened = engine.opened.length;
    await settle(tester);
    expect(engine.opened, hasLength(opened));
    await close(tester);
  });
}
