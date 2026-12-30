// 「按鈕太小」的量法：由外層接手勢的分頁列、被浮動按鈕蓋住一角的捲動內容不
// 誤報，真的太小的照樣報。

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';

import 'layout_dump.dart';

Future<List<String>> _small(WidgetTester tester) async => [
  for (final fault in await layoutFaults(tester))
    if (fault.problem == '按鈕太小') fault.what,
];

void _phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(360, 640);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

class _OtherRecognizer extends OneSequenceGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {}

  @override
  void handleEvent(PointerEvent event) {}

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'other';
}

/// 捲動內容裡 34 見方的按鈕（畫面上 305 到 339），上緣 8 點被一條東西蓋住。
/// [slop] 是點擊範圍往外補多少；[floating] 時那條浮在清單上面，否則是清單內
/// 容自己的一部分。[cover] 換掉蓋住它的位置，[inRow] 時按鈕放在橫向清單裡。
Widget _covered({
  EdgeInsets slop = const EdgeInsets.all(5),
  bool floating = true,
  bool scrolls = true,
  bool inRow = false,
  Rect cover = const Rect.fromLTWH(0, 263, 360, 50),
  Rect? another,
  ScrollPhysics? physics,
}) {
  final button = HitSlop(
    inflate: slop,
    child: Semantics(
      container: true,
      button: true,
      label: '搜尋目錄',
      onTap: () {},
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: () {},
        child: const SizedBox.square(dimension: 34),
      ),
    ),
  );
  final bar = GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onTap: () {},
  );
  // 橫向清單比按鈕高：上下不靠清單自己的裁切放行。
  final row = SizedBox(
    height: inRow ? 100 : 44,
    child: inRow
        ? ListView(
            scrollDirection: Axis.horizontal,
            children: [Center(child: button)],
          )
        : Center(child: button),
  );
  return MaterialApp(
    home: Scaffold(
      body: Stack(
        children: [
          ListView(
            padding: EdgeInsets.zero,
            physics: physics,
            children: [
              const SizedBox(height: 300),
              Stack(
                children: [
                  row,
                  if (!floating)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      // 蓋到按鈕上緣往下 8。
                      height: inRow ? 41 : 13,
                      child: bar,
                    ),
                ],
              ),
              SizedBox(height: scrolls ? 1000 : 0),
            ],
          ),
          if (floating) Positioned.fromRect(rect: cover, child: bar),
          if (another != null) Positioned.fromRect(rect: another, child: bar),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('分頁列每個分頁由整條接手勢：不報太小，上下 44 都點得到', (tester) async {
    _phone(tester);
    final taps = <int>[];
    double? coverFrom;
    Widget app() => MaterialApp(
      home: Stack(
        children: [
          Scaffold(
            bottomNavigationBar: FloatingTabBar(
              items: const [
                FloatingTabItem(icon: Icons.book, label: '書架'),
                FloatingTabItem(icon: Icons.explore, label: '發現'),
              ],
              currentIndex: 0,
              onTap: taps.add,
            ),
          ),
          if (coverFrom case final top?)
            Positioned(
              left: 0,
              right: 0,
              top: top,
              bottom: 0,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTap: () {},
              ),
            ),
        ],
      ),
    );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final item = tester.getSemantics(find.bySemanticsLabel('發現')).rect;
    expect(item.height, lessThan(44), reason: '分頁自己的框比 44 矮');
    expect(await _small(tester), isEmpty);

    final centre = tester.getCenter(find.bySemanticsLabel('發現'));
    for (final dy in [-21.75, 21.75]) {
      await tester.tapAt(centre + Offset(0, dy));
      await tester.pumpAndSettle();
    }
    expect(taps, [1, 1]);

    // 下半截被別的東西蓋住、又不是捲一下就讓開的：照樣報。
    coverFrom = centre.dy + 8;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(await _small(tester), hasLength(2));
  });

  testWidgets('外層不是分頁列的自訂手勢時，裡面太小的按鈕照樣報', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: RawGestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            gestures: {
              _OtherRecognizer:
                  GestureRecognizerFactoryWithHandlers<_OtherRecognizer>(
                    _OtherRecognizer.new,
                    (_) {},
                  ),
            },
            child: SizedBox.square(
              dimension: 200,
              child: Center(
                child: Semantics(
                  button: true,
                  label: '小',
                  onTap: () {},
                  child: const ColoredBox(
                    color: Colors.red,
                    child: SizedBox.square(dimension: 30),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    expect(await _small(tester), hasLength(1));
  });

  testWidgets('浮動按鈕蓋住捲動內容裡按鈕的一角：點擊範圍有 44 就不報', (tester) async {
    _phone(tester);
    await tester.pumpWidget(_covered());
    expect(await _small(tester), isEmpty);
  });

  testWidgets('捲離一條又落到另一條底下時，再往前捲得開就不報', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      _covered(another: const Rect.fromLTWH(0, 200, 360, 50)),
    );
    expect(await _small(tester), isEmpty);
  });

  testWidgets('捲離一條浮動列又落到另一條底下、哪裡都露不全的照樣報', (tester) async {
    _phone(tester);
    Widget bar() => GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: () {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListView(
                padding: EdgeInsets.zero,
                children: [
                  const SizedBox(height: 1000),
                  SizedBox(
                    height: 44,
                    child: Center(
                      child: HitSlop.toMinSize(
                        const Size.square(44),
                        child: Semantics(
                          container: true,
                          button: true,
                          label: '夾在中間',
                          onTap: () {},
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            excludeFromSemantics: true,
                            onTap: () {},
                            child: const SizedBox.square(dimension: 34),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 捲到底時按鈕那一列在 516 到 560。
                  const SizedBox(height: 80),
                ],
              ),
              Positioned(left: 0, right: 0, top: 547, height: 43, child: bar()),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 40,
                child: bar(),
              ),
            ],
          ),
        ),
      ),
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(await _small(tester), hasLength(1));
  });

  testWidgets('被蓋住一角但自己就不足 44、捲不開或被清單內容搶走的照樣報', (tester) async {
    _phone(tester);
    for (final (reason, page) in [
      ('沒有補點擊範圍', _covered(slop: EdgeInsets.zero)),
      ('只往下補，實際 40', _covered(slop: const EdgeInsets.only(bottom: 6))),
      ('清單捲不動', _covered(scrolls: false)),
      ('清單不讓使用者捲', _covered(physics: const NeverScrollableScrollPhysics())),
      ('清單內容自己蓋住', _covered(floating: false)),
      ('橫向清單裡，被直向清單內容蓋住', _covered(floating: false, inRow: true)),
      ('從上到下的側邊條，捲不開', _covered(cover: const Rect.fromLTWH(0, 0, 176, 640))),
    ]) {
      await tester.pumpWidget(page);
      expect(await _small(tester), hasLength(1), reason: reason);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('捲到底仍被底部浮動列蓋住的照樣報', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ListView(
                padding: EdgeInsets.zero,
                children: [
                  const SizedBox(height: 1000),
                  SizedBox(
                    height: 44,
                    child: Center(
                      child: HitSlop.toMinSize(
                        const Size.square(44),
                        child: Semantics(
                          container: true,
                          button: true,
                          label: '最後一顆',
                          onTap: () {},
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            excludeFromSemantics: true,
                            onTap: () {},
                            child: const SizedBox.square(dimension: 34),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 13,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: () {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(await _small(tester), hasLength(1));
  });

  testWidgets('釘在上面、不跟著捲的頁首裡的按鈕被蓋住照樣報', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              CustomScrollView(
                slivers: [
                  PinnedHeaderSliver(
                    child: SizedBox(
                      height: 100,
                      child: Center(
                        child: HitSlop.toMinSize(
                          const Size.square(44),
                          child: Semantics(
                            container: true,
                            button: true,
                            label: '頁首按鈕',
                            onTap: () {},
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              excludeFromSemantics: true,
                              onTap: () {},
                              child: const SizedBox.square(dimension: 34),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 2000)),
                ],
              ),
              Positioned(
                left: 0,
                right: 0,
                // 蓋到按鈕下緣往上 8。
                top: 59,
                height: 40,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  onTap: () {},
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(200);
    await tester.pumpAndSettle();
    expect(await _small(tester), hasLength(1));
  });

  testWidgets('共用一個偵測的分段，左右走到隔壁段不算自己的', (tester) async {
    _phone(tester);
    final picked = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 256,
              height: 44,
              child: Center(
                // 上下補到 44，只剩左右不夠。
                child: HitSlop(
                  inflate: const EdgeInsets.symmetric(vertical: 6),
                  child: GlassSegmented<int>(
                    segments: [
                      for (var i = 0; i < 6; i++) GlassSegment(i, '第$i'),
                    ],
                    selected: 0,
                    onChanged: picked.add,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 每段 42 寬：六段都報；中心往右 21.75 點到的是下一段。
    expect(await _small(tester), hasLength(6));
    await tester.tapAt(
      tester.getCenter(find.text('第2')) + const Offset(21.75, 0),
    );
    expect(picked, [3]);
  });

  testWidgets('分頁列太窄的分頁照樣報', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          bottomNavigationBar: FloatingTabBar(
            items: [
              for (var i = 0; i < 9; i++)
                const FloatingTabItem(icon: Icons.book, label: '頁'),
            ],
            currentIndex: 0,
            onTap: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(await _small(tester), isNotEmpty);
  });
}
