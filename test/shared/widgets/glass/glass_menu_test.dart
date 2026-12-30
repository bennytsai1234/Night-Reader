import 'dart:ui' show CheckedState;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';

import '../../../support/opener.dart';

void main() {
  testWidgets('labels stay put whether a toggle item is on or off', (
    tester,
  ) async {
    Future<double> labelLeft({required bool on}) async {
      await pumpOpener(
        tester,
        (context) => showGlassMenu<String>(
          context: context,
          anchor: const Rect.fromLTWH(20, 20, 40, 40),
          entries: [
            const GlassMenuItem(value: '檢查更新', label: '檢查更新'),
            GlassMenuItem(value: '自動', label: '自動檢查更新', checked: on),
          ],
        ),
        label: '開',
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
      );
      await tester.tap(find.text('開'));
      await tester.pumpAndSettle();
      final left = tester.getTopLeft(find.text('檢查更新')).dx;
      await tester.tapAt(const Offset(5, 590));
      await tester.pumpAndSettle();
      return left;
    }

    expect(await labelLeft(on: false), await labelLeft(on: true));
  });

  // 60Hz、每格都慢一倍的手機，與忙到一格隔 50、120 毫秒時。
  for (final (scale, frame, count, up) in const [
    (1.0, Duration(microseconds: 16667), 10, false),
    (1.0, Duration(microseconds: 16667), 10, true),
    (1.3, Duration(microseconds: 16667), 10, false),
    (2.0, Duration(microseconds: 16667), 10, false),
    (2.0, Duration(microseconds: 16667), 10, true),
    (1.0, Duration(microseconds: 33333), 10, false),
    (1.0, Duration(microseconds: 33333), 30, false),
    (1.0, Duration(microseconds: 33333), 30, true),
    (1.0, Duration(milliseconds: 50), 60, false),
    (1.0, Duration(milliseconds: 120), 60, false),
    (1.0, Duration(milliseconds: 120), 60, true),
  ]) {
    testWidgets('選單往${up ? '上' : '下'}打開：第一格一項都不建，其餘三格內補完，露出來的'
        '都建好了；選單的大小從頭到尾不變（$count 項、字級 $scale、一格 '
        '${frame.inMilliseconds} 毫秒）', (tester) async {
      tester.view.physicalSize = const Size(400, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpOpener(
        tester,
        (context) => showGlassMenu<int>(
          context: context,
          anchor: Rect.fromLTWH(20, up ? 780 : 20, 40, 40),
          entries: [
            for (var i = 0; i < 9; i++) ...[
              if (i == 4) const GlassMenuDivider(),
              GlassMenuItem(
                value: i,
                label: '項目$i',
                subtitle: i == 5 ? '說明' : null,
                icon: i.isEven ? Icons.info_outline : null,
              ),
            ],
            const GlassMenuItem(value: 9, label: '長長的項目名稱會折成兩行才放得下'),
            for (var i = 10; i < count; i++)
              GlassMenuItem(value: i, label: '項目$i'),
          ],
        ),
        label: '開',
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
      );
      await tester.tap(find.text('開'));
      final list = find.byType(ListView);
      final item = find.textContaining('項目', skipOffstage: false);
      final counts = <int>[];
      final sizes = <Size>[];
      for (var i = 0; i < 40; i++) {
        await tester.pump(i == 0 ? Duration.zero : frame);
        counts.add(item.evaluate().length);
        sizes.add(tester.getSize(list));
        // 展開的裁切框裡，每一段高度都有建好的項目或分隔。
        final clip = tester.renderObject<RenderClipRRect>(
          find.ancestor(of: list, matching: find.byType(ClipRRect)).last,
        );
        final open = clip.clipper!.getApproximateClipRect(clip.size);
        final waiting = find.descendant(
          of: list,
          matching: find.byType(LaterRow, skipOffstage: false),
          skipOffstage: false,
        );
        for (final row in waiting.evaluate()) {
          final built = find
              .descendant(
                of: find.byWidget(row.widget, skipOffstage: false),
                matching: find.byType(PressInk, skipOffstage: false),
                skipOffstage: false,
              )
              .evaluate()
              .isNotEmpty;
          if (built) continue;
          final box = row.renderObject! as RenderBox;
          final place = box.localToGlobal(Offset.zero, ancestor: clip);
          expect(
            !open.isEmpty && (place & box.size).overlaps(open),
            isFalse,
            reason: '第 $i 格露出空列',
          );
        }
      }
      expect(sizes.toSet(), hasLength(1));
      if (scale == 1) {
        expect(counts.first, 0);
        if (count == 10) {
          expect(counts[1], inInclusiveRange(4, 7));
          expect(counts[3], counts.last);
        }
      }
      expect(counts[4], counts.last);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('關閉動畫時選單一次建完', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpOpener(
      tester,
      (context) => showGlassMenu<int>(
        context: context,
        anchor: const Rect.fromLTWH(20, 20, 40, 40),
        entries: [
          for (var i = 0; i < 9; i++) GlassMenuItem(value: i, label: '項目$i'),
        ],
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pump();
    expect(find.textContaining('項目', skipOffstage: false), findsNWidgets(9));
  });

  // Android 上任何無障礙服務讀過一次畫面，accessibleNavigation 就一直是真。
  testWidgets('開著無障礙服務時選單照樣分格建，建完讀屏拿得到每一項', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(accessibleNavigation: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final semantics = tester.ensureSemantics();
    await pumpOpener(
      tester,
      (context) => showGlassMenu<int>(
        context: context,
        anchor: const Rect.fromLTWH(20, 20, 40, 40),
        entries: [
          for (var i = 0; i < 9; i++) GlassMenuItem(value: i, label: '項目$i'),
        ],
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pump();
    final item = find.textContaining('項目', skipOffstage: false);
    expect(item, findsNothing);
    await tester.pump();
    expect(item, findsNWidgets(3));
    await tester.pump();
    expect(item, findsNWidgets(6));
    await tester.pumpAndSettle();
    for (var i = 0; i < 9; i++) {
      expect(find.semantics.byLabel('項目$i'), findsOne);
    }
    semantics.dispose();
  });

  testWidgets('長選單先補完看得到的項目，畫面外預留的最後才建', (tester) async {
    await pumpOpener(
      tester,
      (context) => showGlassMenu<int>(
        context: context,
        anchor: const Rect.fromLTWH(20, 20, 40, 40),
        entries: [
          for (var i = 0; i < 120; i++) GlassMenuItem(value: i, label: '模型$i'),
        ],
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pump();
    final list = find.byType(ListView);
    final rows = find.byType(LaterRow, skipOffstage: false);
    final built = find.textContaining('模型', skipOffstage: false);
    final bottom = tester.getBottomLeft(list).dy;
    final shown = rows.evaluate().length;
    expect(built, findsNothing);
    for (final row in rows.evaluate()) {
      final box = row.renderObject! as RenderBox;
      expect(box.localToGlobal(Offset.zero).dy, lessThan(bottom));
    }
    for (var i = 0; i < 3; i++) {
      await tester.pump();
      expect(rows, findsNWidgets(shown), reason: '看得到的還沒補完');
    }
    expect(built, findsNWidgets(shown));
    await tester.pump();
    expect(rows.evaluate().length, greaterThan(shown));
    expect(built, findsNWidgets(rows.evaluate().length));

    await tester.pumpAndSettle();
    expect(tester.getBottomLeft(list).dy, bottom, reason: '選單的大小不變');
    await tester.scrollUntilVisible(find.text('模型119'), 300);
    await tester.pump();
    expect(find.text('模型119').hitTestable(), findsOneWidget);
  });

  testWidgets('項目多到一定要捲的選單，打開那一格不建那一側放不下的項目', (tester) async {
    await pumpOpener(
      tester,
      (context) => showGlassMenu<int>(
        context: context,
        anchor: const Rect.fromLTWH(20, 250, 40, 40),
        entries: [
          for (var i = 0; i < 120; i++) GlassMenuItem(value: i, label: '模型$i'),
        ],
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    var built = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is LaterRow) built++;
    };
    await tester.pump();
    debugOnRebuildDirtyWidget = previous;
    final rows = find.byType(LaterRow, skipOffstage: false).evaluate().length;
    expect(rows, greaterThan(3));
    expect(built, rows, reason: '建了又丟掉的項目');
  });

  testWidgets('a toggle reads as a checkbox and a plain action as a button', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pumpOpener(
      tester,
      (context) => showGlassMenu<String>(
        context: context,
        anchor: const Rect.fromLTWH(20, 20, 40, 40),
        entries: const [
          GlassMenuItem(value: '網格', label: '網格', checked: true),
          GlassMenuItem(value: '列表', label: '列表', checked: false),
          GlassMenuItem(
            value: '統一封面',
            label: '統一封面',
            checked: true,
            toggle: true,
          ),
          GlassMenuItem(value: '選取', label: '選取'),
        ],
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();

    bool exclusive(String label) => tester
        .getSemantics(find.bySemanticsLabel(label))
        .flagsCollection
        .isInMutuallyExclusiveGroup;
    expect(exclusive('網格'), isTrue);
    expect(exclusive('列表'), isTrue);
    expect(exclusive('統一封面'), isFalse, reason: '可以和別項同時勾');
    final action = tester
        .getSemantics(find.bySemanticsLabel('選取'))
        .flagsCollection;
    expect(action.isInMutuallyExclusiveGroup, isFalse, reason: '一般動作照按鈕念');
    expect(action.isChecked, CheckedState.none);
    semantics.dispose();
  });

  testWidgets('a tall preview in landscape leaves every menu item reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 360);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? picked;

    await pumpOpener(
      tester,
      (context) async {
        picked = await showContextPreviewMenu<String>(
          context: context,
          sourceRect: const Rect.fromLTWH(40, 40, 100, 140),
          preview: const ColoredBox(color: Colors.brown),
          entries: [
            for (var i = 0; i < 6; i++)
              GlassMenuItem(value: '項目$i', label: '項目$i'),
            const GlassMenuDivider(),
            const GlassMenuItem(value: '移出書架', label: '移出書架'),
          ],
        );
      },
      label: '長按',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('長按'));
    await tester.pumpAndSettle();

    // 最後一項原本畫在螢幕外；現在選單可捲動，捲到後點得到。
    await tester.drag(find.byType(ListView).last, const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.text('移出書架')).bottom, lessThanOrEqualTo(360));
    await tester.tap(find.text('移出書架'));
    await tester.pumpAndSettle();
    expect(picked, '移出書架');
  });

  testWidgets('字放大後選單比估的高：選單不超出畫面，最後一項捲得到', (tester) async {
    tester.view.physicalSize = const Size(900, 430);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? picked;
    var anchor = const Rect.fromLTWH(840, 31, 44, 44);
    const labels = [
      '檢查更新',
      '自動檢查更新',
      '下載音訊',
      '換封面',
      '匯出全書',
      '編輯資訊',
      '清除已下載的正文',
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(2),
            padding: const EdgeInsets.only(top: 24),
          ),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                picked = await showGlassMenu<String>(
                  context: context,
                  anchor: anchor,
                  entries: [
                    for (final label in labels)
                      GlassMenuItem(
                        value: label,
                        label: label,
                        icon: Icons.refresh_rounded,
                        checked: label == '自動檢查更新' ? true : null,
                      ),
                  ],
                );
              },
              child: const Text('開'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();

    final list = find.byType(ListView).last;
    expect(tester.getRect(list).bottom, lessThanOrEqualTo(430));
    await tester.drag(list, const Offset(0, -400));
    await tester.pumpAndSettle();
    final last = find.text(labels.last).last;
    expect(tester.getRect(last).bottom, lessThanOrEqualTo(430));
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(picked, labels.last);

    // 開在錨點上方：往上長，不壓到錨點。
    anchor = const Rect.fromLTWH(840, 370, 44, 44);
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    final above = tester.getRect(find.byType(ListView).last);
    expect(above.top, greaterThanOrEqualTo(24));
    expect(above.bottom, lessThanOrEqualTo(370));
  });

  testWidgets('預覽只有字、沒有自己包底：照頁面的預設樣式，不是紅字黃底線', (tester) async {
    final theme = buildAppTheme(AppStyle.paper, Brightness.light);
    await pumpOpener(
      tester,
      (context) => showContextPreviewMenu<String>(
        context: context,
        sourceRect: const Rect.fromLTWH(40, 200, 100, 140),
        preview: const Text('預覽的字'),
        entries: const [GlassMenuItem(value: '刪除', label: '刪除')],
      ),
      label: '長按',
      theme: theme,
    );
    await tester.tap(find.text('長按'));
    await tester.pumpAndSettle();
    final style = tester
        .widget<RichText>(
          find.descendant(
            of: find.text('預覽的字'),
            matching: find.byType(RichText),
          ),
        )
        .text
        .style!;
    expect(style.color, theme.textTheme.bodyMedium!.color);
    expect(style.decoration, isNot(TextDecoration.underline));
  });

  testWidgets('the lifted preview shadow grows and shrinks with the lift', (
    tester,
  ) async {
    await pumpOpener(
      tester,
      (context) => showContextPreviewMenu<String>(
        context: context,
        sourceRect: const Rect.fromLTWH(40, 200, 100, 140),
        preview: const ColoredBox(color: Colors.brown),
        entries: const [GlassMenuItem(value: '刪除', label: '刪除')],
      ),
      label: '長按',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    BoxShadow shadow() {
      final box = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byWidgetPredicate(
                (w) => w is ColoredBox && w.color == Colors.brown,
              ),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      return (box.decoration as BoxDecoration).boxShadow!.single;
    }

    await tester.tap(find.text('長按'));
    await tester.pump();
    // 第一幀還沒浮起：沒有陰影。
    expect(shadow().color.a, 0);
    expect(shadow().blurRadius, 0);

    await tester.pump(const Duration(milliseconds: 60));
    final mid = shadow();
    expect(mid.blurRadius, inExclusiveRange(0, 30));
    expect(mid.offset.dy, inExclusiveRange(0, 10));

    await tester.pumpAndSettle();
    final rest = shadow();
    expect(rest.blurRadius, 30);
    expect(rest.offset, const Offset(0, 10));
    final full = rest.color.a;
    expect(full, greaterThan(0));

    // 收起時陰影跟著退，最後一幀之前已經很淡，不會在結束那一刻才消失。
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(shadow().color.a, inExclusiveRange(0, full));
    // 收起的最後 5ms。
    await tester.pump(
      AppMotion.glassMenuExit - const Duration(milliseconds: 85),
    );
    expect(shadow().color.a, lessThan(full * 0.1));
    await tester.pumpAndSettle();
    expect(find.text('刪除'), findsNothing);
  });

  testWidgets('the lifted preview keeps its size on whole device pixels', (
    tester,
  ) async {
    const ratio = 2.625;
    tester.view.devicePixelRatio = ratio;
    tester.view.physicalSize = const Size(393, 852) * ratio;
    addTearDown(tester.view.reset);
    // 靠近畫面底部：預覽要往上推才放得下選單，途中位置一直在變。
    const source = Rect.fromLTWH(40.3, 700.7, 100, 140);
    await pumpOpener(
      tester,
      (context) => showContextPreviewMenu<String>(
        context: context,
        sourceRect: source,
        preview: const Text('預覽'),
        entries: const [GlassMenuItem(value: '刪除', label: '刪除')],
      ),
      label: '長按',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    // 預覽不縮放（字不必每一幀重建），位置落在整數個實體像素上；
    // getRect 經過所有的變形，量到的是畫面上的大小。回傳這一幀的上緣。
    double expectOnPixels() {
      final rect = tester.getRect(find.text('預覽'));
      expect(rect.width, moreOrLessEquals(source.width));
      expect(rect.height, moreOrLessEquals(source.height));
      for (final v in [rect.left, rect.top]) {
        expect(v * ratio, moreOrLessEquals((v * ratio).roundToDouble()));
      }
      return rect.top;
    }

    await tester.tap(find.text('長按'));
    await tester.pump();
    final tops = <double>{};
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      tops.add(expectOnPixels());
    }
    expect(tops.length, greaterThan(2), reason: '途中預覽要真的在移動');
    await tester.pumpAndSettle();

    // 收起時沿原路退回，途中一樣不縮放、對齊像素。
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    final back = <double>{};
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 30));
      back.add(expectOnPixels());
    }
    expect(back.length, greaterThan(2));
    await tester.pumpAndSettle();
  });

  for (final onRight in [true, false]) {
    testWidgets('底部工具列裡的選單往上開：和工具列隔一段，'
        '${onRight ? '右' : '左'}緣切齊工具列', (tester) async {
      tester.view
        ..physicalSize = const Size(393, 852)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      Widget menu(Widget? child) => GlassMenuButton<int>(
        entriesBuilder: (_) => const [
          GlassMenuItem(value: 1, label: '匯出'),
          GlassMenuItem(value: 2, label: '分享'),
        ],
        onSelected: (_) {},
        child: child,
      );
      final dots = menu(
        const SizedBox.square(
          dimension: AppGlass.buttonSize,
          child: Icon(Icons.more_horiz_rounded),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppGrouped.margin,
                  ),
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: menu(null),
                  ),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.all(AppGrouped.margin),
                  child: FloatingGlassToolbar(
                    height: 56,
                    child: Row(
                      children: [
                        if (!onRight) dots,
                        const Spacer(),
                        if (onRight) dots,
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      Rect menuRect() => tester.getRect(find.byType(ListView));

      final header = tester.getRect(find.byType(GlassIconButton));
      await tester.tap(find.byType(GlassIconButton));
      await tester.pumpAndSettle();
      final down = menuRect();
      expect(down.right, header.right);
      await tester.tapAt(const Offset(4, 400));
      await tester.pumpAndSettle();

      final bar = tester.getRect(
        find.descendant(
          of: find.byType(FloatingGlassToolbar),
          matching: find.byType(GlassSurface),
        ),
      );
      await tester.tap(
        find.descendant(
          of: find.byType(FloatingGlassToolbar),
          matching: find.byIcon(Icons.more_horiz_rounded),
        ),
      );
      await tester.pumpAndSettle();
      final up = menuRect();
      expect(bar.top - up.bottom, down.top - header.bottom);
      if (onRight) {
        expect(up.right, bar.right);
      } else {
        expect(up.left, bar.left);
      }
    });
  }

  for (final (:name, :scale, :count, :anchorTop) in [
    (name: '往上開', scale: 1.0, count: 12, anchorTop: 380.0),
    (name: '往下開', scale: 1.0, count: 12, anchorTop: 240.0),
    (name: '往上開、字放大到標籤換行', scale: 2.0, count: 5, anchorTop: 380.0),
  ]) {
    testWidgets('上下都放不下、整張放得進螢幕時，移開錨點一次看得完：$name', (tester) async {
      const safeTop = 40.0;
      const safeBottom = 20.0;
      tester.view
        ..physicalSize = const Size(393, 660)
        ..devicePixelRatio = 1
        ..padding = const FakeViewPadding(top: safeTop, bottom: safeBottom);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showGlassMenu<int>(
                context: context,
                anchor: Rect.fromLTWH(16, anchorTop, 361, 48),
                entries: [
                  for (var i = 0; i < count; i++)
                    GlassMenuItem(
                      value: i,
                      label: scale > 1 ? '會換成兩行的長標籤$i' : '項目$i',
                    ),
                ],
              ),
              child: const Text('開'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('開'));
      await tester.pumpAndSettle();
      final menu = tester.getRect(find.byType(ListView));
      // 真的走到「錨點那一側放不下」。
      expect(menu.height, greaterThan(anchorTop - safeTop));
      expect(menu.top, greaterThanOrEqualTo(safeTop + AppGrouped.margin));
      expect(
        menu.bottom,
        lessThanOrEqualTo(660 - safeBottom - AppGrouped.margin),
      );
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(scroll.position.maxScrollExtent, 0, reason: '不用捲就看得完');
    });
  }

  testWidgets('比整個螢幕還高的選單留在錨點那一側，捲得到最後一項', (tester) async {
    tester.view
      ..physicalSize = const Size(700, 360)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showGlassMenu<int>(
              context: context,
              anchor: const Rect.fromLTWH(600, 290, 44, 44),
              entries: [
                for (var i = 0; i < 9; i++)
                  GlassMenuItem(value: i, label: '項目$i'),
              ],
            ),
            child: const Text('開'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    expect(tester.getRect(list).top, AppGrouped.margin);
    expect(tester.getRect(list).bottom, 290 - AppSpacing.sm);
    // 快滑放手後照慣性繼續捲，不會一放就停。
    await tester.fling(list, const Offset(0, -100), 1500);
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    expect(position.pixels, position.maxScrollExtent);

    // 開著時螢幕變高（旋轉），放得下就全部露出。
    tester.view.physicalSize = const Size(700, 460);
    await tester.pumpAndSettle();
    expect(position.maxScrollExtent, 0);
    expect(find.text('項目8').hitTestable(), findsOneWidget);
  });
}
