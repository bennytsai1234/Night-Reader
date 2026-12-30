// 「按鈕太小」的量法：由外層接手勢的分頁列、被浮動按鈕蓋住一角的捲動內容不
// 誤報，真的太小的照樣報。

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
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
/// [slop] 時點擊範圍補到 44；[floating] 時那條浮在清單上面，否則是清單內容
/// 自己的一部分。
Widget _covered({bool slop = true, bool floating = true, bool scrolls = true}) {
  final button = Semantics(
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
  );
  final cover = GestureDetector(
    behavior: HitTestBehavior.opaque,
    excludeFromSemantics: true,
    onTap: () {},
  );
  final row = SizedBox(
    height: 44,
    child: Center(
      child: slop
          ? HitSlop.toMinSize(const Size.square(44), child: button)
          : button,
    ),
  );
  return MaterialApp(
    home: Scaffold(
      body: Stack(
        children: [
          ListView(
            padding: EdgeInsets.zero,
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
                      height: 13,
                      child: cover,
                    ),
                ],
              ),
              SizedBox(height: scrolls ? 1000 : 0),
            ],
          ),
          if (floating)
            Positioned(left: 0, right: 0, top: 263, height: 50, child: cover),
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

  testWidgets('被蓋住一角但自己就不足 44、捲不開或被清單內容搶走的照樣報', (tester) async {
    _phone(tester);
    for (final (reason, page) in [
      ('沒有補點擊範圍', _covered(slop: false)),
      ('清單捲不動', _covered(scrolls: false)),
      ('清單內容自己蓋住', _covered(floating: false)),
    ]) {
      await tester.pumpWidget(page);
      expect(await _small(tester), hasLength(1), reason: reason);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}
