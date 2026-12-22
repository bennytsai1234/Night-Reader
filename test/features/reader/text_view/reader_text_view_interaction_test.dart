import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_skeleton_page.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_text_selection_layer.dart';
import 'package:night_reader/features/reader/text_view/overlay/selection_service.dart';
import 'package:night_reader/features/reader/text_view/overlay/tts_highlight_overlay.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/view/viewport_commands.dart'
    show pageTurnDistance;
import 'package:night_reader/features/reader/text_view/view/reader_scroll_controller.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/reader_interaction.dart';

/// 同一章的選取在章內的範圍。
extension on ReaderTextSelection {
  ChapterTextRange get range => ChapterTextRange(start.offset, end.offset);
}

void main() {
  test('翻頁扣掉重疊行與餘裕，至少前進半屏', () {
    double? distance(double height, int overlap, double line) =>
        pageTurnDistance(
          viewportHeight: height,
          overlapLines: overlap,
          lineExtent: line,
        );
    expect(distance(0, 1, 30), isNull);
    expect(distance(800, 0, 30), 792);
    expect(distance(800, 1, 18), 768);
    expect(distance(800, 2, 30), 732);
    expect(distance(200, 3, 50), 100);
  });

  final reader = ReaderInteractionHarness();
  final pumpReader = reader.pumpReader;
  final scrollPosition = reader.scrollPosition;
  final settle = reader.settle;

  group('開書骨架照上次那一頁畫', () {
    late ReaderSkeletonPageStore store;
    late ValueNotifier<ProgressSnapshot?> progress;
    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      store = ReaderSkeletonPageStore(await SharedPreferences.getInstance());
      progress = ValueNotifier(null);
    });

    /// 推進到骨架換場播完（同 [settle]，它定義在後面）。
    Future<void> settleReveal(WidgetTester tester) async {
      final frames = readerRevealTime.inMilliseconds ~/ 16 + 12;
      for (var frame = 0; frame < frames; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<ReaderSkeletonPage> leaveMidChapter(WidgetTester tester) async {
      await pumpReader(tester, skeletonPages: store, progress: progress);
      await settleReveal(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -437));
      await settleReveal(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      return store.read('http://interaction.test')!;
    }

    ReaderRuntime reopenAt(ReaderSkeletonPage page) => makeReaderRuntime(
      initialLocation: ReaderLocation(
        chapterIndex: page.chapterIndex,
        charOffset: page.charOffset,
        visualOffsetPx: page.visualOffsetPx,
      ),
    );

    testWidgets('leaving remembers every line on screen', (tester) async {
      final page = await leaveMidChapter(tester);
      expect(page.lines.length, greaterThan(10));
      for (final line in page.lines) {
        expect(line.bottom, greaterThan(0));
        expect(line.top, lessThan(readerTestSize.height));
        expect(line.left, greaterThanOrEqualTo(readerTestStyle.paddingLeft));
      }
      expect(page.progress, isNotNull);
    });

    /// 離開前記下（[ReaderViewportController.prepareForExit]），再把紀錄換成只有
    /// 一行：拆掉時又量了一次，就會被蓋回整頁。
    Future<void> rememberThenShrink(WidgetTester tester) async {
      reader.viewport.prepareForExit!();
      final page = store.read('http://interaction.test')!;
      expect(page.lines.length, greaterThan(1));
      await store.write(
        'http://interaction.test',
        ReaderSkeletonPage(
          chapterIndex: page.chapterIndex,
          charOffset: page.charOffset,
          visualOffsetPx: page.visualOffsetPx,
          layout: page.layout,
          contentHash: page.contentHash,
          lines: page.lines.take(1).toList(),
        ),
      );
    }

    testWidgets('a page remembered before leaving is not measured again when '
        'the reader is torn down', (tester) async {
      await pumpReader(tester, skeletonPages: store, progress: progress);
      await settleReveal(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -437));
      await settleReveal(tester);
      await rememberThenShrink(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(
        store.read('http://interaction.test')!.lines,
        hasLength(1),
        reason: '拆閱讀頁那一幀不再量同一頁',
      );
    });

    testWidgets('moving after the page was remembered remembers it again '
        'when torn down', (tester) async {
      await pumpReader(tester, skeletonPages: store, progress: progress);
      await settleReveal(tester);
      await rememberThenShrink(tester);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -437));
      await settleReveal(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(
        store.read('http://interaction.test')!.lines.length,
        greaterThan(1),
        reason: '動過就照拆掉時的那一頁記',
      );
    });

    testWidgets('a taller text area after the page was remembered remembers '
        'it again when torn down', (tester) async {
      await pumpReader(tester, skeletonPages: store, progress: progress);
      await settleReveal(tester);
      await rememberThenShrink(tester);
      tester.view.physicalSize = Size(
        readerTestSize.width,
        readerTestSize.height + 80,
      );
      await settleReveal(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(
        store.read('http://interaction.test')!.lines.length,
        greaterThan(1),
        reason: '正文區高度變了就照拆掉時的那一頁記',
      );
    });

    testWidgets('reopening there draws those lines, where the text lands', (
      tester,
    ) async {
      final page = await leaveMidChapter(tester);

      progress.value = null;
      await pumpReader(
        tester,
        customRuntime: reopenAt(page),
        skeletonPages: store,
        progress: progress,
        waitForOpen: false,
      );
      expect(
        tester.widget<LoadingVeil>(find.byType(LoadingVeil)).lines,
        page.lines,
        reason: '第一幀的紙就照記下的行畫',
      );
      await tester.pump();
      expect(
        progress.value?.chapterPercent,
        page.progress!.chapterPercent,
        reason: '頁尾的進度骨架照當時的字樣量寬度',
      );

      // 排好之後再記一次：正文的每一行就落在骨架的那一行上。
      for (
        var frame = 0;
        frame < 2000 && find.byType(LoadingVeil).evaluate().isNotEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      _expectSameLines(
        store.read('http://interaction.test')!.lines,
        page.lines,
      );
    });

    testWidgets('opening somewhere else does not use the record', (
      tester,
    ) async {
      final page = await leaveMidChapter(tester);
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(
          initialLocation: ReaderLocation(
            chapterIndex: page.chapterIndex,
            charOffset: page.charOffset + 40,
          ),
        ),
        skeletonPages: store,
        waitForOpen: false,
      );
      expect(
        tester.widget<LoadingVeil>(find.byType(LoadingVeil)).lines,
        isNull,
      );
    });

    testWidgets('leaving while a font change fades the paper in records the '
        'old layout with the old lines', (tester) async {
      await pumpReader(tester, skeletonPages: store, progress: progress);
      await settleReveal(tester);
      final oldSpec = reader.runtime.state.layoutSpec;
      final larger = ReaderLayoutSpec.fromViewport(
        viewportSize: readerTestSize,
        style: ReaderLayoutStyle(
          fontSize: 26,
          lineHeight: readerTestStyle.lineHeight,
          letterSpacing: readerTestStyle.letterSpacing,
          paragraphSpacing: readerTestStyle.paragraphSpacing,
          paddingTop: readerTestStyle.paddingTop,
          paddingBottom: readerTestStyle.paddingBottom,
          paddingLeft: readerTestStyle.paddingLeft,
          paddingRight: readerTestStyle.paddingRight,
          textIndent: readerTestStyle.textIndent,
        ),
      );
      unawaited(reader.runtime.applyPresentation(spec: larger));
      for (
        var frame = 0;
        frame < 200 && find.byType(LoadingVeil).evaluate().isEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final veil = tester.widget<LoadingVeil>(find.byType(LoadingVeil));
      expect(veil.controller.isCovered, isFalse, reason: '紙還在淡入');
      expect(reader.runtime.state.layoutSpec.style.fontSize, 26);

      await tester.pumpWidget(const SizedBox.shrink());
      final page = store.read('http://interaction.test')!;
      expect(
        page.layout,
        ReaderSkeletonPage.layoutKeyOf(oldSpec),
        reason: '畫面上還是舊字級排的行，紀錄的版面也是舊的',
      );
    });
  });

  testWidgets('tapping to stop a fling only stops it', (tester) async {
    await pumpReader(tester);
    await pumpReaderReveal(tester);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -300),
      3000,
    );
    await tester.pump(const Duration(milliseconds: 50));
    final position = scrollPosition(tester);
    expect(position.isScrollingNotifier.value, isTrue);

    await tester.tapAt(const Offset(200, 300));
    final stoppedAt = position.pixels;
    await tester.pump(const Duration(milliseconds: 200));

    expect(position.pixels, stoppedAt);
    expect(reader.taps, isEmpty);

    await tester.tapAt(const Offset(200, 300));
    await tester.pump();
    expect(reader.taps, hasLength(1), reason: '停住之後的下一次點擊照常生效');
  });

  Future<double> plainPageDistance(WidgetTester tester) async {
    final position = scrollPosition(tester);
    final before = position.pixels;
    final turn = reader.viewport.moveToNextPage!();
    await settle(tester);
    expect(await turn, isTrue);
    final distance = position.pixels - before;
    expect(distance, greaterThan(0));
    return distance;
  }

  testWidgets('a tap during a page turn does not stop it and still counts', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester);
    final pageDistance = await plainPageDistance(tester);

    final start = position.pixels;
    final turn = reader.viewport.moveToNextPage!();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    final beforeTap = position.pixels;
    expect(beforeTap, greaterThan(start));
    await tester.tapAt(const Offset(200, 300));
    await tester.pump(const Duration(milliseconds: 16));
    expect(position.pixels, greaterThan(beforeTap), reason: '按下不會停住翻頁動畫');
    await settle(tester);

    expect(await turn, isTrue);
    expect(position.pixels - start, closeTo(pageDistance, 0.5));
    expect(reader.taps, hasLength(1), reason: '翻頁動畫不是使用者甩動，點擊照常生效');
  });

  testWidgets('rapid page taps keep scrolling instead of snapping', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester);
    final pageDistance = await plainPageDistance(tester);

    final start = position.pixels;
    final turns = <Future<bool>>[];
    reader.onTap = (_) => turns.add(reader.viewport.moveToNextPage!());
    final samples = <double>[start];
    Future<void> frame() async {
      await tester.pump(const Duration(milliseconds: 16));
      samples.add(position.pixels);
    }

    await tester.tapAt(const Offset(200, 300));
    await frame();
    await frame();
    await tester.tapAt(const Offset(200, 300));
    for (var i = 0; i < 30; i++) {
      await frame();
    }

    expect(turns, hasLength(2));
    expect(await Future.wait(turns), [isTrue, isTrue]);
    expect(position.pixels - start, closeTo(pageDistance * 2, 0.5));
    for (var i = 1; i < samples.length; i++) {
      final step = samples[i] - samples[i - 1];
      expect(step, greaterThanOrEqualTo(0), reason: '第 $i 幀倒退');
      expect(
        step,
        lessThan(pageDistance * 0.5),
        reason: '第 $i 幀一次跳了 $step px，翻頁應連續捲動',
      );
    }
  });

  testWidgets('a second page tap keeps the text moving through the tap', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester);
    final pageDistance = await plainPageDistance(tester);

    // 120Hz：第二下落在第一下中途，翻頁正在減速。點下去之後的每一幀都要
    // 繼續往前，不能停住一幀才又起步。
    const frame = Duration(microseconds: 8333);
    final start = position.pixels;
    final turns = [reader.viewport.moveToNextPage!()];
    final steps = <double>[];
    var before = position.pixels;
    Future<void> next() async {
      await tester.pump(frame);
      steps.add(position.pixels - before);
      before = position.pixels;
    }

    for (var i = 0; i < 10; i++) {
      await next();
    }
    final tapAt = steps.length;
    turns.add(reader.viewport.moveToNextPage!());
    for (var i = 0; i < 60; i++) {
      await next();
    }

    expect(await Future.wait(turns), [isTrue, isTrue]);
    expect(position.pixels - start, closeTo(pageDistance * 2, 0.5));
    final last = steps[tapAt - 1];
    final stalls = [
      for (var i = tapAt; i <= tapAt + 3; i++)
        if (steps[i] < last * 0.5) '第二下之後第 ${i - tapAt + 1} 幀只走 ${steps[i]}',
    ];
    expect(stalls, isEmpty, reason: '點第二下前一幀走 $last：${stalls.join('；')}');
  });

  testWidgets('a second page tap on the last frames of a turn still counts', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester) as ReaderScrollPosition;
    const frame = Duration(microseconds: 8333);

    /// 從呼叫起算第幾幀翻頁停下（翻頁開始前的幀也算）。
    Future<int> framesUntilStill() async {
      var frames = 0;
      var started = false;
      while (frames < 200) {
        await tester.pump(frame);
        frames++;
        started |= position.isPageTurning;
        if (started && !position.isPageTurning) return frames;
      }
      fail('翻頁沒有停下');
    }

    final measuredFrom = position.pixels;
    final measured = reader.viewport.moveToNextPage!();
    final last = await framesUntilStill();
    expect(await measured, isTrue);
    await settle(tester);
    final pageDistance = position.pixels - measuredFrom;

    // 第二下落在翻頁的最後幾幀、剛好停下那一幀與之後一幀：一律再翻一頁。
    for (final at in [last - 3, last - 2, last - 1, last, last + 1]) {
      final start = position.pixels;
      final turns = [reader.viewport.moveToNextPage!()];
      for (var i = 0; i < at; i++) {
        await tester.pump(frame);
      }
      turns.add(reader.viewport.moveToNextPage!());
      for (var i = 0; i < 120; i++) {
        await tester.pump(frame);
      }
      await settle(tester);
      expect(await Future.wait(turns), [isTrue, isTrue], reason: '第 $at 幀點第二下');
      expect(
        position.pixels - start,
        closeTo(pageDistance * 2, 0.5),
        reason: '第 $at 幀點第二下',
      );
    }
  });

  testWidgets('a jump before the next frame drops a chained page turn', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester) as ReaderScrollPosition;
    final pageDistance = await plainPageDistance(tester);
    const frame = Duration(microseconds: 8333);
    final start = position.pixels;
    final first = position.animatePageTo(
      start + pageDistance,
      duration: const Duration(milliseconds: 400),
      curve: AppMotion.readerPageTurnCurve,
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(frame);
    }
    final second = position.animatePageTo(
      start + pageDistance * 2,
      duration: const Duration(milliseconds: 400),
      curve: AppMotion.readerPageTurnCurve,
    );
    // 程式跳到第一下的目標（翻頁剛好走完的位置）：仍是別人接手，不再捲。
    final stoppedAt = start + pageDistance;
    position.jumpTo(stoppedAt);
    for (var i = 0; i < 30; i++) {
      await tester.pump(frame);
    }
    await first;
    await second;
    expect(position.pixels, stoppedAt);
    expect(position.isPageTurning, isFalse);
  });

  testWidgets('a reverse tap queued behind a turn keeps the tap order', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester);
    final pageDistance = await plainPageDistance(tester);

    final start = position.pixels;
    final finished = <String>[];
    final a = reader.viewport.moveToNextPage!().then((_) => finished.add('A'));
    await tester.pump(const Duration(milliseconds: 16));
    final b = reader.viewport.moveToPrevPage!().then((_) => finished.add('B'));
    final c = reader.viewport.moveToNextPage!().then((_) => finished.add('C'));
    var highest = position.pixels;
    for (var frame = 0; frame < 90; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (position.pixels > highest) highest = position.pixels;
    }
    await Future.wait([a, b, c]);

    expect(finished, ['A', 'B', 'C']);
    expect(
      highest,
      lessThanOrEqualTo(start + pageDistance + 0.5),
      reason: '第三下不能先把第一下延長成兩頁',
    );
    expect(position.pixels - start, closeTo(pageDistance, 0.5));
  });

  testWidgets('dragging during a page turn hands the text to the finger', (
    tester,
  ) async {
    await pumpReader(tester);
    final position = scrollPosition(tester);
    await plainPageDistance(tester);

    final turn = reader.viewport.moveToNextPage!();
    await tester.pump(const Duration(milliseconds: 16));
    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    final held = position.pixels;
    await tester.pump(const Duration(milliseconds: 100));

    expect(position.pixels, held, reason: '手指拖動後翻頁動畫不再推動正文');
    expect(await turn, isFalse);
    await gesture.up();
    await settle(tester);
  });

  testWidgets('a jump covers the text with paper until its chapter arrives', (
    tester,
  ) async {
    final target = Completer<String?>();
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 8,
        contentLoader: (index, chapter) =>
            index == 7 ? target.future : Future.value(chapter.content),
      ),
    );
    final position = scrollPosition(tester);
    final start = position.pixels;

    final jump = reader.runtime.jumpToChapter(7);
    await tester.pump();
    expect(find.byType(LoadingVeil), findsOneWidget, reason: '正文還在取得就蓋紙');
    await tester.drag(
      find.byType(CustomScrollView),
      const Offset(0, -120),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(position.pixels, start, reason: '紙蓋著時不能捲動');
    expect(reader.runtime.stateMachine.currentOperation, isNotNull);

    target.complete(readerTestChapter(7).content);
    for (
      var frame = 0;
      frame < 2000 && reader.runtime.stateMachine.currentOperation != null;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await jump;
    await settle(tester);
    await pumpReaderReveal(tester);

    expect(tester.takeException(), isNull);
    expect(reader.runtime.state.visibleLocation.chapterIndex, 7);
    expect(find.byType(LoadingVeil), findsNothing);
  });

  testWidgets('a jump that cannot load lifts the paper off the old text', (
    tester,
  ) async {
    final target = Completer<String?>();
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 8,
        contentLoader: (index, chapter) =>
            index == 7 ? target.future : Future.value(chapter.content),
      ),
    );
    await pumpReaderReveal(tester);
    final position = scrollPosition(tester);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await settle(tester);
    final start = position.pixels;

    final jump = reader.runtime.jumpToChapter(7);
    await tester.pump();
    await tester.pump();
    expect(find.byType(LoadingVeil), findsOneWidget);

    target.completeError(const ReaderContentUnavailableException('第 7 章暫時取不到'));
    await jump;
    await settle(tester);

    expect(reader.runtime.takeUserNotice()?.message, '第 7 章暫時取不到');
    expect(find.byType(LoadingVeil), findsNothing);
    expect(identical(scrollPosition(tester), position), isTrue);
    expect(position.pixels, start);
    expect(reader.runtime.state.visibleLocation.chapterIndex, 0);
  });

  group('the paper fades in over the old text before the relayout', () {
    LoadingVeilController? veilOf(WidgetTester tester) {
      final veil = find.byType(LoadingVeil);
      return veil.evaluate().isEmpty
          ? null
          : tester.widget<LoadingVeil>(veil).controller;
    }

    /// 一幀一幀推進，直到紙開始淡入；淡入途中每一幀舊正文都還在紙下，
    /// 紙蓋滿後才拿掉。回傳淡入了幾幀。
    Future<int> expectOldTextUntilCovered(WidgetTester tester) async {
      var frame = 0;
      while (frame < 200 && veilOf(tester) == null) {
        await tester.pump(const Duration(milliseconds: 16));
        frame++;
      }
      final veil = veilOf(tester)!;
      var fading = 0;
      while (!veil.isCovered) {
        expect(veil.isVisible, isTrue);
        expect(
          find.byType(CustomScrollView),
          findsOneWidget,
          reason: '紙還沒蓋滿，舊正文留在紙下',
        );
        await tester.pump(const Duration(milliseconds: 16));
        fading++;
        expect(fading, lessThan(100));
      }
      return fading;
    }

    testWidgets('a jump keeps the old text until the paper covers it', (
      tester,
    ) async {
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(chapterCount: 8),
      );
      await settle(tester);

      final jump = reader.runtime.jumpToChapter(5);
      final fading = await expectOldTextUntilCovered(tester);
      expect(fading, greaterThan(5), reason: '紙是淡入的，不是一幀蓋上');

      for (
        var frame = 0;
        frame < 2000 && reader.runtime.stateMachine.currentOperation != null;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await jump;
      await settle(tester);
      expect(reader.runtime.state.visibleLocation.chapterIndex, 5);
      expect(find.byType(LoadingVeil), findsNothing);
    });

    testWidgets('a font size change keeps the old text until covered', (
      tester,
    ) async {
      await pumpReader(tester);
      await settle(tester);
      final larger = ReaderLayoutSpec.fromViewport(
        viewportSize: readerTestSize,
        style: ReaderLayoutStyle(
          fontSize: 26,
          lineHeight: readerTestStyle.lineHeight,
          letterSpacing: readerTestStyle.letterSpacing,
          paragraphSpacing: readerTestStyle.paragraphSpacing,
          paddingTop: readerTestStyle.paddingTop,
          paddingBottom: readerTestStyle.paddingBottom,
          paddingLeft: readerTestStyle.paddingLeft,
          paddingRight: readerTestStyle.paddingRight,
          textIndent: readerTestStyle.textIndent,
        ),
      );

      final applied = reader.runtime.applyPresentation(spec: larger);
      final fading = await expectOldTextUntilCovered(tester);
      expect(fading, greaterThan(5), reason: '紙是淡入的，不是一幀蓋上');

      for (
        var frame = 0;
        frame < 2000 && reader.runtime.stateMachine.currentOperation != null;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await applied;
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(reader.runtime.state.layoutSpec.style.fontSize, 26);
      expect(find.byType(LoadingVeil), findsNothing);
      expect(find.byType(CustomScrollView), findsOneWidget);
    });

    testWidgets('scrolling back to a chapter whose text changed meanwhile '
        'lays out the new text', (tester) async {
      const chapterCount = 25;
      var rewritten = false;
      String? textOf(int index, BookChapter chapter) =>
          index == 0 && rewritten ? '改過的第 0 章。\n只剩兩段。' : chapter.content;
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(
          chapterCount: chapterCount,
          paragraphs: 4,
          contentLoader: (index, chapter) =>
              Future.value(textOf(index, chapter)),
        ),
      );
      await settle(tester);

      // 讀到第 22 章：第 0 章離開閱讀器常駐的範圍，也離開最近 20 章的正文
      // 快取，只剩它的換行計畫。
      for (
        var step = 0;
        step < 400 && reader.runtime.state.visibleLocation.chapterIndex < 22;
        step++
      ) {
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
        await settle(tester);
      }
      expect(reader.runtime.state.visibleLocation.chapterIndex, 22);
      final generation = reader.runtime.state.contentGeneration;

      // 下載把第 0 章換成新的正文，閱讀器沒有收到重新載入。
      rewritten = true;
      for (
        var step = 0;
        step < 400 &&
            (reader.runtime.state.visibleLocation.chapterIndex > 0 ||
                reader.runtime.state.contentGeneration == generation);
        step++
      ) {
        if (reader.runtime.state.hasStableWorld &&
            find.byType(CustomScrollView).evaluate().isNotEmpty) {
          await tester.drag(
            find.byType(CustomScrollView),
            const Offset(0, 500),
          );
        }
        await settle(tester);
      }
      for (
        var frame = 0;
        frame < 2000 && find.byType(LoadingVeil).evaluate().isNotEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.takeException(), isNull);
      expect(reader.runtime.state.contentGeneration, greaterThan(generation));
      expect(reader.runtime.state.visibleLocation.chapterIndex, 0);
      expect(reader.runtime.stateMachine.currentOperation, isNull);
      expect(find.byType(LoadingVeil), findsNothing, reason: '紙掀開了');
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(
        (await reader.runtime.repository.loadContent(0)).displayText,
        contains('改過的第 0 章'),
        reason: '排的是新的正文',
      );
    });

    testWidgets('a page turn waiting for a chapter whose text changed '
        'meanwhile is cancelled, not failed', (tester) async {
      const chapterCount = 25;
      final rewritten = Completer<String?>();
      var holdChapter1 = false;
      // 開在長長的第 0 章中間：開書不等相鄰的章，第 1 章在背景取，被擋住。
      const paragraphs = 300;
      final custom = makeReaderRuntime(
        chapterCount: chapterCount,
        paragraphs: paragraphs,
        initialLocation: ReaderLocation(
          chapterIndex: 0,
          charOffset:
              readerTestChapter(0, paragraphs: paragraphs).content!.length ~/ 2,
        ),
        contentLoader: (index, chapter) => index == 1 && holdChapter1
            ? rewritten.future
            : Future.value(chapter.content),
      );
      // 先讀過第 1–24 章：第 1 章的正文記得是哪一份，但已經不在最近 20 章
      // 的快取裡，再取時才發現正文換了。
      for (var index = 1; index < chapterCount; index++) {
        await custom.repository.loadContent(index);
      }
      holdChapter1 = true;
      await pumpReader(tester, customRuntime: custom);
      await settle(tester);
      final generation = reader.runtime.state.contentGeneration;

      // 捲到已經排好的盡頭（第 0 章結尾），再翻下一頁就要等第 1 章。
      final position = scrollPosition(tester);
      for (var step = 0; step < 40; step++) {
        final before = position.pixels;
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -500));
        await settle(tester);
        if (position.pixels == before) break;
      }
      expect(position.pixels, position.maxScrollExtent);
      final turn = reader.viewport.moveToNextPage!();
      await settle(tester);
      rewritten.complete('改過的第 1 章。\n只剩兩段。');
      var turned = false;
      var failed = false;
      unawaited(
        turn.then((_) => turned = true, onError: (Object _) => failed = true),
      );
      for (
        var frame = 0;
        frame < 2000 &&
            (!turned ||
                reader.runtime.stateMachine.currentOperation != null ||
                find.byType(LoadingVeil).evaluate().isNotEmpty);
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(failed, isFalse, reason: '翻頁作廢，不丟出錯誤');
      expect(turned, isTrue);
      expect(tester.takeException(), isNull);
      expect(reader.runtime.state.contentGeneration, greaterThan(generation));
      expect(find.byType(LoadingVeil), findsNothing);
      expect(find.byType(CustomScrollView), findsOneWidget);
    });
  });

  /// 第 7 章的正文等 [target] 才到，其餘章節立刻到。
  Future<void> pumpReaderWaitingForChapter7(
    WidgetTester tester,
    Completer<String?> target,
  ) => pumpReader(
    tester,
    customRuntime: makeReaderRuntime(
      chapterCount: 8,
      contentLoader: (index, chapter) =>
          index == 7 ? target.future : Future.value(chapter.content),
    ),
  );

  /// 等跳章的紙蓋上（紙比 runtime 通知晚一幀）。
  Future<void> paperFalls(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    expect(find.byType(LoadingVeil), findsOneWidget);
  }

  /// 正文到了之後排版要等下一幀，邊推幀邊等跳章結束。
  Future<void> finishJump(WidgetTester tester, Future<void> jump) async {
    for (
      var frame = 0;
      frame < 2000 && reader.runtime.stateMachine.currentOperation != null;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await jump;
    await settle(tester);
    await pumpReaderReveal(tester);
  }

  group('a paper whose owner gives up never leaves the reader blank', () {
    ReaderLayoutSpec specWithFont(double fontSize) =>
        ReaderLayoutSpec.fromViewport(
          viewportSize: readerTestSize,
          style: ReaderLayoutStyle(
            fontSize: fontSize,
            lineHeight: readerTestStyle.lineHeight,
            letterSpacing: readerTestStyle.letterSpacing,
            paragraphSpacing: readerTestStyle.paragraphSpacing,
            paddingTop: readerTestStyle.paddingTop,
            paddingBottom: readerTestStyle.paddingBottom,
            paddingLeft: readerTestStyle.paddingLeft,
            paddingRight: readerTestStyle.paddingRight,
            textIndent: readerTestStyle.textIndent,
          ),
        );

    LoadingVeilController? veilOf(WidgetTester tester) {
      final veil = find.byType(LoadingVeil);
      return veil.evaluate().isEmpty
          ? null
          : tester.widget<LoadingVeil>(veil).controller;
    }

    /// 推進到沒有操作、紙掀完、正文在畫面上（最多 2000 幀）。
    Future<void> untilSettled(WidgetTester tester) async {
      for (
        var frame = 0;
        frame < 2000 &&
            (reader.runtime.stateMachine.currentOperation != null ||
                find.byType(LoadingVeil).evaluate().isNotEmpty ||
                find.byType(CustomScrollView).evaluate().isEmpty);
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    void expectTextBack({required double fontSize, int chapter = 0}) {
      expect(find.byType(CustomScrollView), findsOneWidget, reason: '正文回來');
      expect(find.byType(LoadingVeil), findsNothing, reason: '紙掀掉');
      expect(reader.runtime.stateMachine.currentOperation, isNull);
      expect(reader.runtime.state.visibleLocation.chapterIndex, chapter);
      expect(reader.runtime.state.layoutSpec.style.fontSize, fontSize);
    }

    testWidgets('a jump that fails while a font change fades the paper in', (
      tester,
    ) async {
      final target = Completer<String?>();
      await pumpReaderWaitingForChapter7(tester, target);
      await settle(tester);

      final applied = reader.runtime.applyPresentation(spec: specWithFont(26));
      for (
        var frame = 0;
        frame < 200 && reader.runtime.state.layoutGeneration == 0;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(reader.runtime.state.layoutGeneration, 1, reason: '新版面已經生效');
      await tester.pump(const Duration(milliseconds: 16));
      expect(veilOf(tester)!.isCovered, isFalse, reason: '紙還在淡入');

      final jump = reader.runtime.jumpToChapter(7);
      await tester.pump(const Duration(milliseconds: 16));
      target.completeError(
        const ReaderContentUnavailableException('第 7 章暫時取不到'),
      );
      await untilSettled(tester);
      await jump;
      await applied;

      expect(tester.takeException(), isNull);
      expect(reader.runtime.takeUserNotice()?.message, '第 7 章暫時取不到');
      expectTextBack(fontSize: 26);
    });

    testWidgets('a jump that fails after a font change covered the text', (
      tester,
    ) async {
      final target = Completer<String?>();
      await pumpReaderWaitingForChapter7(tester, target);
      await settle(tester);

      final applied = reader.runtime.applyPresentation(spec: specWithFont(26));
      for (
        var frame = 0;
        frame < 200 && reader.runtime.state.layoutGeneration == 0;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final jump = reader.runtime.jumpToChapter(7);
      for (
        var frame = 0;
        frame < 200 && find.byType(CustomScrollView).evaluate().isNotEmpty;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(CustomScrollView), findsNothing, reason: '舊正文已拆掉');

      target.completeError(
        const ReaderContentUnavailableException('第 7 章暫時取不到'),
      );
      await untilSettled(tester);
      await jump;
      await applied;

      expect(tester.takeException(), isNull);
      expectTextBack(fontSize: 26);
    });

    testWidgets('a second font change during the fade-in wins', (tester) async {
      await pumpReader(tester);
      await settle(tester);

      final first = reader.runtime.applyPresentation(spec: specWithFont(26));
      for (
        var frame = 0;
        frame < 200 && reader.runtime.state.layoutGeneration == 0;
        frame++
      ) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(veilOf(tester)!.isCovered, isFalse);
      final second = reader.runtime.applyPresentation(spec: specWithFont(30));
      await untilSettled(tester);
      await first;
      await second;

      expect(tester.takeException(), isNull);
      expectTextBack(fontSize: 30);
    });

    testWidgets('a finger already down cannot drag the text under a '
        'speech-follow paper', (tester) async {
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(chapterCount: 8),
      );
      await settle(tester);
      final position = scrollPosition(tester);
      final start = position.pixels;
      final gesture = await tester.startGesture(const Offset(200, 300));

      final followed = reader.viewport.ensureCharRangeVisible!(
        chapterIndex: 7,
        startCharOffset: 0,
        endCharOffset: 4,
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final veil = veilOf(tester);
      expect(veil, isNotNull, reason: '紙淡入時就畫在正文上');
      expect(veil!.isCovered, isFalse);
      for (var step = 0; step < 5; step++) {
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump();
      }
      expect(position.pixels, start, reason: '紙下的拖動作廢');
      await gesture.up();
      await untilSettled(tester);

      expect(tester.takeException(), isNull);
      expect(await followed, isTrue, reason: '拖動不取消朗讀跟隨');
      expect(find.byType(LoadingVeil), findsNothing);
      expect(reader.runtime.state.visibleLocation.chapterIndex, 7);
    });

    testWidgets('a speech-follow paper cancelled mid-fade lifts off the old '
        'text', (tester) async {
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(chapterCount: 8),
      );
      await settle(tester);
      final position = scrollPosition(tester);
      final start = position.pixels;

      final followed = reader.viewport.ensureCharRangeVisible!(
        chapterIndex: 7,
        startCharOffset: 0,
        endCharOffset: 4,
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(veilOf(tester)!.isCovered, isFalse, reason: '紙還在淡入');
      // 停止自動捲動這類「停在原處」的要求讓這次跟隨作廢，沒有別的操作接手。
      unawaited(reader.viewport.settleScroll!());
      await untilSettled(tester);

      expect(tester.takeException(), isNull);
      expect(await followed, isFalse);
      expect(find.byType(LoadingVeil), findsNothing, reason: '紙掀回舊正文');
      expect(identical(scrollPosition(tester), position), isTrue);
      expect(position.pixels, start);
      expect(reader.runtime.state.visibleLocation.chapterIndex, 0);
    });
  });

  testWidgets('the jump paper stops a fling and still lets taps through', (
    tester,
  ) async {
    final target = Completer<String?>();
    await pumpReaderWaitingForChapter7(tester, target);
    await pumpReaderReveal(tester);
    final position = scrollPosition(tester);
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -300),
      3000,
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(position.isScrollingNotifier.value, isTrue);

    final jump = reader.runtime.jumpToChapter(7);
    await paperFalls(tester);
    final coveredAt = position.pixels;
    await tester.pump(const Duration(milliseconds: 200));
    expect(position.pixels, coveredAt, reason: '甩動的慣性不在紙下繼續跑');
    final operation = reader.runtime.stateMachine.currentOperation;
    expect(operation, isNotNull);

    await tester.tapAt(const Offset(200, 300));
    await tester.pump();
    expect(reader.taps, hasLength(1), reason: '點紙不會被當成停住甩動而吞掉');
    expect(
      identical(reader.runtime.stateMachine.currentOperation, operation),
      isTrue,
    );

    target.completeError(const ReaderContentUnavailableException('第 7 章暫時取不到'));
    await jump;
    await settle(tester);

    expect(reader.runtime.takeUserNotice()?.message, '第 7 章暫時取不到');
    expect(find.byType(LoadingVeil), findsNothing);
    expect(position.pixels, coveredAt, reason: '掀紙回到蓋紙那一刻的位置');
    expect(reader.runtime.state.visibleLocation.chapterIndex, 0);
  });

  testWidgets('a finger down before the paper falls cannot drag under it', (
    tester,
  ) async {
    final target = Completer<String?>();
    await pumpReaderWaitingForChapter7(tester, target);
    await pumpReaderReveal(tester);
    final position = scrollPosition(tester);
    final start = position.pixels;
    final gesture = await tester.startGesture(const Offset(200, 300));

    final jump = reader.runtime.jumpToChapter(7);
    await paperFalls(tester);
    final operation = reader.runtime.stateMachine.currentOperation;
    for (var step = 0; step < 6; step++) {
      await gesture.moveBy(const Offset(0, -30));
      await tester.pump();
    }
    await gesture.up();
    await tester.pump();

    expect(position.pixels, start, reason: '紙下的拖動作廢');
    expect(
      identical(reader.runtime.stateMachine.currentOperation, operation),
      isTrue,
      reason: '拖動不取消跳章',
    );

    target.complete(readerTestChapter(7).content);
    await finishJump(tester, jump);
    expect(tester.takeException(), isNull);
    expect(reader.runtime.state.visibleLocation.chapterIndex, 7);
    expect(find.byType(LoadingVeil), findsNothing);
  });

  testWidgets('nothing moves the text under the jump paper', (tester) async {
    final target = Completer<String?>();
    await pumpReaderWaitingForChapter7(tester, target);
    final position = scrollPosition(tester);
    final start = position.pixels;
    final jump = reader.runtime.jumpToChapter(7);
    await paperFalls(tester);
    final operation = reader.runtime.stateMachine.currentOperation;

    final scrolled = reader.viewport.continuousScrollBy!(60);
    await tester.pump();
    expect(await scrolled, isFalse, reason: '自動捲動不推動紙下的正文');
    final turned = reader.viewport.moveToNextPage!();
    await settle(tester);
    expect(await turned, isFalse, reason: '翻頁不推動紙下的正文');
    final followed = reader.viewport.ensureCharRangeVisible!(
      chapterIndex: 3,
      startCharOffset: 0,
      endCharOffset: 4,
    );
    await settle(tester);
    expect(await followed, isFalse, reason: '朗讀跟隨等跳章結束');

    expect(position.pixels, start);
    expect(find.byType(LoadingVeil), findsOneWidget, reason: '紙不會被提早掀開');
    expect(
      identical(reader.runtime.stateMachine.currentOperation, operation),
      isTrue,
    );

    target.complete(readerTestChapter(7).content);
    await finishJump(tester, jump);
    expect(reader.runtime.state.visibleLocation.chapterIndex, 7);
    expect(find.byType(LoadingVeil), findsNothing);
  });

  testWidgets('opening fades the text in from paper without a spinner', (
    tester,
  ) async {
    await pumpReader(tester, waitForOpen: false);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('正在準備閱讀內容'), findsNothing);

    for (
      var frame = 0;
      frame < 2000 && find.byType(CustomScrollView).evaluate().isEmpty;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.byType(LoadingVeil), findsOneWidget, reason: '紙還在正文上');

    // 正文在整張紙底下建好、畫出來，隔一幀才開始掀。
    await pumpReaderUntilRevealing(tester);
    expect(find.byType(LoadingVeil), findsOneWidget, reason: '紙還在正文上淡出');
    await tester.tapAt(const Offset(200, 300));
    await tester.pump();
    expect(reader.taps, hasLength(1), reason: '淡出中的紙不攔點擊');

    // 掀紙從正文畫出後的下一幀開始算。
    await tester.pump(
      AppMotion.skeletonReveal + const Duration(milliseconds: 16),
    );
    expect(find.byType(LoadingVeil), findsNothing);
  });

  for (final jump in [false, true]) {
    testWidgets('${jump ? '跳章' : '開書'}掀紙時開始的拖動不捲正文，掀完後新手勢才能捲', (tester) async {
      await pumpReader(tester, waitForOpen: jump);
      if (jump) {
        await pumpReaderReveal(tester);
        unawaited(reader.runtime.jumpToChapter(1));
        await paperFalls(tester);
      }
      await pumpReaderUntilRevealing(tester);
      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      final veil = find.byType(LoadingVeil);
      expect(tester.widget<LoadingVeil>(veil).controller.isRevealing, isTrue);
      final position = scrollPosition(tester);
      final start = position.pixels;
      const down = Offset(200, 400);
      final drag = await tester.startGesture(down);
      await drag.moveBy(const Offset(0, -80));
      await tester.pump();
      expect(position.pixels, start, reason: '掀紙期間正文不能跟著手指移動');

      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      await tester.pump(const Duration(milliseconds: 16));
      expect(veil, findsNothing);
      await drag.moveBy(const Offset(0, -48));
      await drag.up();
      await tester.pump();
      expect(position.pixels, start, reason: '同一根手指繼續拖也不補捲');
      expect(reader.taps, isEmpty, reason: '拖動不能被當成點擊');

      await tester.dragFrom(down, const Offset(0, -128));
      await tester.pump();
      expect(position.pixels, closeTo(start + 128, 0.1));
    });
  }

  testWidgets('關閉動畫時，開書途中變高仍等定位完成才接受拖動', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    // 開在第二章，只夠填滿排版時的高度。變高後要等第三章送到才補得滿，
    // 等多久由測試決定，不看排版快慢。往回的第一章已排好，隨時有得捲。
    String lines(int count) => List.filled(count, '窗外的雨停了，巷口的燈也亮了。').join('\n');
    final nextChapter = Completer<String>();
    await pumpReader(
      tester,
      waitForOpen: false,
      customRuntime: makeReaderRuntime(
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        contentLoader: (index, _) => switch (index) {
          0 => Future.value(lines(160)),
          1 => Future.value(lines(32)),
          _ => nextChapter.future,
        },
      ),
    );

    // 讓正文第一次掛上時的視窗比排版時高，必須再補排。
    final view = tester.element(find.byType(ReaderTextView));
    final scroll = find.byType(CustomScrollView);
    for (var i = 0; i < 2000 && scroll.evaluate().isEmpty; i++) {
      if (view.dirty) {
        tester.view.physicalSize += const Offset(0, 600);
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    await pumpReaderUntilRevealing(tester);
    expect(find.byType(LoadingVeil), findsNothing);
    expect(reader.runtime.state.hasStableWorld, isFalse, reason: '尚在補排定位');

    final position = scrollPosition(tester);
    final start = position.pixels;
    const down = Offset(200, 400);
    await tester.dragFrom(down, const Offset(0, 128));
    expect(position.pixels, start, reason: '動畫省略也不能先捲再被拉回');
    nextChapter.complete(lines(160));
    for (var i = 0; i < 200 && !reader.runtime.state.hasStableWorld; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(reader.runtime.state.hasStableWorld, isTrue);
    // 定位完成後的第一個畫面就能拖，不等其他動畫或工作跑完。
    await tester.pump(const Duration(milliseconds: 16));
    await tester.dragFrom(down, const Offset(0, -128));
    expect(position.pixels, closeTo(start + 128, 0.1));
  });

  testWidgets('the paper starts lifting the set number of frames after the '
      'text frame has been rasterized', (tester) async {
    // 建正文那一幀很重：紙整張蓋著時建好、畫出。繪製執行緒畫那一幀（第一次
    // 建字的貼圖）時主執行緒還能多走一幀，再隔一幀才確定畫完；之後隔
    // AppMotion.readerOpening.framesBeforeReveal 幀才開始掀。
    await pumpReader(tester, waitForOpen: false);
    var watching = true;
    addTearDown(() => watching = false);
    var frame = 0;
    int? builtAt;
    int? liftedAt;
    var coveredWhenBuilt = false;
    // 每一幀建好、畫完之後看一次：這一幀畫的是什麼。
    tester.binding.addPersistentFrameCallback((_) {
      if (!watching) return;
      frame++;
      final veil = find.byType(LoadingVeil);
      if (veil.evaluate().isEmpty) return;
      final controller = tester.widget<LoadingVeil>(veil).controller;
      if (builtAt == null &&
          find.byType(CustomScrollView).evaluate().isNotEmpty) {
        builtAt = frame;
        coveredWhenBuilt = controller.isCovered;
      }
      if (liftedAt == null && controller.isRevealing) liftedAt = frame;
    });
    for (var i = 0; i < 2000 && liftedAt == null; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(coveredWhenBuilt, isTrue, reason: '建正文那一幀紙還整張蓋著');
    expect(
      liftedAt! - builtAt!,
      AppMotion.readerOpening.framesBeforeReveal + 1,
      reason: '建正文那一幀交給繪製後主執行緒多走的一幀不算',
    );
    await settle(tester);
  });

  testWidgets('opening inside a chapter whose previous chapter arrives late '
      'stays in that chapter', (tester) async {
    final previous = Completer<String?>();
    final neverLoaded = Completer<String?>();
    await pumpReader(
      tester,
      waitForOpen: false,
      customRuntime: makeReaderRuntime(
        paragraphs: 400,
        // 第一頁在這一章裡，往前的領先量跨進前一章。
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 600),
        contentLoader: (index, chapter) => switch (index) {
          0 => previous.future,
          1 => Future.value(chapter.content),
          _ => neverLoaded.future,
        },
      ),
    );
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    previous.complete(readerTestChapter(0, paragraphs: 40).content);
    await settle(tester);
    expect(reader.runtime.state.hasStableWorld, isTrue, reason: '開書做完');
    expect(reader.runtime.pendingLocation, isNull);
    final position = scrollPosition(tester);
    expect(
      position.pixels - position.minScrollExtent,
      greaterThan(0),
      reason: '停在第 1 章裡、前一章接在上面',
    );
    expect(reader.runtime.state.visibleLocation.chapterIndex, 1);
  });

  testWidgets('auto-scroll keeps running while the paper lifts after a jump', (
    tester,
  ) async {
    await pumpReader(tester);
    await settle(tester);
    ReaderFrameCallback? tick;
    final auto = ReaderAutoPageController(
      runtime: reader.runtime,
      viewportController: reader.viewport,
      viewportExtent: () => readerTestSize.height,
      frameSource: (callback) {
        tick = callback;
        return () => tick = null;
      },
    );
    addTearDown(auto.dispose);
    auto.start();
    tick!(Duration.zero);

    var jumped = false;
    unawaited(reader.runtime.jumpToChapter(1).then((_) => jumped = true));
    for (var i = 0; i < 2000 && !jumped; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(jumped, isTrue);
    expect(find.byType(LoadingVeil), findsOneWidget, reason: '跳章排好了，紙還在');

    // 紙蓋著正文時這一步跳過，不當成到了書尾而停下。
    tick!(const Duration(milliseconds: 16));
    await tester.pump();
    expect(auto.isRunning, isTrue);
    auto.stop();
    await pumpReaderReveal(tester);
  });

  testWidgets('短章當頁可讀就開書，拖回後翻上一頁不用等下一章', (tester) async {
    final next = Completer<String?>();
    await pumpReader(
      tester,
      waitForOpen: false,
      customRuntime: makeReaderRuntime(
        paragraphs: 40,
        chapterCount: 2,
        contentLoader: (i, c) => i == 1 ? next.future : Future.value(c.content),
      ),
    );
    await settle(tester);
    expect(reader.runtime.state.hasStableWorld, isTrue);
    expect(find.byType(LoadingVeil), findsNothing);
    final position = scrollPosition(tester);
    position.jumpTo(position.maxScrollExtent);
    await settle(tester);
    final turn = reader.viewport.moveToNextPage!();
    await tester.pump(const Duration(milliseconds: 32));
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 150));
    await settle(tester);
    final held = position.pixels;
    final back = reader.viewport.moveToPrevPage!();
    await settle(tester);
    final returned = position.pixels;
    next.complete(readerTestChapter(1).content);
    await settle(tester);
    expect(await turn, isFalse);
    expect(await back, isTrue);
    expect(returned, lessThan(held));
    expect(position.pixels, closeTo(returned, 0.01));
  });

  for (final pause in [false, true]) {
    testWidgets('等到下一章保留自動捲動速度，暫停=$pause', (tester) async {
      final next = Completer<String?>();
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(
          chapterCount: 2,
          contentLoader: (index, chapter) =>
              index == 1 ? next.future : Future.value(chapter.content),
        ),
      );
      await settle(tester);
      final position = scrollPosition(tester);
      // 捲到第一章排好的盡頭：盡頭跟著排版往後長，捲到不再長為止。
      for (var i = 0; i < 20; i++) {
        final end = position.maxScrollExtent;
        position.jumpTo(end);
        await settle(tester);
        if (position.maxScrollExtent == end) break;
      }
      ReaderFrameCallback? tick;
      final auto = ReaderAutoPageController(
        runtime: reader.runtime,
        viewportController: reader.viewport,
        viewportExtent: () => readerTestSize.height,
        frameSource: (callback) {
          tick = callback;
          return () => tick = null;
        },
      );
      addTearDown(auto.dispose);
      auto.start();
      tick!(Duration.zero);
      tick!(const Duration(milliseconds: 16));
      await tester.pump();
      final paused = position.pixels;

      if (pause) auto.setPaused(true);
      next.complete(readerTestChapter(1).content);
      await settle(tester);

      expect(auto.isRunning, isTrue);
      expect(position.pixels, closeTo(paused, 0.01), reason: '正文到達時不補翻一頁');
      if (!pause) {
        tick!(const Duration(milliseconds: 32));
        await tester.pump();
        expect(position.pixels - paused, greaterThan(0));
        expect(position.pixels - paused, lessThan(4));
      }
      auto.stop();
    });
  }

  // 轉螢幕、分割畫面這類改了正文寬度的重排：紙蓋著、正文在排版中，自動
  // 捲動等它排好，不當成到了書尾而停下。
  testWidgets('auto-scroll keeps going through a re-layout', (tester) async {
    await pumpReader(tester);
    await settle(tester);
    ReaderFrameCallback? tick;
    final auto = ReaderAutoPageController(
      runtime: reader.runtime,
      viewportController: reader.viewport,
      viewportExtent: () => readerTestSize.height,
      frameSource: (callback) {
        tick = callback;
        return () => tick = null;
      },
    );
    addTearDown(auto.dispose);
    auto.start();
    var elapsed = Duration.zero;
    tick!(elapsed);

    // 正文欄變窄（同轉螢幕、分割畫面改了寬度）：排版簽章跟著變。
    final narrower = ReaderLayoutSpec.fromViewport(
      viewportSize: readerTestSize,
      style: ReaderLayoutStyle(
        fontSize: readerTestStyle.fontSize,
        lineHeight: readerTestStyle.lineHeight,
        letterSpacing: readerTestStyle.letterSpacing,
        paragraphSpacing: readerTestStyle.paragraphSpacing,
        paddingTop: readerTestStyle.paddingTop,
        paddingBottom: readerTestStyle.paddingBottom,
        paddingLeft: readerTestStyle.paddingLeft + 40,
        paddingRight: readerTestStyle.paddingRight + 40,
        textIndent: readerTestStyle.textIndent,
      ),
    );
    final applied = reader.runtime.applyPresentation(spec: narrower);
    for (
      var frame = 0;
      frame < 2000 && reader.runtime.stateMachine.currentOperation != null;
      frame++
    ) {
      elapsed += const Duration(milliseconds: 16);
      tick?.call(elapsed);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await applied;
    expect(auto.isRunning, isTrue);
    auto.stop();
    await settle(tester);
  });

  testWidgets('opening mid-chapter does not wait for adjacent chapters', (
    tester,
  ) async {
    final neverLoaded = Completer<String?>();
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        // Long enough that both 3000px leads stay inside chapter 1.
        paragraphs: 400,
        initialLocation: const ReaderLocation(
          chapterIndex: 1,
          charOffset: 6000,
        ),
        contentLoader: (index, chapter) =>
            index == 1 ? Future.value(chapter.content) : neverLoaded.future,
      ),
    );

    expect(reader.runtime.state.visibleLocation.chapterIndex, 1);
    expect(reader.runtime.pendingLocation, isNull);
  });

  testWidgets('opening at a chapter start still waits for the previous one', (
    tester,
  ) async {
    final previous = Completer<String?>();
    final neverLoaded = Completer<String?>();
    await pumpReader(
      tester,
      waitForOpen: false,
      customRuntime: makeReaderRuntime(
        paragraphs: 400,
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        contentLoader: (index, chapter) => switch (index) {
          0 => previous.future,
          1 => Future.value(chapter.content),
          _ => neverLoaded.future,
        },
      ),
    );
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(
      reader.runtime.state.hasStableWorld,
      isFalse,
      reason: 'The backward lead crosses into chapter 0.',
    );

    previous.complete(readerTestChapter(0, paragraphs: 400).content);
    for (
      var frame = 0;
      frame < 2000 &&
          !(reader.runtime.state.hasStableWorld &&
              find.byType(CustomScrollView).evaluate().isNotEmpty);
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(reader.runtime.state.hasStableWorld, isTrue);
    expect(reader.runtime.state.visibleLocation.chapterIndex, 1);
    final position = scrollPosition(tester);
    expect(
      position.pixels - position.minScrollExtent,
      greaterThanOrEqualTo(3000),
      reason: 'The backward lead exists before the reader is interactive.',
    );
  });

  testWidgets('with the previous chapter unavailable the forward lead is '
      'counted from where the scroll stops', (tester) async {
    await pumpReader(
      tester,
      waitForOpen: false,
      customRuntime: makeReaderRuntime(
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        contentLoader: (index, chapter) => index == 0
            ? Future.error(
                const ReaderContentUnavailableException('第 0 章暫時取不到'),
              )
            : Future.value(chapter.content),
      ),
    );
    // 開書一完成就量：之後捲動位置附近的補排會把差距補上。
    for (
      var frame = 0;
      frame < 2000 && !reader.runtime.state.hasStableWorld;
      frame++
    ) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(reader.runtime.state.hasStableWorld, isTrue);
    final position = scrollPosition(tester);
    expect(
      position.pixels,
      position.minScrollExtent,
      reason: '前面沒有正文，章名頂在最上面。',
    );
    expect(
      position.maxScrollExtent - position.pixels,
      greaterThanOrEqualTo(3000),
      reason: '開書完成時，停住的位置之後已經排好一整段領先量。',
    );
  });

  testWidgets('a resize while the text appears restores for the new size', (
    tester,
  ) async {
    // 一章很短的書，從一章往下 120 的位置打開：矮的正文區還捲得到那裡，
    // 變高之後整章不到一屏、捲動只能停在 0。
    tester.view.physicalSize = const Size(400, 100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    reader.runtime = makeReaderRuntime(
      chapterCount: 1,
      paragraphs: 5,
      initialLocation: const ReaderLocation(
        chapterIndex: 0,
        charOffset: 0,
        visualOffsetPx: 120,
      ),
    );
    final owned = reader.runtime;
    addTearDown(() => disposeReaderRuntime(owned));
    final outside = <double>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ReaderRuntimeOwner(
          runtime: reader.runtime,
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.metrics.outOfRange) {
                outside.add(notification.metrics.pixels);
              }
              return false;
            },
            child: ReaderTextView(
              runtime: reader.runtime,
              backgroundColor: Colors.white,
              textColor: Colors.black,
              style: readerTestStyle,
              enableDiskCache: false,
              preprocessor: const TextPreprocessor(useIsolate: false),
            ),
          ),
        ),
      ),
    );
    unawaited(reader.runtime.openBook());
    var resized = false;
    for (
      var frame = 0;
      frame < 2000 && !reader.runtime.state.hasStableWorld;
      frame++
    ) {
      // 正文剛在紙底下建好（紙停過預留停頓才掀）：停住的位置已經算好，正文
      // 的捲動位置還沒套上。
      if (!resized &&
          find.byType(LoadingVeil).evaluate().isNotEmpty &&
          find.byType(CustomScrollView).evaluate().isNotEmpty) {
        tester.view.physicalSize = readerTestSize;
        resized = true;
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(resized, isTrue);
    expect(reader.runtime.state.hasStableWorld, isTrue);
    expect(outside, isEmpty, reason: '還原不會跳到捲不到的位置');
    final position = scrollPosition(tester);
    expect(position.pixels, closeTo(position.maxScrollExtent, 0.5));
  });

  testWidgets('opened at a chapter start, an unavailable previous chapter is '
      'reported and retried at the top', (tester) async {
    var requests = 0;
    var available = false;
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 2,
        initialLocation: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        contentLoader: (index, chapter) async {
          if (index != 0) return chapter.content;
          requests += 1;
          if (!available) {
            throw const ReaderContentUnavailableException('第 0 章暫時取不到');
          }
          return chapter.content;
        },
      ),
    );
    await pumpReaderReveal(tester);
    final position = scrollPosition(tester);
    final afterOpen = requests;
    expect(position.pixels, closeTo(position.minScrollExtent, 0.5));

    available = true;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
    await settle(tester);
    expect(reader.runtime.takeUserNotice()?.message, '第 0 章暫時取不到');
    expect(requests, afterOpen + 1, reason: '停在上緣時重試一次');
    for (var frame = 0; frame < 200; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.minScrollExtent, lessThan(0), reason: '重試成功後前一章接在上面');
  });

  testWidgets('an unavailable next chapter is reported at the edge, not '
      'requested every frame', (tester) async {
    var requests = 0;
    var available = false;
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        chapterCount: 2,
        paragraphs: 20,
        contentLoader: (index, chapter) async {
          if (index != 1) return chapter.content;
          requests += 1;
          if (!available) {
            throw const ReaderContentUnavailableException('第 1 章暫時取不到');
          }
          return chapter.content;
        },
      ),
    );
    await pumpReaderReveal(tester);
    final position = scrollPosition(tester);
    final afterOpen = requests;
    expect(afterOpen, greaterThan(0));

    final gesture = await tester.startGesture(const Offset(200, 500));
    for (var step = 0; step < 40; step++) {
      await gesture.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(requests, afterOpen, reason: '捲動中不重複向書源要取不到的章節');
    await gesture.up();
    await settle(tester);

    final edge = position.maxScrollExtent;
    expect(position.pixels, closeTo(edge, 0.5));
    // 提示帶著取不到的那一章：登入或前往驗證回來後跳過去。
    expect(reader.runtime.takeUserNotice(), (
      message: '第 1 章暫時取不到',
      chapterIndex: 1,
    ));
    expect(requests, afterOpen + 1, reason: '停在邊緣時重試一次');

    available = true;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -40));
    await settle(tester);
    expect(requests, afterOpen + 2);
    for (var frame = 0; frame < 200; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.maxScrollExtent, greaterThan(edge), reason: '重試成功後正文接上');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
    await settle(tester);
    expect(reader.runtime.state.visibleLocation.chapterIndex, 1);
  });

  testWidgets('paging past the first or last page says the book ends there', (
    tester,
  ) async {
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(chapterCount: 1, paragraphs: 30),
    );
    final position = scrollPosition(tester);
    expect(await reader.viewport.moveToPrevPage!(), isFalse);
    expect(reader.runtime.takeUserNotice()?.message, '已到書首');

    for (var i = 0; i < 5 && position.pixels < position.maxScrollExtent; i++) {
      position.jumpTo(position.maxScrollExtent);
      await settle(tester);
    }
    final turn = reader.viewport.moveToNextPage!();
    await settle(tester);
    expect(await turn, isFalse);
    expect(reader.runtime.takeUserNotice()?.message, '已到書尾');
  });

  testWidgets('speech follow scrolls to laid-out text below the screen', (
    tester,
  ) async {
    // 第 0 章第 40 段：已經排好、在畫面下方。朗讀高亮標在同一段，看它在
    // 畫面上的位置。
    final offset = readerTestChapter(0).content!.indexOf('第 0 章第 40 段');
    await pumpReader(
      tester,
      ttsHighlight: ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: offset,
        sentenceEnd: offset + 4,
      ),
    );
    await tester.pump(AppMotion.skeletonReveal);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(LoadingVeil), findsNothing);
    List<LineBox> boxes() => tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence;
    expect(boxes(), isNotEmpty, reason: '跟隨前那一段已經排好');
    expect(
      boxes().first.top,
      greaterThan(readerTestSize.height),
      reason: '在畫面下方',
    );

    final followed = reader.viewport.ensureCharRangeVisible!(
      chapterIndex: 0,
      startCharOffset: offset,
      endCharOffset: offset + 4,
    );
    for (var frame = 0; frame < 40; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        find.byType(LoadingVeil),
        findsNothing,
        reason: '排好的範圍裡不蓋紙（第 $frame 幀）',
      );
    }
    expect(await followed, isTrue);
    final after = boxes();
    expect(after, isNotEmpty);
    expect(after.first.top, greaterThanOrEqualTo(0));
    expect(after.last.bottom, lessThanOrEqualTo(readerTestSize.height));
  });

  testWidgets('paging into a paid chapter jumps past it', (tester) async {
    await pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        paragraphs: 20,
        locked: const {1},
        contentLoader: (index, chapter) async {
          if (index == 1) {
            throw const ReaderContentUnavailableException(lockedChapterNotice);
          }
          return chapter.content;
        },
      ),
    );
    final position = scrollPosition(tester);
    for (var i = 0; i < 5 && position.pixels < position.maxScrollExtent; i++) {
      position.jumpTo(position.maxScrollExtent);
      await settle(tester);
    }
    final turn = reader.viewport.moveToNextPage!();
    await settle(tester);
    await settle(tester);
    expect(await turn, isFalse);
    expect(
      reader.runtime.state.visibleLocation.chapterIndex,
      2,
      reason: '跳過付費的第 1 章',
    );
  });

  testWidgets('捲動前後直接繪製快取中的文字段落', (tester) async {
    await pumpReader(tester);
    await pumpReaderReveal(tester);
    final block = find.byType(CachedBlockWidget).first;
    void expectParagraph() {
      final widget = tester.widget<CachedBlockWidget>(block);
      final entry = widget.paragraphCache.acquireEntry(
        widget.blockKey,
        widget.epoch,
      )!;
      expect(block, paints..paragraph(paragraph: entry.paragraph));
    }

    expectParagraph();
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await tester.pump();
    expectParagraph();
  });

  testWidgets('the speech highlight follows the text while scrolling', (
    tester,
  ) async {
    await pumpReader(
      tester,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 40,
      ),
    );
    List<LineBox> boxes() => tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence;
    final before = boxes();
    expect(before, isNotEmpty);

    final position = scrollPosition(tester);
    for (final step in [50.0, 30.0]) {
      final previous = boxes();
      position.jumpTo(position.pixels + step);
      await tester.pump();
      final after = boxes();
      expect(after, hasLength(previous.length));
      for (var i = 0; i < after.length; i++) {
        expect(after[i].top, closeTo(previous[i].top - step, 0.01));
        expect(after[i].bottom, closeTo(previous[i].bottom - step, 0.01));
        expect(after[i].left, previous[i].left);
        expect(after[i].right, previous[i].right);
      }
    }
    // 四次各四分之一像素，捲動距離如實累加，正文和朗讀反白一起跨過整個像素。
    final paragraph = find.byType(CachedBlockWidget).first;
    double textTop() => tester.getTopLeft(paragraph).dy;
    double highlightTop() =>
        tester.getTopLeft(find.byType(TtsHighlightOverlay)).dy +
        boxes().first.top;
    final start = position.pixels;
    final text = textTop();
    final highlight = highlightTop();
    for (final delta in [0.25, 0.5, 0.75, 1.0]) {
      position.jumpTo(start + delta);
      await tester.pump();
      expect(position.pixels, closeTo(start + delta, 1e-6));
      final painted = (start + delta).round() - start.round();
      expect(text - textTop(), closeTo(painted, 0.001));
      expect(highlight - highlightTop(), closeTo(painted, 0.001));
    }
  });

  testWidgets('a selection drags into the next paragraphs and scrolls past '
      'the bottom edge', (tester) async {
    // 原生斷詞不在，長按只選一個字。
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      segmenter,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    // 朗讀高亮只拿來找第一段字在畫面上的位置。
    await pumpReader(
      tester,
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 12,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    final service = layer.selection;
    final height = tester.getSize(find.byType(ReaderTextSelectionLayer)).height;

    // 放開時事件的時間要過了長按門檻，才不會被當成點正文、收掉選取。
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final selected = service.selection;
    expect(selected, isNotNull);
    expect(selected!.text, isNot(contains('\n')));
    final end = layer.paintFor(selected, height).endBox!;

    final gesture = await tester.startGesture(
      Offset(end.right + 8, end.bottom + 12),
    );
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 160));
    await tester.pump();
    final across = service.selection!;
    expect(across.text, contains('\n\n'), reason: '拉到下面幾段');
    expect(across.inParagraphs.pieces.length, greaterThan(1));
    expect(across.range.start, selected.range.start);

    final position = scrollPosition(tester);
    final before = position.pixels;
    await gesture.moveTo(Offset(end.right + 8, height + 15));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, greaterThan(before), reason: '拖出下緣時正文往下捲');
    final scrolled = service.selection!;
    expect(scrolled.range.end, greaterThan(across.range.end));
    expect(scrolled.range.start, selected.range.start);
    expect(layer.paintFor(scrolled, height).endBox, isNotNull);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));
    final rested = position.pixels;
    await tester.pump(const Duration(milliseconds: 200));
    expect(position.pixels, rested, reason: '放開就停');
    expect(service.selection?.range, scrolled.range, reason: '選取留著');
  });

  testWidgets('long pressing while selection is off reports why instead of '
      'doing nothing', (tester) async {
    var blocked = 0;
    await pumpReader(tester, onSelectionBlocked: () => blocked += 1);
    await settle(tester);
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(const Offset(200, 300));
    await tester.pump(held);
    await press.up(timeStamp: held);
    await tester.pump();
    expect(blocked, 1);
    expect(
      tester
          .widget<ReaderTextSelectionLayer>(
            find.byType(ReaderTextSelectionLayer),
          )
          .selection
          .active,
      isFalse,
    );
  });

  testWidgets('the back command closes the submenu first and clears the '
      'selection on the next one', (tester) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      segmenter,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    await pumpReader(
      tester,
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 12,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    expect(find.text('分享'), findsOneWidget);

    expect(reader.viewport.dismissSelection!(), isTrue);
    await tester.pumpAndSettle();
    expect(find.text('分享'), findsNothing);
    expect(find.text('複製'), findsOneWidget, reason: '收回第一層，選取還在');
    expect(layer.selection.selection, isNotNull);

    expect(reader.viewport.dismissSelection!(), isTrue);
    await tester.pump();
    expect(layer.selection.selection, isNull);
  });

  testWidgets('long pressing selects one character right away and widens to '
      'the word when the segmenter answers', (tester) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    final pending = Completer<List<int>?>();
    MethodCall? call;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(segmenter, (
      method,
    ) {
      call = method;
      return pending.future;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    await pumpReader(
      tester,
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 12,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    final service = layer.selection;

    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    final single = service.selection;
    expect(single, isNotNull, reason: '不必等斷詞回來就先反白');
    expect(single!.text, hasLength(1));

    final arguments = call!.arguments as Map<Object?, Object?>;
    final paragraph = arguments['text']! as String;
    final offset = arguments['offset']! as int;
    final start = math.max(0, offset - 2);
    final end = math.min(paragraph.length, offset + 3);
    pending.complete(<int>[start, end]);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(service.selection!.text, paragraph.substring(start, end));
  });

  testWidgets('a long press stays on the single character when the segmenter '
      'never answers', (tester) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      segmenter,
      (_) => Completer<List<int>?>().future,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    await pumpReader(
      tester,
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 12,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final service = tester
        .widget<ReaderTextSelectionLayer>(find.byType(ReaderTextSelectionLayer))
        .selection;
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    final single = service.selection!;
    expect(single.text, hasLength(1));
    await tester.pump(const Duration(milliseconds: 400));
    expect(service.selection!.range, single.range, reason: '斷詞沒回來就停在單字');
    await press.up(timeStamp: held);
    await tester.pump(const Duration(milliseconds: 16));
    expect(service.selection!.range, single.range);
  });

  testWidgets('dragging a handle before the segmenter answers keeps the '
      'dragged range', (tester) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    final pending = Completer<List<int>?>();
    MethodCall? call;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(segmenter, (
      method,
    ) {
      call = method;
      return pending.future;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    await pumpReader(
      tester,
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 12,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    final service = layer.selection;
    final height = tester.getSize(find.byType(ReaderTextSelectionLayer)).height;
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    final single = service.selection!.range;
    final end = layer.paintFor(service.selection!, height).endBox!;
    final drag = await tester.startGesture(
      Offset(end.right + 8, end.bottom + 12),
    );
    await drag.moveBy(const Offset(40, 0));
    await tester.pump();
    final dragged = service.selection!.range;
    expect(dragged, isNot(single));

    final arguments = call!.arguments as Map<Object?, Object?>;
    final paragraph = arguments['text']! as String;
    final offset = arguments['offset']! as int;
    pending.complete(<int>[
      math.max(0, offset - 2),
      math.min(paragraph.length, offset + 3),
    ]);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(service.selection!.range, dragged, reason: '拖曳開始後不擴詞');
    await drag.up();
    await press.up(timeStamp: held);
    await tester.pump(const Duration(milliseconds: 16));
  });

  testWidgets('dragging past the bottom edge stops scrolling at the end of '
      'the chapter when the next one is paid', (tester) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      segmenter,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    // 一章 30 段，從倒數幾段開始讀；下一章是付費章節，選取到不了。朗讀
    // 高亮只拿來找那裡的字。
    const start = 800;
    await pumpReader(
      tester,
      // 章末是兩個單位的字（表情符號）。
      customRuntime: makeReaderRuntime(
        paragraphs: 30,
        contentLoader: (index, chapter) async {
          if (index == 1) {
            throw const ReaderContentUnavailableException(lockedChapterNotice);
          }
          return '${chapter.content}😀';
        },
        initialLocation: const ReaderLocation(
          chapterIndex: 0,
          charOffset: start,
        ),
        locked: const <int>{1},
      ),
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: start + 2,
        sentenceEnd: start + 4,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    final height = tester.getSize(find.byType(ReaderTextSelectionLayer)).height;
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final selected = layer.selection.selection!;
    final end = layer.paintFor(selected, height).endBox!;
    final gesture = await tester.startGesture(
      Offset(end.right + 8, end.bottom + 12),
    );
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveTo(Offset(end.right + 8, height + 20));
    final position = scrollPosition(tester);
    for (var i = 0; i < 300; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final stopped = position.pixels;
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, stopped, reason: '章末已經在畫面上，不再捲');
    expect(tester.binding.transientCallbackCount, 0, reason: '到了邊界就停掉自動捲動，不空轉');
    expect(
      layer.paintFor(layer.selection.selection!, height).reachBelow,
      lessThanOrEqualTo(0),
      reason: '這一章的最後一行整行在畫面上',
    );
    // 手指往右拖到行尾外，選到這一章最後一個字。
    await gesture.moveTo(Offset(390, height + 20));
    await tester.pump();
    expect(
      layer.selection.selection!.range.end,
      ReaderTextSelection.bodyRangeOf(selected.start.blocks).end,
    );
    expect(layer.selection.selection!.crossesChapter, isFalse);
    await gesture.up();
    await tester.pump();
  });

  testWidgets('dragging past the bottom edge crosses into the next chapter '
      'and stops at its end', (tester) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      segmenter,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    // 每章 12 段，從第 0 章後半開始讀；選取最多跨一個章界，到第 1 章尾停，
    // 不進第 2 章。
    const start = 310;
    await pumpReader(
      tester,
      // 章末是兩個單位的字（表情符號）。
      customRuntime: makeReaderRuntime(
        paragraphs: 12,
        contentLoader: (_, chapter) =>
            Future<String?>.value('${chapter.content}😀'),
        initialLocation: const ReaderLocation(
          chapterIndex: 0,
          charOffset: start,
        ),
      ),
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: start + 2,
        sentenceEnd: start + 4,
      ),
    );
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    final height = tester.getSize(find.byType(ReaderTextSelectionLayer)).height;
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final selected = layer.selection.selection!;
    final end = layer.paintFor(selected, height).endBox!;
    final gesture = await tester.startGesture(
      Offset(end.right + 8, end.bottom + 12),
    );
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveTo(Offset(end.right + 8, height + 20));
    final position = scrollPosition(tester);
    var stopped = position.pixels;
    for (var still = 0, i = 0; still < 30 && i < 1200; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      still = position.pixels == stopped ? still + 1 : 0;
      stopped = position.pixels;
    }
    final crossed = layer.selection.selection!;
    expect(crossed.crossesChapter, isTrue, reason: '選取延伸進下一章');
    expect(crossed.start, selected.start);
    expect(crossed.end.blocks.chapterIndex, 1, reason: '只跨一個章界');
    expect(
      layer.paintFor(crossed, height).reachBelow,
      lessThanOrEqualTo(0),
      reason: '下一章的最後一行整行在畫面上',
    );
    expect(tester.binding.transientCallbackCount, 0, reason: '到了邊界就停掉自動捲動，不空轉');
    expect(
      crossed.text,
      contains('😀\n\n第 1 章第 0 段'),
      reason: '兩章之間空一行，下一章的章名不算',
    );
    // 手指往右拖到行尾外，選到下一章最後一個字。
    await gesture.moveTo(Offset(390, height + 20));
    await tester.pump();
    final last = layer.selection.selection!;
    expect(
      last.end.offset,
      ReaderTextSelection.bodyRangeOf(last.end.blocks).end,
    );
    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(position.pixels, stopped, reason: '放開就停');
    expect(
      layer.selection.selection?.sameSpan(last),
      isTrue,
      reason: '兩章的正文都還在，選取留著',
    );
    expect(layer.paintFor(last, height).boxes, isNotEmpty);
  });

  testWidgets('releasing a handle during a page turn lets the turn finish', (
    tester,
  ) async {
    const segmenter = MethodChannel('com.inkpage.reader/word_segmenter');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      segmenter,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        segmenter,
        null,
      ),
    );
    await pumpReader(
      tester,
      textSelectionEnabled: true,
      ttsHighlight: const ReaderTtsHighlight(
        chapterIndex: 0,
        sentenceStart: 10,
        sentenceEnd: 12,
      ),
    );
    await settle(tester);
    final position = scrollPosition(tester);
    final pageDistance = await plainPageDistance(tester);
    position.jumpTo(0);
    await settle(tester);
    final word = tester
        .widget<TtsHighlightOverlay>(find.byType(TtsHighlightOverlay))
        .sentence
        .first;
    final layer = tester.widget<ReaderTextSelectionLayer>(
      find.byType(ReaderTextSelectionLayer),
    );
    final height = tester.getSize(find.byType(ReaderTextSelectionLayer)).height;
    const held = Duration(milliseconds: 600);
    final press = await tester.startGesture(
      Offset((word.left + word.right) / 2, (word.top + word.bottom) / 2),
    );
    await tester.pump(held);
    await press.up(timeStamp: held);
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    final end = layer.paintFor(layer.selection.selection!, height).endBox!;
    final gesture = await tester.startGesture(
      Offset(end.right + 8, end.bottom + 12),
    );
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    // 拖到下緣自動捲一下，再回到中間。
    await gesture.moveTo(Offset(end.right + 8, height - 5));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.moveTo(Offset(end.right + 8, height / 2));
    await tester.pump(const Duration(milliseconds: 16));
    expect(position.pixels, greaterThan(0), reason: '自動捲過');

    // 音量鍵翻頁，翻到一半放開把手。
    final start = position.pixels;
    final turn = reader.viewport.moveToNextPage!();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.up();
    await settle(tester);
    expect(await turn, isTrue);
    expect(position.pixels, closeTo(start + pageDistance, 1));
  });

  testWidgets('a highlight several screens long is drawn on every screen '
      'while scrolling through it', (tester) async {
    final highlights = ValueNotifier<List<ReaderHighlightMark>>(const [
      (
        id: 1,
        location: ReaderLocation(chapterIndex: 0, charOffset: 10),
        length: 2000,
        unanchoredQuote: null,
        color: HighlightColor.amber,
        style: HighlightStyle.fill,
      ),
    ]);
    addTearDown(highlights.dispose);
    await pumpReader(tester, highlights: highlights);
    await settle(tester);
    final position = scrollPosition(tester);
    for (var screen = 0; screen < 8; screen++) {
      final boxes = tester
          .widget<HighlightMarksOverlay>(find.byType(HighlightMarksOverlay))
          .items
          .single
          .boxes;
      final visible = boxes.where((box) => box.bottom > 0 && box.top < 600);
      expect(
        visible.length,
        greaterThan(10),
        reason: '第 $screen 屏每一行都畫著（捲到 ${position.pixels}）',
      );
      position.jumpTo(position.pixels + 550);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }
  });

  testWidgets('stopping auto-scroll does not cancel the finger on the text', (
    tester,
  ) async {
    await pumpReader(tester);
    await pumpReaderReveal(tester);
    final position = scrollPosition(tester);
    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();

    await reader.viewport.settleScroll!();
    final afterSettle = position.pixels;
    await gesture.moveBy(const Offset(0, -60));
    await tester.pump();

    expect(position.pixels, closeTo(afterSettle + 60, 0.5));
    await gesture.up();
    await settle(tester);
  });

  group('手指捲動', () {
    Future<void> flingUp(WidgetTester tester) async {
      await tester.fling(
        find.byType(CustomScrollView),
        const Offset(0, -300),
        3000,
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(scrollPosition(tester).isScrollingNotifier.value, isTrue);
    }

    testWidgets('a fling saves where it comes to rest', (tester) async {
      await pumpReader(tester);
      await settle(tester);
      final before = reader.runtime.state.visibleLocation;
      savedReaderProgress = null;

      await flingUp(tester);
      await settle(tester);

      final rest = reader.runtime.state.visibleLocation;
      expect(scrollPosition(tester).isScrollingNotifier.value, isFalse);
      expect((
        rest.chapterIndex,
        rest.charOffset,
      ), isNot((before.chapterIndex, before.charOffset)));
      expect(savedReaderProgress, (
        chapter: rest.chapterIndex,
        pos: rest.charOffset,
      ));
    });

    testWidgets('a page turn while the fling runs leaves the text to it', (
      tester,
    ) async {
      await pumpReader(tester);
      await settle(tester);
      await flingUp(tester);

      final turn = reader.viewport.moveToNextPage!();
      await settle(tester);
      expect(await turn, isFalse, reason: '甩動中的捲動歸手指，翻頁不接');

      final rest = scrollPosition(tester).pixels;
      final next = reader.viewport.moveToNextPage!();
      await settle(tester);
      expect(await next, isTrue, reason: '停下之後照常翻頁');
      expect(scrollPosition(tester).pixels, greaterThan(rest));
    });

    testWidgets('pulling at the edge keeps the text to the finger', (
      tester,
    ) async {
      await pumpReader(tester);
      await settle(tester);
      final position = scrollPosition(tester);
      expect(position.pixels, closeTo(position.minScrollExtent, 0.5));

      // 書首往下拉：正文不動，手指還按著時翻頁不接。
      final gesture = await tester.startGesture(const Offset(200, 200));
      for (var step = 0; step < 5; step++) {
        await gesture.moveBy(const Offset(0, 40));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(position.pixels, closeTo(position.minScrollExtent, 0.5));
      final turn = reader.viewport.moveToNextPage!();
      await tester.pump(const Duration(milliseconds: 16));
      await gesture.up();
      await settle(tester);
      expect(await turn, isFalse, reason: '手指按著時捲動歸手指');

      final next = reader.viewport.moveToNextPage!();
      await settle(tester);
      expect(await next, isTrue, reason: '放開之後照常翻頁');
    });
  });

  group('正文骨架與開書紀錄', () {
    const bookUrl = 'http://interaction.test';
    late ReaderSkeletonPageStore store;
    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      store = ReaderSkeletonPageStore(await SharedPreferences.getInstance());
    });

    LoadingVeil? veilWidget(WidgetTester tester) {
      final veil = find.byType(LoadingVeil);
      return veil.evaluate().isEmpty ? null : tester.widget<LoadingVeil>(veil);
    }

    /// 一幀一幀推進到紙掀完；回傳途中紙上有沒有畫過正文骨架。
    Future<bool> bodySkeletonUntilVeilGone(WidgetTester tester) async {
      var drawn = false;
      for (var frame = 0; frame < 2000 && veilWidget(tester) != null; frame++) {
        final veil = veilWidget(tester)!;
        drawn = drawn || (veil.lines != null && veil.controller.hasSkeleton);
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.byType(LoadingVeil), findsNothing);
      return drawn;
    }

    /// 開書時紙上照 [lines] 畫骨架的紀錄。
    Future<void> remember(
      List<Rect> lines, {
      required ReaderRuntime runtime,
      required String contentHash,
    }) => store.write(
      bookUrl,
      ReaderSkeletonPage(
        chapterIndex: 0,
        charOffset: 0,
        visualOffsetPx: 0,
        layout: ReaderSkeletonPage.layoutKeyOf(runtime.state.layoutSpec),
        contentHash: contentHash,
        lines: lines,
      ),
    );

    testWidgets('opening without a record draws no text skeleton', (
      tester,
    ) async {
      await pumpReader(tester, skeletonPages: store, waitForOpen: false);
      expect(await bodySkeletonUntilVeilGone(tester), isFalse);
    });

    testWidgets('a jump draws no text skeleton', (tester) async {
      final target = Completer<String?>();
      await pumpReader(
        tester,
        customRuntime: makeReaderRuntime(
          chapterCount: 8,
          contentLoader: (index, chapter) =>
              index == 7 ? target.future : Future.value(chapter.content),
        ),
        skeletonPages: store,
      );
      await bodySkeletonUntilVeilGone(tester);

      final jump = reader.runtime.jumpToChapter(7);
      await paperFalls(tester);
      await tester.pump(const Duration(milliseconds: 500));
      target.complete(readerTestChapter(7).content);
      expect(await bodySkeletonUntilVeilGone(tester), isFalse);
      await jump;
      expect(reader.runtime.state.visibleLocation.chapterIndex, 7);
    });

    testWidgets('a record of different text stays until the paper '
        'lifts', (tester) async {
      // 即使正文很快排好，也不能在換場前抽掉舊骨架。
      final custom = makeReaderRuntime(paragraphs: 1);
      const stale = [Rect.fromLTRB(12, 10, 200, 28)];
      await remember(stale, runtime: custom, contentHash: '替換規則改過之前的正文');
      await pumpReader(
        tester,
        customRuntime: custom,
        skeletonPages: store,
        waitForOpen: false,
      );
      expect(veilWidget(tester)!.lines, stale, reason: '開書時還不知道正文換過');

      var sawReveal = false;
      for (var frame = 0; frame < 2000 && veilWidget(tester) != null; frame++) {
        final veil = veilWidget(tester)!;
        expect(veil.lines, stale, reason: '第 $frame 幀保留原本的形狀');
        expect(veil.controller.hasSkeleton, isTrue, reason: '第 $frame 幀不可先退場');
        sawReveal |= veil.controller.isRevealing;
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(sawReveal, isTrue);
      expect(veilWidget(tester), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(store.read(bookUrl)!.lines, isNot(stale), reason: '離開時記下新的一頁');
    });

    for (final duringReveal in [false, true]) {
      testWidgets(
        'jumping ${duringReveal ? "during" : "before"} the opening reveal drops the record',
        (tester) async {
          final custom = makeReaderRuntime();
          const remembered = [Rect.fromLTRB(12, 10, 200, 28)];
          await remember(remembered, runtime: custom, contentHash: '上一章');
          await pumpReader(
            tester,
            customRuntime: custom,
            skeletonPages: store,
            waitForOpen: duringReveal,
          );
          expect(veilWidget(tester)!.lines, remembered);
          expect(veilWidget(tester)!.controller.isRevealing, duringReveal);
          final jump = reader.runtime.jumpToChapter(1);
          var dropped = false;
          for (
            var frame = 0;
            frame < 2000 && veilWidget(tester) != null;
            frame++
          ) {
            dropped = dropped || !veilWidget(tester)!.controller.hasSkeleton;
            await tester.pump(const Duration(milliseconds: 16));
          }
          expect(dropped, isTrue, reason: '跳章不照開書的紀錄畫');
          await jump;
          expect(reader.runtime.state.visibleLocation.chapterIndex, 1);
        },
      );
    }
  });
}

/// 紀錄存到小數一位，兩次記下的同一行最多差 0.1。
void _expectSameLines(List<Rect> actual, List<Rect> expected) {
  expect(actual.length, expected.length);
  for (var i = 0; i < expected.length; i++) {
    for (final (a, e) in [
      (actual[i].left, expected[i].left),
      (actual[i].top, expected[i].top),
      (actual[i].right, expected[i].right),
      (actual[i].bottom, expected[i].bottom),
    ]) {
      expect(a, closeTo(e, 0.11), reason: '第 $i 行');
    }
  }
}
