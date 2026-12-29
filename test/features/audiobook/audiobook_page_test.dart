import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/heavy.dart';
import '../../support/real_work.dart';
import 'audiobook_test_doubles.dart';

const _sourceUrl = 'https://audio.test';

Book _book({int chapterIndex = 0}) => Book(
  bookUrl: '$_sourceUrl/book/1',
  origin: _sourceUrl,
  name: '長夜將盡',
  author: '沈墨',
  type: SourceType.audio,
  chapterIndex: chapterIndex,
  totalChapterNum: 40,
  isInBookshelf: true,
);

class _World {
  _World(this.db)
    : books = BookDao(db),
      chapters = ChapterDao(db),
      sources = BookSourceDao(db);

  final AppDatabase db;
  final BookDao books;
  final ChapterDao chapters;
  final BookSourceDao sources;
  final engine = FakeAudioEngine();
  final focusSession = FakeAudioFocusSession();
  final sync = FakeSync();
  late final AudiobookPlayer player = AudiobookPlayer(
    engine: () => engine,
    bookDao: books,
    chapterDao: chapters,
    sourceDao: sources,
    sourceService: FakeAudioSourceService(),
    sync: sync,
    playback: RecordingPlayback(),
    audioFocus: AudioFocus(platform: focusSession),
    random: Random(1),
  );

  Future<void> seed(Book book, {String? loginUrl}) async {
    await addSource(loginUrl: loginUrl);
    await addBook(book);
  }

  Future<void> addSource({String? loginUrl}) => sources.upsert(
    BookSource(
      bookSourceUrl: _sourceUrl,
      bookSourceName: '夜雨聽書',
      bookSourceType: SourceType.audio,
      loginUrl: loginUrl,
    ),
  );

  Future<void> addBook(Book book, {int? volumeAt}) async {
    await books.upsert(book);
    await chapters.insertChapters([
      for (var i = 0; i < 40; i++)
        BookChapter(
          url: '$_sourceUrl/ep$i',
          title: i == volumeAt ? '下一卷' : '第 ${i + 1} 集',
          isVolume: i == volumeAt,
          bookUrl: book.bookUrl,
          index: i,
        ),
    ]);
  }
}

void main() {
  late _World world;

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(
    WidgetTester tester,
    Book book, {
    AppStyle style = AppStyle.paper,
    Brightness brightness = Brightness.light,
    bool play = true,
  }) async {
    tester.view
      ..physicalSize = const Size(1179, 2556)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(style, brightness),
        home: AudiobookPage(book: book, player: world.player, play: play),
      ),
    );
  }

  /// 讓播放器讀完資料庫，再把骨架換場播完。
  Future<void> settle(WidgetTester tester) async {
    await waitForRealWork(
      tester,
      () => openedOrFailed(world.player),
      limit: const Duration(milliseconds: 300),
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.runAsync(world.player.stop);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(world.db.close);
  }

  testWidgets('the list shows a skeleton until the episodes arrive', (
    tester,
  ) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));

    await open(tester, book);
    expect(find.byType(SkeletonSwitcher), findsOneWidget);
    expect(find.byType(SkeletonLine), findsNothing);
    expect(find.text('第 1 集'), findsNothing);
    // 書資訊開頁就在，不等目錄。
    expect(find.text('長夜將盡'), findsWidgets);
    expect(find.text('共 40 集'), findsOneWidget);

    await settle(tester);
    expect(find.text('第 1 集'), findsWidgets);
    await close(tester);
  });

  testWidgets('a source moved elsewhere while playing: the episodes '
      'downloaded under the new URL show as downloaded', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('audiobook_moved'),
    ))!;
    addTearDown(() => root.deleteSync(recursive: true));
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    await settle(tester);
    expect(find.byIcon(Icons.download_done_rounded), findsNothing);

    const newUrl = 'https://audio-new.test';
    await tester.runAsync(() async {
      await world.sources.upsert(
        BookSource(
          bookSourceUrl: newUrl,
          bookSourceName: '新書源',
          bookSourceType: SourceType.audio,
        ),
      );
      await world.books.moveOrigin(_sourceUrl, newUrl, toName: '新書源');
      // 書本資料夾已經搬到新網址底下。
      final moved = book.copyWith(origin: newUrl);
      final dir = Directory(await BookChapterFiles.dirFor(moved));
      await dir.create(recursive: true);
      final first = BookChapter(
        url: '$_sourceUrl/ep0',
        title: '第 1 集',
        bookUrl: book.bookUrl,
      );
      await File(BookChapterFiles.pathFor(dir.path, first, '.mp3'))
          .writeAsString('x');
      AppEventBus().fire(
        AppEventBus.sourceMoved,
        data: const SourceMovedEvent(fromUrl: _sourceUrl, toUrl: newUrl),
      );
    });
    // 播放器換好書源後，播放頁照新網址讀書本資料夾。
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }

    expect(find.byIcon(Icons.download_done_rounded), findsOneWidget);
    await close(tester);
  });

  // 淺色的 App 玻璃和清單卡片可以同色（紙墨都是白的）：控制區照閱讀選單的
  // 配色，才不會和底下的清單連成一片。
  test('閱讀選單的底色和清單分得開：每種介面風格、深淺', () {
    for (final style in AppStyle.values) {
      for (final brightness in Brightness.values) {
        final palette = style.of(brightness);
        final menu = ReaderMenuStyle.fromPalette(palette);
        expect(
          (AppLayers.lightness(menu.background.withValues(alpha: 1)) -
                  AppLayers.lightness(palette.surface))
              .abs(),
          greaterThan(5),
          reason: '${style.name}、${brightness.name}',
        );
      }
    }
  });

  // 控制區真的用上選單的配色：日常每種介面風格輪流配深淺，完整範圍才開全部
  // 組合的頁面。
  for (final style in AppStyle.values) {
    for (final brightness in Brightness.values) {
      if (!heavyTests && style.index % 2 != brightness.index) continue;
      testWidgets('the controls use the reader menu colours '
          '(${style.name}, ${brightness.name})', (tester) async {
        final book = _book();
        world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
        await tester.runAsync(() => world.seed(book));
        await open(tester, book, style: style, brightness: brightness);
        await settle(tester);

        final palette = style.of(brightness);
        final menu = ReaderMenuStyle.fromPalette(palette);
        Color opaque(Color color) => color.withValues(alpha: 1);
        final button = find.descendant(
          of: find.byTooltip('倍速'),
          matching: find.byType(GlassSurface),
        );
        final capsule = find.ancestor(
          of: find.byType(Slider),
          matching: find.byType(GlassSurface),
        );
        for (final glass in [button, capsule]) {
          expect(
            opaque(tester.widget<GlassSurface>(glass.first).tint!),
            opaque(menu.background),
          );
        }
        expect(
          Theme.of(tester.element(find.byType(Slider))).colorScheme.onSurface,
          menu.foreground,
        );
        await close(tester);
      });
    }
  }

  testWidgets('opening scrolls to the episode being played', (tester) async {
    final book = _book(chapterIndex: 30);
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));

    await open(tester, book);
    await settle(tester);

    // 第 31 集（序號 30）在畫面上、點得到；開頭幾集已經捲出去。
    expect(find.text('第 31 集').hitTestable(), findsWidgets);
    expect(find.text('第 1 集').hitTestable(), findsNothing);
    await close(tester);
  });

  testWidgets('有聲書目錄直接展開，按卷名不會換集或把正在聽的那一集收起來', (tester) async {
    final book = _book(chapterIndex: 30);
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() async {
      await world.addSource();
      await world.addBook(book, volumeAt: 29);
    });
    await open(tester, book);
    await settle(tester);
    final current = find.text('第 31 集').hitTestable().first;
    final before = tester.getRect(current);
    expect(find.text('10 集'), findsOneWidget);
    await tester.tap(find.text('下一卷'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(world.player.chapterIndex, 30);
    expect(tester.getRect(current), before);
    expect(find.text('第 32 集').hitTestable(), findsOneWidget);
    await close(tester);
  });

  // 拖進度條的途中這一集播完、換到下一集（播放出錯按播放重載也一樣）：
  // 拖動作廢，進度條跟著新的這一集，不把新的一集跳到舊那集拖到的位置。
  for (final liftWhileLoading in [true, false]) {
    testWidgets('switching episodes in the middle of a drag drops the drag '
        '(finger lifted ${liftWhileLoading ? 'while' : 'after'} loading)', (
      tester,
    ) async {
      final book = _book();
      world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
      await tester.runAsync(() => world.seed(book));
      await open(tester, book);
      await settle(tester);

      final slider = find.byType(Slider);
      final box = tester.getRect(slider);
      final gesture = await tester.startGesture(
        box.centerLeft + const Offset(20, 0),
      );
      await gesture.moveTo(box.center);
      await tester.pump();

      world.engine.openGate = Completer<void>();
      final opens = world.engine.opened.length;
      world.engine.finish();
      for (var i = 0; i < 100 && world.engine.opened.length == opens; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(world.engine.opened.length, opens + 1, reason: '換到下一集');
      if (liftWhileLoading) {
        await gesture.up();
        await tester.pump();
      }
      world.engine.openGate!.complete();
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      if (!liftWhileLoading) {
        await gesture.up();
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }

      expect(
        world.engine.position,
        lessThan(const Duration(seconds: 5)),
        reason: '新的一集從頭播，不跳到舊那集拖到的位置',
      );
      world.engine.advance(const Duration(minutes: 1));
      await tester.pump();
      expect(
        tester.widget<Slider>(slider).value,
        const Duration(minutes: 1).inMilliseconds,
      );
      await close(tester);
    });
  }

  testWidgets('dragging the progress bar while playing keeps the thumb under '
      'the finger and seeks where it is let go', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    await settle(tester);
    expect(world.player.playing, isTrue);

    final slider = find.byType(Slider);
    final box = tester.getRect(slider);
    final gesture = await tester.startGesture(
      box.centerLeft + const Offset(20, 0),
    );
    await gesture.moveTo(box.center);
    await tester.pump();
    final dragged = tester.widget<Slider>(slider).value;
    expect(dragged, greaterThan(const Duration(minutes: 5).inMilliseconds));

    // 拖的途中引擎照常報播放位置。
    world.engine.advance(const Duration(seconds: 30));
    await tester.pump();
    expect(tester.widget<Slider>(slider).value, dragged);

    await gesture.up();
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(
      world.engine.position.inMilliseconds,
      closeTo(dragged, const Duration(seconds: 1).inMilliseconds),
    );
    await close(tester);
  });

  testWidgets('the header is measured in the interface font the title is '
      'drawn in', (tester) async {
    // 測試預設字型每個字都是一整格寬：照它量，這個書名要兩行；照介面字型
    // （混合字寬的測試字型，英文字母半格）畫只要一行，頁首應該只有封面高。
    await tester.runAsync(() async {
      final loader = FontLoader('NarrowUi')
        ..addFont(
          Future.value(
            ByteData.sublistView(
              File('test/fixtures/fonts/mixed_width_test.ttf')
                  .readAsBytesSync(),
            ),
          ),
        );
      await loader.load();
      final punct = FontLoader(AppTextStyles.punctuationFontFamily)
        ..addFont(
          Future.value(
            ByteData.sublistView(
              File('assets/fonts/NightReaderPunct-Regular.ttf')
                  .readAsBytesSync(),
            ),
          ),
        );
      await punct.load();
    });
    final book = _book().copyWith(name: 'Night Over Rivers');
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    tester.view
      ..physicalSize = const Size(1179, 2556)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(
          AppStyle.paper,
          Brightness.light,
          fontFamily: 'NarrowUi',
        ),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.5)),
          child: child!,
        ),
        home: AudiobookPage(book: book, player: world.player),
      ),
    );
    await settle(tester);

    final header = find
        .ancestor(
          of: find.byType(AspectRatio).first,
          matching: find.byType(Container),
        )
        .first;
    expect(tester.getSize(header).height, closeTo(72 * 7 / 5, 0.01));
    await close(tester);
  });

  testWidgets('when the book cannot be opened it says so, and retrying '
      'opens it', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.addBook(book));

    await open(tester, book);
    await settle(tester);
    expect(find.text('有聲書打不開'), findsOneWidget);

    await tester.runAsync(world.addSource);
    await tester.tap(find.text('重試'));
    await settle(tester);

    expect(find.text('有聲書打不開'), findsNothing);
    expect(find.text('第 1 集'), findsWidgets);
    await close(tester);
  });

  testWidgets('從桌面捷徑進來打不開，按重試開好後停著等讀者按播放', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.addBook(book));

    await open(tester, book, play: false);
    await settle(tester);
    await tester.runAsync(world.addSource);
    await tester.tap(find.text('重試'));
    await settle(tester);

    expect(world.player.phase, AudiobookPhase.paused);
    await close(tester);
  });

  testWidgets('an episode that fails to play shows the reason', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));

    await open(tester, book);
    await settle(tester);
    expect(find.text('第 1 集'), findsWidgets);

    world.engine.fail(LoginCheckException('需要登入才聽得到這一集'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('播放失敗：需要登入才聽得到這一集'), findsOneWidget);
    // 這個書源沒有登入，提示旁不給「登入」。
    expect(find.widgetWithText(SnackBarAction, '登入'), findsNothing);
    await close(tester);
  });

  testWidgets('a newer position on the other phone asks before jumping', (
    tester,
  ) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));

    // 雲端進度晚到：開書先照這台的位置播，正文（集數清單）已經在畫面上。
    final gate = Completer<void>();
    world.sync
      ..pullGate = gate
      ..pulled = PulledProgress(
        const SyncedProgress(
          chapterIndex: 3,
          charOffset: 1000,
          chapterTitle: '第 4 集',
          time: 1,
        ),
        (_) async => world.sync.commits++,
      );
    await open(tester, book);
    await settle(tester);
    expect(world.player.chapterIndex, 0);

    gate.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.text('另一台聽到：第 4 集'), findsOneWidget);
    expect(find.widgetWithText(SnackBarAction, '跳過去'), findsOneWidget);
    expect(world.player.chapterIndex, 0, reason: '還沒按，不自己跳');

    await tester.tap(find.text('跳過去'));
    for (var i = 0; i < 100 && world.sync.commits == 0; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(world.player.chapterIndex, 3);
    expect(world.sync.commits, 1);
    await close(tester);
  });

  testWidgets('a source with a login gets 「登入」 beside the reason, and the '
      'same failure is announced once', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(
      () => world.seed(book, loginUrl: '$_sourceUrl/login'),
    );

    await open(tester, book);
    await settle(tester);

    world.engine.fail(LoginCheckException('需要登入才聽得到這一集'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.widgetWithText(SnackBarAction, '登入'), findsOneWidget);

    // 播放器為別的事通知（調倍速），同一次失敗不再跳一則。
    await tester.runAsync(() => world.player.setSpeed(1.5));
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);
    await close(tester);
  });
}
