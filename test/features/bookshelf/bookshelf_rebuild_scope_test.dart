// 書架的操作只重建畫面上真的跟著變的那一塊（ADR 0037 策略二）：書架通知
// 整頁重建時，換單本的設定、檢查更新、換排序都會把整張清單連頁首一起重建，
// 動畫途中再重建一次。這裡照元件型別數每一幀重建幾個，並確認這幾種操作
// 不再通知整個書架。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../support/app_harness.dart';
import '../../support/shelf_fakes.dart';

/// 一幀裡重建的書卡與頁首數；[freshCards] 是第一次換上畫面的新書卡
/// （換排序後的新清單整份都是新的元素）。[cards] 只算已經建過的重建。
typedef _FrameBuilds = ({int cards, int freshCards, int headers});

/// 逐幀推時一幀的長度。
const _frame = Duration(milliseconds: 16);

void main() {
  /// 點選單上的字；選單在最上層，取最後一個。
  Future<void> tapText(WidgetTester tester, String text) async {
    await tester.tap(find.text(text).last);
    await settle(tester, const Duration(milliseconds: 600));
  }

  /// 點下去之後逐幀推到 [frames] 幀，回傳每一幀重建的書卡與頁首數。
  /// 每幀之間讓出真實時間，資料庫與其他非同步工作才做得完。第 0 幀是點
  /// 下去後的第一幀，照 ADR 0036 第 1 條可以重；這裡的幾種操作不該重。
  Future<List<_FrameBuilds>> countFrames(
    WidgetTester tester,
    Future<void> Function() action, {
    int frames = 50,
  }) async {
    var cards = 0;
    var freshCards = 0;
    var headers = 0;
    // 已經在畫面上的元件自己記：回呼的第二個參數平常永遠是 false
    // （debugPrintRebuildDirtyWidgets 開著才會變）。
    final built = tester.allElements.toSet();
    debugOnRebuildDirtyWidget = (element, _) {
      final widget = element.widget;
      final again = !built.add(element);
      if (widget is BookshelfGridTile || widget is BookshelfListCard) {
        if (again) {
          cards++;
        } else {
          freshCards++;
        }
      }
      if (again && widget is GlassNavHeader) headers++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final counts = <_FrameBuilds>[];
    try {
      await action();
      for (var i = 0; i < frames; i++) {
        cards = 0;
        freshCards = 0;
        headers = 0;
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(_frame);
        counts.add((cards: cards, freshCards: freshCards, headers: headers));
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return counts;
  }

  void expectQuietFrames(List<_FrameBuilds> frames) {
    for (var i = 0; i < frames.length; i++) {
      expect(frames[i].cards, 0, reason: '第 $i 幀不重建書卡');
      expect(frames[i].headers, 0, reason: '第 $i 幀不重建頁首');
    }
  }

  testWidgets('turning automatic updates off notifies neither the shelf nor '
      'its cards', (tester) async {
    final provider = await launchBookshelf(tester);
    await tester.longPress(shelfTile('星河彼岸'));
    await settle(tester, const Duration(milliseconds: 600));

    var notified = 0;
    provider.addListener(() => notified++);
    final frames = await countFrames(
      tester,
      () => tester.tap(find.text('自動檢查更新').last),
    );
    expect(notified, 0, reason: '設定寫回資料庫，不必通知整個書架');
    expectQuietFrames(frames);
    await closeBookshelf(tester);
  });

  testWidgets('checking one book notifies neither the shelf nor its cards', (
    tester,
  ) async {
    final provider = await launchBookshelf(tester);
    await tester.longPress(shelfTile('夜雨聽書'));
    await settle(tester, const Duration(milliseconds: 600));

    var notified = 0;
    provider.addListener(() => notified++);
    final frames = await countFrames(
      tester,
      () => tester.tap(find.text('檢查更新').last),
    );
    expect(notified, 0, reason: '單本檢查不佔批次進度，也不通知整個書架');
    expectQuietFrames(frames);
    await closeBookshelf(tester);
  });

  testWidgets('a shelf notification rebuilds neither the cards nor the '
      'header', (tester) async {
    final provider = await launchBookshelf(tester);
    // 分組改名、同步設定這些更新會通知書架；書架上看得到的都沒變時，
    // 清單與頁首不跟著重建。
    final frames = await countFrames(tester, () async {
      provider.notifyListeners();
    });
    expectQuietFrames(frames);
    await closeBookshelf(tester);
  });

  testWidgets('switching the sort mode rebuilds the new list once, then '
      'cross-fades it without rebuilding', (tester) async {
    final provider = await launchBookshelf(tester);
    await tester.tap(find.byTooltip('整理書架').last);
    await settle(tester, const Duration(milliseconds: 600));
    await tapText(tester, '排序與篩選');

    final frames = await countFrames(
      tester,
      () => tester.tap(find.text('書名').last),
    );
    expect(provider.sortMode, BookshelfSortMode.bookName);
    expect(
      provider.books.first.name,
      '三體之後：一部很長很長很長的書名測試',
      reason: '通知與畫面都是新讀好的順序',
    );
    final first = frames.indexWhere(
      (frame) => frame.cards + frame.freshCards > 0,
    );
    expect(first, isNot(-1), reason: '新順序的清單要在畫面靜止時建好');
    // 新清單全透明的那一段（[AppMotion.stillGap]）：分幾幀建，一幀最多三張、
    // 每張只建一次；淡化一開始就不再建。
    final fading =
        first + AppMotion.stillGap.inMicroseconds ~/ _frame.inMicroseconds;
    for (final (i, frame) in frames.indexed.skip(first)) {
      expect(frame.cards, 0, reason: '第 $i 幀不重建已經建好的書卡');
      expect(
        frame.freshCards,
        i < fading ? lessThanOrEqualTo(3) : 0,
        reason: '第 $i 幀：淡化從第 $fading 幀開始，那時清單已經是新的',
      );
    }
    await closeBookshelf(tester);
  });
}
