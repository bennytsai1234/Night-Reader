import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/features/reader/text_view/pump/layout_pump.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_skeleton_page.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';

/// 這項測試改用固定的排版成本，每個字算 [microsPerChar] 微秒：一幀排多少
/// 不隨電腦忙閒改變。
void useFixedLayoutCost(int microsPerChar) {
  final previous = debugFixedLayoutCost;
  debugFixedLayoutCost = microsPerChar;
  addTearDown(() => debugFixedLayoutCost = previous);
}

/// 正文排好到紙掀完：骨架長完後停著等正文（[LoadingVeilController
/// .AppMotion.readerVeilRest]），超過才開始呼吸、收住時呼完這一口（從最深起步的
/// 第一口最多一輪半），紙底下建好、畫出正文後停 [AppMotion.stillGap]，
/// 再照骨架換場的預設時長掀紙。
final Duration readerRevealTime =
    AppMotion.readerVeilRest +
    AppMotion.skeletonBreathCycle * 1.5 +
    AppMotion.skeletonReveal +
    AppMotion.stillGap;

/// 推進到正文開始露出。需要用手指捲動時，改用 [pumpReaderReveal]。
Future<void> pumpReaderUntilRevealing(WidgetTester tester) async {
  for (var frame = 0; frame < 200; frame++) {
    final veil = find.byType(LoadingVeil);
    if (veil.evaluate().isEmpty ||
        tester.widget<LoadingVeil>(veil).controller.isRevealing) {
      // 開始掀的那一幀排了重建，下一幀才畫出換場。
      await tester.pump(const Duration(milliseconds: 16));
      return;
    }
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// 正文排好後推進到紙掀完。
Future<void> pumpReaderReveal(WidgetTester tester) async {
  await pumpReaderUntilRevealing(tester);
  await tester.pump(AppMotion.skeletonReveal);
  await tester.pump(const Duration(milliseconds: 16));
}

/// 最後一次寫進資料庫的閱讀進度（章、字）。
({int chapter, int pos})? savedReaderProgress;

/// 只收閱讀進度，記在 [savedReaderProgress]。
class FakeReaderBookDao extends Fake implements BookDao {
  @override
  Future<int?> updateProgress(
    String bookUrl,
    int chapterIndex,
    String chapterTitle,
    int pos, {
    double visualOffsetPx = 0.0,
    String? readerAnchorJson,
  }) async {
    savedReaderProgress = (chapter: chapterIndex, pos: pos);
    return null;
  }
}

/// 沒有存目錄的書。
class FakeReaderChapterDao extends Fake implements ChapterDao {
  @override
  Future<int?> indexOfUrl(String bookUrl, String url) async => null;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async => const [];

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) => action();
}

class FakeReaderSourceDao extends Fake implements BookSourceDao {}

/// 釋放 [runtime]；已經釋放過就不再釋放。
void disposeReaderRuntime(ReaderRuntime runtime) {
  if (!runtime.disposed) runtime.dispose();
}

/// 跟閱讀頁一樣由畫面擁有 runtime：樹拆掉時釋放，排著的進度在測試框架
/// 檢查有沒有剩下的計時器之前寫完。測試中途失敗時框架不拆樹，另外在
/// teardown 補釋放一次。
class ReaderRuntimeOwner extends StatefulWidget {
  const ReaderRuntimeOwner({
    super.key,
    required this.runtime,
    required this.child,
  });

  final ReaderRuntime runtime;
  final Widget child;

  @override
  State<ReaderRuntimeOwner> createState() => _ReaderRuntimeOwnerState();
}

class _ReaderRuntimeOwnerState extends State<ReaderRuntimeOwner> {
  @override
  void dispose() {
    disposeReaderRuntime(widget.runtime);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

const Size readerTestSize = Size(400, 600);

const ReaderStylePreferences readerTestStyle = ReaderStylePreferences(
  fontSize: 18,
  lineHeight: 1.5,
  letterSpacing: 0,
  paragraphSpacing: 0.8,
  paddingTop: 12,
  paddingBottom: 12,
  paddingLeft: 12,
  paddingRight: 12,
  textIndent: 2,
);

/// [readerTestStyle] 排在 [size] 這麼大的正文區；[fontSize] 換字級、[lineHeight]
/// 換行高。
ReaderLayoutSpec readerTestSpec({
  Size size = readerTestSize,
  double? fontSize,
  double? lineHeight,
}) => ReaderLayoutSpec.fromViewport(
  viewportSize: size,
  style: ReaderLayoutStyle(
    fontSize: fontSize ?? readerTestStyle.fontSize,
    lineHeight: lineHeight ?? readerTestStyle.lineHeight,
    letterSpacing: readerTestStyle.letterSpacing,
    paragraphSpacing: readerTestStyle.paragraphSpacing,
    paddingTop: readerTestStyle.paddingTop,
    paddingBottom: readerTestStyle.paddingBottom,
    paddingLeft: readerTestStyle.paddingLeft,
    paddingRight: readerTestStyle.paddingRight,
    textIndent: readerTestStyle.textIndent,
  ),
);

BookChapter readerTestChapter(int index, {int paragraphs = 80}) => BookChapter(
  url: 'chapter_$index',
  title: '第 $index 章',
  bookUrl: 'http://interaction.test',
  index: index,
  content: List<String>.generate(
    paragraphs,
    (paragraph) => '第 $index 章第 $paragraph 段，夜深人靜時翻開書頁，字句在燈下慢慢展開。',
  ).join('\n'),
);

ReaderRuntime makeReaderRuntime({
  int chapterCount = 3,
  int paragraphs = 80,
  ReaderLocation initialLocation = const ReaderLocation(
    chapterIndex: 0,
    charOffset: 0,
  ),
  ReaderTestContentLoader? contentLoader,
  Set<int> locked = const <int>{},
  Size size = readerTestSize,
  double? lineHeight,
}) {
  final book = Book(
    bookUrl: 'http://interaction.test',
    name: '互動測試書',
    author: '作者',
    origin: 'local',
    originName: '本地',
  );
  final bookDao = FakeReaderBookDao();
  final repository = ReaderChapterRepository(
    book: book,
    initialChapters: List<BookChapter>.generate(
      chapterCount,
      (index) =>
          readerTestChapter(index, paragraphs: paragraphs)
            ..isVip = locked.contains(index),
    ),
    contentLoader:
        contentLoader ?? (_, chapter) => Future<String?>.value(chapter.content),
    bookDao: bookDao,
    chapterDao: FakeReaderChapterDao(),
    sourceDao: FakeReaderSourceDao(),
  );
  return ReaderRuntime(
    book: book,
    repository: repository,
    progressController: ReaderProgressController(
      book: book,
      repository: repository,
      bookDao: bookDao,
    ),
    initialLayoutSpec: readerTestSpec(size: size, lineHeight: lineHeight),
    initialLocation: initialLocation,
  );
}

final class ReaderInteractionHarness {
  ReaderInteractionHarness({this.scale = 1, this.dark = false});
  final double scale;
  final bool dark;
  late ReaderRuntime runtime;
  late ReaderViewportController viewport;
  late List<TapUpDetails> taps;
  GestureTapUpCallback? onTap;

  Future<void> pumpReader(
    WidgetTester tester, {
    ReaderRuntime? customRuntime,
    Size size = readerTestSize,
    bool waitForOpen = true,
    int pageTurnOverlap = 1,
    bool fadeRepeatedLines = false,
    ReaderTtsHighlight? ttsHighlight,
    ReaderSkeletonPageStore? skeletonPages,
    ValueNotifier<ProgressSnapshot?>? progress,
    bool textSelectionEnabled = false,
    VoidCallback? onSelectionBlocked,
    ValueListenable<List<ReaderHighlightMark>>? highlights,
  }) async {
    tester.view.physicalSize = size * scale;
    tester.view.devicePixelRatio = scale;
    addTearDown(tester.view.reset);
    final owned = runtime = customRuntime ?? makeReaderRuntime();
    addTearDown(() => disposeReaderRuntime(owned));
    viewport = ReaderViewportController();
    taps = <TapUpDetails>[];
    onTap = null;
    await tester.pumpWidget(
      MaterialApp(
        scrollBehavior: const AppScrollBehavior(),
        home: ReaderRuntimeOwner(
          runtime: runtime,
          child: ReaderTextView(
            runtime: runtime,
            backgroundColor: dark ? Colors.black : Colors.white,
            textColor: dark ? Colors.white : Colors.black,
            style: readerTestStyle,
            viewportController: viewport,
            pageTurnOverlap: pageTurnOverlap,
            fadeRepeatedLines: fadeRepeatedLines,
            ttsHighlight: ttsHighlight,
            textSelectionEnabled: textSelectionEnabled,
            onSelectionBlocked: onSelectionBlocked,
            highlights: highlights,
            bookUrl: skeletonPages == null ? null : 'http://interaction.test',
            skeletonPages: skeletonPages,
            progressListenable: progress,
            enableDiskCache: false,
            preprocessor: const TextPreprocessor(useIsolate: false),
            onContentTapUp: (details) {
              taps.add(details);
              onTap?.call(details);
            },
          ),
        ),
      ),
    );
    unawaited(runtime.openBook());
    if (!waitForOpen) return;
    for (
      var frame = 0;
      frame < 2000 &&
          !(runtime.state.hasStableWorld &&
              find.byType(CustomScrollView).evaluate().isNotEmpty);
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 16));
    expect(runtime.state.hasStableWorld, isTrue);
    expect(find.byType(CustomScrollView), findsOneWidget);
    // 停在開始掀紙，讓測試能檢查換場中的操作。
    await pumpReaderUntilRevealing(tester);
  }

  ScrollPosition scrollPosition(WidgetTester tester) {
    return tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
  }

  /// 推進到骨架換場（預設時長）播完再多幾幀。
  Future<void> settle(WidgetTester tester) async {
    // 跳章時紙先淡入蓋滿。
    final frames =
        (readerRevealTime + AppMotion.fade).inMilliseconds ~/ 16 + 12;
    for (var frame = 0; frame < frames; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
}
