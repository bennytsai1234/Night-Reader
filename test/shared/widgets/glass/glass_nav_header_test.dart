import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';

import '../../../support/glass_motion.dart';

void main() {
  Widget page(GlassNavHeader header, {bool disableAnimations = false}) {
    return MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(
          size: const Size(400, 800),
          padding: const EdgeInsets.only(top: 24),
          disableAnimations: disableAnimations,
        ),
        child: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: header,
          body: const SizedBox.expand(),
        ),
      ),
    );
  }

  testWidgets('the title stays a single centred title', (tester) async {
    await tester.pumpWidget(page(const GlassNavHeader(title: '書架')));

    expect(find.text('書架'), findsOneWidget);
    expect(
      tester.getCenter(find.text('書架')).dx,
      closeTo(tester.getCenter(find.byType(GlassNavHeader)).dx, 0.5),
    );
  });

  testWidgets('a header with nothing in its toolbar keeps only the status '
      'bar and the fade', (tester) async {
    await tester.pumpWidget(
      page(const GlassNavHeader(automaticallyImplyLeading: false)),
    );

    expect(
      tester.getSize(find.byType(GlassNavHeader)).height,
      24 + AppGlass.headerFadeHeight,
    );
  });

  testWidgets('the buttons sit as far below the status bar text as above the '
      'first content on a tall status bar', (tester) async {
    // Pixel 9：狀態列 54，字的下緣在 54 / 2 + 5 = 32。
    AppGlass.statusBarSlack = AppGlass.statusBarSlackOf(54);
    addTearDown(() => AppGlass.statusBarSlack = 0);
    late double contentTop;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.only(top: 54),
          ),
          child: Scaffold(
            extendBodyBehindAppBar: true,
            appBar: GlassNavHeader(
              title: '書架',
              leading: GlassIconButton(icon: Icons.sort, onPressed: () {}),
            ),
            body: Builder(
              builder: (context) {
                contentTop = MediaQuery.paddingOf(context).top;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    );

    final button = tester.getRect(find.byType(GlassIconButton));
    expect(button.top - 32, AppGlass.headerGap);
    expect(contentTop - button.bottom, AppGlass.headerGap);
  });

  testWidgets('a morphing slot without a button grows its glass from a point', (
    tester,
  ) async {
    GlassNavHeader header({required bool withButton}) => GlassNavHeader(
      title: '書源管理',
      morph: true,
      automaticallyImplyLeading: false,
      leading: withButton
          ? GlassTextButton(label: '全選', onPressed: () {})
          : null,
    );
    Size leading() => tester.getSize(find.byType(GlassMorph).first);

    await tester.pumpWidget(page(header(withButton: false)));
    expect(leading(), Size.zero, reason: '沒有按鈕時玻璃縮成一個點');

    await tester.pumpWidget(page(header(withButton: true)));
    await tester.pump(AppMotion.fade ~/ 2);
    final midway = leading();
    expect(midway.width, greaterThan(0));
    expect(midway.height, greaterThan(0));

    await tester.pumpAndSettle();
    final full = leading();
    expect(midway.width, lessThan(full.width), reason: '玻璃從點長大，不是一幀冒出來');
    expect(full.height, 44, reason: '照按鈕自己的高度，不被工具列拉高');

    await tester.pumpWidget(page(header(withButton: false)));
    await tester.pumpAndSettle();
    expect(leading(), Size.zero);
  });

  testWidgets('搜尋框和標題互換時交叉淡換：標題一路置中，玻璃不在淡入裡', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    GlassNavHeader header({required bool selecting}) => GlassNavHeader(
      morph: true,
      title: selecting ? '選取書源' : null,
      search: selecting ? null : SearchField(controller: controller),
      leading: GlassTextButton(
        label: selecting ? '全不選' : '返回',
        onPressed: () {},
      ),
      actions: [GlassTextButton(label: '完成', onPressed: () {})],
    );
    await tester.pumpWidget(page(header(selecting: false)));
    final row = tester.getRect(find.byType(GlassMorph).first);
    final field = tester.getRect(find.byType(SearchField));
    expect((field.top, field.bottom), (row.top, row.bottom));
    expect(field.left - row.right, AppSpacing.md);
    final height = tester.getSize(find.byType(GlassNavHeader)).height;

    final middle = tester.getCenter(find.byType(GlassNavHeader)).dx;
    await tester.pumpWidget(page(header(selecting: true)));
    for (var i = 0; i < 4; i++) {
      await tester.pump(AppMotion.fade ~/ 5);
      expect(find.byType(SearchField), findsOneWidget);
      expect(tester.getCenter(find.text('選取書源')).dx, closeTo(middle, 0.5));
      expectNoGlassUnderFade(tester);
    }
    // 快速來回：退場中的和新的不會撞在一起，退場的那個也點不到。
    await tester.pumpWidget(page(header(selecting: false)));
    await tester.pump(AppMotion.fade ~/ 5);
    await tester.pumpWidget(page(header(selecting: true)));
    await tester.pump(AppMotion.fade ~/ 5);
    expect(tester.takeException(), isNull);
    expect(find.byType(SearchField).hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(SearchField), findsNothing);
    expect(tester.getSize(find.byType(GlassNavHeader)).height, height);
  });

  testWidgets('the left button keeps its own height like the right one', (
    tester,
  ) async {
    await tester.pumpWidget(
      page(
        GlassNavHeader(
          title: '已選 2 項',
          leading: GlassTextButton(label: '全選', onPressed: () {}),
          actions: [GlassTextButton(label: '完成', onPressed: () {})],
        ),
      ),
    );

    final left = tester.getSize(find.byType(GlassTextButton).first);
    final right = tester.getSize(find.byType(GlassTextButton).last);
    expect(left, right, reason: '同樣兩個字的鈕，左右一樣大');
    expect(left.height, AppGlass.buttonSize, reason: '不被工具列拉高');
  });

  group('tap targets', () {
    Widget tall({required double statusBar, required GlassNavHeader header}) {
      return MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(400, 800),
            padding: EdgeInsets.only(top: statusBar),
          ),
          child: Scaffold(
            extendBodyBehindAppBar: true,
            appBar: header,
            body: const SizedBox.expand(),
          ),
        ),
      );
    }

    // Android 的狀態列視窗收走它那一條的觸控，頁首的鈕往上收進狀態列的那一段
    // （ADR 0075）點不到；鈕往下補同樣多，可點的高度才還是 44。
    testWidgets('buttons under a tall status bar reach as far below as the '
        'status bar covers', (tester) async {
      AppGlass.statusBarSlack = AppGlass.statusBarSlackOf(54);
      addTearDown(() => AppGlass.statusBarSlack = 0);
      var taps = 0;
      await tester.pumpWidget(
        tall(
          statusBar: 54,
          header: GlassNavHeader(
            title: '書源管理',
            leading: GlassIconButton(icon: Icons.sort, onPressed: () => taps++),
          ),
        ),
      );
      final button = tester.getRect(find.byType(GlassIconButton));
      // 圓鈕上緣 46、狀態列下緣 54：蓋住 8。
      expect(button.top, 46);

      await tester.tapAt(button.bottomCenter + const Offset(0, 6));
      expect(taps, 1);
      await tester.tapAt(button.bottomCenter + const Offset(0, 9));
      expect(taps, 1, reason: '只補被狀態列蓋住的那 8');
      expect(
        tester.getRect(find.byType(GlassIconButton)),
        button,
        reason: '看得到的圓鈕不動',
      );
    });

    testWidgets('a header that clears the status bar adds nothing', (
      tester,
    ) async {
      var taps = 0;
      await tester.pumpWidget(
        tall(
          statusBar: 24,
          header: GlassNavHeader(
            title: '書源管理',
            leading: GlassIconButton(icon: Icons.sort, onPressed: () => taps++),
          ),
        ),
      );
      final button = tester.getRect(find.byType(GlassIconButton));
      await tester.tapAt(button.bottomCenter + const Offset(0, 2));
      expect(taps, 0);
    });

    testWidgets('the row under the title reaches 44 tall around a 34 tall '
        'capsule row', (tester) async {
      var taps = 0;
      await tester.pumpWidget(
        tall(
          statusBar: 24,
          header: GlassNavHeader(
            title: '搜尋',
            bottomHeight: GlassCapsule.height,
            bottom: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 16),
                child: GlassCapsule(label: '搜尋', onTap: () => taps++),
              ),
            ),
          ),
        ),
      );
      final capsule = tester.getRect(find.byType(GlassCapsule));
      expect(capsule.height, GlassCapsule.height, reason: '看得到的高度不動');

      await tester.tapAt(capsule.topCenter + const Offset(0, -4));
      await tester.tapAt(capsule.bottomCenter + const Offset(0, 4));
      expect(taps, 2);
      await tester.tapAt(capsule.topCenter + const Offset(0, -6));
      expect(taps, 2);
    });
  });
}
