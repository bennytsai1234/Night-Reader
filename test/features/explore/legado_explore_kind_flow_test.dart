import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/explore/widgets/legado_explore_kind_flow.dart';

/// 自己有固定寬高的鈕，記下被排了幾次。
class _Probe extends LeafRenderObjectWidget {
  const _Probe(this.layouts, this.index);

  final List<int> layouts;
  final int index;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderProbe(layouts, index);
}

class _RenderProbe extends RenderBox {
  _RenderProbe(this.layouts, this.index);

  final List<int> layouts;
  final int index;

  @override
  void performLayout() {
    layouts[index]++;
    size = constraints.constrain(const Size(60, 30));
  }
}

void main() {
  /// 在 300 寬的空間裡排 [styles] 那麼多顆 60×30 的鈕，回傳每顆被排的次數。
  /// 同一個測試裡再呼叫是頁面重建：鈕是原來那幾顆，次數接著算。
  final layouts = <int>[];
  setUp(layouts.clear);

  Future<List<int>> pumpFlow(
    WidgetTester tester,
    List<FlexChildStyle> styles,
  ) async {
    if (layouts.isEmpty) layouts.addAll(List.filled(styles.length, 0));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            child: LegadoExploreKindFlow(
              styles: styles,
              children: [
                for (var i = 0; i < styles.length; i++) _Probe(layouts, i),
              ],
            ),
          ),
        ),
      ),
    );
    return layouts;
  }

  Rect rectOf(WidgetTester tester, int index) =>
      tester.getRect(find.byType(_Probe).at(index));

  testWidgets('沒指定寬度的鈕量寬度時排的那一次就是結果，不再排第二次', (tester) async {
    final layouts = await pumpFlow(
      tester,
      List.filled(10, FlexChildStyle.defaultStyle),
    );

    expect(layouts, List.filled(10, 1));
    // 一列放四顆（60×4 加三個 8 的間距），第五顆換到下一列。
    expect(rectOf(tester, 0), const Rect.fromLTWH(0, 0, 60, 30));
    expect(rectOf(tester, 3), const Rect.fromLTWH(204, 0, 60, 30));
    expect(rectOf(tester, 4), const Rect.fromLTWH(0, 38, 60, 30));
    expect(rectOf(tester, 9), const Rect.fromLTWH(68, 76, 60, 30));
    expect(
      tester.getSize(find.byType(LegadoExploreKindFlow)),
      const Size(300, 106),
    );
  });

  testWidgets('會長寬的鈕照分到的寬度再排一次，同一列不長寬的不重排', (tester) async {
    final layouts = await pumpFlow(tester, const [
      FlexChildStyle(layoutFlexGrow: 1),
      FlexChildStyle.defaultStyle,
    ]);

    expect(layouts, [2, 1]);
    expect(rectOf(tester, 0), const Rect.fromLTWH(0, 0, 232, 30));
    expect(rectOf(tester, 1), const Rect.fromLTWH(240, 0, 60, 30));
  });

  testWidgets('頁面重建給了內容一樣的排法，鈕不重排', (tester) async {
    List<FlexChildStyle> styles() => [
      const FlexChildStyle(layoutFlexGrow: 1),
      FlexChildStyle.defaultStyle,
    ];
    await pumpFlow(tester, styles());
    final layouts = await pumpFlow(tester, styles());

    expect(layouts, [2, 1]);
  });

  testWidgets('排法換了就照新的重排', (tester) async {
    await pumpFlow(tester, const [
      FlexChildStyle(layoutFlexGrow: 1),
      FlexChildStyle.defaultStyle,
    ]);
    final layouts = await pumpFlow(tester, const [
      FlexChildStyle.defaultStyle,
      FlexChildStyle(layoutFlexGrow: 1),
    ]);

    // 第一顆改回自己的寬度，多排一次；第二顆量寬度時和上次一樣不用排，
    // 只照分到的寬度多排一次。
    expect(layouts, [3, 2]);
    expect(rectOf(tester, 0), const Rect.fromLTWH(0, 0, 60, 30));
    expect(rectOf(tester, 1), const Rect.fromLTWH(68, 0, 232, 30));
  });

  testWidgets('寬度照比例給的鈕不量寬度，只照那個寬度排一次', (tester) async {
    final layouts = await pumpFlow(tester, const [
      FlexChildStyle(layoutFlexBasisPercent: 0.5),
      FlexChildStyle(layoutFlexBasisPercent: 0.5),
    ]);

    expect(layouts, [1, 1]);
    expect(rectOf(tester, 0), const Rect.fromLTWH(0, 0, 146, 30));
    expect(rectOf(tester, 1), const Rect.fromLTWH(154, 0, 146, 30));
  });
}
