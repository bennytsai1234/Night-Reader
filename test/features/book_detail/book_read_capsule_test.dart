import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/book_read_capsule.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

void main() {
  testWidgets('讀屏點兩下「開始閱讀」照樣開書', (tester) async {
    final semantics = tester.ensureSemantics();
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: BookReadCapsule(
              started: false,
              visible: true,
              onPressed: () => opened++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final node = tester.getSemantics(find.bySemanticsLabel('開始閱讀'));
    expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
    node.owner!.performAction(node.id, SemanticsAction.tap);
    await tester.pump();
    expect(opened, 1);
    semantics.dispose();
  });

  for (final brightness in Brightness.values) {
    testWidgets('膠囊淺色比頁面暗、深色比頁面亮，和卡片分得開（${brightness.name}）', (tester) async {
      // 茶褐沒有定色，照原本的算法；牛皮、紙墨淺色見下面。
      final theme = buildAppTheme(AppStyle.tea, brightness);
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: BookReadCapsule(
                started: true,
                visible: true,
                onPressed: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chrome = theme.extension<AppChrome>()!;
      final surface = tester.widget<GlassSurface>(
        find.descendant(
          of: find.byType(BookReadCapsule),
          matching: find.byType(GlassSurface),
        ),
      );
      final capsule = AppLayers.lightness(surface.tint!);
      final page = AppLayers.lightness(chrome.groupedBackground);
      final card = AppLayers.lightness(chrome.groupedSurface);
      final gap = AppLayers.readerMenuGap(brightness);
      if (brightness == Brightness.light) {
        expect(capsule, closeTo(page - gap, 1));
      } else {
        expect(capsule, closeTo(page + gap, 1));
        expect(capsule, greaterThan(card));
      }
    });
  }

  // 牛皮、紙墨淺色：胡桃棕填滿、象牙白字與圖示，不跟強調色，也不照頁面算。
  for (final style in [AppStyle.kraft, AppStyle.paper]) {
    testWidgets('膠囊用共用的胡桃棕與象牙白（${style.name}淺色）', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            style,
            Brightness.light,
            accent: AppAccent.sky,
            contrast: AppContrast.higher,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: BookReadCapsule(
                started: true,
                visible: true,
                onPressed: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = tester.widget<GlassSurface>(
        find.descendant(
          of: find.byType(BookReadCapsule),
          matching: find.byType(GlassSurface),
        ),
      );
      expect(surface.tint, const Color(0xFF7A5230));
      final icon = tester.widget<Icon>(
        find.descendant(
          of: find.byType(BookReadCapsule),
          matching: find.byType(Icon),
        ),
      );
      expect(icon.color, const Color(0xFFF9F4E6));
      final label = tester.widget<Text>(
        find.descendant(
          of: find.byType(BookReadCapsule),
          matching: find.text('繼續閱讀'),
        ),
      );
      expect(label.style?.color, const Color(0xFFF9F4E6));
    });
  }

  // 閱讀選單上的字的規則（docs/design/appearance.md「對比」）：沒有定色的
  // 風格，強調色都要和膠囊底色差到 45，淺色的強調色多半是中間調，不推就看不清。
  for (final brightness in Brightness.values) {
    for (final style in AppStyle.values) {
      if (style.of(brightness).fixedMenu != null) continue;
      test('膠囊的字和底色至少差 ${AppLayers.minTextGap}'
          '（${style.name}、${brightness.name}）', () {
        final theme = buildAppTheme(style, brightness);
        final tint = BookReadCapsule.capsuleTint(
          theme.extension<AppChrome>()!,
          StylePalette.ofTheme(theme),
          brightness,
        );
        final text = BookReadCapsule.capsuleForeground(
          theme.colorScheme.primary,
          tint,
          brightness,
        );
        expect(
          (AppLayers.lightness(text) - AppLayers.lightness(tint)).abs(),
          greaterThanOrEqualTo(AppLayers.minTextGap - 0.5),
        );
      });
    }
  }
}
