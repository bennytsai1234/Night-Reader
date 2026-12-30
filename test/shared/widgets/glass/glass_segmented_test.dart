import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';

import '../../../support/haptics.dart';
import '../../../support/lens.dart';
import '../../../support/tap_reach.dart';

void main() {
  const segments = [
    GlassSegment(0, '不轉換'),
    GlassSegment(1, '簡轉繁'),
    GlassSegment(2, '繁轉簡', icon: Icons.translate),
  ];

  /// 受控用法：外層保存選取值，回傳每次 onChanged 的值。
  Future<List<int>> pump(
    WidgetTester tester, {
    int initial = 0,
    ValueChanged<int>? onReselected,
  }) async {
    final changes = <int>[];
    var selected = initial;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 300,
              child: StatefulBuilder(
                builder: (context, setState) => GlassSegmented<int>(
                  segments: segments,
                  selected: selected,
                  onChanged: (value) {
                    changes.add(value);
                    setState(() => selected = value);
                  },
                  onReselected: onReselected,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return changes;
  }

  SemanticsNode node(WidgetTester tester, String label) =>
      tester.getSemantics(find.text(label));

  bool isSelected(WidgetTester tester, String label) =>
      isSemantics(isSelected: true).matches(node(tester, label), {});

  testWidgets('點擊分段回報新值並更新選取狀態', (tester) async {
    final handle = tester.ensureSemantics();
    final changes = await pump(tester);
    expect(isSelected(tester, '不轉換'), isTrue);

    await tester.tap(find.text('簡轉繁'));
    await tester.pumpAndSettle();

    expect(changes, [1]);
    expect(isSelected(tester, '簡轉繁'), isTrue);
    expect(isSelected(tester, '不轉換'), isFalse);
    handle.dispose();
  });

  testWidgets('點擊已選分段不重複回報', (tester) async {
    final changes = await pump(tester, initial: 1);
    await tester.tap(find.text('簡轉繁'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
  });

  testWidgets('點了目前那一段，有給 onReselected 時回報給它', (tester) async {
    final reselected = <int>[];
    final changes = await pump(
      tester,
      initial: 1,
      onReselected: reselected.add,
    );
    await tester.tap(find.text('簡轉繁'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(reselected, [1]);
  });

  testWidgets('從選取塊拖到最後一段，放開後選取該段', (tester) async {
    final changes = await pump(tester);
    final start = tester.getCenter(find.text('不轉換'));
    final end = tester.getCenter(find.text('繁轉簡'));
    await tester.dragFrom(start, end - start);
    await tester.pumpAndSettle();
    expect(changes, [2]);
  });

  testWidgets('從未選取的分段開始拖動不移動選取', (tester) async {
    final changes = await pump(tester);
    final start = tester.getCenter(find.text('簡轉繁'));
    await tester.dragFrom(start, const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
  });

  testWidgets('按住選取塊浮起、跟著手指走，放手滑到定位，和點過去的樣子相同', (tester) async {
    final changes = await pump(tester);
    Rect thumb() => lensRect(tester, find.byType(GlassSegmented<int>));
    final track = tester.getRect(find.byType(GlassSegmented<int>));
    final rest = thumb();
    await tester.tap(find.text('繁轉簡'));
    await tester.pumpAndSettle();
    final tapped = thumb();
    await tester.tap(find.text('不轉換'));
    await tester.pumpAndSettle();
    expect(thumb(), rest);
    changes.clear();

    final haptics = recordHaptics(tester);
    final start = tester.getCenter(find.text('不轉換'));
    final step = (tester.getCenter(find.text('繁轉簡')) - start) / 24;
    final finger = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 120));
    var before = rest.center.dx;
    for (var i = 1; i <= 24; i++) {
      await finger.moveTo(
        start + step * i.toDouble(),
        timeStamp: Duration(milliseconds: 16 * i),
      );
      await tester.pump(const Duration(milliseconds: 16));
      final now = thumb();
      expect(now.center.dx - before, inInclusiveRange(-1, 40));
      expect(now.left, greaterThanOrEqualTo(track.left + 0.99));
      expect(now.right, lessThanOrEqualTo(track.right - 0.99));
      expect(now.height, lessThanOrEqualTo(34.01));
      before = now.center.dx;
    }
    expect(thumb().height, greaterThan(rest.height + 0.5));
    expect(changes, isEmpty, reason: '放手才算選了');
    await finger.up(timeStamp: const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(changes, [2]);
    expect(haptics, hasLength(1));
    expect(thumb(), tapped);
  });

  testWidgets('點別段時選取塊也浮著滑過去，到了才落下', (tester) async {
    final changes = await pump(tester);
    Rect thumb() => lensRect(tester, find.byType(GlassSegmented<int>));
    final rest = thumb();
    final end = rest.center.dx + rest.width * 2;
    await tester.tap(find.text('繁轉簡'));
    var highest = 0.0;
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      if (end - thumb().center.dx > rest.width / 2) {
        highest = math.max(highest, thumb().height);
      }
    }
    expect(changes, [2]);
    expect(highest, greaterThan(rest.height + 0.5));
    expect(thumb().size, within(distance: 1e-6, from: rest.size));
    expect(thumb().center.dx, closeTo(end, 1));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('系統關閉動畫時選取塊直接到位、不浮起', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pump(tester);
    Rect thumb() => lensRect(tester, find.byType(GlassSegmented<int>));
    final rest = thumb();
    final finger = await tester.startGesture(
      tester.getCenter(find.text('不轉換')),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(thumb(), rest);
    await finger.up();
    await tester.tap(find.text('簡轉繁'));
    await tester.pump();
    expect(thumb().center.dx, closeTo(400, 0.01));
    expect(thumb().size, within(distance: 1e-6, from: rest.size));
  });

  testWidgets('選取值不在分段中時不選取任何分段，點擊仍可選取', (tester) async {
    final handle = tester.ensureSemantics();
    final changes = await pump(tester, initial: 7);
    for (final s in segments) {
      expect(isSelected(tester, s.label), isFalse);
    }
    await tester.tap(find.text('繁轉簡'));
    await tester.pumpAndSettle();
    expect(changes, [2]);
    expect(isSelected(tester, '繁轉簡'), isTrue);
    handle.dispose();
  });

  testWidgets('每個分段是可由無障礙點擊的按鈕', (tester) async {
    final handle = tester.ensureSemantics();
    final changes = await pump(tester);
    final semantics = node(tester, '繁轉簡');
    expect(semantics, isSemantics(isButton: true, hasTapAction: true));
    semantics.owner!.performAction(semantics.id, SemanticsAction.tap);
    await tester.pumpAndSettle();
    expect(changes, [2]);
    handle.dispose();
  });

  group('選取塊的顏色', () {
    Future<RenderCustomPaint> pumpTrack(
      WidgetTester tester,
      AppStyle style,
      Brightness brightness,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(style, brightness),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: GlassSegmented<int>(
                  segments: segments,
                  selected: 0,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return find
          .descendant(
            of: find.byType(GlassSegmented<int>),
            matching: find.byType(CustomPaint),
          )
          .evaluate()
          .map((e) => e.renderObject!)
          .whereType<RenderCustomPaint>()
          .firstWhere((r) => r.painter != null);
    }

    testWidgets('牛皮淺色是駝色，沒有陰影', (tester) async {
      final track = await pumpTrack(tester, AppStyle.kraft, Brightness.light);
      expect(
        track,
        paints
          ..rrect()
          ..rrect(color: const Color(0xFFDEBC8F)),
      );
      // 軌道一塊、選取塊一塊，沒有第三塊陰影。
      var rrects = 0;
      expect(
        track,
        paints..everything((method, arguments) {
          if (method == #drawRRect) rrects++;
          return true;
        }),
      );
      expect(rrects, 2);
    });

    testWidgets('其他風格的淺色是卡片色', (tester) async {
      final track = await pumpTrack(tester, AppStyle.paper, Brightness.light);
      final chrome = Theme.of(tester.element(find.byType(GlassSegmented<int>)))
          .extension<AppChrome>()!;
      expect(
        track,
        paints
          ..rrect()
          ..rrect(color: chrome.groupedSurface),
      );
    });
  });

  testWidgets('the track stays 36 tall but taps reach 44 tall', (tester) async {
    final changes = <int>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            // 上層要有地方收：一個剛好和軌道一樣高的框收不到多出來的那一圈。
            child: SizedBox(
              width: 300,
              height: 80,
              child: Center(
                child: GlassSegmented<int>(
                  segments: segments,
                  selected: 0,
                  onChanged: changes.add,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final finder = find.byType(GlassSegmented<int>);
    final track = tester.getRect(finder);
    expect(track.height, GlassSegmented.trackHeight);

    final far = reach(tester, track, finder, max: 12);
    expect(far.top, closeTo(4, 0.5));
    expect(far.bottom, closeTo(4, 0.5));
    expect(far.left, 0, reason: '左右不補，分段之間緊鄰');

    // 點在軌道上緣外 3dp，選到那個位置的分段。
    await tester.tapAt(track.topCenter + const Offset(0, -3));
    await tester.pumpAndSettle();
    expect(changes, [1]);
  });

  testWidgets('撐滿的分段放不下時整排一起縮，每一段的字都看得完、一樣大', (tester) async {
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const plain = [
      GlassSegment(0, '不轉換'),
      GlassSegment(1, '轉繁體'),
      GlassSegment(2, '簡'),
    ];
    for (final (width, scale, shrinks) in [
      (300.0, 1.0, false),
      (256.0, 2.0, true),
      (200.0, 2.0, true),
    ]) {
      final reason = '寬 $width、字級 $scale';
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: GlassSegmented<int>(
                  segments: plain,
                  selected: 0,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      final heights = <double>{};
      for (final (index, segment) in plain.indexed) {
        final text = find.text(segment.label);
        final box = tester.renderObject<RenderBox>(text);
        final shown = tester.getRect(text);
        final cell = (width - 4) / plain.length;
        final left =
            tester.getRect(find.byType(GlassSegmented<int>)).left +
            2 +
            cell * index;
        expect(
          box.size.width,
          greaterThanOrEqualTo(box.getMaxIntrinsicWidth(double.infinity) - 0.5),
          reason: '「${segment.label}」$reason',
        );
        expect(shown.left, greaterThanOrEqualTo(left), reason: reason);
        expect(shown.right, lessThanOrEqualTo(left + cell), reason: reason);
        heights.add((shown.height / box.size.height * 100).roundToDouble());
      }
      expect(heights, hasLength(1), reason: '每一段縮一樣多，$reason');
      expect(heights.single < 100, shrinks, reason: reason);
    }
  });
}
