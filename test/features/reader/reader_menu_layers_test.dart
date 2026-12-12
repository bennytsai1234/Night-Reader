import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

void main() {
  testWidgets('閱讀器面板的卡片照分層：淺色是紙那一階，深色比面板亮一階；選單底與卡片上的分隔線和底色的差距同 App', (
    tester,
  ) async {
    for (final style in AppStyle.values) {
      for (final brightness in Brightness.values) {
        for (final pureBlack in [true, false]) {
          late ReaderMenuStyle menu;
          late StylePalette palette;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(style, brightness, pureBlack: pureBlack),
              // 換主題不漸變：下一幀就要讀到這一組的配色。
              themeAnimationDuration: Duration.zero,
              home: Builder(
                builder: (context) {
                  menu = ReaderMenuStyle.of(context);
                  palette = StylePalette.of(context);
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          final reason = '${style.label} ${brightness.name} 純黑 $pureBlack';
          final panel = AppLayers.lightness(palette.readerMenu);
          final card = AppLayers.lightness(menu.backgroundElevated);
          final line = AppLayers.lightness(menu.cardOutline);

          expect(menu.backgroundElevated.a, 1.0, reason: reason);
          final fixed = palette.fixedMenu;
          if (fixed != null) {
            // 牛皮、紙墨淺色：面板卡片是共用的定色，不照紙推算。
            expect(menu.backgroundElevated, fixed.card, reason: reason);
          } else if (brightness == Brightness.light) {
            expect(
              card - panel,
              closeTo(AppLayers.cardGapLight, 0.6),
              reason: reason,
            );
          } else {
            expect(
              card - panel,
              closeTo(AppLayers.floatGapDark, 0.6),
              reason: reason,
            );
          }
          final appGap =
              (AppLayers.lightness(fixed?.border ?? palette.border) -
                      AppLayers.lightness(fixed?.card ?? palette.surface))
                  .abs();
          expect((line - card).abs(), closeTo(appGap, 0.6), reason: reason);
          expect(
            (AppLayers.lightness(menu.outline) - panel).abs(),
            closeTo(appGap, 0.6),
            reason: '$reason：直接畫在選單底上的分隔線',
          );
        }
      }
    }
  });
}
