import 'dart:async';
import 'dart:ui' show DartPerformanceMode;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/animation_latency.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 手指拖著畫面走（拖著捲清單、拖著閱讀器正文、返回手勢拖動）時，動畫中不回收
/// 記憶體的開關也要開著：這時沒有動畫在播，畫面是手指一格一格推著走的。
/// 每一種畫面各跑兩次：手指放開、和系統取消這次觸控；都涵蓋按下並開始拖、
/// 持續拖、放開（或取消）後畫面靜止超過 [AppMotion.latencySettle]。

DartPerformanceMode? _mode() =>
    SchedulerBinding.instance.debugGetRequestedPerformanceMode();

const Duration _frame = Duration(milliseconds: 16);

/// 一次拖動四段的結果：每一段不合的地方記一行，最後一起回報，才看得出是哪幾段。
class _Segments {
  final List<String> failures = [];

  /// 開關自己開著：框架的記數是 latency，而且是開關拿著的那一份（換頁的路由也會
  /// 要 latency，但那只是記數，不會通知 Dart）。
  void expectLatency(String segment) {
    final mode = _mode();
    if (mode != DartPerformanceMode.latency || !AnimationLatency.debugHolding) {
      failures.add('$segment：框架記數 $mode，開關開著 ${AnimationLatency.debugHolding}');
    }
  }

  void expectReleased(String segment) {
    final mode = _mode();
    if (mode != null || AnimationLatency.debugHolding) {
      failures.add('$segment：框架記數 $mode，開關開著 ${AnimationLatency.debugHolding}');
    }
  }
}

/// 一個畫面的拖動：從 [from] 按下，每次移 [step]，再放開或取消。
/// 回報按下並開始拖、持續拖、放開（或取消）後靜止的結果。
Future<void> _dragAndRelease(
  WidgetTester tester, {
  required Offset from,
  required Offset step,
  required bool cancel,
}) async {
  // 從靜止開始：開關是放開的。排版在真的時間裡做，電腦忙的時候晚一點才
  // 排好，那時還會多動幾幀，等到真的靜下來。
  for (var wait = 0; wait < 100; wait++) {
    await tester.pump(AppMotion.latencySettle * 2);
    if (_mode() == null && !AnimationLatency.debugHolding) break;
  }
  expect(_mode(), isNull, reason: '拖之前畫面靜止，開關是放開的');
  expect(AnimationLatency.debugHolding, isFalse);

  final result = _Segments();
  final gesture = await tester.startGesture(from);
  await tester.pump(_frame);
  // 按下並開始拖：第一次移動就超過觸控判定的距離。
  await gesture.moveBy(step);
  await tester.pump(_frame);
  result.expectLatency('按下並開始拖');
  // 持續拖：每次移動後一幀。
  for (var i = 0; i < 8; i++) {
    await gesture.moveBy(step);
    await tester.pump(_frame);
    result.expectLatency('持續拖第 ${i + 1} 次');
  }
  if (cancel) {
    await gesture.cancel();
  } else {
    await gesture.up();
  }
  await tester.pump(_frame);
  // 放開（或取消）後：動畫或慣性滑動播完，畫面靜止超過放開時間。
  await tester.pumpAndSettle();
  await tester.pump(AppMotion.latencySettle * 2);
  result.expectReleased(cancel ? '取消後靜止' : '放開後靜止');

  expect(result.failures, isEmpty, reason: result.failures.join('\n'));
}

// ───────────────────────── 清單頁（書架列表） ─────────────────────────

class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.shelf);

  final List<Book> shelf;

  @override
  Future<List<Book>> getInBookshelf() async => List.of(shelf);
}

class _FakeBookSourceDao extends Fake implements BookSourceDao {
  final StreamController<bool> hasAny = StreamController<bool>.broadcast();

  @override
  Stream<bool> watchHasAny() => hasAny.stream;
}

class _FakeChapterDao extends Fake implements ChapterDao {}

void _bookshelfTests() {
  late BookshelfProvider provider;

  setUp(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues(<String, Object>{
      'bookshelf_is_grid': false,
    });
    final shelf = [
      for (var i = 0; i < 40; i++)
        Book(bookUrl: 'u$i', origin: 'o', name: '書$i', durChapterTime: 40 - i)
          ..isInBookshelf = true,
    ];
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(_FakeBookDao(shelf))
      ..registerSingleton<BookSourceDao>(_FakeBookSourceDao())
      ..registerSingleton<ChapterDao>(_FakeChapterDao());
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
    );
  });

  tearDown(() async {
    provider.dispose();
    await GetIt.instance.reset();
  });

  Future<void> pumpShelf(WidgetTester tester) async {
    await tester.pumpWidget(
      AnimationLatency(
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: ChangeNotifierProvider<BookshelfProvider>.value(
            value: provider,
            child: const BookshelfPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ListView), findsOneWidget);
  }

  for (final cancel in [false, true]) {
    testWidgets('書架列表：拖著捲，${cancel ? '取消' : '放開'}後靜止', (tester) async {
      await pumpShelf(tester);
      await _dragAndRelease(
        tester,
        from: const Offset(400, 450),
        step: const Offset(0, -30),
        cancel: cancel,
      );
    });
  }
}

// ───────────────────────── 閱讀器正文 ─────────────────────────

const Size _viewport = Size(400, 600);

const ReaderStylePreferences _style = ReaderStylePreferences(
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

class _FakeReaderBookDao extends Fake implements BookDao {
  @override
  Future<int?> updateProgress(
    String bookUrl,
    int chapterIndex,
    String chapterTitle,
    int pos, {
    double visualOffsetPx = 0.0,
    String? readerAnchorJson,
  }) async => null;
}

class _FakeReaderChapterDao extends Fake implements ChapterDao {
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

class _FakeSourceDao extends Fake implements BookSourceDao {}

/// 跟閱讀頁一樣由畫面擁有 runtime：樹拆掉時釋放。
class _RuntimeOwner extends StatefulWidget {
  const _RuntimeOwner({required this.runtime, required this.child});

  final ReaderRuntime runtime;
  final Widget child;

  @override
  State<_RuntimeOwner> createState() => _RuntimeOwnerState();
}

class _RuntimeOwnerState extends State<_RuntimeOwner> {
  @override
  void dispose() {
    if (!widget.runtime.disposed) widget.runtime.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

ReaderRuntime _makeRuntime() {
  final book = Book(
    bookUrl: 'http://drag.test',
    name: '拖動測試書',
    author: '作者',
    origin: 'local',
    originName: '本地',
  );
  final bookDao = _FakeReaderBookDao();
  final repository = ReaderChapterRepository(
    book: book,
    initialChapters: [
      for (var index = 0; index < 3; index++)
        BookChapter(
          url: 'chapter_$index',
          title: '第 $index 章',
          bookUrl: book.bookUrl,
          index: index,
          content: List<String>.generate(
            80,
            (paragraph) => '第 $index 章第 $paragraph 段，夜深人靜時翻開書頁，字句在燈下慢慢展開。',
          ).join('\n'),
        ),
    ],
    contentLoader: (_, chapter) => Future<String?>.value(chapter.content),
    bookDao: bookDao,
    chapterDao: _FakeReaderChapterDao(),
    sourceDao: _FakeSourceDao(),
  );
  return ReaderRuntime(
    book: book,
    repository: repository,
    progressController: ReaderProgressController(
      book: book,
      repository: repository,
      bookDao: bookDao,
    ),
    initialLayoutSpec: ReaderLayoutSpec.fromViewport(
      viewportSize: _viewport,
      style: ReaderLayoutStyle(
        fontSize: _style.fontSize,
        lineHeight: _style.lineHeight,
        letterSpacing: _style.letterSpacing,
        paragraphSpacing: _style.paragraphSpacing,
        paddingTop: _style.paddingTop,
        paddingBottom: _style.paddingBottom,
        paddingLeft: _style.paddingLeft,
        paddingRight: _style.paddingRight,
        textIndent: _style.textIndent,
      ),
    ),
    initialLocation: const ReaderLocation(chapterIndex: 0, charOffset: 0),
  );
}

void _readerTests() {
  Future<void> pumpReader(WidgetTester tester) async {
    tester.view.physicalSize = _viewport;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final runtime = _makeRuntime();
    addTearDown(() {
      if (!runtime.disposed) runtime.dispose();
    });
    await tester.pumpWidget(
      AnimationLatency(
        child: MaterialApp(
          home: _RuntimeOwner(
            runtime: runtime,
            child: ReaderTextView(
              runtime: runtime,
              backgroundColor: Colors.white,
              textColor: Colors.black,
              style: _style,
              viewportController: ReaderViewportController(),
              enableDiskCache: false,
              preprocessor: const TextPreprocessor(useIsolate: false),
            ),
          ),
        ),
      ),
    );
    unawaited(runtime.openBook());
    for (
      var frame = 0;
      frame < 2000 &&
          !(runtime.state.hasStableWorld &&
              find.byType(CustomScrollView).evaluate().isNotEmpty);
      frame++
    ) {
      await tester.pump(_frame);
    }
    expect(find.byType(CustomScrollView), findsOneWidget);
    // 紙掀完、骨架撤掉，畫面只剩正文。
    for (var frame = 0; frame < 200; frame++) {
      if (find.byType(LoadingVeil).evaluate().isEmpty) break;
      await tester.pump(_frame);
    }
    await tester.pump(AppMotion.skeletonReveal);
    await tester.pump(_frame);
  }

  for (final cancel in [false, true]) {
    testWidgets('閱讀器正文：拖著捲，${cancel ? '取消' : '放開'}後靜止', (tester) async {
      await pumpReader(tester);
      await _dragAndRelease(
        tester,
        from: const Offset(200, 450),
        step: const Offset(0, -30),
        cancel: cancel,
      );
    });
  }
}

// ───────────────────────── 返回手勢拖動 ─────────────────────────

void _backSwipeTests() {
  late BuildContext home;

  Future<void> pumpAppWithRoute(WidgetTester tester) async {
    await tester.pumpWidget(
      AnimationLatency(
        child: MaterialApp(
          theme: buildAppTheme(
            AppStyle.paper,
            Brightness.light,
            pageTransition: AppPageTransition.slide,
          ),
          home: Builder(
            builder: (context) {
              home = context;
              return const Scaffold(body: Center(child: Text('主頁')));
            },
          ),
        ),
      ),
    );
    unawaited(
      Navigator.push(
        home,
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Center(child: Text('新頁'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('新頁'), findsOneWidget);
  }

  for (final cancel in [false, true]) {
    testWidgets('返回手勢：從左緣往右拖，${cancel ? '取消' : '放開'}後靜止', (tester) async {
      await pumpAppWithRoute(tester);
      await _dragAndRelease(
        tester,
        from: const Offset(5, 300),
        step: const Offset(20, 0),
        cancel: cancel,
      );
    });
  }
}

void main() {
  group('書架列表', _bookshelfTests);
  group('閱讀器正文', _readerTests);
  group('返回手勢', _backSwipeTests);
}
