import 'dart:math' as math;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import '../../test/support/app_harness.dart';
import '../../test/support/navigation_budget.dart';
import '../../test/support/reader_reopen.dart';

void main() {
  const stress = String.fromEnvironment('READER_STRESS');
  if (stress != 'close' && stress != 'ctrl') {
    throw ArgumentError.value(stress, 'READER_STRESS');
  }
  testWidgets('甩動途中返回，重開後停在離開時看見的字（$stress）', (tester) async {
    final reader = ReaderReopenHarness(tester);
    await reader.openLibrary();
    final visible = reader.visible;
    final saved = reader.saved;

    const paired = stress == 'ctrl';
    await openReader(tester);
    final errors = <int>[];
    final view = find.byType(ReaderTextView);
    final scroll = find
        .descendant(of: view, matching: find.byType(Scrollable))
        .first;
    MiddleBlock? pairStart;
    MiddleBlock? pairEnd;
    ReaderLocation? pairLocation;
    void checkPosition(MiddleBlock actual, MiddleBlock expected) {
      expect(actual.key, expected.key);
      expect(actual.top, closeTo(expected.top, .001));
    }

    void checkPair(MiddleBlock block, ReaderLocation location) {
      final expected = pairLocation!;
      checkPosition(block, pairEnd!);
      expect(
        (location.chapterIndex, location.charOffset),
        (expected.chapterIndex, expected.charOffset),
      );
      expect(location.visualOffsetPx, closeTo(expected.visualOffsetPx, .001));
    }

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
        expect(
          (visible().chapterIndex, visible().charOffset),
          (dest.chapterIndex, dest.charOffset),
        );
        final start = reader.middleBlock();
        if (stop) {
          checkPosition(start, pairStart!);
        } else {
          pairStart = start;
        }
      }
      final f = find
          .descendant(of: view, matching: find.byType(CustomScrollView))
          .first;
      final height = tester.getSize(f).height;
      final speed = 3500 + r.nextDouble() * 4000;
      await tester.fling(f, Offset(0, -height * .45), speed);
      await tester.pump(Duration(milliseconds: 45 + r.nextInt(120)));
      await tester.fling(
        f,
        Offset(0, height * .33),
        2200 + r.nextDouble() * 2800,
      );
      await tester.pump(Duration(milliseconds: 12 + r.nextInt(100)));
      final p = tester.state<ScrollableState>(scroll).position;
      expect(p.isScrollingNotifier.value, isTrue, reason: '第 $round 輪未進入慣性');
      if (stop) {
        checkPair(reader.middleBlock(), visible());
        p.jumpTo(p.pixels);
        await tester.pump();
      }
      final wasMoving = p.isScrollingNotifier.value;
      expect(wasMoving, !stop, reason: '第 $round 輪返回前的慣性狀態不符');
      final before = p.pixels;
      final loc = visible();
      final middle = reader.middleBlock();
      if (paired) {
        if (stop) {
          checkPair(middle, loc);
        } else {
          pairEnd = middle;
          pairLocation = loc;
        }
      }
      expect(await reader.back(), isTrue, reason: '返回未生效');
      await rest(tester);
      final db = await saved();
      await openReader(tester);
      await rest(tester);
      final reopened = visible();
      checkPosition(reader.middleBlock(), middle);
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
        'reopened=${reopened.chapterIndex}/${reopened.charOffset}/${reopened.visualOffsetPx}',
      );
    }
    await reader.back();
    await rest(tester);
    await tearDownApp(tester);
    debugPrintSynchronously('EXIT SUMMARY $obs');
    expect(errors, isEmpty, reason: '按下返回時看見的章、字和高度要與重開時相同');
  });
}
