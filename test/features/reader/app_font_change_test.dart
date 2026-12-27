import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  // 測試環境不會自動載入夜讀隨附的臺灣標點字型。
  setUpAll(() async {
    const name = AppTextStyles.punctuationFontFamily;
    final loader = FontLoader(name);
    for (final weight in ['Regular', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/$name-$weight.ttf'));
    }
    await loader.load();
  });

  testWidgets('讀到章節中途才換手機字型、改用匯入字型，重新排版仍停在原句', (tester) async {
    setUpPhone(tester);
    const sample = 'test/fixtures/fonts/mixed_width_test.ttf';
    final original = FontLibrary.instance;
    final dir = Directory.systemTemp.createTempSync('nr-reading-font');
    var usePhone = false;
    final fonts = FontLibrary.instance = FontLibrary(
      directoryLoader: () async => dir,
      readPhoneFont: (_) async =>
          usePhone ? {'key': 'phone', 'path': sample, 'index': 0} : null,
    );
    addTearDown(() {
      FontLibrary.instance = original;
      dir.deleteSync(recursive: true);
    });
    await tester.runAsync(() async {
      await setUpApp();
      // 只用這份測試字型收錄的字。測試機沒有手機用來補齊其餘漢字的字型。
      await seedLibrary(
        content: (chapter) =>
            [for (var i = 0; i < 32; i++) '「一二三四，五六七八！」九十……一二三四五六七八九十。' * 3]
                .join('\n'),
      );
    });
    await pumpApp(tester);
    await openReader(tester);
    final position = readerTextPosition(tester);
    position.jumpTo(position.pixels + readerPageDistance(tester));
    await rest(tester);
    final runtime = readerRuntimeOf(tester);
    final before = runtime.captureVisibleLocation()!;
    expect(before.charOffset, greaterThan(0));

    Future<void> check(String? family) async {
      await rest(tester);
      expect(tester.takeException(), isNull);
      await waitForText(tester);
      expect(readerSettled(), isTrue);
      expect(runtime.state.layoutSpec.style.fontFamily, family);
      final after = runtime.captureVisibleLocation()!;
      expect(after.chapterIndex, before.chapterIndex);
      expect(after.charOffset, before.charOffset);
      expect(after.visualOffsetPx, closeTo(before.visualOffsetPx, 0.01));
    }

    usePhone = true;
    await tester.runAsync(fonts.refreshPhoneFont);
    final mobile = fonts.familyOf(AppFont.system);
    expect(mobile, isNotNull);
    await check(mobile);
    final selected = (await tester.runAsync(() => fonts.importFont(sample)))!;
    final theme = tester
        .element(find.byType(ReaderTextView))
        .read<ThemeSettingsProvider>();
    theme.setUiFont(selected);
    final imported = fonts.familyOf(selected);
    expect(imported, isNotNull);
    expect(imported, isNot(mobile));
    await check(imported);
    usePhone = false;
    await tester.runAsync(fonts.refreshPhoneFont);
    await check(imported);
    theme.setUiFont(AppFont.system);
    await check(null);
    await tearDownApp(tester);
  });
}
