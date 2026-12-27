import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late FontLibrary fonts;
  late SharedPreferences prefs;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('app_fonts');
    final old = FontLibrary.instance;
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    GetIt.instance.registerSingleton<SharedPreferences>(prefs);
    addTearDown(() async {
      FontLibrary.instance = old;
      await GetIt.instance.reset();
      await dir.delete(recursive: true);
    });
    fonts = FontLibrary.instance = FontLibrary(
      directoryLoader: () async => dir,
      register: (_, _) async {},
      fileOf: (font) => font.file == null
          ? null
          : AppFontFile(
              family: font.id,
              fileName: font.file!.fileName,
              url: 'https://fonts.example/regular.ttf',
              bytes: 1,
              sha256: '',
            ),
    );
    for (final font in AppFont.values) {
      if (font.file case final spec?) {
        await File.fromUri(dir.uri.resolve(spec.fileName)).writeAsBytes([1]);
        await fonts.ensure(font);
      }
    }
  });

  test('沒另選過正文，改 App 字型時開著的書也一起換', () async {
    final theme = ThemeSettingsProvider();
    final reader = ReaderSettingsController();
    addTearDown(theme.dispose);
    addTearDown(reader.dispose);
    final changes = <String?>[];
    reader.addListener(() => changes.add(reader.readerFontFamily));

    theme.setUiFont(AppFont.wenkaiTc);
    expect(theme.uiFontFamily, 'wenkaiTc');
    expect(reader.readerFontFamily, 'wenkaiTc');
    expect(changes, contains('wenkaiTc'));
    expect(prefs.containsKey(PreferKey.readerFont), isFalse);

    reader.setReaderFont(AppFont.notoSerifTc);
    theme.setUiFont(AppFont.system);
    expect(reader.readerFontFamily, 'notoSerifTc');
    await pumpEventQueue();
    expect(prefs.getString(PreferKey.readerFont), 'notoSerifTc');
  });

  test('保留舊版明選的手機或下載字型，選回跟隨 App 後重開也跟隨', () async {
    await prefs.setString(PreferKey.uiFont, 'wenkaiTc');
    await prefs.setString(PreferKey.readerFont, 'system');
    final theme = ThemeSettingsProvider();
    final reader = ReaderSettingsController();
    addTearDown(theme.dispose);
    addTearDown(reader.dispose);
    expect(theme.uiFontFamily, 'wenkaiTc');
    expect(reader.readerFont, AppFont.system);
    expect(reader.readerFontFamily, isNull);

    await prefs.setString(PreferKey.readerFont, 'notoSerifTc');
    await reader.loadSettings();
    expect(reader.readerFontFamily, 'notoSerifTc');
    reader.setReaderFont(AppFont.followApp);
    await pumpEventQueue();
    final opened = ReaderSettingsController();
    addTearDown(opened.dispose);
    expect(opened.readerFont, AppFont.followApp);
    expect(opened.readerFontFamily, 'wenkaiTc');
  });

  test('只同步匯入字型的識別碼，已匯入相同字型的手機可套用', () async {
    final theme = ThemeSettingsProvider();
    final reader = ReaderSettingsController();
    addTearDown(theme.dispose);
    addTearDown(reader.dispose);
    final selected = (await fonts.importFont(
      'test/fixtures/fonts/mixed_width_test.ttf',
    ))!;
    theme.setUiFont(selected);
    expect(theme.fontInUse(selected), isTrue);
    final sync = SettingsSync(prefs: prefs);
    final records = await sync.local();
    final value = records[PreferKey.uiFont]!.data['v'];
    expect(value, matches(RegExp(r'^local-[0-9a-f]{64}$')));
    theme.setUiFont(AppFont.system);
    expect(theme.fontInUse(selected), isFalse);
    await sync.apply(records);
    expect(reader.readerFontFamily, fonts.familyOf(selected));
    expect(theme.uiFontFamily, reader.readerFontFamily);
    reader.setReaderFont(selected);
    await pumpEventQueue();
    theme.setUiFont(AppFont.system);
    expect(theme.fontInUse(selected), isTrue);
    expect((await sync.local())[PreferKey.readerFont]!.data['v'], value);
  });
}
