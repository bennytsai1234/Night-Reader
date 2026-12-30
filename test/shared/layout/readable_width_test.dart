import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/book_read_capsule.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';

void main() {
  const row = Key('row');
  const back = Key('back');
  const more = Key('more');
  const below = Key('below');

  Future<void> pumpPage(
    WidgetTester tester,
    Size size, {
    bool readable = true,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: GlassNavHeader(
            readable: readable,
            title: '閱讀偏好',
            leading: GlassIconButton(
              key: back,
              icon: Icons.arrow_back_ios_new_rounded,
              onPressed: () {},
            ),
            actions: [
              GlassIconButton(
                key: more,
                icon: Icons.more_horiz_rounded,
                onPressed: () {},
              ),
            ],
            bottomHeight: 40,
            bottom: const SizedBox.expand(key: below),
          ),
          body: const GroupedListView(
            children: [SizedBox(key: row, height: 44)],
          ),
        ),
      ),
    );
    await tester.pump();
  }

  test('the column is as wide as a bottom sheet and only narrows on wide '
      'screens', () {
    expect(ReadableWidth.sideOf(400), 0);
    expect(ReadableWidth.sideOf(640), 0);
    expect(ReadableWidth.sideOf(880), 120);
    expect(ReadableWidth.sideOf(1280), 320);
  });

  testWidgets('a phone keeps the list and header buttons where they were', (
    tester,
  ) async {
    await pumpPage(tester, const Size(400, 800));

    expect(tester.getRect(find.byKey(row)).left, 0);
    expect(tester.getRect(find.byKey(row)).right, 400);
    expect(tester.getRect(find.byKey(back)).left, 16);
    expect(tester.getRect(find.byKey(more)).right, 400 - 16);
    expect(tester.getRect(find.byKey(below)).width, 400);
  });

  testWidgets('a landscape tablet centres the list in a 640 column and lines '
      'the header buttons up with the cards', (tester) async {
    await pumpPage(tester, const Size(1280, 880));

    final list = tester.getRect(find.byKey(row));
    expect(list.left, 320);
    expect(list.width, 640);
    // 卡片在內容欄裡左右各留 16，按鈕外緣和卡片邊切齊。
    expect(tester.getRect(find.byKey(back)).left, 320 + 16);
    expect(tester.getRect(find.byKey(more)).right, 960 - 16);
    final bottom = tester.getRect(find.byKey(below));
    expect(bottom.left, 320);
    expect(bottom.width, 640);
  });

  testWidgets('a portrait tablet centres the header buttons in the narrower '
      'margins', (tester) async {
    await pumpPage(tester, const Size(880, 1280));

    expect(tester.getRect(find.byKey(row)).left, 120);
    // 留白 120，按鈕中心在 60。
    expect(tester.getCenter(find.byKey(back)).dx, 60);
    expect(tester.getCenter(find.byKey(more)).dx, 880 - 60);
  });

  for (final (size, left) in [
    (const Size(400, 800), 16.0),
    (const Size(1280, 880), 336.0),
    (const Size(880, 1280), 136.0),
  ]) {
    testWidgets('the read capsule lines up with the cards at $size', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            extendBody: true,
            body: const SizedBox.expand(),
            bottomNavigationBar: BookReadCapsule(
              started: true,
              visible: true,
              onPressed: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final capsule = tester.getRect(
        find.descendant(
          of: find.byType(BookReadCapsule),
          matching: find.byType(GlassSurface),
        ),
      );
      expect(capsule.left, left);
      expect(capsule.right, size.width - left);
    });
  }

  group('the search field in the header', () {
    final controller = TextEditingController();
    tearDownAll(controller.dispose);

    Widget app({required bool selecting, bool all = false, double scale = 1}) {
      final search = SearchField(controller: controller);
      return MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Builder(
              builder: (context) => Scaffold(
                extendBodyBehindAppBar: true,
                appBar: selecting
                    ? GlassNavHeader.selecting(
                        context,
                        search: search,
                        allSelected: all,
                        onSelectAll: () {},
                        onDone: () {},
                      )
                    : GlassNavHeader(
                        morph: true,
                        search: search,
                        leading: GlassIconButton(
                          icon: Icons.arrow_back_ios_new_rounded,
                          onPressed: () {},
                        ),
                        actions: [
                          GlassIconButton(
                            icon: Icons.more_horiz_rounded,
                            onPressed: () {},
                          ),
                        ],
                      ),
                body: const GroupedListView(
                  children: [
                    GroupedSection(children: [SizedBox(key: row, height: 44)]),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    void useSize(WidgetTester tester, Size size) {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
    }

    Rect field(WidgetTester tester) => tester.getRect(find.byType(SearchField));
    Rect button(WidgetTester tester, int index) =>
        tester.getRect(find.byType(GlassMorph).at(index));

    for (final size in const [
      Size(744, 1133),
      Size(834, 1112),
      Size(880, 1280),
    ]) {
      testWidgets('lines up with the cards on a portrait tablet at $size', (
        tester,
      ) async {
        useSize(tester, size);
        // 小平板的留白放得下圓鈕，放不下多選的字鈕，那時搜尋框讓位。
        for (final selecting in [false, if (size.width > 800) true]) {
          await tester.pumpWidget(app(selecting: selecting));
          await tester.pumpAndSettle();
          final card = tester.getRect(find.byKey(row));
          expect(field(tester).left, card.left, reason: '多選 $selecting');
          expect(field(tester).right, card.right, reason: '多選 $selecting');
        }
      });
    }

    testWidgets('gives way to select buttons wider than the margin, through '
        'the whole transition', (tester) async {
      useSize(tester, const Size(834, 1112));
      const gap = AppSpacing.sm;
      await tester.pumpWidget(app(selecting: false, scale: 1.8));
      await tester.pumpAndSettle();
      final card = tester.getRect(find.byKey(row));
      expect(field(tester).left, card.left);

      void expectClear(String reason) {
        final left = button(tester, 0).right + gap;
        final right = button(tester, 1).left - gap;
        expect(
          field(tester).left,
          closeTo(left > card.left ? left : card.left, 0.01),
          reason: reason,
        );
        expect(
          field(tester).right,
          closeTo(right < card.right ? right : card.right, 0.01),
          reason: reason,
        );
      }

      for (final selecting in [true, false]) {
        await tester.pumpWidget(
          app(selecting: selecting, all: true, scale: 1.8),
        );
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expectClear('多選 $selecting，第 $frame 幀');
        }
        await tester.pumpAndSettle();
        expectClear('多選 $selecting，停下');
        if (selecting) {
          expect(field(tester).left, greaterThan(card.left), reason: '真的讓位了');
        } else {
          expect(field(tester).left, card.left);
        }
      }
    });

    for (final size in const [Size(390, 844), Size(1280, 880)]) {
      testWidgets('fills the space between the buttons at $size', (
        tester,
      ) async {
        useSize(tester, size);
        await tester.pumpWidget(app(selecting: false));
        await tester.pumpAndSettle();
        expect(field(tester).left, button(tester, 0).right + AppSpacing.md);
        expect(field(tester).right, button(tester, 1).left - AppSpacing.md);
      });
    }
  });

  testWidgets('a page that fills the screen keeps its header at the edges', (
    tester,
  ) async {
    await pumpPage(tester, const Size(1280, 880), readable: false);

    expect(tester.getRect(find.byKey(back)).left, 16);
    expect(tester.getRect(find.byKey(more)).right, 1280 - 16);
    expect(tester.getRect(find.byKey(below)).width, 1280);
  });
}
