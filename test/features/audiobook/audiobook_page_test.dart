import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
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
import 'package:night_reader/core/playback/sleep_timer.dart';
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
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';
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
      sources = BookSourceDao(db) {
    cleanup = PlayerCleanup(() => player, db);
  }

  final AppDatabase db;
  late final PlayerCleanup cleanup;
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

  /// 從別的頁推入，停在第一格。
  Future<void> push(WidgetTester tester, Book book) async {
    tester.view
      ..physicalSize = const Size(1179, 2556)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SizedBox.expand(),
      ),
    );
    unawaited(
      navigator.currentState!.push<void>(
        MaterialPageRoute(
          builder: (_) => AudiobookPage(book: book, player: world.player),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> open(
    WidgetTester tester,
    Book book, {
    AppStyle style = AppStyle.paper,
    Brightness brightness = Brightness.light,
    bool play = true,
    Size size = const Size(393, 852),
  }) async {
    tester.view
      ..physicalSize = size * 3
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(style, brightness),
        home: AudiobookPage(book: book, player: world.player, play: play),
      ),
    );
  }

  /// 系統說讀屏開著。TalkBack 會這樣報，自動點擊、隨選朗讀讀過一次畫面也會。
  void screenReader(WidgetTester tester) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }

  /// 讓播放器讀完資料庫，再把骨架換場播完。
  Future<void> settle(WidgetTester tester) async {
    await waitForRealWork(
      tester,
      () => openedOrFailed(world.player),
      limit: const Duration(milliseconds: 300),
    );
    // 骨架底下一格建一列，都建好才換場。
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// [action] 之後半秒內重建了幾次集數列與書資訊。
  Future<Map<String, int>> rebuildsAfter(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final counts = {'_EpisodeRow': 0, '_BookHeader': 0};
    debugOnRebuildDirtyWidget = (element, _) {
      final name = '${element.widget.runtimeType}';
      if (counts.containsKey(name)) counts[name] = counts[name]! + 1;
    };
    try {
      await action();
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return counts;
  }

  Future<void> close(WidgetTester tester) => world.cleanup.close(tester);

  /// 等第 [episode] 集聽到的位置 [ms] 真的寫進資料庫。
  Future<void> expectStored(
    WidgetTester tester,
    Book book,
    int ms, {
    int episode = 0,
  }) async {
    (int, int)? stored;
    var reading = false;
    bool done() {
      if (!reading && stored != (episode, ms)) {
        reading = true;
        unawaited(
          world.books.getByUrl(book.bookUrl).then((saved) {
            stored = (saved!.chapterIndex, saved.charOffset);
            reading = false;
          }),
        );
      }
      return !reading && stored == (episode, ms);
    }

    await waitForRealWork(tester, done, limit: const Duration(seconds: 2));
    expect(stored, (episode, ms));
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

  testWidgets('按鍵與開關面板只重建看得出變化的列，不連整頁一起重排', (tester) async {
    final book = _book(chapterIndex: 2);
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    await settle(tester);
    expect(find.text('第 3 集'), findsWidgets);

    Matcher rows(int most) => isA<Map<String, int>>()
        .having((c) => c['_EpisodeRow'], '集數列', lessThanOrEqualTo(most))
        .having((c) => c['_BookHeader'], '書資訊', 0);

    expect(
      await rebuildsAfter(tester, () => tester.tap(find.byTooltip('倍速'))),
      rows(0),
      reason: '打開面板',
    );
    expect(
      await rebuildsAfter(tester, () => tester.tapAt(const Offset(200, 100))),
      rows(0),
      reason: '關掉面板',
    );
    expect(
      await rebuildsAfter(
        tester,
        () => tester.tap(find.byTooltip(world.player.mode.label)),
      ),
      rows(0),
      reason: '換播放模式',
    );
    // 換集：原本那列與新的那列，各自最多跟著載入、出聲變兩次。
    final next = await rebuildsAfter(
      tester,
      () => tester.tap(find.byTooltip('下一集')),
    );
    expect(next, rows(4), reason: '下一集');
    expect(next['_EpisodeRow'], greaterThanOrEqualTo(2));
    expect(
      await rebuildsAfter(tester, () async => world.player.toggle()),
      rows(1),
      reason: '暫停或繼續',
    );
    await close(tester);
  });

  testWidgets('最小的手機把字放到最大，頁面與定時、倍速、更多的面板都放得下', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final faults = <String>[];
    var at = '';
    final before = FlutterError.onError;
    FlutterError.onError = (details) {
      final message = details.exceptionAsString().split('\n').first;
      if (!message.contains('overflowed by')) return before?.call(details);
      final source = RegExp(r'lib/[\w/]+\.dart:\d+')
          .firstMatch('$details')
          ?.group(0);
      faults.add('$at：$message $source');
    };
    try {
      world.engine.openDuration = const Duration(hours: 1, minutes: 2);
      for (final scale in const [2.0, 2.5, 3.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        at = '字級 $scale，頁面';
        // 同一個元件放不下只報一次：每種字級都重新打開。
        await tester.pumpWidget(const SizedBox());
        await open(tester, book, size: const Size(320, 568));
        await settle(tester);
        for (final (panel, timed) in const [
          ('定時', false),
          ('定時', true),
          ('倍速', false),
          ('更多', false),
        ]) {
          at = '字級 $scale，$panel${timed ? '倒數中' : ''}';
          if (timed) {
            await world.player.sleepTimer.choose(SleepTimerOption.custom);
          }
          await tester.tap(find.byTooltip(panel));
          for (var i = 0; i < 30; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(
            switch (panel) {
              '定時' => find.byType(SleepTimerSection),
              '倍速' => find.byType(NumberStepperRow),
              _ => find.text('換源'),
            },
            findsOneWidget,
            reason: at,
          );
          await tester.tapAt(const Offset(4, 40));
          for (var i = 0; i < 40; i++) {
            await tester.pump(const Duration(milliseconds: 16));
          }
          if (timed) await world.player.sleepTimer.choose(SleepTimerOption.off);
        }
      }
    } finally {
      FlutterError.onError = before;
    }
    expect(faults, isEmpty);
    await close(tester);
  });

  // 卡片晚一格才建：高度先佔好，手機忙、格與格隔得久時也不露出空的面板。
  for (final still in [false, true]) {
    testWidgets('定時面板點下去那一格不建卡片，露出來的每一格都有、高度不變'
        '${still ? '（移除動畫）' : ''}', (tester) async {
      if (still) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      final book = _book();
      world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
      await tester.runAsync(() => world.seed(book));
      await open(tester, book);
      await settle(tester);
      final sheet = find.byType(BottomSheet);
      final card = find.byType(SleepTimerSection);
      final bottom =
          tester.view.physicalSize.height / tester.view.devicePixelRatio;
      for (final gap in const [8, 16, 33, 50]) {
        await tester.tap(find.byTooltip('定時'));
        await tester.pump();
        expect(tester.getRect(sheet).top, moreOrLessEquals(bottom));
        if (!still) expect(card, findsNothing, reason: '點下去那一格就建了卡片');
        final height = tester.getSize(sheet).height;
        for (var elapsed = gap; elapsed <= 400; elapsed += gap) {
          await tester.pump(Duration(milliseconds: gap));
          final reason = '每格 $gap 毫秒，$elapsed 毫秒時';
          expect(card, findsOneWidget, reason: '$reason卡片是空的');
          expect(tester.getSize(sheet).height, height, reason: '$reason高度變了');
        }
        await tester.tapAt(const Offset(200, 60));
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        expect(sheet, findsNothing);
      }
    });
  }

  testWidgets('書源在打開頁面之後才讀到或換了內容，「更多」照現在的書源開放登入', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    await settle(tester);

    Future<List<bool>> enabled() async {
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      final states = [
        for (final label in ['登入', '編輯書源'])
          tester
              .getSemantics(find.text(label))
              .flagsCollection
              .isEnabled
              .toBoolOrNull()!,
      ];
      await tester.tapAt(const Offset(20, 400));
      await tester.pumpAndSettle();
      return states;
    }

    expect(await enabled(), [false, true]);
    await tester.runAsync(() async {
      await world.addSource(loginUrl: '$_sourceUrl/login');
      await world.player.reloadBookOrigin();
    });
    await tester.pump();
    expect(await enabled(), [true, true]);
    await close(tester);
  });

  testWidgets('打開時一格建一塊：頁首、書資訊與骨架、膠囊、播放鍵、圓鈕', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await push(tester, book);
    final pieces = [
      find.byType(CustomScrollView, skipOffstage: false),
      find.byType(Slider, skipOffstage: false),
      find.byTooltip('下一集', skipOffstage: false),
      find.byTooltip('倍速', skipOffstage: false),
    ];
    int shown() => pieces.where((p) => p.evaluate().isNotEmpty).length;
    // 第一格頁面還在畫面外。
    final header = find.byType(GlassNavHeader, skipOffstage: false);
    expect(header, findsOneWidget);
    expect(shown(), 0);
    for (var i = 1; i <= pieces.length; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(shown(), i);
    }
    // 骨架每列只有一條分隔線，卡片的底整張畫一次：第一格要連書資訊一起建完。
    final list = find.byType(SliverFixedExtentList);
    int under(Finder what) =>
        find.descendant(of: list, matching: what).evaluate().length;
    final rows = under(find.byType(InsetSeparator)) + 1;
    expect(rows, greaterThan(10));
    expect(
      under(find.byWidgetPredicate((_) => true)),
      lessThanOrEqualTo(rows * 6),
    );
    await close(tester);
  });

  testWidgets('換頁播完、目錄到了都不重建控制列與沒變的播放鍵', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await push(tester, book);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    final built = <String>[];
    debugOnRebuildDirtyWidget = (element, _) {
      final widget = element.widget;
      if (widget is IconButton) built.add('${widget.tooltip}');
      if ('${widget.runtimeType}' == '_ControlDock') built.add('控制列');
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    for (var i = 0; i < 300; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    debugOnRebuildDirtyWidget = null;
    expect(find.text('第 1 集', skipOffstage: false), findsWidgets);
    expect(built, isNot(contains('控制列')));
    expect(built, isNot(contains('倒退 10 秒')));
    expect(built, isNot(contains('快轉 10 秒')));
    await close(tester);
  });

  testWidgets('骨架換成清單前一格最多建三列', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    var built = 0;
    var most = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if ('${element.widget.runtimeType}' == '_EpisodeRow') built++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final first = find.text('第 1 集', skipOffstage: false);
    for (var i = 0; i < 300; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 1)),
      );
      built = 0;
      await tester.pump(const Duration(milliseconds: 16));
      if (built > most) most = built;
    }
    debugOnRebuildDirtyWidget = null;
    expect(first, findsWidgets);
    expect(most, 3);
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

  testWidgets('頁首、清單頭尾與圓鈕之間都是同一段間距，骨架和清單一樣', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 35 * 3, bottom: 34 * 3);
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);

    double gap() =>
        tester.getRect(find.byType(AspectRatio).first).top -
        tester
            .getRect(
              find.widgetWithIcon(GlassIconButton, Icons.more_horiz_rounded),
            )
            .bottom;
    expect(gap(), AppGlass.headerGap, reason: '骨架');
    await settle(tester);
    expect(gap(), AppGlass.headerGap, reason: '清單');

    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    await tester.pump();
    final last = tester.getRect(
      find.ancestor(
        of: find.text('第 40 集'),
        matching: find.byType(GroupedSliceItem),
      ),
    );
    final timer = tester.getRect(find.byType(SleepTimerButton));
    expect(timer.top - last.bottom, closeTo(AppGrouped.sectionGap, 0.01));
    await close(tester);
  });

  testWidgets('打開時正在播最後一集，停的位置就是清單捲到底的位置', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 35 * 3, bottom: 34 * 3);
    final book = _book(chapterIndex: 39);
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);

    ScrollPosition position() =>
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
    expect(
      position().pixels,
      closeTo(position().maxScrollExtent, 0.01),
      reason: '骨架',
    );
    await settle(tester);
    expect(
      position().pixels,
      closeTo(position().maxScrollExtent, 0.01),
      reason: '清單',
    );
    await close(tester);
  });

  for (final (size, side) in [
    // 內容欄 640 置中，卡片邊再往內 16。
    (const Size(1280, 880), 336.0),
    (const Size(834, 1112), 113.0),
  ]) {
    testWidgets('平板 ${size.width.toInt()} 寬：書資訊、清單、圓鈕與播放列收在內容欄裡，'
        '左右緣切齊', (tester) async {
      // 書名長到會換行：內容欄的寬度也決定書資訊多高、清單捲到哪裡。
      final book = _book(chapterIndex: 39)..name = '長夜將盡' * 14;
      world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
      await tester.runAsync(() => world.seed(book));
      await open(tester, book, size: size);
      final (left, right) = (side, size.width - side);
      // 清單還沒換上：骨架的卡片也收在內容欄裡，和換上的清單同一個左右緣。
      final skeletonRows = find.descendant(
        of: find.byType(DecoratedSliver),
        matching: find.byType(InsetSeparator),
      );
      expect(skeletonRows, findsWidgets);
      expect(find.byType(GroupedSliceItem), findsNothing);
      for (var i = 0; i < skeletonRows.evaluate().length; i++) {
        final rect = tester.getRect(skeletonRows.at(i));
        expect((rect.left, rect.right), (left, right), reason: '骨架');
      }
      await settle(tester);

      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      position.jumpTo(0);
      await tester.pump();
      await tester.pump();
      final cover = tester.getRect(find.byType(AspectRatio).first);
      expect(cover.left, left);
      final row = tester.getRect(
        find
            .descendant(
              of: find.byType(GroupedSliceItem).first,
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      expect((row.left, row.right), (left, right));
      expect(row.top - cover.bottom, closeTo(AppGrouped.sectionGap, 0.01));
      // 倍速鈕上寫的是倍數，不畫圖示，照元件的圖示找。
      Rect rectOf(IconData icon) => tester.getRect(
        find.byWidgetPredicate((w) => w is GlassIconButton && w.icon == icon),
      );
      expect(rectOf(Icons.speed_rounded).left, left);
      expect(rectOf(Icons.playlist_play_rounded).right, right);
      final capsule = tester.getRect(
        find
            .ancestor(
              of: find.byType(Slider),
              matching: find.byType(GlassSurface),
            )
            .first,
      );
      expect((capsule.left, capsule.right), (left, right));
      final more = rectOf(Icons.more_horiz_rounded);
      // 橫拿時頁首的鈕和內容欄切齊；直拿時置中在兩側的留白裡。
      expect(more.right, size.width > size.height ? right : greaterThan(right));

      position.jumpTo(position.maxScrollExtent);
      await tester.pump();
      await tester.pump();
      final last = tester.getRect(
        find.ancestor(
          of: find.text('第 40 集'),
          matching: find.byType(GroupedSliceItem),
        ),
      );
      expect(
        rectOf(Icons.speed_rounded).top - last.bottom,
        closeTo(AppGrouped.sectionGap, 0.01),
      );
      await close(tester);
    });
  }

  testWidgets('進度條軌道、時間的字、最左最右的圖示切齊，鈕的大小不變', (tester) async {
    final book = _book(chapterIndex: 3);
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    await settle(tester);

    final slider = tester.getRect(find.byType(Slider));
    // 軌道兩端各留半顆圓鈕（13）。
    final (left, right) = (slider.left + 13, slider.right - 13);
    final times = find.textContaining(RegExp(r'^(\d\d|--):(\d\d|--)$'));
    expect(tester.getRect(times.first).left, closeTo(left, 0.01));
    expect(tester.getRect(times.last).right, closeTo(right, 0.01));
    // 圖形在 28 的圖示框裡左右各空 7。
    final previous = find.byIcon(Icons.skip_previous_rounded);
    final next = find.byIcon(Icons.skip_next_rounded);
    expect(tester.getRect(previous).left + 7, closeTo(left, 0.01));
    expect(tester.getRect(next).right - 7, closeTo(right, 0.01));
    for (final icon in [previous, next]) {
      expect(
        tester.getSize(
          find.ancestor(of: icon, matching: find.byType(IconButton)),
        ),
        const Size.square(kMinInteractiveDimension),
      );
    }
    await close(tester);
  });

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
        await gesture.moveBy(const Offset(8, 0));
        await tester.pump();
        expect(tester.widget<Slider>(slider).value, 0);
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

  // 手指還按著時換集、重載或總長變了，再移動也不算：以前滑桿會照舊的那次
  // 拖動接著算，把新的一集跳到中間、還存進去。下一次重新按下才算。
  for (final (what, interrupt, episode) in [
    ('the next episode starts', (AudiobookPlayer p) => p.next(), 1),
    (
      'the episode is reloaded within one frame',
      (AudiobookPlayer p) => p.playChapter(0),
      0,
    ),
    ('the length changes', null, 0),
  ]) {
    testWidgets('a drag stays dropped when the finger keeps moving after '
        '$what, and the next drag works', (tester) async {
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
      expect(tester.widget<Slider>(slider).value, greaterThan(300000));

      if (interrupt == null) {
        world.engine.reportDuration(const Duration(minutes: 30));
      } else {
        // 換好之前都不畫：重載完總長和原來一樣，畫面看不出中間換過。
        var switched = false;
        unawaited(interrupt(world.player).then((_) => switched = true));
        await waitForRealWork(
          tester,
          () => switched,
          limit: const Duration(seconds: 10),
        );
        expect(switched, isTrue);
      }
      expect(world.player.chapterIndex, episode);
      await gesture.moveBy(const Offset(8, 0));
      await tester.pump();
      expect(tester.widget<Slider>(slider).value, 0);
      await gesture.moveBy(const Offset(8, 0));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      expect(world.engine.position, Duration.zero);
      expect(world.player.position.value, Duration.zero);
      await expectStored(tester, book, 0, episode: episode);

      final again = await tester.startGesture(
        box.centerLeft + const Offset(20, 0),
      );
      await again.moveTo(box.center);
      await tester.pump();
      final dragged = tester.widget<Slider>(slider).value.round();
      expect(dragged, greaterThan(300000));
      await again.up();
      await tester.pump();
      expect(world.engine.position.inMilliseconds, dragged);
      await expectStored(tester, book, dragged, episode: episode);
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

  // 20 分鐘一集時，這些位置（毫秒）前後半秒內百分比會進位。滑桿手上的位置
  // 可能晚半秒：讀屏念的百分比要和畫面上的時間一致，往前往後跳要從播放器當下
  // 的位置算。
  const roundingEdges = [
    173500, 174000, 174500, 175000, //
    341500, 342000, 342500, 343000,
    677500, 678000, 678500, 679000,
    689500, 690000, 690500, 691000,
  ];

  testWidgets(
    'with a screen reader on, the progress bar reads out and adjusts from '
    'the exact playing position',
    (tester) async {
      final book = _book();
      world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
      await tester.runAsync(() => world.seed(book));
      screenReader(tester);
      await open(tester, book);
      await settle(tester);
      final bar = find.semantics.byFlag(SemanticsFlag.isSlider);
      // 系統規定的一步：Android 是全長的 5%，iPhone 是 10%。
      final step = switch (defaultTargetPlatform) {
        TargetPlatform.iOS => 120000,
        _ => 60000,
      };

      for (final at in roundingEdges) {
        // 和播放時一樣連著回報：前一次在半秒前，只有這一次進位。
        Future<void> playTo() async {
          for (final ms in [at - 500, at]) {
            world.engine.advance(Duration(milliseconds: ms));
            await tester.pump();
          }
        }

        await playTo();
        expect(
          bar.evaluate().single.value,
          '${(at ~/ 1000 * 1000 / 1200000 * 100).round()}%',
          reason: '$at',
        );
        tester.semantics.increase(bar);
        await tester.pump();
        expect(world.engine.position.inMilliseconds, at + step);
        await expectStored(tester, book, at + step);
        await playTo();
        tester.semantics.decrease(bar);
        await tester.pump();
        expect(world.engine.position.inMilliseconds, at - step);
        await expectStored(tester, book, at - step);
      }

      // 離頭尾不到一步，就停在頭尾。
      for (final (at, action, to) in [
        (30500, tester.semantics.decrease, 0),
        (1190500, tester.semantics.increase, 1200000),
      ]) {
        for (final ms in [at - 500, at]) {
          world.engine.advance(Duration(milliseconds: ms));
          await tester.pump();
        }
        action(bar);
        await tester.pump();
        expect(world.engine.position.inMilliseconds, to);
      }

      await close(tester);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('the progress bar only follows visible progress, even while the '
      'system reports a screen reader', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    screenReader(tester);
    await open(tester, book);
    await settle(tester);
    final slider = find.byType(Slider);
    Future<void> playTo(int ms) async {
      world.engine.advance(Duration(milliseconds: ms));
      await tester.pump();
    }

    // 一分鐘回報 120 次，時間文字只換 60 次。
    var rebuilt = 0;
    var last = tester.widget<Slider>(slider);
    for (var i = 1; i <= 120; i++) {
      final at = 60000 + i * 500;
      await playTo(at);
      expect(find.text(formatPlayTime(Duration(milliseconds: at))), findsOne);
      final now = tester.widget<Slider>(slider);
      if (!identical(now, last)) rebuilt++;
      last = now;
    }
    expect(rebuilt, lessThanOrEqualTo(61));

    // 手指點哪就跳到哪，不加上滑桿比播放器慢的那一點。
    await playTo(174000);
    await playTo(174500);
    expect(tester.widget<Slider>(slider).value, 174000);
    await tester.tap(slider);
    await tester.pump();
    expect(world.engine.position.inMilliseconds, 600000);
    await close(tester);
  });

  testWidgets('while the progress bar has keyboard focus, the arrow keys '
      'move from the exact playing position', (tester) async {
    final book = _book();
    world = _World(AppDatabase.forTesting(NativeDatabase.memory()));
    await tester.runAsync(() => world.seed(book));
    await open(tester, book);
    await settle(tester);
    final slider = find.byType(Slider);
    bool focused() =>
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorWidgetOfExactType<Slider>() !=
        null;
    for (var i = 0; i < 100 && !focused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(focused(), isTrue);

    for (final at in [174000, 174500]) {
      world.engine.advance(Duration(milliseconds: at));
      await tester.pump();
      expect(tester.widget<Slider>(slider).value, at);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(world.engine.position.inMilliseconds, 234500);
    await expectStored(tester, book, 234500);

    FocusManager.instance.primaryFocus!.unfocus();
    await tester.pump();
    for (final at in [240000, 240500]) {
      world.engine.advance(Duration(milliseconds: at));
      await tester.pump();
    }
    expect(tester.widget<Slider>(slider).value, 240000);
    await close(tester);
  }, semanticsEnabled: false);
}
