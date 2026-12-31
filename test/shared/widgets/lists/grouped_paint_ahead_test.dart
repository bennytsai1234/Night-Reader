import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

import '../../../support/opener.dart';

/// 一格畫面：像素、要整塊混色的圖層有幾張，與全部圖層有幾張。
typedef _Shot = ({Uint8List pixels, int blended, int layers});

/// [GroupedListView.paintsRowsAhead]：每一列建好就在骨架底下先畫，讀者看到的、
/// 點得到的、讀屏念得到的都和換場才畫一樣。
void main() {
  /// 推入一頁分組清單，停在進場的第一格。
  Future<void> open(
    WidgetTester tester, {
    required bool ahead,
    int rows = 12,
    Brightness brightness = Brightness.light,
    VoidCallback? onTap,
  }) async {
    await pumpOpener(
      tester,
      (context) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: GroupedListView(
              paintsRowsAhead: ahead,
              children: [
                for (final part in ['上', '下'])
                  GroupedSection(
                    header: '$part半',
                    children: [
                      for (var i = 0; i < rows ~/ 2; i++)
                        GroupedRow(title: '$part$i', onTap: onTap),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
      label: '開啟',
      theme: buildAppTheme(AppStyle.paper, brightness),
    );
    await tester.tap(find.text('開啟'));
    await tester.pump();
  }

  bool covered(WidgetTester tester) =>
      find.byType(GroupedListSkeleton).evaluate().isNotEmpty;

  Future<_Shot> shoot(WidgetTester tester) async {
    final view = tester.binding.renderViews.first;
    final layer = view.debugLayer! as OffsetLayer;
    var blended = 0;
    var layers = 0;
    void count(Layer? at) {
      for (; at != null; at = at.nextSibling) {
        layers++;
        // 完全不透明的透明度圖層直接畫，不必整塊混色。
        if (at is OpacityLayer && at.alpha != 255 ||
            at is ShaderMaskLayer ||
            at is BackdropFilterLayer) {
          blended++;
        }
        if (at is ContainerLayer) count(at.firstChild);
      }
    }

    count(layer);
    final pixels = (await tester.runAsync(() async {
      final image = await layer.toImage(view.paintBounds);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    }))!;
    return (pixels: pixels, blended: blended, layers: layers);
  }

  for (final (name, brightness, still) in [
    ('淺色', Brightness.light, false),
    ('深色', Brightness.dark, false),
    ('系統關閉動畫', Brightness.light, true),
  ]) {
    testWidgets('$name：從推入到換場播完，每一格和換場才畫逐像素相同，沒有多出要整塊混色的圖層', (tester) async {
      if (still) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Future<List<_Shot>> record({required bool ahead}) async {
        await open(tester, ahead: ahead, brightness: brightness);
        final shots = <_Shot>[];
        for (var i = 0; i < 100; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          shots.add(await shoot(tester));
        }
        expect(covered(tester), isFalse, reason: '換場播完了');
        await tester.pumpWidget(const SizedBox.shrink());
        return shots;
      }

      final before = await record(ahead: false);
      final after = await record(ahead: true);
      for (final (i, shot) in after.indexed) {
        expect(
          listEquals(shot.pixels, before[i].pixels),
          isTrue,
          reason: '第 $i 格的畫面',
        );
        expect(shot.blended, before[i].blended, reason: '第 $i 格要混色的圖層');
      }
      // 每一列各自一層，換場後也留著：最多多出定位與繪圖各一張，不混色。
      final added = after.last.layers - before.last.layers;
      expect(added, inInclusiveRange(1, 12 * 2));
    });
  }

  testWidgets('骨架還蓋著時，先畫的列點不到、讀屏也念不到', (tester) async {
    final semantics = tester.ensureSemantics();
    var tapped = 0;
    await open(tester, ahead: true, onTap: () => tapped++);
    var checked = 0;
    for (var i = 0; i < 70; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final row = find.text('上1');
      if (row.evaluate().isEmpty) continue;
      final paragraph = tester.renderObject<RenderBox>(
        find.descendant(of: row, matching: find.byType(RichText)),
      );
      // 換場一開始，露出來的地方就照舊點得到。
      if (find.bySemanticsLabel(RegExp('上1')).evaluate().isNotEmpty) break;
      if (paragraph.debugNeedsPaint) continue;
      await tester.tapAt(tester.getCenter(row));
      checked++;
    }
    expect(checked, greaterThan(5));
    expect(tapped, 0);
    await tester.pumpAndSettle();
    await tester.tap(find.text('上1'));
    expect(tapped, 1);
    semantics.dispose();
  });

  testWidgets('列很多、骨架開始呼吸了還沒建完：每一格只畫新建好的那一列', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(400, 4000);
    addTearDown(tester.view.reset);
    await open(tester, ahead: true, rows: 60);
    final painted = <RenderObject, int>{};
    final perFrame = <int>[];
    debugOnProfilePaint = (object) {
      if (object is RenderParagraph &&
          RegExp(r'^[上下]\d+$').hasMatch(object.text.toPlainText())) {
        painted[object] = (painted[object] ?? 0) + 1;
        perFrame.last++;
      }
    };
    try {
      for (var i = 0; i < 180 && (i < 10 || covered(tester)); i++) {
        perFrame.add(0);
        await tester.pump(const Duration(milliseconds: 16));
      }
    } finally {
      debugOnProfilePaint = null;
    }
    expect(covered(tester), isFalse);
    expect(painted.length, greaterThanOrEqualTo(60));
    expect(painted.values, everyElement(1), reason: '畫過的不重畫');
    expect(perFrame, everyElement(lessThanOrEqualTo(1)));
    await tester.pumpAndSettle();
  });

  testWidgets('建到一半返回，不出錯、不留計時器', (tester) async {
    await open(tester, ahead: true, rows: 40);
    while (find.text('上0').evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    Navigator.of(tester.element(find.text('上0'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('開啟'), findsOneWidget);
    expect(find.byType(GroupedListView), findsNothing);
  });
}
