import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/features/comic_reader/comic_chapter_transition.dart';
import 'package:night_reader/features/comic_reader/comic_page_view.dart';
import 'package:night_reader/features/comic_reader/comic_strip_model.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../../support/real_work.dart';
import 'comic_test_pages.dart';

const _screen = Size(400, 800);

class _Harness {
  _Harness(
    this.source, {
    int chapter = 0,
    int page = 0,
    int chapters = 5,
    ComicStripModel? model,
  }) : model =
           model ??
           ComicStripModel(
             source: source,
             chapterCount: chapters,
             chapterIndex: chapter,
             pageIndex: page,
           );

  final FakeComicSource source;
  final ComicStripModel model;
  final ComicStripController controller = ComicStripController();
  final List<ComicLocation> locations = [];
  final List<int> taps = [];

  ComicLocation get last => locations.last;

  Future<void> pump(
    WidgetTester tester, {
    SourceFailureRemedy? Function(Object error)? remedyFor,
    ValueChanged<String>? webUrlOpener,
    double initialFraction = 0,
    bool started = false,
    ThemeData? theme,
  }) async {
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: ComicStripView(
            model: model,
            controller: controller,
            foreground: Colors.black,
            accent: Colors.orange,
            onLocation: locations.add,
            onTap: taps.add,
            titleOf: (i) => '第${i + 1}話',
            gapBetween: (a, b) => 0,
            remedyFor: remedyFor,
            webUrlOpener: webUrlOpener,
            initialFraction: initialFraction,
          ),
        ),
      ),
    );
    if (!started) model.start();
    await _settle(tester);
  }
}

/// 等假來源的非同步工作（讀圖、解碼）與畫面。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await waitForRealWork(
      tester,
      comicImagesSettled,
      limit: const Duration(milliseconds: 30),
    );
    await tester.pump(const Duration(milliseconds: 300));
  }
}

double _scrollPixels(WidgetTester tester) =>
    tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels;

/// 沒登入時每一話都要登入才讀得到；登入後（[locked] 改成 false）照常給圖。
class _LockedSource extends FakeComicSource {
  bool locked = true;

  @override
  Future<List<ComicPage>> pagesOf(
    int chapterIndex, {
    CancelToken? cancelToken,
  }) async {
    if (locked) {
      requestedChapters.add(chapterIndex);
      throw LoginCheckException('第 $chapterIndex 話需要登入才看得到');
    }
    return super.pagesOf(chapterIndex);
  }
}

/// 數條漫問了幾次圖的比例：每算一次一張圖的高度問一次。
class _CountingModel extends ComicStripModel {
  _CountingModel({required super.source, required super.chapterCount})
    : super(chapterIndex: 0);

  int measured = 0;

  @override
  double aspectRatioOf(ComicPageItem item) {
    measured++;
    return super.aspectRatioOf(item);
  }
}

void main() {
  // 文字閱讀器同樣的兩道（ReaderAutoPageController）：一幀最多推進 0.08 秒
  // 的量，退到背景就停。
  testWidgets('replacing the comic model preserves the image fraction', (
    tester,
  ) async {
    final first = _Harness(FakeComicSource(), chapter: 1, page: 1);
    await first.pump(tester, initialFraction: 0.25);
    final second = _Harness(FakeComicSource(), chapter: 1, page: 1);
    await second.pump(tester, initialFraction: 0.5);
    expect(second.last.chapterIndex, 1);
    expect(second.last.pageIndex, 1);
    expect(second.last.fraction, closeTo(0.5, 0.001));
  });

  testWidgets('換一份內容（新的模型）後同一個控制器照樣捲得動', (tester) async {
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = ComicStripController();
    Future<void> show(ComicStripModel model) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ComicStripView(
              // 閱讀器重抓這一話、換目錄時照模型換一個新的條漫。
              key: ObjectKey(model),
              model: model,
              controller: controller,
              foreground: Colors.black,
              accent: Colors.orange,
              onLocation: (_) {},
              onTap: (_) {},
              titleOf: (i) => '第${i + 1}話',
              gapBetween: (a, b) => 0,
            ),
          ),
        ),
      );
      model.start();
      await _settle(tester);
    }

    ComicStripModel modelOf() => ComicStripModel(
      source: FakeComicSource(pagesPerChapter: 6),
      chapterCount: 3,
      chapterIndex: 0,
      pageIndex: 0,
    );
    await show(modelOf());
    await show(modelOf());
    final before = _scrollPixels(tester);
    controller.scrollByScreen(forward: true);
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(_scrollPixels(tester), greaterThan(before));
  });

  testWidgets('自動捲動遇到停很久的一幀不一口氣補上', (tester) async {
    final harness = _Harness(FakeComicSource(pagesPerChapter: 3));
    await harness.pump(tester);
    harness.controller.setAutoScroll(0.1);
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final before = _scrollPixels(tester);

    // App 在背景、螢幕關著時不畫幀；回來的第一幀和上一幀差了一分鐘。
    await tester.pump(const Duration(minutes: 1));

    final moved = _scrollPixels(tester) - before;
    expect(moved, greaterThan(0));
    expect(moved, lessThanOrEqualTo(0.1 * _screen.height * 0.08 + 0.01));
    harness.controller.setAutoScroll(0);
  });

  testWidgets('自動捲動在退到背景時停下', (tester) async {
    final harness = _Harness(FakeComicSource(pagesPerChapter: 3));
    var stopped = false;
    harness.controller.onAutoScrollStopped = () => stopped = true;
    await harness.pump(tester);
    harness.controller.setAutoScroll(0.1);
    await tester.pump(const Duration(milliseconds: 16));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    final before = _scrollPixels(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));

    expect(stopped, isTrue);
    expect(_scrollPixels(tester), before);
  });

  testWidgets('目錄或圖還沒到時，佔位方塊照正文配色，不照介面風格', (tester) async {
    final source = FakeComicSource(pagesPerChapter: 1)
      ..chapterGates[0] = Completer<void>()
      ..pageGates[(0, 0)] = Completer<void>();
    final harness = _Harness(source);
    final theme = buildAppTheme(
      AppStyle.plain,
      Brightness.dark,
      textStyle: NightTextStyle.candle,
    );
    await harness.pump(tester, theme: theme);

    final expected = Skeleton.tint(
      NightTextStyle.candle.text,
      dark: true,
      strength: const SkeletonLook().strength,
    );
    Set<Key?> expectReaderInk() {
      final boxes = tester.widgetList<SkeletonBox>(find.byType(SkeletonBox));
      expect(boxes, isNotEmpty);
      for (final box in boxes) {
        expect(box.color, expected);
      }
      return {for (final box in boxes) box.key};
    }

    // 這一話的目錄還沒到，再來是目錄到了、圖還沒到。
    final chapter = expectReaderInk();
    source.chapterGates[0]!.complete();
    await _settle(tester);
    expect(expectReaderInk(), isNot(chapter), reason: '換成圖的那一塊');

    source.pageGates[(0, 0)]!.complete();
    await _settle(tester);
    expect(find.byType(SkeletonBox), findsNothing);
  });

  testWidgets('開在錨點那一張，往下捲接上下一話，換章分隔寫兩話章名', (tester) async {
    final harness = _Harness(
      FakeComicSource(pagesPerChapter: 3),
      chapter: 1,
      page: 2,
    );
    await harness.pump(tester);

    expect(harness.last, const ComicLocation(1, 2));
    // 圖都到了、淡入播完：骨架拿掉，不再呼吸重畫。
    expect(find.byType(SkeletonBox), findsNothing);
    expect(find.text('已閱畢：'), findsOneWidget);
    expect(find.text('第2話'), findsOneWidget);
    expect(find.text('第3話'), findsOneWidget);
    // 錨點那一話放上去後，先拿前後各兩話（下一話先、上一話後）。
    expect(harness.source.requestedChapters, [1, 2, 0, 3]);

    await tester.drag(find.byType(ComicStripView), const Offset(0, -1200));
    await _settle(tester);
    expect(harness.last.chapterIndex, 2);
  });

  testWidgets('開書、跳章時畫面上的圖讀完，才向書源要前後幾話的圖片清單', (tester) async {
    final source = FakeComicSource(knownSizes: false)
      ..pageGates[(10, 0)] = Completer<void>()
      ..pageGates[(20, 0)] = Completer<void>();
    final harness = _Harness(source, chapter: 10, chapters: 30);
    await harness.pump(tester);
    expect(source.requestedChapters, [10]);
    source.pageGates[(10, 0)]!.complete();
    await _settle(tester);
    expect(source.requestedChapters, [10, 11, 9, 12, 8]);

    source.requestedChapters.clear();
    harness.model.jumpTo(20);
    await _settle(tester);
    expect(source.requestedChapters, [20]);
    source.pageGates[(20, 0)]!.complete();
    await _settle(tester);
    expect(source.requestedChapters, [20, 21, 19, 22, 18]);
  });

  testWidgets('第一張圖一直讀不出來，讀者動手捲了就照樣接上下一話', (tester) async {
    final source = FakeComicSource(knownSizes: false)
      ..pageGates[(1, 0)] = Completer<void>();
    final harness = _Harness(source, chapter: 1);
    await harness.pump(tester);
    expect(source.requestedChapters, [1]);
    await tester.drag(find.byType(ComicStripView), const Offset(0, -80));
    await _settle(tester);
    expect(source.requestedChapters, containsAll([0, 2, 3]));
    source.pageGates[(1, 0)]!.complete();
    await _settle(tester);
  });

  testWidgets('第一話上面寫已達盡頭，往上捲到也不會再要上一話', (tester) async {
    final harness = _Harness(FakeComicSource(pagesPerChapter: 2));
    await harness.pump(tester);
    await tester.drag(find.byType(ComicStripView), const Offset(0, 700));
    await _settle(tester);
    expect(find.text('已達盡頭'), findsOneWidget);
    expect(find.text('這一章：'), findsOneWidget);
    expect(harness.source.requestedChapters, isNot(contains(-1)));
  });

  testWidgets('單張失敗仍可開啟網頁、重試後只補回該張', (tester) async {
    final source = FakeComicSource()..failingPages.add((0, 0));
    final harness = _Harness(source);
    final opened = <String>[];
    await harness.pump(tester, webUrlOpener: opened.add);
    expect(find.text('這張圖載不到'), findsOneWidget);
    expect(find.text('圖抓不到'), findsOneWidget);
    await tester.tap(find.text('用網頁開啟'));
    await _settle(tester);
    expect(opened, ['https://example.com/0/0-0.png']);
    source.failingPages.clear();
    await tester.tap(find.text('重試'));
    await _settle(tester);
    expect(find.text('這張圖載不到'), findsNothing);
    expect(harness.last, const ComicLocation(0, 0));
  });

  testWidgets('單張需要驗證時「重試」換成驗證，完成後重抓', (tester) async {
    final source = FakeComicSource()..failingPages.add((0, 0));
    final harness = _Harness(source);
    await harness.pump(
      tester,
      webUrlOpener: (_) {},
      remedyFor: (_) => SourceFailureRemedy(
        label: '前往驗證',
        icon: Icons.lock,
        run: (_) async {
          source.failingPages.clear();
          return true;
        },
      ),
    );
    expect(find.text('用網頁開啟'), findsOneWidget);
    expect(find.text('重試'), findsNothing);
    await tester.tap(find.text('前往驗證'));
    await _settle(tester);
    expect(find.text('這張圖載不到'), findsNothing);
  });

  testWidgets('這一話抓不到時寫原因，重試後照常顯示', (tester) async {
    final source = FakeComicSource()..failingChapters.add(0);
    final harness = _Harness(source);
    await harness.pump(tester);
    expect(find.textContaining('第 0 話抓不到'), findsOneWidget);

    source.failingChapters.clear();
    await tester.tap(find.text('重試'));
    await _settle(tester);
    expect(find.textContaining('抓不到'), findsNothing);
    expect(harness.last, const ComicLocation(0, 0));
  });

  testWidgets('要登入才讀得到的一話：「重試」換成「登入」，登入後重抓', (tester) async {
    final source = _LockedSource();
    var runs = 0;
    final harness = _Harness(source);
    await harness.pump(
      tester,
      remedyFor: (error) => SourceFailureRemedy(
        label: '登入',
        icon: Icons.login_rounded,
        run: (context) async {
          runs += 1;
          source.locked = false;
          return true;
        },
      ),
    );
    expect(find.text('登入'), findsOneWidget);
    expect(find.text('重試'), findsNothing);

    await tester.tap(find.text('登入'));
    await _settle(tester);
    expect(runs, 1);
    // 重抓錨點那一話，放上去後先拿後面兩話。
    expect(source.requestedChapters, [0, 0, 1, 2]);
    expect(harness.last, const ComicLocation(0, 0));
  });

  testWidgets('登入頁回來什麼都沒變：不自己重抓，給「重試」；重抓又失敗再給「登入」', (tester) async {
    final source = _LockedSource();
    final harness = _Harness(source);
    await harness.pump(
      tester,
      remedyFor: (error) => SourceFailureRemedy(
        label: '登入',
        icon: Icons.login_rounded,
        run: (context) async => false,
      ),
    );
    await tester.tap(find.text('登入'));
    await _settle(tester);
    expect(source.requestedChapters, [0]);
    expect(find.text('登入'), findsNothing);

    await tester.tap(find.text('重試'));
    await _settle(tester);
    expect(source.requestedChapters, [0, 0]);
    expect(find.text('登入'), findsOneWidget);
    expect(find.text('重試'), findsNothing);
  });

  testWidgets('點一下回報點在九格的哪一格；慣性滑動中按下去只停下來', (tester) async {
    final harness = _Harness(FakeComicSource());
    await harness.pump(tester);
    for (final at in const [
      Offset(200, 400),
      Offset(200, 750),
      Offset(10, 10),
      Offset(390, 790),
    ]) {
      await tester.tapAt(at);
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(harness.taps, [4, 7, 0, 8]);

    await tester.fling(
      find.byType(ComicStripView),
      const Offset(0, -300),
      3000,
    );
    await tester.pump(const Duration(milliseconds: 16));
    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 400));
    expect(harness.taps, hasLength(4));
  });

  testWidgets('上面那張圖晚到、高度變了，畫面頂端看到的內容不動', (tester) async {
    final source = FakeComicSource(knownSizes: false, height: 120)
      ..pageGates[(0, 0)] = Completer<void>();
    final harness = _Harness(source);
    await harness.pump(tester);

    await tester.drag(find.byType(ComicStripView), const Offset(0, -300));
    await _settle(tester);
    final before = _scrollPixels(tester);
    final location = harness.last;

    // 第一張的圖到了：比例 2.0，比骨架的 1.42 高。
    source.pageGates[(0, 0)]!.complete();
    await _settle(tester);
    final grew = 400 * (2.0 - ComicStripModel.defaultAspectRatio);
    expect(_scrollPixels(tester), closeTo(before + grew, 0.5));
    expect(harness.last.pageIndex, location.pageIndex);
  });

  testWidgets('一話的圖清單在畫面建好之前就讀好：照樣接回上次在那張圖的幾成', (tester) async {
    final harness = _Harness(FakeComicSource(), chapters: 1);
    // 本地漫畫讀檔很快，第一幀之前就讀好了。
    harness.model.start();
    await waitForRealWork(
      tester,
      () => harness.model.pageCountOf(0) == 4,
      limit: const Duration(seconds: 1),
    );
    expect(harness.model.pageCountOf(0), 4);

    await harness.pump(tester, initialFraction: 0.5, started: true);

    // 60×90 的圖在寬 400 的畫面上高 600：一半是 300。
    expect(_scrollPixels(tester), closeTo(300, 0.5));
    expect(harness.last.pageIndex, 0);
    expect(harness.last.fraction, closeTo(0.5, 0.001));
  });

  testWidgets('接回上次的位置時圖還沒到：圖到了、高度變了，仍停在那張圖的同一成', (tester) async {
    final source = FakeComicSource(knownSizes: false, height: 120)
      ..pageGates[(0, 0)] = Completer<void>();
    final harness = _Harness(source);
    await harness.pump(tester, initialFraction: 0.5);
    expect(harness.last.fraction, closeTo(0.5, 0.001));

    // 圖的比例 2.0，骨架是 1.42：圖高 800，一半是 400。
    source.pageGates[(0, 0)]!.complete();
    await _settle(tester);
    expect(_scrollPixels(tester), closeTo(400, 0.5));
    expect(harness.last.pageIndex, 0);
    expect(harness.last.fraction, closeTo(0.5, 0.001));
  });

  testWidgets('最後一張的骨架捲不到上次的位置，圖晚到仍接回同一成', (tester) async {
    final source = FakeComicSource(
      pagesPerChapter: 1,
      height: 360,
      knownSizes: false,
    )..pageGates[(0, 0)] = Completer<void>();
    final harness = _Harness(source, chapters: 1);
    await harness.pump(tester, initialFraction: 0.5);
    // 只有一張，骨架連同書末的留白也不足以讓畫面頂端停在骨架中間。
    expect(
      _scrollPixels(tester),
      lessThan(_screen.width * ComicStripModel.defaultAspectRatio / 2),
    );
    source.pageGates[(0, 0)]!.complete();
    await _settle(tester);
    expect(_scrollPixels(tester), closeTo(1200, 0.5));
    expect(harness.last.fraction, closeTo(0.5, 0.001));
  });

  testWidgets('長條圖先縮小再畫，接回進度、轉螢幕都照原圖比例', (tester) async {
    const width = 73;
    const height = 9301;
    final harness = _Harness(
      FakeComicSource(
        pagesPerChapter: 1,
        width: width,
        height: height,
        knownSizes: false,
      ),
      chapters: 1,
    );
    await harness.pump(tester, initialFraction: 0.5);
    for (final screen in [_screen, const Size(800, 400)]) {
      tester.view.physicalSize = screen;
      await _settle(tester);
      final picture = tester.widget<RawImage>(find.byType(RawImage));
      expect(picture.image!.height, lessThanOrEqualTo(8192));
      expect(picture.height, closeTo(screen.width * height / width, 0.5));
      expect(
        _scrollPixels(tester),
        closeTo(screen.width * height / width / 2, 0.5),
      );
      expect(harness.last.fraction, closeTo(0.5, 0.001));
    }
  });

  testWidgets('轉螢幕、改視窗寬度：圖照新寬度變高，畫面頂端仍是同一張的同一成', (tester) async {
    final harness = _Harness(
      FakeComicSource(pagesPerChapter: 20, width: 60, height: 60),
      chapters: 1,
    );
    await harness.pump(tester);
    // 正方形的圖在寬 400 時一張高 400：4100 是第 11 張（第 10 張）的四分之一。
    tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position
        .jumpTo(4100);
    await _settle(tester);
    expect(harness.last.pageIndex, 10);
    expect(harness.last.fraction, closeTo(0.25, 0.001));

    tester.view.physicalSize = const Size(800, 800);
    await _settle(tester);

    expect(harness.last.pageIndex, 10);
    expect(harness.last.fraction, closeTo(0.25, 0.001));
    expect(_scrollPixels(tester), closeTo(10 * 800 + 200, 0.5));
  });

  testWidgets('慣性滑動中轉螢幕：停回轉之前頂端的那一張、那一成', (tester) async {
    final harness = _Harness(
      FakeComicSource(pagesPerChapter: 20, width: 60, height: 60),
      chapters: 1,
    );
    await harness.pump(tester);
    tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position
        .jumpTo(4100);
    await _settle(tester);
    await tester.fling(
      find.byType(ComicStripView),
      const Offset(0, -300),
      3000,
    );
    await tester.pump(const Duration(milliseconds: 100));
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    // 手放開了，還在慣性滑動。
    expect(position.isScrollingNotifier.value, isTrue);
    final before = harness.last;
    final target = before.pageIndex * 800.0 + before.fraction * 800.0;

    tester.view.physicalSize = const Size(800, 400);
    await tester.pump();

    // 轉之前讀到第 11 張的某處：換算後停在同一張的同一成，慣性不再照舊
    // 座標接著滑。
    expect(harness.last.pageIndex, before.pageIndex);
    expect(harness.last.fraction, closeTo(before.fraction, 0.02));
    expect(position.pixels, closeTo(target, 1));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, closeTo(target, 1));
    expect(position.isScrollingNotifier.value, isFalse);
  });

  testWidgets('換章分隔在畫面頂端時轉螢幕：分隔留在頂端，不跳到下一話', (tester) async {
    final harness = _Harness(FakeComicSource(pagesPerChapter: 3), chapters: 2);
    await harness.pump(tester);
    final separator = find.ancestor(
      of: find.text(ComicChapterTransition.finishedLabel),
      matching: find.byType(ComicChapterTransition),
    );
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    // 第 1 話的 3 張各高 600：換章分隔從 1800 開始。
    position.jumpTo(1800);
    await _settle(tester);
    final height = tester.getSize(separator).height;
    position.jumpTo(1800 + height / 2);
    await _settle(tester);

    tester.view.physicalSize = const Size(800, 400);
    await _settle(tester);

    // 轉之前分隔在畫面頂端的中間：轉之後分隔留在頂端、還在中間，不是把
    // 分隔捲過去、停在下一話第一張的頂端。
    final visible = find.text(ComicChapterTransition.finishedLabel);
    expect(visible, findsOneWidget);
    final visibleSeparator = find.ancestor(
      of: visible,
      matching: find.byType(ComicChapterTransition),
    );
    expect(tester.getCenter(visibleSeparator).dy, closeTo(0, 1));
    expect(tester.getBottomLeft(visibleSeparator).dy, greaterThan(1));
  });

  testWidgets('點兩下放大到兩倍、再點兩下回到原本大小', (tester) async {
    final harness = _Harness(FakeComicSource());
    await harness.pump(tester);
    Matrix4 transform() => tester
        .widget<Transform>(
          find
              .descendant(
                of: find.byType(ComicStripView),
                matching: find.byType(Transform),
              )
              .first,
        )
        .transform;
    // 縮放動畫 200ms，一幀一幀推完。
    Future<void> zoomFrames() async {
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await tester.tapAt(const Offset(100, 400));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(100, 400));
    await zoomFrames();
    expect(transform().getMaxScaleOnAxis(), closeTo(2, 0.001));
    // 點的位置留在原處：x = 100 的內容放大後還在 100。
    expect(transform().getTranslation().x, closeTo(-100, 0.5));

    await tester.tapAt(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(const Offset(200, 400));
    await zoomFrames();
    expect(transform().getMaxScaleOnAxis(), closeTo(1, 0.001));
    expect(harness.taps, isEmpty);
  });

  testWidgets('連續讀到一千多張之後，捲動不再從第一張重算高度，圖也照樣首尾相接', (tester) async {
    final source = FakeComicSource(pagesPerChapter: 100);
    final model = _CountingModel(source: source, chapterCount: 20);
    await _Harness(source, model: model).pump(tester);
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    const page = 600.0; // 60×90 的圖鋪滿 400 寬。
    for (var i = 0; i < 100 && position.pixels < 1200 * page; i++) {
      position.jumpTo(
        (position.pixels + 40 * page).clamp(0, position.maxScrollExtent),
      );
      await tester.pump();
      await tester.pump();
    }
    expect(position.pixels, greaterThanOrEqualTo(1200 * page));
    await _settle(tester);

    void expectNoGaps() {
      final blocks = [
        for (final element
            in find
                .byWidgetPredicate(
                  (w) => w is ComicPageView || w is ComicChapterTransition,
                )
                .evaluate())
          tester.getRect(find.byElementPredicate((e) => e == element)),
      ]..sort((a, b) => a.top.compareTo(b.top));
      expect(blocks.first.top, lessThanOrEqualTo(0));
      expect(blocks.last.bottom, greaterThanOrEqualTo(_screen.height));
      for (var i = 1; i < blocks.length; i++) {
        expect(blocks[i].top, closeTo(blocks[i - 1].bottom, 1e-6));
      }
    }

    var highest = 0;
    final loaded = model.after.length;
    for (var i = 0; i < 120; i++) {
      model.measured = 0;
      position.jumpTo(position.pixels + 12);
      await tester.pump(const Duration(milliseconds: 8));
      highest = math.max(highest, model.measured);
      if (i % 10 == 0) expectNoGaps();
    }
    expect(model.after.length, loaded, reason: '這一段沒有接上新的一話');
    // 只有剛捲進來的那一兩張要問；從第一張加起會是一千多次。
    expect(highest, lessThan(10));
  });
}
