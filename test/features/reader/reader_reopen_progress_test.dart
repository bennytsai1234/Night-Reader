import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';
import '../../support/reader_reopen.dart';

void main() {
  testWidgets('開書、關掉、再開好幾次，進度停在同一個字，不會一點一點跑掉', (tester) async {
    final reader = ReaderReopenHarness(tester);
    await reader.openLibrary();
    final visible = reader.visible;
    final saved = reader.saved;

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
      await reader.back();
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
    await reader.back();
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
    await reader.back();
    await rest(tester);
    expect(await saved(), (atExit.chapterIndex, atExit.charOffset));
    final tops = <double>[];
    BlockKey? middle;
    double? firstOffset;
    for (var round = 0; round < 10; round++) {
      await openReader(tester);
      await rest(tester);
      final location = visible();
      expect(location.chapterIndex, atExit.chapterIndex);
      expect(location.charOffset, atExit.charOffset);
      expect(location.visualOffsetPx, closeTo(atExit.visualOffsetPx, 0.5));
      firstOffset ??= location.visualOffsetPx;
      expect(location.visualOffsetPx, closeTo(firstOffset, 0.001));
      final centerY = tester.getCenter(find.byType(ReaderTextView)).dy;
      final block = find.byType(CachedBlockWidget).evaluate().singleWhere((
        element,
      ) {
        final box = element.renderObject! as RenderBox;
        final top = box.localToGlobal(Offset.zero).dy;
        return top <= centerY && centerY < top + box.size.height;
      });
      final current = block.widget as CachedBlockWidget;
      middle ??= current.blockKey;
      expect(current.blockKey, middle);
      tops.add(
        (block.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
      );
      expect(tops.last, closeTo(tops.first, 0.001));
      await reader.back();
      await rest(tester);
      expect(await saved(), (atExit.chapterIndex, atExit.charOffset));
    }
    debugPrint('重開 10 次，畫面中央同一段的頂端 $tops');
    await tearDownApp(tester);
  });
}
