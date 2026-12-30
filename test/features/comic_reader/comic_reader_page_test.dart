import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/comic_reader/comic_reader_page.dart';
import 'package:night_reader/features/comic_reader/comic_reader_menu.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/features/settings/comic_paper_tint.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/screen_dim.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../../support/reader_menu.dart';
import '../../support/real_work.dart';
import '../../support/sheet_entrance.dart';
import 'comic_test_pages.dart';
import '../../support/volume_keys.dart';

/// 開著的書抓到另一台的進度：照 [pulled] 給。
class _CloudSync extends SyncService {
  PulledProgress? pulled;

  @override
  Future<PulledProgress?> pullProgress(String bookUrl) async => pulled;
}

void main() {
  late AppDatabase db;
  final book = Book(
    bookUrl: 'local://comic/1',
    origin: 'local',
    name: '夜行漫畫',
    type: 2,
    chapterIndex: 1,
    charOffset: 2,
    isInBookshelf: true,
  );
  final chapters = [
    for (var i = 0; i < 4; i++)
      BookChapter(
        url: 'local://comic/1/$i',
        title: '第${i + 1}話',
        bookUrl: book.bookUrl,
        index: i,
      ),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await getIt<BookDao>().upsert(book);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await waitForRealWork(
        tester,
        comicImagesSettled,
        limit: const Duration(milliseconds: 30),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    Brightness brightness = Brightness.light,
    List<BookChapter>? toc,
    FakeComicSource? source,
    bool untilPaperOpens = true,
    Book? initial,
    bool settled = true,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => ScreenDim(child: child!),
        home: ComicReaderPage(
          book: (initial ?? book).copyWith(),
          initialChapters: toc ?? chapters,
          pageSource: source ?? FakeComicSource(),
        ),
      ),
    );
    if (!settled) return;
    await settle(tester);
    // 紙等呼吸收住才掀（最多再一輪半），測試的假時間一步比較大。
    for (var i = 0; untilPaperOpens && i < 4; i++) {
      if (find.byType(LoadingVeil).evaluate().isEmpty) break;
      await settle(tester);
    }
  }

  double scrollPixels(WidgetTester tester) => tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position
      .pixels;

  Finder fadingInStrip() => find.descendant(
    of: find.byType(ComicStripView),
    matching: find.byType(FadeTransition),
  );

  group('紙', () {
    testWidgets('開書時紙蓋到畫面上的圖都讀完才掀；蓋著時拖不動，圖不淡入', (tester) async {
      final source = FakeComicSource();
      final gates = {for (var i = 0; i < 4; i++) (1, i): Completer<void>()};
      source.pageGates.addAll(gates);
      await open(tester, source: source, untilPaperOpens: false);
      expect(find.byType(LoadingVeil), findsOneWidget, reason: '圖還沒到');
      final before = scrollPixels(tester);
      await tester.dragFrom(const Offset(200, 600), const Offset(0, -300));
      await settle(tester);
      expect(scrollPixels(tester), before, reason: '紙蓋著時拖動不給條漫');
      expect(find.byType(LoadingVeil), findsOneWidget);

      for (final gate in gates.values) {
        gate.complete();
      }
      for (var i = 0; i < 6; i++) {
        await waitForRealWork(
          tester,
          comicImagesSettled,
          limit: const Duration(milliseconds: 30),
        );
        await tester.pump(const Duration(milliseconds: 16));
        expect(fadingInStrip(), findsNothing, reason: '紙底下的圖直接畫');
      }
      await settle(tester);
      await settle(tester);
      expect(find.byType(LoadingVeil), findsNothing, reason: '圖都到了就掀紙');
      expect(scrollPixels(tester), before);
    });

    testWidgets('紙蓋著時音量鍵照常調音量、點一下叫出選單', (tester) async {
      final paging = watchVolumeKeyPaging();
      final source = FakeComicSource();
      final gate = Completer<void>();
      source.pageGates[(1, 2)] = gate;
      await open(tester, source: source, untilPaperOpens: false);
      expect(find.byType(LoadingVeil), findsOneWidget);
      expect(paging.lastOrNull, isNot(isTrue), reason: '紙蓋著不攔音量鍵');

      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      expect(find.text('上一話').hitTestable(), findsOneWidget);
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);

      gate.complete();
      await settle(tester);
      await settle(tester);
      expect(find.byType(LoadingVeil), findsNothing);
      expect(paging.last, isTrue, reason: '紙掀開後音量鍵翻頁');
    });

    testWidgets('跳章時紙先淡入蓋滿才換到那一話', (tester) async {
      await open(tester);
      expect(find.byType(LoadingVeil), findsNothing);
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      expect(find.text('第2話').hitTestable(), findsWidgets);

      await tester.tap(find.text('下一話').hitTestable());
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(LoadingVeil), findsOneWidget);
      expect(
        find.text('第3話').hitTestable(),
        findsNothing,
        reason: '紙還在淡入，條漫還是原本那一話',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await settle(tester);
      await settle(tester);
      expect(find.text('第3話').hitTestable(), findsWidgets);
      expect(find.byType(LoadingVeil), findsNothing);
    });

    testWidgets('開書時條漫先建，選單接著一格一塊；紙還蓋著就叫得出選單', (tester) async {
      final source = FakeComicSource();
      final gate = Completer<void>();
      source.pageGates[(1, 2)] = gate;
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      await open(tester, source: source, settled: false);
      for (var i = 0; find.byType(ComicStripView).evaluate().isEmpty; i++) {
        expect(i, lessThan(300), reason: '條漫一直沒建');
        await waitForRealWork(
          tester,
          comicImagesSettled,
          limit: const Duration(milliseconds: 5),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      final menus = find.byType(ReaderTopMenu, skipOffstage: false);
      expect(menus, findsNothing, reason: '建條漫那一格不建選單');
      await tester.pump(const Duration(milliseconds: 16));
      expect(menus, findsOneWidget);
      final buttons = find.byTooltip('開始自動捲動', skipOffstage: false);
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.byType(ComicReaderBottomMenu, skipOffstage: false),
        findsOneWidget,
      );
      expect(buttons, findsNothing, reason: '上方圓鈕不和下選單同一格');
      await tester.pump(const Duration(milliseconds: 16));
      expect(buttons, findsOneWidget);
      expect(find.byType(LoadingVeil), findsOneWidget);
      gate.complete();
      await settle(tester);
      await settle(tester);
    });

    testWidgets('換話、掀紙時不重建選單與收著的目錄', (tester) async {
      await open(tester);
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      // 看過一次目錄，收起後它留在畫面外。
      await tester.tap(find.text('目錄').hitTestable());
      await settle(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(
        find.byType(ReaderChaptersDrawer, skipOffstage: false),
        findsOneWidget,
      );
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);

      final rebuilds = <Type, int>{};
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        final type = element.widget.runtimeType;
        rebuilds[type] = (rebuilds[type] ?? 0) + 1;
      };
      try {
        await tester.tap(find.text('下一話').hitTestable());
        await settle(tester);
        await settle(tester);
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(find.byType(LoadingVeil), findsNothing, reason: '紙掀開了');
      expect(find.text('第3話').hitTestable(), findsWidgets, reason: '真的換話了');
      for (final type in [
        ComicReaderPage,
        ReaderTopMenu,
        ComicReaderBottomMenu,
        ReaderChaptersDrawer,
      ]) {
        expect(rebuilds[type] ?? 0, 0, reason: '不重建 $type');
      }
    });

    testWidgets('開書失敗：紙掀開露出原因與「重試」', (tester) async {
      await open(tester, toc: const []);
      await settle(tester);
      expect(find.byType(LoadingVeil), findsNothing);
      expect(find.text('打不開這本漫畫').hitTestable(), findsOneWidget);
      expect(find.text('目錄是空的'), findsOneWidget);
      expect(find.text('重試').hitTestable(), findsOneWidget);
    });

    testWidgets('開書失敗：左上角的返回照離開流程，沒加入書架的書先問', (tester) async {
      await open(
        tester,
        toc: const [],
        initial: book.copyWith(isInBookshelf: false),
      );
      await settle(tester);
      await tester.tap(find.byTooltip('返回'));
      await settle(tester);
      expect(find.textContaining('加入書架？'), findsOneWidget);
    });
  });

  testWidgets('開在上次讀到的那一話那一張，點中間叫出選單', (tester) async {
    await open(tester);
    expect(find.byType(ComicStripView), findsOneWidget);
    // 選單收著時滑到畫面外，點不到。
    expect(find.text('第 3 / 4 張').hitTestable(), findsNothing);

    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('第 3 / 4 張').hitTestable(), findsOneWidget);
    expect(find.text('第2話').hitTestable(), findsWidgets);
    expect(find.text('上一話').hitTestable(), findsOneWidget);
    expect(find.text('漫畫偏好').hitTestable(), findsOneWidget);
  });

  /// 往下捲一段，等進度寫進資料庫，再把那本書讀出來。
  Future<Book> scrollAndSave(WidgetTester tester) async {
    await tester.drag(find.byType(ComicStripView), const Offset(0, -700));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    return (await tester.runAsync(
      () => getIt<BookDao>().getByUrl(book.bookUrl),
    ))!;
  }

  testWidgets('捲動後把第幾話第幾張存進書裡', (tester) async {
    await open(tester);
    final saved = await scrollAndSave(tester);
    expect(saved.chapterIndex, 1);
    expect(saved.charOffset, 3);
    expect(saved.durChapterTitle, '第2話');
  });

  testWidgets('閱讀中檢查更新換了目錄，存的第幾話照章節網址對到新目錄', (tester) async {
    await open(tester);
    // 開 App 的書架檢查更新在閱讀時換上新目錄：最前面多了一話，資料庫的
    // 進度照網址對到新的序號 2。
    await tester.runAsync(() async {
      await getIt<ChapterDao>().replaceByBook(book.bookUrl, [
        BookChapter(
          url: 'local://comic/1/extra',
          title: '番外',
          bookUrl: book.bookUrl,
          index: 0,
        ),
        for (final chapter in chapters)
          chapter.copyWith(index: chapter.index + 1),
      ]);
      final stored = (await getIt<BookDao>().getByUrl(book.bookUrl))!
        ..chapterIndex = 2;
      await getIt<BookDao>().upsert(stored);
    });

    final saved = await scrollAndSave(tester);
    expect(saved.chapterIndex, 2);
    expect(saved.durChapterTitle, '第2話');
  });

  testWidgets('閱讀中檢查更新換了話的網址，存的第幾話照換目錄記下的新網址對到新目錄', (tester) async {
    addTearDown(MovedChapters.clear);
    await open(tester);
    // 檢查更新換上新目錄：最前面多了一話，每一話都換了網址。
    await tester.runAsync(() async {
      await getIt<ChapterDao>().replaceByBook(book.bookUrl, [
        BookChapter(
          url: 'local://comic/1/extra',
          title: '番外',
          bookUrl: book.bookUrl,
          index: 0,
        ),
        for (final chapter in chapters)
          chapter.copyWith(url: '${chapter.url}/v2', index: chapter.index + 1),
      ]);
      MovedChapters.record(book.bookUrl, {
        for (final chapter in chapters) chapter.url: '${chapter.url}/v2',
      });
    });

    final saved = await scrollAndSave(tester);
    expect(saved.chapterIndex, 2);
    expect(saved.durChapterTitle, '第2話');
  });

  testWidgets('閱讀中檢查更新換了話的網址與序號、只留話號：存的第幾話照話名對到新目錄', (tester) async {
    addTearDown(MovedChapters.clear);
    final titled = [
      for (final (i, title) in const [
        '第1話 開端',
        '第2話 風起',
        '第3話 雲湧',
        '第4話 終章',
      ].indexed)
        BookChapter(
          url: 'local://comic/1/$i',
          title: title,
          bookUrl: book.bookUrl,
          index: i,
        ),
    ];
    await open(tester, toc: titled);
    // 檢查更新換上新目錄：最前面多了一話，第 2 話換了網址、只回來話號。
    await tester.runAsync(() async {
      await getIt<ChapterDao>().replaceByBook(book.bookUrl, [
        BookChapter(
          url: 'local://comic/1/extra',
          title: '番外',
          bookUrl: book.bookUrl,
          index: 0,
        ),
        titled[0].copyWith(index: 1),
        titled[1].copyWith(url: 'local://comic/1/v2/1', title: '第2話', index: 2),
        titled[2].copyWith(index: 3),
        titled[3].copyWith(index: 4),
      ]);
      final stored = (await getIt<BookDao>().getByUrl(book.bookUrl))!
        ..chapterIndex = 2;
      await getIt<BookDao>().upsert(stored);
      // 換目錄時沒認出換了網址的那一話，對應是空的。
      MovedChapters.record(book.bookUrl, const {});
    });

    final saved = await scrollAndSave(tester);
    expect(saved.chapterIndex, 2);
    expect(saved.durChapterTitle, '第2話 風起');
  });

  testWidgets('選單與換章分隔的章名照繁簡轉換', (tester) async {
    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
    await getIt<SharedPreferences>().setInt(PreferKey.readerChineseConvert, 1);
    await open(
      tester,
      toc: [
        for (final (i, title) in const ['第一话 开始', '第二话 归来', '第三话 开始'].indexed)
          BookChapter(
            url: 'local://comic/1/$i',
            title: title,
            bookUrl: book.bookUrl,
            index: i,
          ),
      ],
    );

    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('第二話 歸來'), findsWidgets);
    expect(find.text('第二话 归来'), findsNothing);
  });

  /// 畫面上已經畫出來的漫畫圖各乘上什麼顏色。
  Set<Color?> pageTints(WidgetTester tester) => {
    for (final image in tester.widgetList<RawImage>(find.byType(RawImage)))
      image.color,
  };

  testWidgets('深色時照選的紙色染每張圖，淺色時照原色', (tester) async {
    await getIt<SharedPreferences>().setString(
      PreferKey.comicPaperTint,
      ComicPaperTint.warmGray.name,
    );
    await open(tester, brightness: Brightness.dark);
    expect(find.byType(RawImage), findsWidgets);
    expect(pageTints(tester), {ComicPaperTint.warmGray.color});
    expect(
      tester
          .widgetList<RawImage>(find.byType(RawImage))
          .map((image) => image.colorBlendMode)
          .toSet(),
      {BlendMode.modulate},
    );

    await open(tester);
    expect(find.byType(RawImage), findsWidgets);
    expect(pageTints(tester), {null});
  });

  testWidgets('漫畫偏好選了紙色，圖跟著換、記下來；淺色時那一排灰掉', (tester) async {
    Future<void> openPreferences() async {
      await tester.tapAt(const Offset(200, 400));
      await tester.pump(const Duration(milliseconds: 400));
      await settle(tester);
      await tester.tap(find.text('漫畫偏好').hitTestable());
      await settle(tester);
      await waitForSheetContent(tester);
    }

    await open(tester, brightness: Brightness.dark);
    expect(pageTints(tester), {null});
    await openPreferences();
    expect(find.text('深色時的紙色'), findsOneWidget);
    await tester.tap(find.text('宣紙'));
    await settle(tester);
    expect(pageTints(tester), {ComicPaperTint.xuan.color});
    expect(
      getIt<SharedPreferences>().getString(PreferKey.comicPaperTint),
      ComicPaperTint.xuan.name,
    );

    await open(tester);
    await openPreferences();
    await tester.tap(find.text('深灰'), warnIfMissed: false);
    await settle(tester);
    expect(
      getIt<SharedPreferences>().getString(PreferKey.comicPaperTint),
      ComicPaperTint.xuan.name,
    );
    expect(pageTints(tester), {null});
  });

  // ─── 點擊區域、音量鍵、亮度條 ──────────────────────────────────────

  Future<void> setClickActions(Map<int, ReaderTapAction> zones) =>
      getIt<SharedPreferences>().setString(
        PreferKey.readerClickActions,
        [for (var i = 0; i < 9; i++) (zones[i] ?? ReaderTapAction.menu).code]
            .join(','),
      );

  testWidgets('滑動畫面收起選單，同一次手勢仍捲動條漫', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    expect(readerMenuAt(1), isTrue);
    final before = scrollPixels(tester);
    await tester.dragFrom(const Offset(200, 415), const Offset(0, -175));
    await settle(tester);
    expect(scrollPixels(tester), greaterThan(before));
    expect(readerMenuAt(0), isTrue);
  });

  for (final target in ['全域系統設定', '書籍詳情']) {
    testWidgets('更多開啟$target，返回動畫結束才復原選單', (tester) async {
      await open(tester);
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      await tester.tap(find.byTooltip('更多').hitTestable());
      await settle(tester);
      final visible = tester
          .widget<ReaderTopMenu>(find.byType(ReaderTopMenu))
          .controlsVisible;
      await tester.tap(find.text(target));
      await settle(tester);
      expect(find.byType(ComicStripView), findsNothing);
      expect(visible.value, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(visible.value, isFalse);
      await settle(tester);
      expect(find.byType(ComicStripView), findsOneWidget);
      expect(readerMenuAt(1), isTrue);
    });
  }

  testWidgets('從詳情點一話，回到那一話直接閱讀', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    await tester.tap(find.byTooltip('更多').hitTestable());
    await settle(tester);
    await tester.tap(find.text('書籍詳情'));
    await settle(tester);
    Navigator.of(tester.element(find.byType(BookDetailPage)))
        .pop<String>(chapters[2].url);
    await settle(tester);
    await settle(tester);
    final top = tester.widget<ReaderTopMenu>(find.byType(ReaderTopMenu));
    expect(top.navigation.current.value, 2);
    expect(readerMenuAt(0), isTrue);
  });

  testWidgets('點擊區域照閱讀偏好的九格：預設點邊角也叫出選單', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(40, 760));
    await settle(tester);
    expect(find.text('漫畫偏好').hitTestable(), findsOneWidget);
    expect(readerMenuAt(1), isTrue);
  });

  group('另一台讀到較新的地方', () {
    final hint = '另一台讀到：第3話';

    /// 開在第 1 話，雲端那一筆在第 3 話；上一章那一格按了只提示「已經是
    /// 第一話」，位置不動。
    Future<void> openAtFirst(WidgetTester tester) async {
      final previous = SyncService.instance;
      final cloud = _CloudSync();
      SyncService.instance = cloud;
      addTearDown(() => SyncService.instance = previous);
      await setClickActions({0: ReaderTapAction.prevChapter});
      await tester.runAsync(
        () => getIt<BookDao>().upsert(
          book.copyWith(chapterIndex: 0, charOffset: 0),
        ),
      );
      await open(
        tester,
        initial: book.copyWith(chapterIndex: 0, charOffset: 0),
      );
      cloud.pulled = PulledProgress(
        const SyncedProgress(
          chapterIndex: 2,
          charOffset: 0,
          chapterTitle: '第3話',
          time: 5,
        ),
        (_) async {},
      );
      TestWidgetsFlutterBinding.instance
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
    }

    testWidgets('提示寫出要跳去的話名', (tester) async {
      await openAtFirst(tester);
      expect(find.text(hint), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, '跳過去'), findsOneWidget);
    });

    testWidgets('被別的提示蓋掉：那則收起後補回來', (tester) async {
      await openAtFirst(tester);
      AppNotice.of(tester.element(find.byType(Scaffold).first)).show('已經是第一話');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('已經是第一話'), findsOneWidget);
      expect(find.text(hint), findsNothing);

      await settle(tester);
      await settle(tester);
      expect(find.text('已經是第一話'), findsNothing, reason: '那則已經收起');
      expect(find.text(hint), findsOneWidget);
      expect(find.widgetWithText(SnackBarAction, '跳過去'), findsOneWidget);
    });

    testWidgets('點別處叫出別的提示：那則跟著收起，不再補回', (tester) async {
      await openAtFirst(tester);
      await tester.tapAt(const Offset(40, 40));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('已經是第一話'), findsOneWidget);

      await settle(tester);
      await settle(tester);
      expect(find.text('已經是第一話'), findsNothing);
      expect(find.text(hint), findsNothing);
    });
  });

  testWidgets('改了一格就照那一格做：下一頁捲四分之三屏，上一章到頭時提示', (tester) async {
    await setClickActions({
      4: ReaderTapAction.nextPage,
      0: ReaderTapAction.prevChapter,
    });
    await open(tester);
    final before = scrollPixels(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    expect(scrollPixels(tester), closeTo(before + 600, 1));
    expect(readerMenuAt(0), isTrue, reason: '正中間改成下一頁，不叫出選單');

    // 開在第 2 話：上一章到第 1 話，再按就提示已經是第一話。
    await tester.tapAt(const Offset(40, 40));
    await settle(tester);
    await tester.tapAt(const Offset(40, 40));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('已經是第一話'), findsOneWidget);
  });

  testWidgets('自動捲動中點「自動翻頁」格是停下，不會又開回來', (tester) async {
    await setClickActions({
      for (var i = 0; i < 9; i++) i: ReaderTapAction.toggleAutoPage,
    });
    await open(tester);
    final before = scrollPixels(tester);
    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 500));
    final running = scrollPixels(tester);
    expect(running, greaterThan(before), reason: '點了開始自動捲動');

    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 300));
    final stopped = scrollPixels(tester);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(scrollPixels(tester), stopped, reason: '按下去停下，放開不再開回來');
  });

  group('音量鍵', () {
    final paging = recordVolumeKeyPaging();

    Future<void> press(WidgetTester tester, {required bool down}) async {
      await sendVolumeKey(down: down);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(AppMotion.scroll + const Duration(milliseconds: 40));
    }

    testWidgets('選單收著時捲四分之三屏；選單、目錄開著時照常調音量', (tester) async {
      await open(tester);
      expect(paging.last, isTrue);
      final before = scrollPixels(tester);
      await press(tester, down: true);
      expect(scrollPixels(tester), closeTo(before + 600, 1));
      await press(tester, down: false);
      expect(scrollPixels(tester), closeTo(before, 1));

      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      expect(paging.last, isFalse, reason: '選單開著不攔');

      await tester.tap(find.text('目錄').hitTestable());
      await settle(tester);
      expect(paging.last, isFalse, reason: '目錄開著不攔');

      // 點暗幕收起目錄（開目錄時選單已收起）：目錄離開畫面，音量鍵又歸條漫。
      await tester.tapAt(const Offset(380, 400));
      await settle(tester);
      expect(find.byType(ReaderChaptersDrawer), findsNothing);
      expect(paging.last, isTrue, reason: '目錄收起後又攔');
    });

    testWidgets('「反向」時音量上往下捲', (tester) async {
      await getIt<SharedPreferences>().setBool(
        PreferKey.readerVolumeKeyReversed,
        true,
      );
      await open(tester);
      final before = scrollPixels(tester);
      await press(tester, down: false);
      expect(scrollPixels(tester), closeTo(before + 600, 1));
    });
  });

  testWidgets('選單打開時左側有亮度條；拖到加暗段整個畫面疊黑，條漫不重建', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    final bar = find.byType(ReaderBrightnessBar).hitTestable();
    expect(bar, findsOneWidget);
    final rect = tester.getRect(find.byType(ReaderBrightnessBar));
    expect(rect.left, lessThan(40), reason: '亮度條在左側');

    final dimLayer = find
        .descendant(
          of: find.byType(ScreenDim),
          matching: find.byType(CustomPaint),
        )
        .last;
    expect(dimLayer, paintsNothing);

    final strip = tester.state(find.byType(ComicStripView));
    final rebuilds = <Type, int>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      final type = element.widget.runtimeType;
      rebuilds[type] = (rebuilds[type] ?? 0) + 1;
    };
    // 膠囊從中間一路拖到底，跨過加暗段那條線。
    final gesture = await tester.startGesture(
      Offset(rect.center.dx, rect.top + rect.height * 0.6),
    );
    try {
      for (var i = 1; i <= 8; i++) {
        await gesture.moveTo(
          Offset(rect.center.dx, rect.top + rect.height * (0.6 + 0.05 * i)),
          timeStamp: Duration(milliseconds: 16 * i),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(dimLayer, paints..rect(), reason: '拉到加暗段疊上一層黑');
      for (final type in [
        ComicStripView,
        ReaderTopMenu,
        ComicReaderBottomMenu,
      ]) {
        expect(rebuilds[type] ?? 0, 0, reason: '拖亮度條不應重建 $type');
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
      await gesture.up();
    }
    await settle(tester);
    expect(
      identical(tester.state(find.byType(ComicStripView)), strip),
      isTrue,
      reason: '疊上黑層時條漫不重掛',
    );
    expect(dimLayer, paints..rect());
    expect(
      getIt<SharedPreferences>().getBool(PreferKey.readerBrightnessAuto),
      isFalse,
    );
  });

  testWidgets('iPhone 也有亮度條：往下拖疊黑，跟隨系統時不疊', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    final dimLayer = find
        .descendant(
          of: find.byType(ScreenDim),
          matching: find.byType(CustomPaint),
        )
        .last;
    expect(dimLayer, paintsNothing);

    final rect = tester.getRect(find.byType(ReaderBrightnessBar));
    await tester.tapAt(Offset(rect.center.dx, rect.center.dy));
    await settle(tester);
    expect(dimLayer, paints..rect());

    await tester.tap(find.byTooltip('亮度跟隨系統'));
    await settle(tester);
    expect(dimLayer, paintsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('打開漫畫偏好時上下選單與亮度條收起，關掉後回到選單打開的樣子', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    expect(readerMenuAt(1), isTrue);

    await tester.tap(find.text('漫畫偏好').hitTestable());
    await settle(tester);
    await waitForSheetContent(tester);
    expect(readerMenuAt(0), isTrue, reason: '面板開著時選單收起');

    await tester.tapAt(const Offset(200, 20));
    await settle(tester);
    expect(readerMenuAt(1), isTrue, reason: '面板關掉後選單回來');
  });

  testWidgets('格距拉長時，漫畫偏好露出來的每一格都有骨架或內容', (tester) async {
    useSheetClock(Duration.zero);
    await open(tester);
    for (final gap in kSheetFrameGaps) {
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      await tester.tap(find.text('漫畫偏好').hitTestable());
      await expectCoveredEntrance(tester, '漫畫偏好', gap: gap);
      // 關掉面板，再收起選單，下一輪從頭打開。
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
    }
  });

  testWidgets('系統開「移除動畫」時，漫畫偏好露出來的第一格只畫骨架', (tester) async {
    removeAnimations(tester);
    await open(tester);
    for (final gap in const [16, 50, 300]) {
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
      await tester.tap(find.text('漫畫偏好').hitTestable());
      await expectSkeletonAfterSlide(tester, '漫畫偏好', gap: gap);
      // 關掉面板，再收起選單，下一輪從頭打開。
      await tester.tapAt(const Offset(200, 20));
      await settle(tester);
      await tester.tapAt(const Offset(200, 400));
      await settle(tester);
    }
  });

  testWidgets('漫畫偏好的九格和閱讀偏好是同一個值', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    await tester.tap(find.text('漫畫偏好').hitTestable());
    await settle(tester);
    await waitForSheetContent(tester);
    final cell = find.text('喚起選單').first;
    await tester.ensureVisible(cell);
    await settle(tester);
    await tester.tap(cell);
    await settle(tester);
    await tester.tap(find.text('下一頁').last);
    await settle(tester);
    expect(
      getIt<SharedPreferences>()
          .getString(PreferKey.readerClickActions)
          ?.split(',')
          .first,
      '${ReaderTapAction.nextPage.code}',
    );
  });

  testWidgets('讀著網路漫畫時別處換了書源網址：選單上的書源換成新的', (tester) async {
    const oldUrl = 'https://comic-old.test';
    const newUrl = 'https://comic-new.test';
    final network = Book(
      bookUrl: '$oldUrl/book/1',
      origin: oldUrl,
      originName: '舊書源',
      name: '夜行漫畫',
      type: 2,
      isInBookshelf: true,
    );
    await tester.runAsync(() async {
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: oldUrl, bookSourceName: '舊書源'),
      );
      await getIt<BookDao>().upsert(network);
    });
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: ComicReaderPage(
          book: network.copyWith(),
          initialChapters: [
            for (var i = 0; i < 4; i++)
              BookChapter(
                url: '$oldUrl/c/$i',
                title: '第${i + 1}話',
                bookUrl: network.bookUrl,
                index: i,
              ),
          ],
          pageSource: FakeComicSource(),
        ),
      ),
    );
    await settle(tester);
    await tester.tapAt(const Offset(200, 400));
    await settle(tester);
    expect(find.text('舊書源').hitTestable(), findsOneWidget);

    await tester.runAsync(() async {
      await getIt<BookSourceDao>().upsert(
        BookSource(bookSourceUrl: newUrl, bookSourceName: '新書源'),
      );
      await getIt<BookDao>().moveOrigin(oldUrl, newUrl, toName: '新書源');
      AppEventBus().fire(
        AppEventBus.sourceMoved,
        data: const SourceMovedEvent(fromUrl: oldUrl, toUrl: newUrl),
      );
    });
    await settle(tester);

    expect(find.text('新書源').hitTestable(), findsOneWidget);
  });
}
