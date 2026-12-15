import 'dart:async';

import 'package:dio/dio.dart' show CancelToken, DioException, RequestOptions;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_operation_token.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/session/reader_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBookDao extends Fake implements BookDao {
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

class _FakeChapterDao extends Fake implements ChapterDao {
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

/// 這本書的書源還在。
class _OneSourceDao extends Fake implements BookSourceDao {
  @override
  Future<BookSource?> getByUrl(String url) async =>
      BookSource.fromJson({'bookSourceName': '測試', 'bookSourceUrl': url});
}

/// 規則等網站等過這一段的時限，目錄抓不到（[RuleJsStageTimeoutException]）。
class _SlowTocSite extends BookSourceService {
  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => throw RuleJsStageTimeoutException();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  ReaderLayoutSpec specWithFontSize(
    double fontSize, {
    Size viewportSize = const Size(220, 180),
  }) {
    return ReaderLayoutSpec.fromViewport(
      viewportSize: viewportSize,
      style: ReaderLayoutStyle(
        fontSize: fontSize,
        lineHeight: 1.5,
        letterSpacing: 0,
        paragraphSpacing: 0.8,
        paddingTop: 12,
        paddingBottom: 12,
        paddingLeft: 12,
        paddingRight: 12,
        textIndent: 2,
      ),
    );
  }

  BookChapter chapter(int index) => BookChapter(
    url: 'chapter_$index',
    title: '第 $index 章',
    bookUrl: 'http://book.test',
    index: index,
    content: '第 $index 章內容。',
  );

  ReaderRuntime makeRuntime(
    List<BookChapter> chapters, {
    ReaderTestContentLoader? contentLoader,
    ReaderLayoutSpec? initialLayoutSpec,
    String origin = 'local',
    ReaderLocation initialLocation = const ReaderLocation(
      chapterIndex: 0,
      charOffset: 0,
    ),
  }) {
    final book = Book(
      bookUrl: 'http://book.test',
      name: '測試書',
      author: '作者',
      origin: origin,
      originName: '本地',
    );
    final bookDao = _FakeBookDao();
    final repository = ReaderChapterRepository(
      book: book,
      initialChapters: chapters,
      contentLoader: contentLoader,
      bookDao: bookDao,
      chapterDao: _FakeChapterDao(),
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
      initialLayoutSpec: initialLayoutSpec ?? specWithFontSize(18),
      initialLocation: initialLocation,
    );
  }

  test('opening from a bookmark finds its chapter by title once the chapter '
      'list is loaded', () async {
    // 書籤記的是別處目錄的「第 1 章」、序號 1；這台的目錄前面多一個楔子。
    final chapters = [
      BookChapter(
        url: 'prologue',
        title: '楔子',
        bookUrl: 'http://book.test',
        index: 0,
        content: '楔子內容。',
      ),
      for (var i = 0; i < 3; i++) chapter(i).copyWith(index: i + 1),
    ];
    final runtime = makeRuntime(
      chapters,
      initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 2),
    );
    addTearDown(runtime.dispose);
    final restores = <ReaderLocation>[];
    runtime.registerViewportRestore(Object(), (location) async {
      restores.add(location);
      return true;
    });

    await runtime.openBook(chapterTitle: '第 1 章');

    expect(restores.last.chapterIndex, 2);
    expect(restores.last.charOffset, 2);
  });

  group('reading ahead on tap (ADR 0097)', () {
    late List<int> loads;
    late Map<int, Completer<String?>> pending;
    setUp(() {
      loads = <int>[];
      pending = <int, Completer<String?>>{};
    });

    Future<String?> loader(int index, BookChapter chapter) {
      loads.add(index);
      return (pending[index] = Completer<String?>()).future;
    }

    ReaderRuntime networkBook(List<BookChapter> chapters) {
      final runtime = makeRuntime(
        chapters,
        contentLoader: loader,
        origin: 'http://source.test',
      );
      addTearDown(runtime.dispose);
      return runtime;
    }

    test('the chapter read ahead is the one the layout gets', () async {
      final runtime = networkBook([chapter(0), chapter(1)]);
      runtime.prefetchChapter(1);
      runtime.prefetchChapter(1);
      await pumpEventQueue();
      final read = runtime.repository.loadContent(1);
      await pumpEventQueue();
      pending[1]!.complete('第 1 章內容。');
      expect((await read).chapterIndex, 1);
      expect(loads, [1], reason: '只抓一次');
    });

    test('a failed read ahead leaves the chapter to load again', () async {
      final runtime = networkBook([chapter(0), chapter(1)]);
      runtime.prefetchChapter(1);
      await pumpEventQueue();
      pending[1]!.completeError(
        const ReaderContentUnavailableException('網站沒回應'),
      );
      await pumpEventQueue();
      final read = runtime.repository.loadContent(1);
      await pumpEventQueue();
      pending[1]!.complete('第 1 章內容。');
      expect((await read).chapterIndex, 1);
      expect(loads, [1, 1]);
    });

    test('paid chapters and local books are not read ahead', () async {
      final runtime = networkBook([chapter(0), chapter(1)..isVip = true]);
      runtime.prefetchChapter(1);
      await pumpEventQueue();
      expect(loads, isEmpty);

      final local = makeRuntime([chapter(0)], contentLoader: loader);
      addTearDown(local.dispose);
      local.prefetchChapter(0);
      await pumpEventQueue();
      expect(loads, isEmpty);
    });

    test('a jump before the book has opened reads its chapter ahead', () async {
      final runtime = networkBook([chapter(0), chapter(1), chapter(2)]);
      unawaited(runtime.jumpToChapter(2));
      await pumpEventQueue();
      expect(loads, contains(2));
    });

    test(
      'opening at a paid chapter reads ahead the chapter it opens at',
      () async {
        final runtime = makeRuntime(
          [chapter(0), chapter(1)..isVip = true, chapter(2)],
          contentLoader: loader,
          origin: 'http://source.test',
          initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        );
        addTearDown(runtime.dispose);
        runtime.prefetchOpening();
        await pumpEventQueue();
        expect(loads, [2]);
      },
    );
  });

  group('opening at a paid chapter (ADR 0057)', () {
    BookChapter paid(int index) => chapter(index)..isVip = true;

    // 同書源工作入口：付費章節不抓，正文準備回「付費章節」。
    Future<String?> loader(int index, BookChapter chapter) async {
      if (chapter.isLocked) {
        throw const ReaderContentUnavailableException(lockedChapterNotice);
      }
      return chapter.content;
    }

    Future<(ReaderRuntime, List<ReaderLocation>)> open(
      List<BookChapter> chapters, {
      required int at,
    }) async {
      final runtime = makeRuntime(
        chapters,
        contentLoader: loader,
        initialLocation: ReaderLocation(chapterIndex: at, charOffset: 5),
      );
      addTearDown(runtime.dispose);
      final restores = <ReaderLocation>[];
      runtime.registerViewportRestore(Object(), (location) async {
        restores.add(location);
        return true;
      });
      await runtime.openBook();
      return (runtime, restores);
    }

    test('opens at the start of the first free chapter after it', () async {
      final (runtime, restores) = await open([
        chapter(0),
        paid(1),
        paid(2),
        chapter(3),
      ], at: 1);

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(restores.single.chapterIndex, 3);
      expect(restores.single.charOffset, 0);
      expect(
        restores.single.visualOffsetPx,
        runtime.state.layoutSpec.anchorOffsetInViewport,
      );
    });

    test('opens at the nearest free chapter before it when every later '
        'chapter is paid', () async {
      final (runtime, restores) = await open([
        chapter(0),
        chapter(1),
        paid(2),
        paid(3),
      ], at: 2);

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(restores.single.chapterIndex, 1);
      expect(restores.single.charOffset, 0);
    });

    test('jumping back to the paid chapter before the first open is laid '
        'out reopens at the free chapter', () async {
      // 例如還在開書就點了停在那一章的書籤：跳不過去，回到開書改開的章。
      final openRestore = Completer<bool>();
      final runtime = makeRuntime([
        paid(0),
        chapter(1),
        chapter(2),
      ], contentLoader: loader);
      addTearDown(runtime.dispose);
      final restores = <ReaderLocation>[];
      runtime.registerViewportRestore(Object(), (location) {
        restores.add(location);
        return restores.length == 1 ? openRestore.future : Future.value(true);
      });

      final opening = runtime.openBook();
      await pumpEventQueue();
      await runtime.jumpToChapter(0);
      openRestore.complete(true);
      await opening;

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.visibleLocation.chapterIndex, 1);
      expect(restores.map((location) => location.chapterIndex), [1, 1]);
      expect(runtime.takeUserNotice()?.message, lockedChapterNotice);
    });

    test('a book of only paid chapters shows it cannot be read', () async {
      final (runtime, restores) = await open([paid(0), paid(1)], at: 1);

      expect(runtime.state.lifecycle, ReaderLifecycle.unavailable);
      expect(runtime.state.unavailableMessage, lockedChapterNotice);
      expect(restores, isEmpty);
    });
  });

  test('latest operation owns the semantic target', () async {
    final content = Completer<String?>();
    final chapters = List.generate(4, chapter);
    final runtime = makeRuntime(
      chapters,
      contentLoader: (index, chapter) =>
          index == 3 ? content.future : Future.value(chapter.content),
    );
    addTearDown(runtime.dispose);
    final restores = <ReaderLocation>[];
    runtime.registerViewportRestore(Object(), (location) async {
      restores.add(location);
      return true;
    });
    await runtime.openBook();

    const target = ReaderLocation(chapterIndex: 3, charOffset: 4);
    final jump = runtime.jumpToLocation(target);
    final presentation = runtime.applyPresentation(spec: specWithFontSize(22));

    expect(runtime.pendingLocation, target);
    expect(runtime.state.hasStableWorld, isTrue);
    content.complete(chapters[3].content);
    await Future.wait([jump, presentation]);

    expect(runtime.state.lifecycle, ReaderLifecycle.ready);
    expect(runtime.state.visibleLocation, target);
    expect(
      runtime.state.layoutSpec.layoutSignature,
      specWithFontSize(22).layoutSignature,
    );
    expect(restores.last, target);
    expect(runtime.pendingLocation, isNull);
  });

  test(
    'progress flush can catch persistence up without notifying Reader UI',
    () async {
      final runtime = makeRuntime([chapter(0)]);
      addTearDown(runtime.dispose);
      runtime.registerViewportRestore(Object(), (_) async => true);
      await runtime.openBook();

      const captured = ReaderLocation(
        chapterIndex: 0,
        charOffset: 2,
        visualOffsetPx: 12,
      );
      runtime.registerVisibleLocationCapture(Object(), () => captured);
      var notifications = 0;
      runtime.addListener(() => notifications += 1);

      await runtime.flushProgress();

      expect(runtime.state.visibleLocation, captured);
      expect(runtime.state.committedLocation, captured);
      expect(notifications, 0);
    },
  );

  test('viewport height updates only the viewport listener', () async {
    final runtime = makeRuntime([chapter(0)]);
    addTearDown(runtime.dispose);
    var restores = 0;
    runtime.registerViewportRestore(Object(), (_) async {
      restores += 1;
      return true;
    });
    await runtime.openBook();

    var semanticNotifications = 0;
    var viewportNotifications = 0;
    runtime.addListener(() => semanticNotifications += 1);
    runtime.addViewportGeometryListener(() => viewportNotifications += 1);

    final generation = runtime.state.layoutGeneration;
    final restoresBeforeResize = restores;
    final resized = specWithFontSize(18, viewportSize: const Size(220, 160));
    expect(resized.layoutSignature, runtime.state.layoutSpec.layoutSignature);

    await runtime.applyPresentation(spec: resized);

    expect(runtime.state.layoutGeneration, generation);
    expect(runtime.state.layoutSpec.viewportSize.height, 160);
    expect(
      runtime.state.layoutSpec.presentationSignature,
      resized.presentationSignature,
    );
    expect(restores, restoresBeforeResize);
    expect(semanticNotifications, 0);
    expect(viewportNotifications, 1);
  });

  test(
    'viewport change does not replace an in-flight jump operation',
    () async {
      final runtime = makeRuntime(List.generate(4, chapter));
      addTearDown(runtime.dispose);
      var restores = 0;
      runtime.registerViewportRestore(Object(), (_) async {
        restores += 1;
        return true;
      });
      await runtime.openBook();

      final staged = specWithFontSize(22);
      runtime.stateMachine.beginPresentation(
        spec: staged,
        layoutGeneration: runtime.state.layoutGeneration + 1,
      );
      const target = ReaderLocation(chapterIndex: 3, charOffset: 4);
      final jump = runtime.beginJumpOperation(location: target);
      final restoresBeforeResize = restores;
      final resized = specWithFontSize(22, viewportSize: const Size(220, 160));

      await runtime.applyPresentation(spec: resized);

      expect(runtime.stateMachine.currentOperation, same(jump));
      expect(
        runtime.stateMachine.currentOperation!.kind,
        ReaderOperationKind.jump,
      );
      expect(runtime.pendingLocation, target);
      expect(
        runtime.stateMachine.stagedLayoutSpec!.presentationSignature,
        resized.presentationSignature,
      );
      expect(restores, restoresBeforeResize);
    },
  );

  test(
    'content generation change re-resolves the same active operation token',
    () async {
      final chapters = List<BookChapter>.generate(21, chapter);
      final raw = <int, String>{
        for (var index = 0; index < chapters.length; index++)
          index: chapters[index].content ?? '',
      };
      final runtime = makeRuntime(
        chapters,
        contentLoader: (index, _) async => raw[index],
      );
      addTearDown(runtime.dispose);

      var simulateGenerationChange = false;
      var restoreAttempts = 0;
      final operationIds = <int>[];
      runtime.registerViewportRestore(Object(), (_) async {
        if (!simulateGenerationChange) return true;
        restoreAttempts += 1;
        operationIds.add(runtime.stateMachine.currentOperation!.id);
        if (restoreAttempts == 1) {
          await runtime.loadContentAt(0);
          return false;
        }
        return true;
      });

      await runtime.openBook();
      for (var index = 1; index < chapters.length; index += 1) {
        await runtime.loadContentAt(index);
      }
      expect(runtime.repository.cachedContent(0), isNull);
      final contentBefore = runtime.state.contentGeneration;

      raw[0] = '第一章由外部持久層更新';
      simulateGenerationChange = true;
      await runtime.jumpToChapter(1);

      expect(runtime.state.contentGeneration, contentBefore + 1);
      expect(runtime.state.visibleLocation.chapterIndex, 1);
      expect(restoreAttempts, 2);
      expect(operationIds.toSet(), hasLength(1));
      expect(runtime.pendingLocation, isNull);
    },
  );

  test(
    'a jump from the contents covers at once and loads once settled',
    () async {
      final loads = <int>[];
      final runtime = makeRuntime(
        [chapter(0), chapter(1)],
        contentLoader: (index, chapter) async {
          loads.add(index);
          return chapter.content;
        },
      );
      addTearDown(runtime.dispose);
      runtime.registerViewportRestore(Object(), (_) async => true);
      await runtime.openBook();
      loads.clear();

      // 目錄收起、紙蓋上的動畫還在播：紙已經蓋上（算跳章中），還沒開始載入。
      final settled = Completer<void>();
      final jump = runtime.jumpToChapter(1, settled: settled.future);
      expect(runtime.isJumpingToAnotherChapter, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(loads, isEmpty);

      settled.complete();
      await jump;
      expect(loads, [1]);
      expect(runtime.state.visibleLocation.chapterIndex, 1);
    },
  );

  test('only a jump to another chapter counts as jumping chapters', () async {
    final target = Completer<String?>();
    final runtime = makeRuntime(
      [chapter(0), chapter(1)],
      contentLoader: (index, chapter) async =>
          index == 1 ? target.future : chapter.content,
    );
    addTearDown(runtime.dispose);
    runtime.registerViewportRestore(Object(), (_) async => true);
    await runtime.openBook();
    expect(runtime.isJumpingToAnotherChapter, isFalse);

    final sameChapter = runtime.jumpToLocation(
      const ReaderLocation(chapterIndex: 0, charOffset: 2),
    );
    expect(runtime.stateMachine.currentOperation, isNotNull);
    expect(runtime.isJumpingToAnotherChapter, isFalse);
    await sameChapter;

    final jump = runtime.jumpToChapter(1);
    expect(runtime.isJumpingToAnotherChapter, isTrue);
    target.complete(chapter(1).content);
    await jump;
    expect(runtime.isJumpingToAnotherChapter, isFalse);
    expect(runtime.state.visibleLocation.chapterIndex, 1);
  });

  test('relayout and content reload count as rebuilding the text', () async {
    final runtime = makeRuntime([chapter(0)]);
    addTearDown(runtime.dispose);
    Completer<bool>? heldRestore;
    var holdRestores = false;
    runtime.registerViewportRestore(Object(), (_) {
      if (!holdRestores) return Future.value(true);
      return (heldRestore = Completer<bool>()).future;
    });
    await runtime.openBook();
    expect(runtime.isRebuildingText, isFalse);

    holdRestores = true;
    final relayout = runtime.applyPresentation(spec: specWithFontSize(22));
    expect(runtime.isRebuildingText, isTrue);
    await pumpEventQueue();
    heldRestore!.complete(true);
    await relayout;
    expect(runtime.isRebuildingText, isFalse);

    final reload = runtime.reloadContentPreservingLocation();
    expect(runtime.isRebuildingText, isTrue);
    await pumpEventQueue();
    heldRestore!.complete(true);
    await reload;
    expect(runtime.isRebuildingText, isFalse);
  });

  test(
    'target content unavailable leaves the existing Reader world intact',
    () async {
      final runtime = makeRuntime(
        [chapter(0), chapter(1)],
        contentLoader: (index, chapter) async {
          if (index == 1) {
            throw ReaderContentUnavailableException('目標章節暫時無法取得');
          }
          return chapter.content;
        },
      );
      addTearDown(runtime.dispose);
      final owner = Object();
      runtime.registerViewportRestore(owner, (_) async => true);
      await runtime.openBook();
      final before = runtime.state.visibleLocation;
      final generation = runtime.state.layoutGeneration;

      await runtime.jumpToChapter(1);

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.hasStableWorld, isTrue);
      expect(runtime.state.visibleLocation, before);
      expect(runtime.state.layoutGeneration, generation);
      expect(runtime.pendingLocation, isNull);
      // 提示帶著取不到的那一章：登入或前往驗證回來後重抓的是它。
      expect(runtime.takeUserNotice(), (
        message: '目標章節暫時無法取得',
        chapterIndex: 1,
      ));
    },
  );

  test('content reload publishes semantic generation without changing layout generation', () async {
    var raw = '第一版正文。';
    final runtime = makeRuntime([
      chapter(0),
    ], contentLoader: (_, _) async => raw);
    addTearDown(runtime.dispose);
    runtime.registerViewportRestore(Object(), (_) async => true);
    await runtime.openBook();

    final layoutBefore = runtime.state.layoutGeneration;
    final contentBefore = runtime.state.contentGeneration;
    raw = '第二版正文，內容已改變。';

    expect(await runtime.reloadContentPreservingLocation(), isTrue);

    expect(runtime.state.layoutGeneration, layoutBefore);
    expect(runtime.state.contentGeneration, contentBefore + 1);
    expect(
      runtime.state.contentGeneration,
      runtime.repository.contentGeneration,
    );
    expect(runtime.state.hasStableWorld, isTrue);
  });

  test(
    'failed content reload rolls back to the committed content identity',
    () async {
      var failRefresh = false;
      final runtime = makeRuntime(
        [chapter(0)],
        contentLoader: (_, chapter) async {
          if (failRefresh) {
            throw ReaderContentUnavailableException('重新載入正文失敗');
          }
          return chapter.content;
        },
      );
      addTearDown(runtime.dispose);
      runtime.registerViewportRestore(Object(), (_) async => true);
      await runtime.openBook();

      final before = runtime.repository.cachedContent(0);
      final generationBefore = runtime.repository.contentGeneration;
      final publishedBefore = runtime.state.contentGeneration;
      final layoutBefore = runtime.state.layoutGeneration;
      expect(before, isNotNull);
      failRefresh = true;

      expect(await runtime.reloadContentPreservingLocation(), isFalse);

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.hasStableWorld, isTrue);
      expect(runtime.repository.cachedContent(0), same(before));
      expect(runtime.repository.contentGeneration, generationBefore);
      expect(runtime.state.contentGeneration, publishedBefore);
      expect(
        runtime.state.contentGeneration,
        runtime.repository.contentGeneration,
      );
      expect(runtime.state.layoutGeneration, layoutBefore);
      expect(runtime.takeUserNotice()?.message, '重新載入正文失敗');
    },
  );

  test('重新取得本章失敗時把原因與章號交給原提示，不重複通知', () async {
    var refresh = false;
    final runtime = makeRuntime(
      [chapter(0)],
      contentLoader: (_, chapter) async {
        if (refresh) throw const ReaderContentUnavailableException('請登入');
        return chapter.content;
      },
    );
    addTearDown(runtime.dispose);
    runtime.registerViewportRestore(Object(), (_) async => true);
    await runtime.openBook();
    refresh = true;
    final reports = <(String, int)>[];
    final succeeded = await runtime.reloadContentPreservingLocation(
      onUnavailable: (error, index) => reports.add((error.message, index)),
    );
    expect(succeeded, isFalse);
    expect(reports, [('請登入', 0)]);
    expect(runtime.takeUserNotice(), isNull);
    expect(runtime.state.hasStableWorld, isTrue);
  });

  test(
    'unknown content failure is exposed without replacing the stable world',
    () async {
      final runtime = makeRuntime(
        [chapter(0), chapter(1)],
        contentLoader: (index, chapter) async {
          if (index == 1) throw StateError('layout/content invariant broke');
          return chapter.content;
        },
      );
      addTearDown(runtime.dispose);
      runtime.registerViewportRestore(Object(), (_) async => true);
      await runtime.openBook();
      final before = runtime.state.visibleLocation;

      await expectLater(
        runtime.jumpToChapter(1),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'layout/content invariant broke',
          ),
        ),
      );

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.hasStableWorld, isTrue);
      expect(runtime.state.visibleLocation, before);
      expect(runtime.pendingLocation, isNull);
      expect(runtime.takeUserNotice()?.message, isNull);
    },
  );

  test(
    'first readable world unavailable marks the Reader unavailable',
    () async {
      final runtime = makeRuntime(
        [chapter(0)],
        contentLoader: (_, _) async {
          throw ReaderContentUnavailableException('正文暫時無法取得');
        },
      );
      addTearDown(runtime.dispose);
      runtime.registerViewportRestore(Object(), (_) async => true);

      await runtime.openBook();

      expect(runtime.state.lifecycle, ReaderLifecycle.unavailable);
      expect(runtime.state.hasStableWorld, isFalse);
      expect(runtime.pendingLocation, isNull);
      expect(runtime.state.unavailableMessage, contains('正文暫時無法取得'));
      expect(runtime.takeUserNotice()?.message, isNull);
    },
  );

  // 網站太慢（規則等網站逾時）不是 AppException：漏接的話開書停在骨架，
  // 沒有說明、沒有重試與換源。
  test('a site too slow for the chapter list marks the Reader '
      'unavailable', () async {
    final book = Book(
      bookUrl: 'http://book.test',
      name: '測試書',
      author: '作者',
      origin: 'http://source.test',
      originName: '測試',
    );
    final bookDao = _FakeBookDao();
    final repository = ReaderChapterRepository(
      book: book,
      bookDao: bookDao,
      chapterDao: _FakeChapterDao(),
      sourceDao: _OneSourceDao(),
      service: _SlowTocSite(),
    );
    final runtime = ReaderRuntime(
      book: book,
      repository: repository,
      progressController: ReaderProgressController(
        book: book,
        repository: repository,
        bookDao: bookDao,
      ),
      initialLayoutSpec: specWithFontSize(18),
      initialLocation: const ReaderLocation(chapterIndex: 0, charOffset: 0),
    );
    addTearDown(runtime.dispose);
    runtime.registerViewportRestore(Object(), (_) async => true);

    await runtime.openBook();

    expect(runtime.state.lifecycle, ReaderLifecycle.unavailable);
    expect(runtime.state.hasStableWorld, isFalse);
    expect(runtime.pendingLocation, isNull);
    expect(runtime.state.unavailableMessage, '章節目錄載入失敗: 連線逾時');
  });

  test('an unexpected failure before the first readable world marks the Reader '
      'unavailable instead of leaving the skeleton up', () async {
    final runtime = makeRuntime(
      [chapter(0)],
      contentLoader: (_, _) async {
        throw TimeoutException('等網站回應超過這一段的時限');
      },
    );
    addTearDown(runtime.dispose);
    runtime.registerViewportRestore(Object(), (_) async => true);

    await runtime.openBook();

    expect(runtime.state.lifecycle, ReaderLifecycle.unavailable);
    expect(runtime.state.hasStableWorld, isFalse);
    expect(runtime.pendingLocation, isNull);
    expect(runtime.state.unavailableMessage, contains('連線逾時'));
    expect(runtime.takeUserNotice()?.message, isNull);
  });

  test('a cancelled first open is not shown as unavailable', () async {
    final runtime = makeRuntime(
      [chapter(0)],
      contentLoader: (_, _) async {
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(),
          reason: '已取消',
        );
      },
    );
    addTearDown(runtime.dispose);
    runtime.registerViewportRestore(Object(), (_) async => true);

    await expectLater(runtime.openBook(), throwsA(isA<DioException>()));

    expect(runtime.state.lifecycle, isNot(ReaderLifecycle.unavailable));
    expect(runtime.state.unavailableMessage, isNull);
  });

  group('開書取不到正文時讀到的位置', () {
    // 開書前才拿到較新的位置（例如同步來的第 3 章），那一章取不到：畫面上
    // 的位置還是建立閱讀器時給的第 1 章。失敗頁的重試與換源照讀到的位置，
    // 退回第 1 章的話，讀到之後存進度就蓋掉同步來的。
    late bool targetReadable;
    late ReaderRuntime runtime;
    final restores = <ReaderLocation>[];
    const synced = ReaderLocation(chapterIndex: 2, charOffset: 4);

    setUp(() async {
      targetReadable = false;
      restores.clear();
      runtime = makeRuntime(
        [chapter(0), chapter(1), chapter(2)],
        contentLoader: (index, chapter) async {
          if (index == 2 && !targetReadable) {
            throw const ReaderContentUnavailableException('網站沒回應');
          }
          return chapter.content;
        },
      );
      runtime.registerViewportRestore(Object(), (location) async {
        restores.add(location);
        return true;
      });
      await runtime.openBook(at: synced);
    });

    tearDown(() => runtime.dispose());

    test('is where it was opening, not where the reader was created', () {
      expect(runtime.state.lifecycle, ReaderLifecycle.unavailable);
      expect(runtime.state.visibleLocation.chapterIndex, 0);
      expect(runtime.readingLocation.chapterIndex, 2);
      expect(runtime.readingLocation.charOffset, 4);
    });

    test('reopening there lands on the synced chapter', () async {
      targetReadable = true;
      await runtime.openBook(at: runtime.unavailableLocation);

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(restores.last.chapterIndex, 2);
      expect(runtime.state.visibleLocation.chapterIndex, 2);
      expect(runtime.readingLocation.chapterIndex, 2);
    });

    test('once the book reads, it follows the screen again', () async {
      targetReadable = true;
      await runtime.openBook(at: runtime.unavailableLocation);
      await runtime.jumpToChapter(1);

      expect(runtime.readingLocation.chapterIndex, 1);
    });
  });

  test(
    'a failed jump that replaced the first open reopens the book instead',
    () async {
      final openRestore = Completer<bool>();
      final runtime = makeRuntime(
        [chapter(0), chapter(1)],
        contentLoader: (index, chapter) async {
          if (index == 1) {
            throw ReaderContentUnavailableException('目標章節暫時無法取得');
          }
          return chapter.content;
        },
      );
      addTearDown(runtime.dispose);
      final restores = <ReaderLocation>[];
      runtime.registerViewportRestore(Object(), (location) {
        restores.add(location);
        return restores.length == 1 ? openRestore.future : Future.value(true);
      });

      final open = runtime.openBook();
      await pumpEventQueue();
      expect(restores, hasLength(1));
      expect(runtime.state.hasStableWorld, isFalse);

      await runtime.jumpToChapter(1);
      openRestore.complete(true);
      await open;

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.unavailableMessage, isNull);
      expect(runtime.state.visibleLocation.chapterIndex, 0);
      expect(restores.last.chapterIndex, 0);
      expect(runtime.pendingLocation, isNull);
      expect(runtime.takeUserNotice()?.message, '目標章節暫時無法取得');
    },
  );

  test('a relayout carrying a failed jump during the first open reopens the '
      'book with the new layout', () async {
    final openRestore = Completer<bool>();
    final targetContent = Completer<String?>();
    final runtime = makeRuntime(
      [chapter(0), chapter(1)],
      contentLoader: (index, chapter) =>
          index == 1 ? targetContent.future : Future.value(chapter.content),
    );
    addTearDown(runtime.dispose);
    final restores = <ReaderLocation>[];
    runtime.registerViewportRestore(Object(), (location) {
      restores.add(location);
      return restores.length == 1 ? openRestore.future : Future.value(true);
    });

    final open = runtime.openBook();
    await pumpEventQueue();
    final jump = runtime.jumpToChapter(1);
    await pumpEventQueue();
    final relayout = runtime.applyPresentation(spec: specWithFontSize(22));
    expect(runtime.pendingLocation?.chapterIndex, 1);

    targetContent.completeError(
      const ReaderContentUnavailableException('目標章節暫時無法取得'),
    );
    await Future.wait([jump, relayout]);
    openRestore.complete(true);
    await open;

    expect(runtime.state.lifecycle, ReaderLifecycle.ready);
    expect(runtime.state.unavailableMessage, isNull);
    expect(runtime.state.visibleLocation.chapterIndex, 0);
    expect(
      runtime.state.layoutSpec.layoutSignature,
      specWithFontSize(22).layoutSignature,
    );
    expect(restores.last.chapterIndex, 0);
    expect(runtime.pendingLocation, isNull);
    expect(runtime.takeUserNotice()?.message, '目標章節暫時無法取得');
  });

  test('a relayout before the book starts opening only changes the layout '
      'the book opens with', () async {
    // 開書前（例如等雲端進度的那段）版面變了：不先排一次正文，否則開書時
    // 又排一次，骨架長出、換上正文後又被紙蓋回去重長一次。
    final runtime = makeRuntime([chapter(0), chapter(1)]);
    addTearDown(runtime.dispose);
    final restores = <ReaderLocation>[];
    runtime.registerViewportRestore(Object(), (location) async {
      restores.add(location);
      return true;
    });

    await runtime.applyPresentation(spec: specWithFontSize(22));
    expect(restores, isEmpty);
    expect(runtime.state.lifecycle, ReaderLifecycle.cold);

    await runtime.openBook();

    expect(restores, hasLength(1));
    expect(runtime.state.lifecycle, ReaderLifecycle.ready);
    expect(
      runtime.state.layoutSpec.layoutSignature,
      specWithFontSize(22).layoutSignature,
    );
  });

  test('a jump before the book starts opening is laid out once, by the '
      'open', () async {
    // 例如換頁動畫期間就從目錄點了別章：開書直接開在那一章，不先排一次。
    final runtime = makeRuntime([chapter(0), chapter(1)]);
    addTearDown(runtime.dispose);
    final restores = <ReaderLocation>[];
    runtime.registerViewportRestore(Object(), (location) async {
      restores.add(location);
      return true;
    });

    final jump = runtime.jumpToChapter(1);
    await pumpEventQueue();
    expect(restores, isEmpty);

    await runtime.openBook();
    await jump;

    expect(restores.map((location) => location.chapterIndex), [1]);
    expect(runtime.state.visibleLocation.chapterIndex, 1);
  });

  test('internal viewport ownership violation is exposed as a bug', () async {
    final runtime = makeRuntime([chapter(0), chapter(1)]);
    addTearDown(runtime.dispose);
    final owner = Object();
    runtime.registerViewportRestore(owner, (_) async => true);
    await runtime.openBook();
    runtime.unregisterViewportRestore(owner);

    await expectLater(runtime.jumpToChapter(1), throwsStateError);

    expect(runtime.state.lifecycle, ReaderLifecycle.ready);
    expect(runtime.state.hasStableWorld, isTrue);
    expect(runtime.pendingLocation, isNull);
  });

  test(
    'detaching the active viewport owner cancels its current operation',
    () async {
      final runtime = makeRuntime([chapter(0), chapter(1)]);
      addTearDown(runtime.dispose);
      final owner = Object();
      runtime.registerViewportRestore(owner, (_) async => true);
      await runtime.openBook();

      final operation = runtime.beginJumpOperation(
        location: const ReaderLocation(chapterIndex: 1, charOffset: 0),
      );
      expect(runtime.stateMachine.currentOperation, same(operation));
      expect(runtime.state.hasStableWorld, isTrue);

      runtime.unregisterViewportRestore(owner);

      expect(runtime.stateMachine.currentOperation, isNull);
      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.hasStableWorld, isTrue);
    },
  );

  test(
    'detaching a stale viewport owner does not cancel the active operation',
    () async {
      final runtime = makeRuntime([chapter(0), chapter(1)]);
      addTearDown(runtime.dispose);
      final staleOwner = Object();
      final activeOwner = Object();
      runtime.registerViewportRestore(staleOwner, (_) async => true);
      runtime.registerViewportRestore(activeOwner, (_) async => true);
      await runtime.openBook();

      final operation = runtime.beginJumpOperation(
        location: const ReaderLocation(chapterIndex: 1, charOffset: 0),
      );
      runtime.unregisterViewportRestore(staleOwner);

      expect(runtime.stateMachine.currentOperation, same(operation));
      expect(runtime.state.hasStableWorld, isTrue);
    },
  );

  test('disposing runtime expires an awaiting viewport operation', () async {
    final runtime = makeRuntime([chapter(0)]);
    final entered = Completer<void>();
    final restore = Completer<bool>();
    runtime.registerViewportRestore(Object(), (_) {
      entered.complete();
      return restore.future;
    });

    final opening = runtime.openBook();
    await entered.future;
    runtime.dispose();
    restore.complete(true);
    await opening;

    expect(runtime.state.hasStableWorld, isFalse);
  });

  test(
    'presentation and reload converge through the same viewport owner',
    () async {
      final runtime = makeRuntime(List.generate(3, chapter));
      addTearDown(runtime.dispose);
      final restores = <ReaderLocation>[];
      runtime.registerViewportRestore(Object(), (location) async {
        restores.add(location);
        return true;
      });

      await runtime.openBook();
      await runtime.jumpToChapter(1);
      await runtime.applyPresentation(spec: specWithFontSize(22));
      await runtime.reloadContentPreservingLocation();

      expect(runtime.state.lifecycle, ReaderLifecycle.ready);
      expect(runtime.state.visibleLocation.chapterIndex, 1);
      expect(runtime.pendingLocation, isNull);
      expect(restores, isNotEmpty);
    },
  );

  test(
    'overlapping reload failure cannot hide a later semantic identity change',
    () async {
      var loadCount = 0;
      final firstReload = Completer<String?>();
      final secondReload = Completer<String?>();
      final runtime = makeRuntime(
        [chapter(0)],
        contentLoader: (_, _) {
          loadCount += 1;
          switch (loadCount) {
            case 1:
              return Future<String?>.value('第一版正文。');
            case 2:
              return firstReload.future;
            case 3:
              return secondReload.future;
            default:
              return Future<String?>.value('第三版正文。');
          }
        },
      );
      addTearDown(runtime.dispose);
      final repository = runtime.repository;

      final committed = await repository.loadContent(0);
      final generationBefore = repository.contentGeneration;

      final refresh1 = repository.reloadContent(0);
      await pumpEventQueue();
      expect(loadCount, 2);

      final refresh2 = repository.reloadContent(0);
      await pumpEventQueue();
      expect(
        loadCount,
        2,
        reason: '第二個 destructive reload 必須等第一個 transaction 結束。',
      );

      firstReload.complete('第二版正文。');
      final firstCommitted = await refresh1;
      await pumpEventQueue();
      expect(loadCount, 3);

      secondReload.completeError(
        const ReaderContentUnavailableException('第二次重新載入失敗'),
      );
      await expectLater(
        refresh2,
        throwsA(isA<ReaderContentUnavailableException>()),
      );

      final afterFailure = repository.cachedContent(0);
      expect(afterFailure?.contentHash, firstCommitted.contentHash);
      expect(firstCommitted.contentHash, isNot(committed.contentHash));
      expect(
        repository.contentGeneration,
        greaterThan(generationBefore),
        reason:
            '後繼 reload 失敗時必須保留前一個已提交 semantic identity；'
            'transaction 不得 rollback 到另一個 reload 的半成品快照。',
      );
    },
  );

  testWidgets('host starts opening the book only after the entrance', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final getIt = GetIt.instance;
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    getIt.registerSingleton<BookDao>(_FakeBookDao());
    getIt.registerSingleton<ChapterDao>(_FakeChapterDao());
    getIt.registerSingleton<BookSourceDao>(_FakeSourceDao());

    final entrance = Completer<void>();
    final host = ReaderControllerHost(
      book: Book(
        bookUrl: 'http://entrance.test',
        name: '進場測試書',
        author: '作者',
        origin: 'local',
        originName: '本地',
      ),
      initialChapters: [chapter(0), chapter(1)],
      openTarget: null,
      entrance: entrance.future,
      onChanged: () {},
      isMounted: () => true,
    );
    addTearDown(() async {
      host.dispose();
      await getIt.reset();
    });

    final runtime = host.ensureRuntime(
      const Size(220, 180),
      const ReaderStylePreferences(
        fontSize: 18,
        lineHeight: 1.5,
        letterSpacing: 0,
        paragraphSpacing: 0.8,
        paddingTop: 12,
        paddingBottom: 12,
        paddingLeft: 12,
        paddingRight: 12,
        textIndent: 2,
      ),
    );
    runtime.registerViewportRestore(Object(), (_) async => true);
    var opened = false;
    runtime.addListener(() {
      if (runtime.stateMachine.currentOperation?.kind ==
          ReaderOperationKind.open) {
        opened = true;
      }
    });

    // 換頁動畫與骨架淡入還在播：幾幀過去都不開始載入。
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(opened, isFalse);

    entrance.complete();
    await tester.pump();
    expect(opened, isTrue);
  });

  testWidgets('auto page stays paused while a page pushed from the menu '
      'covers the reader', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final getIt = GetIt.instance;
    await getIt.reset();
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    getIt.registerSingleton<BookDao>(_FakeBookDao());
    getIt.registerSingleton<ChapterDao>(_FakeChapterDao());
    getIt.registerSingleton<BookSourceDao>(_FakeSourceDao());

    final host = ReaderControllerHost(
      book: Book(
        bookUrl: 'http://auto-page-away.test',
        name: '自動捲動測試書',
        author: '作者',
        origin: 'local',
        originName: '本地',
      ),
      initialChapters: [chapter(0), chapter(1)],
      openTarget: null,
      entrance: Completer<void>().future,
      onChanged: () {},
      isMounted: () => true,
    );
    addTearDown(() async {
      host.dispose();
      await getIt.reset();
    });
    final runtime = host.ensureRuntime(
      const Size(220, 180),
      const ReaderStylePreferences(
        fontSize: 18,
        lineHeight: 1.5,
        letterSpacing: 0,
        paragraphSpacing: 0.8,
        paddingTop: 12,
        paddingBottom: 12,
        paddingLeft: 12,
        paddingRight: 12,
        textIndent: 2,
      ),
    );
    // 換成看得到幀來源有沒有在跑的自動捲動。
    host.autoPage?.dispose();
    var framesRunning = false;
    final autoPage = host.autoPage = ReaderAutoPageController(
      runtime: runtime,
      frameSource: (_) {
        framesRunning = true;
        return () => framesRunning = false;
      },
    );
    autoPage.start();
    expect(framesRunning, isTrue);

    // 打開選單暫停；從選單推一整頁時選單收起，自動捲動仍停著。
    host.menu.showControls();
    expect(framesRunning, isFalse);
    host.holdAutoPageWhileAway();
    host.menu.dismissControls();
    expect(framesRunning, isFalse);

    // 回來後選單滑回：仍停著；關上選單才接著捲。
    host.menu.showControls();
    expect(framesRunning, isFalse);
    host.menu.dismissControls();
    expect(framesRunning, isTrue);

    // 沒推出去（或回來不滑回選單）時照選單狀態恢復。
    host.menu.showControls();
    host.holdAutoPageWhileAway();
    host.menu.dismissControls();
    expect(framesRunning, isFalse);
    host.releaseAutoPage();
    expect(framesRunning, isTrue);
  });

  testWidgets(
    'host reconciles desired presentation after an in-flight request is abandoned',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final getIt = GetIt.instance;
      await getIt.reset();
      getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      );
      getIt.registerSingleton<BookDao>(_FakeBookDao());
      getIt.registerSingleton<ChapterDao>(_FakeChapterDao());
      getIt.registerSingleton<BookSourceDao>(_FakeSourceDao());

      final book = Book(
        bookUrl: 'http://host.test',
        name: 'Host 測試書',
        author: '作者',
        origin: 'local',
        originName: '本地',
      );
      final host = ReaderControllerHost(
        book: book,
        initialChapters: [chapter(0), chapter(1)],
        openTarget: null,
        entrance: Future<void>.value(),
        onChanged: () {},
        isMounted: () => true,
      );
      addTearDown(() async {
        host.dispose();
        await getIt.reset();
      });

      const size = Size(220, 180);
      const initialStyle = ReaderStylePreferences(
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
      final desiredStyle = initialStyle.copyWith(fontSize: 22);
      final initialSpec = host.specFromStyle(size, initialStyle);
      final desiredSignature = host
          .specFromStyle(size, desiredStyle)
          .presentationSignature;
      final targetContent = Completer<String?>();
      final runtime = makeRuntime(
        [chapter(0), chapter(1)],
        initialLayoutSpec: initialSpec,
        contentLoader: (index, chapter) =>
            index == 1 ? targetContent.future : Future.value(chapter.content),
      );
      addTearDown(runtime.dispose);

      final initialSignature = runtime.state.layoutSpec.presentationSignature;
      expect(desiredSignature, isNot(initialSignature));

      runtime.registerViewportRestore(Object(), (_) async => true);
      await runtime.openBook();
      expect(runtime.state.hasStableWorld, isTrue);

      // Prime Host bookkeeping with the presentation already committed.
      host.syncRuntimeConfiguration(runtime, size, initialStyle);
      await tester.pump();
      await tester.pump();

      final jump = runtime.jumpToChapter(1);
      expect(
        runtime.stateMachine.currentOperation?.kind,
        ReaderOperationKind.jump,
      );

      host.syncRuntimeConfiguration(runtime, size, desiredStyle);
      for (
        var frame = 0;
        frame < 6 &&
            runtime.stateMachine.currentOperation?.kind !=
                ReaderOperationKind.presentation;
        frame++
      ) {
        await tester.pump();
      }

      expect(
        runtime.stateMachine.currentOperation?.kind,
        ReaderOperationKind.presentation,
        reason: 'presentation 必須接手 jump 的 pending target 才算有效重現。',
      );
      expect(runtime.pendingLocation?.chapterIndex, 1);
      expect(
        runtime.stateMachine.stagedLayoutSpec?.presentationSignature,
        desiredSignature,
      );
      expect(runtime.state.layoutSpec.presentationSignature, initialSignature);

      targetContent.completeError(
        const ReaderContentUnavailableException('目標章節暫時無法取得'),
      );
      await jump;
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }

      expect(runtime.stateMachine.currentOperation, isNull);
      expect(runtime.stateMachine.stagedLayoutSpec, isNull);
      expect(runtime.state.layoutSpec.presentationSignature, initialSignature);
      expect(runtime.takeUserNotice()?.message, '目標章節暫時無法取得');

      host.syncRuntimeConfiguration(runtime, size, desiredStyle);
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }

      expect(
        runtime.state.layoutSpec.presentationSignature,
        desiredSignature,
        reason:
            'presentation 在 commit 前因 inherited target 載入失敗時，'
            'Host 仍必須知道 desired presentation 尚未提交。',
      );
    },
  );

  testWidgets(
    'host retries unapplied content settings after the Reader world changes',
    (tester) async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final getIt = GetIt.instance;
      await getIt.reset();
      getIt.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      );
      getIt.registerSingleton<BookDao>(_FakeBookDao());
      getIt.registerSingleton<ChapterDao>(_FakeChapterDao());
      getIt.registerSingleton<BookSourceDao>(_FakeSourceDao());

      final book = Book(
        bookUrl: 'http://content-settings.test',
        name: '正文設定測試書',
        author: '作者',
        origin: 'local',
        originName: '本地',
      );
      final host = ReaderControllerHost(
        book: book,
        initialChapters: [chapter(0), chapter(1)],
        openTarget: null,
        entrance: Future<void>.value(),
        onChanged: () {},
        isMounted: () => true,
      );
      addTearDown(() async {
        host.dispose();
        await getIt.reset();
      });

      await host.settings.loadSettings();

      const size = Size(220, 180);
      const style = ReaderStylePreferences(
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
      final initialSpec = host.specFromStyle(size, style);

      final loads = <int, int>{};
      var failNextReload = false;
      final runtime = makeRuntime(
        [chapter(0), chapter(1)],
        initialLayoutSpec: initialSpec,
        contentLoader: (index, chapter) async {
          loads[index] = (loads[index] ?? 0) + 1;
          if (failNextReload) {
            failNextReload = false;
            throw const ReaderContentUnavailableException('正文設定重新載入失敗');
          }
          return chapter.content;
        },
      );
      addTearDown(runtime.dispose);
      runtime.registerViewportRestore(Object(), (_) async => true);
      await runtime.openBook();

      Widget buildHarness() {
        return Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (_) {
              host.syncRuntimeConfiguration(runtime, size, style);
              return const SizedBox.expand();
            },
          ),
        );
      }

      await tester.pumpWidget(buildHarness());
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump();
        if (runtime.stateMachine.currentOperation == null) break;
      }
      final chapter0Baseline = loads[0] ?? 0;
      final generationBefore = host.settings.contentSettingsGeneration;

      final nextChineseConvert = host.settings.chineseConvert == 1 ? 0 : 1;
      host.settings.setChineseConvert(nextChineseConvert);
      expect(
        host.settings.contentSettingsGeneration,
        greaterThan(generationBefore),
      );

      failNextReload = true;
      await tester.pumpWidget(buildHarness());
      for (
        var frame = 0;
        frame < 12 &&
            ((loads[0] ?? 0) < chapter0Baseline + 1 ||
                runtime.stateMachine.currentOperation != null);
        frame++
      ) {
        await tester.pump();
      }

      expect(loads[0], chapter0Baseline + 1);
      expect(runtime.stateMachine.currentOperation, isNull);
      expect(runtime.takeUserNotice()?.message, '正文設定重新載入失敗');

      // Failure must not create a rebuild/retry loop in the same Reader world.
      await tester.pumpWidget(buildHarness());
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }
      expect(loads[0], chapter0Baseline + 1);

      // The desired setting is still unapplied. Moving to a different Reader
      // world must make it eligible for reconciliation again.
      await runtime.jumpToChapter(1);
      expect(loads[1], 1);

      await tester.pumpWidget(buildHarness());
      for (
        var frame = 0;
        frame < 12 &&
            ((loads[1] ?? 0) < 2 ||
                runtime.stateMachine.currentOperation != null);
        frame++
      ) {
        await tester.pump();
      }

      expect(
        loads[1],
        2,
        reason:
            '失敗的正文設定 request 不能被永久視為 applied；'
            'Reader world 改變後必須能重新收斂。',
      );

      // Once the same desired generation was applied successfully, rebuilds
      // must stay quiet.
      await tester.pumpWidget(buildHarness());
      for (var frame = 0; frame < 4; frame++) {
        await tester.pump();
      }
      expect(loads[1], 2);
    },
  );
}
