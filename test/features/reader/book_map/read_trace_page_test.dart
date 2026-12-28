import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/app_harness.dart';
import '../../../support/navigation_budget.dart' show tearDownApp;
import 'book_map_book.dart';

/// 真的閱讀頁上，什麼算看過、跳走時記不記原處（ADR 0105）。
void main() {
  tearDown(() async => closeAppDatabase());

  Future<Map<int, List<(int, int)>>> seen(WidgetTester tester) async => {
    for (final row in await traceRows(tester))
      if (row.seen.isNotEmpty) row.chapterIndex: row.seen.list,
  };

  testWidgets('停在畫面上的才算；快速捲過的、預先排好的與選單蓋著時都不算', (tester) async {
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 4));
    final first = await seen(tester);
    final (start, end) = first[12]!.single;
    final reading = readerRuntimeOf(tester).state.visibleLocation.charOffset;
    expect(start, lessThanOrEqualTo(reading + 40));
    expect(end, greaterThan(reading + 200));
    final position = readerTextPosition(tester);
    final screen = position.viewportDimension;

    // 一路捲三個畫面，每一處停不到 0.8 秒；途中不寫檔。
    for (var i = 0; i < 12; i++) {
      position.jumpTo(position.pixels + screen / 4);
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(await seen(tester), first);
    // 停下來馬上叫出選單：蓋著時不算。
    await tester.tapAt(const Offset(196, 420));
    await settle(tester, const Duration(seconds: 5));
    expect(await seen(tester), first);

    // 收起選單、停在那裡才算；中間捲過的與下一章開頭都沒亮。
    await tester.tapAt(const Offset(196, 420));
    await settle(tester, const Duration(seconds: 4));
    final after = await seen(tester);
    expect(after.keys, [12, 13]);
    expect(after[12], first[12]);
    expect(after[13]!.single.$1, greaterThan(100));
    await tearDownApp(tester);
  });

  testWidgets('App 不在前景時不算，回來停在那裡才算', (tester) async {
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 4));
    final before = await seen(tester);
    final position = readerTextPosition(tester);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    position.jumpTo(position.pixels + position.viewportDimension);
    await settle(tester, const Duration(seconds: 5));
    expect(await seen(tester), before);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester, const Duration(seconds: 4));
    expect(await seen(tester), isNot(before));
    await tearDownApp(tester);
  });

  testWidgets('從目錄跳走才記原處，連跳留第一個；回到那裡就清掉', (tester) async {
    await openMapBook(tester);
    await settle(tester, const Duration(seconds: 3));
    expect(await returnPlace(tester), isNull);

    Future<void> jump(String title) async {
      await showReaderMenu(tester);
      await tester.tap(find.text('目錄'));
      await settle(tester, const Duration(milliseconds: 800));
      await tester.tap(find.text(title).hitTestable().last);
      await waitForText(tester);
    }

    await jump('第 15 章');
    expect((await returnPlace(tester))?.chapterIndex, 12);
    await jump('第 17 章');
    expect((await returnPlace(tester))?.chapterIndex, 12);
    await jump('第 13 章');
    await settle(tester, const Duration(seconds: 2));
    final home = await returnPlace(tester);
    expect(home, isNull, reason: '原本在讀的那一行又在畫面上');
    await tearDownApp(tester);
  });
}
