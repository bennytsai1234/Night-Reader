import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/action_tiles.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';

void main() {
  testWidgets('a two-line description splits evenly instead of leaving one '
      'character on the last line', (tester) async {
    // 測試字型每個字一樣寬（字級 14 就是 14 寬）；說明 15 個字，照最大寬度排
    // 會是 14 + 1。
    const description = '開始閱讀一本書之後這裡會顯示時間';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 14 * 14 + 2 * 32,
              child: AppStateView(
                icon: Icons.history,
                title: '尚無閱讀紀錄',
                description: description,
                actions: [
                  AppStateAction(
                    label: '重試',
                    icon: Icons.refresh_rounded,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.text(description),
        matching: find.byType(RichText),
      ),
    );
    final lines = paragraph.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: description.length),
    );
    final rows = <double, double>{};
    for (final box in lines) {
      rows.update(
        box.top,
        (w) => w + box.right - box.left,
        ifAbsent: () => box.right - box.left,
      );
    }
    expect(rows, hasLength(2));
    final widths = rows.values.toList()..sort();
    expect(widths.first, greaterThanOrEqualTo(widths.last - 14));
  });

  Future<void> pumpActions(
    WidgetTester tester,
    List<String> labels, {
    double width = 360,
    double textScale = 1,
  }) => tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        child: Scaffold(
          body: Center(
            child: SizedBox(
              width: width,
              child: AppStateView(
                icon: Icons.explore,
                title: '沒有書源',
                actions: [
                  for (final label in labels)
                    AppStateAction(
                      label: label,
                      icon: Icons.add_rounded,
                      onPressed: () {},
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );

  List<Size> tileSizes(WidgetTester tester) => [
    for (final tile in find.byType(ActionTile).evaluate()) tile.size!,
  ];

  testWidgets('一個、兩個、三個動作的方塊都一樣大', (tester) async {
    await pumpActions(tester, ['重試', '換源', '單章借源']);
    final three = tileSizes(tester);
    expect(three.toSet(), hasLength(1));
    for (final labels in [
      ['重試'],
      ['重試', '用網頁開啟'],
    ]) {
      await pumpActions(tester, labels);
      expect(tileSizes(tester), everyElement(three.first));
    }
  });

  testWidgets('字放大、字太長時整排一起加寬或換行，按鈕上的字看得完', (tester) async {
    await pumpActions(
      tester,
      ['關閉精準搜尋並重試', '切換至全部書源'],
      textScale: 2,
      width: 320,
    );
    final sizes = tileSizes(tester);
    expect(sizes, hasLength(2));
    expect(sizes.toSet(), hasLength(1));
    expect(tester.takeException(), isNull);
    // 沒有換成要拖才看得完的那一種。
    for (final label in ['關閉精準搜尋並重試', '切換至全部書源']) {
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(label), matching: find.byType(RichText)),
      );
      expect(text.didExceedMaxLines, isFalse);
    }
  });

  testWidgets('一排裡有的一行、有的兩行時，圖示照樣對齊', (tester) async {
    await pumpActions(tester, ['關閉精準搜尋並重試', '重試'], textScale: 2, width: 320);
    final icons = find.byIcon(Icons.add_rounded);
    expect(icons, findsNWidgets(2));
    expect(tester.getTopLeft(icons.first).dy, tester.getTopLeft(icons.last).dy);
  });

  group('整塊的中心都在頁首下緣到底部的同一個比例', () {
    const size = Size(393, 852);
    const padding = EdgeInsets.only(top: 93, bottom: 34);
    // 頁首下緣 93、底部 818。
    const center = 93 + (818 - 93) * AppStateView.centerAt;

    Future<Rect> block(
      WidgetTester tester, {
      EdgeInsets given = EdgeInsets.zero,
      Size size = size,
      EdgeInsets padding = padding,
      double scale = 1,
      String? description,
      List<String> actions = const [],
    }) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              padding: padding,
              textScaler: TextScaler.linear(scale),
            ),
            child: Material(
              child: Padding(
                padding: given,
                child: AppStateView(
                  // 每次重建一份，不留上一次的捲動位置。
                  key: UniqueKey(),
                  icon: Icons.history_rounded,
                  title: '沒有閱讀紀錄',
                  description: description,
                  actions: [
                    for (final label in actions)
                      AppStateAction(
                        label: label,
                        icon: Icons.refresh_rounded,
                        onPressed: () {},
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      return tester.getRect(
        find
            .descendant(
              of: find.byType(AppStateView),
              matching: find.byType(Column),
            )
            .first,
      );
    }

    testWidgets('呼叫端讓出頁首、只讓狀態列、讓出上下、整頁交過來都一樣，有沒有按鈕也一樣', (tester) async {
      for (final given in [
        EdgeInsets.zero,
        EdgeInsets.only(top: padding.top),
        // 只讓出狀態列，頁首還沒讓。
        const EdgeInsets.only(top: 35),
        padding,
      ]) {
        for (final (description, actions) in [
          (null, <String>[]),
          ('請確認網路連線後再試一次。', <String>[]),
          (null, ['重試']),
          ('請確認網路連線後再試一次。', ['重試', '換源', '單章借源']),
        ]) {
          final rect = await block(
            tester,
            given: given,
            description: description,
            actions: actions,
          );
          expect(rect.center.dy, closeTo(center, 0.5), reason: '$given');
        }
      }
    });

    testWidgets('分頁列、附加分段列在內距裡時照剩下的高度算', (tester) async {
      const tabs = EdgeInsets.only(top: 143, bottom: 110);
      final rect = await block(tester, given: tabs, padding: tabs);
      expect(
        rect.center.dy,
        closeTo(143 + (742 - 143) * AppStateView.centerAt, 0.5),
      );
    });

    testWidgets('橫拿、窄螢幕加大字級放不下時從頁首下面排起，捲得到最後一顆', (tester) async {
      for (final (size, scale) in [
        (const Size(852, 300), 1.0),
        (const Size(320, 420), 2.0),
      ]) {
        final rect = await block(
          tester,
          size: size,
          scale: scale,
          description: '請確認網路連線後再試一次。',
          actions: ['重試', '換源'],
        );
        expect(rect.top, greaterThanOrEqualTo(padding.top));
        await tester.drag(find.byType(AppStateView), const Offset(0, -900));
        await tester.pumpAndSettle();
        expect(
          tester.getRect(find.byType(ActionTile).last).bottom,
          lessThanOrEqualTo(size.height - padding.bottom),
        );
      }
    });
  });
}
