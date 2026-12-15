import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

// 整個 App 一個檔案只開一次（setUpApp）。
void main() {
  const stress = String.fromEnvironment('READER_STRESS');
  const measureExit = stress == 'close' || stress == 'ctrl';
  const name = measureExit
      ? '甩動途中返回，重開後停在離開時看見的字（$stress）'
      : '開書、關掉、再開好幾次，進度停在同一個字，不會一點一點跑掉';
  testWidgets(name, (tester) async {
    setUpPhone(tester);
    tester.view.padding = const FakeViewPadding(top: 100);
    tester.view.viewPadding = const FakeViewPadding(top: 100);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    const systemBars = MethodChannel('night_reader/system_bars');
    const readerDevice = MethodChannel('night_reader/reader_device');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      systemBars,
      (call) async => call.method == 'topCutoutExtent' ? 20.0 : 50.0,
    );
    messenger.setMockMethodCallHandler(readerDevice, (call) async {
      if (call.method != 'topCutoutExtent') return null;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return 20.0;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(systemBars, null);
      messenger.setMockMethodCallHandler(readerDevice, null);
    });
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      // 存的位置在第三章中間（不在行首），排版後要停回同一個字。
      final book = (await getIt<BookDao>().getByUrl(kBookUrl))!;
      book.charOffset = 137;
      await getIt<BookDao>().upsert(book);
    });
    await pumpApp(tester);

    ReaderLocation visible() => tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime
        .state
        .visibleLocation;
    Future<(int, int)> saved() async {
      final book = (await tester.runAsync(
        () => getIt<BookDao>().getByUrl(kBookUrl),
      ))!;
      return (book.chapterIndex, book.charOffset);
    }

    if (measureExit) {
      const paired = stress == 'ctrl';
      await openReader(tester);
      final errors = <int>[];
      final view = find.byType(ReaderTextView);
      final scroll = find
          .descendant(of: view, matching: find.byType(Scrollable))
          .first;
      final obs = <String, int>{};
      // 固定組連續關書重開，對照組在不同章節各做兩次相同手勢，只改離開前是否先停住。
      for (var round = 0; round < (paired ? 24 : 100); round++) {
        final pair = round ~/ 2;
        final stop = paired && round.isOdd;
        final r = math.Random(64510 + (paired ? pair : round));
        final runtime = tester.widget<ReaderTextView>(view).runtime;
        if (paired) {
          final dest = ReaderLocation(chapterIndex: 5 + pair, charOffset: 790);
          final jump = runtime.jumpToLocation(dest);
          await rest(tester);
          await waitForText(tester);
          await rest(tester);
          expect(await jump, isTrue);
          expect(visible().chapterIndex, dest.chapterIndex);
        }
        final f = find
            .descendant(of: view, matching: find.byType(CustomScrollView))
            .first;
        final speed = 3500 + r.nextDouble() * 4000;
        await tester.fling(f, const Offset(0, -370), speed);
        await tester.pump(Duration(milliseconds: 45 + r.nextInt(120)));
        await tester.fling(
          f,
          const Offset(0, 270),
          2200 + r.nextDouble() * 2800,
        );
        await tester.pump(Duration(milliseconds: 12 + r.nextInt(100)));
        final p = tester.state<ScrollableState>(scroll).position;
        if (stop) {
          p.jumpTo(p.pixels);
          await tester.pump();
        }
        final wasMoving = p.isScrollingNotifier.value;
        final before = p.pixels;
        final loc = visible();
        final trail = <String>[];
        final back = tester.binding.handlePopRoute();
        if (paired) {
          for (int k = 0; k < 68; k++) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump(const Duration(microseconds: 8333));
            if (runtime.disposed) break;
            if (k % 4 == 0) {
              final x = runtime.state.visibleLocation;
              trail.add(
                '$k/${p.pixels.toStringAsFixed(1)}/${x.chapterIndex}.${x.charOffset}',
              );
            }
          }
        }
        await back;
        await rest(tester);
        final db = await saved();
        await openReader(tester);
        await rest(tester);
        final reopened = visible();
        final ok =
            db == (loc.chapterIndex, loc.charOffset) &&
            db == (reopened.chapterIndex, reopened.charOffset) &&
            (loc.visualOffsetPx - reopened.visualOffsetPx).abs() <= 0.5;
        if (!ok) errors.add(round);
        final key = 'stop=$stop ok=$ok';
        obs[key] = (obs[key] ?? 0) + 1;
        debugPrintSynchronously(
          'OBS F $round $ok $key moving=$wasMoving before=$before '
          'visible=${loc.chapterIndex}/${loc.charOffset}/${loc.visualOffsetPx} saved=$db '
          'reopened=${reopened.chapterIndex}/${reopened.charOffset}/${reopened.visualOffsetPx} trail=$trail',
        );
      }
      await tester.binding.handlePopRoute();
      await rest(tester);
      await tearDownApp(tester);
      debugPrintSynchronously('EXIT SUMMARY $obs');
      expect(errors, isEmpty, reason: '按下返回時看見的章、字和高度要與重開時相同');
      return;
    }

    // 從畫面量位置記的是錨線上那一行的行首；存的位置在行中間時，沒捲動
    // 就關掉，存的還是原本那個字，不會變成行首。
    ReaderLocation? first;
    for (var round = 0; round < 3; round++) {
      if (round == 1) {
        await tester.tap(find.text('夜雨聽書').first);
        final paper = find.byType(LoadingVeil);
        for (var frame = 0; frame < 120 && paper.evaluate().isEmpty; frame++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 16));
        }
        final veil = tester.widget<LoadingVeil>(paper);
        expect(veil.lines, isNotEmpty, reason: '第一幀就要照上次那一頁畫正文骨架');
        expect(veil.controller.hasSkeleton, isTrue);
        await waitForText(tester);
      } else {
        await openReader(tester);
      }
      await rest(tester);
      final location = visible();
      first ??= location;
      expect(
        (location.chapterIndex, location.charOffset),
        (first.chapterIndex, first.charOffset),
        reason: '第 ${round + 1} 次打開停的字',
      );
      expect(
        location.visualOffsetPx,
        closeTo(first.visualOffsetPx, 0.5),
        reason: '第 ${round + 1} 次打開那個字在畫面上的高度',
      );
      await tester.binding.handlePopRoute();
      await rest(tester);
      expect(await saved(), (2, 137), reason: '第 ${round + 1} 次關掉後存的進度');
    }

    // 書首：第一行到不了錨線，還原時停在最上面；沒捲動也還是書首。
    await tester.runAsync(() async {
      final book = (await getIt<BookDao>().getByUrl(kBookUrl))!;
      book
        ..chapterIndex = 0
        ..charOffset = 0
        ..visualOffsetPx = 0;
      await getIt<BookDao>().upsert(book);
    });
    AppEventBus().fire(AppEventBus.upBookshelf);
    await rest(tester);
    await openReader(tester);
    await rest(tester);
    expect(visible().chapterIndex, 0);
    expect(visible().charOffset, 0, reason: '書首開書停的字');
    await tester.binding.handlePopRoute();
    await rest(tester);
    expect(await saved(), (0, 0), reason: '書首開書沒捲動，存的還是書首');
    await openReader(tester);
    await rest(tester);
    final list = find
        .descendant(
          of: find.byType(ReaderTextView),
          matching: find.byType(CustomScrollView),
        )
        .first;
    await tester.fling(list, const Offset(0, -370), 4700);
    await tester.pump(const Duration(milliseconds: 70));
    final atExit = visible();
    expect(atExit.charOffset, greaterThan(0));
    await tester.binding.handlePopRoute();
    await rest(tester);
    expect(await saved(), (atExit.chapterIndex, atExit.charOffset));
    await openReader(tester);
    await rest(tester);
    expect(visible().chapterIndex, atExit.chapterIndex);
    expect(visible().charOffset, atExit.charOffset);
    expect(visible().visualOffsetPx, closeTo(atExit.visualOffsetPx, 0.5));
    await tester.binding.handlePopRoute();
    await rest(tester);
    await tearDownApp(tester);
  });
}
