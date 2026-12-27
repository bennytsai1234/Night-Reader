import 'dart:io';

import 'package:file_picker/file_picker.dart';
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/app_font_picker_row.dart';

import '../../../support/real_work.dart';

class _Picker extends FilePickerPlatform {
  String? path;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async {
    if (path == null) return null;
    return FilePickerResult([
      PlatformFile(path: path, name: '試讀.ttf', size: 1),
    ]);
  }
}

void main() {
  testWidgets('App 與正文共用匯入清單，取消與失敗不改選擇，仍在使用的不能移除', (tester) async {
    final old = FontLibrary.instance;
    final previousPicker = FilePickerPlatform.instance;
    final picker = _Picker();
    final dir = Directory.systemTemp.createTempSync('nr-font-row');
    final file = File('test/fixtures/fonts/mixed_width_test.ttf')
        .copySync('${dir.path}/試讀.ttf');
    final fonts = FontLibrary.instance = FontLibrary(
      register: (_, _) async {},
      directoryLoader: () async => dir,
    );
    FilePickerPlatform.instance = picker;
    addTearDown(() {
      FilePickerPlatform.instance = previousPicker;
      FontLibrary.instance = old;
      dir.deleteSync(recursive: true);
    });
    var app = AppFont.system;
    var reader = AppFont.followApp;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.kraft, Brightness.light),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, change) => Column(
              children: [
                AppFontPickerRow(
                  title: 'App 字型',
                  value: app,
                  onChanged: (font) => change(() => app = font),
                  inUse: (font) => app == font || reader == font,
                ),
                AppFontPickerRow(
                  title: '正文',
                  forReader: true,
                  value: reader,
                  onChanged: (font) => change(() => reader = font),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    Future<void> tap(String title) async {
      final target = find.text(title).last;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap('App 字型');
    await tap('匯入字型檔');
    expect(fonts.imported, isEmpty);
    expect(app, AppFont.system);

    picker.path = file.path;
    await tap('App 字型');
    await tap('匯入字型檔');
    await waitForRealWork(
      tester,
      () => app.isImported,
      limit: const Duration(seconds: 5),
    );
    await tester.pumpAndSettle();
    expect(fonts.imported, [app]);
    expect(find.text('試讀'), findsOneWidget);

    picker.path = '${dir.path}/錯誤.jpg';
    await tap('App 字型');
    await tap('匯入字型檔');
    expect(find.text('請選 TTF、OTF、TTC 或 OTC 字型檔'), findsOneWidget);
    expect(app, fonts.imported.single);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tap('正文');
    await tap('試讀');
    expect(reader, app);
    await tap('App 字型');
    await tap('跟隨手機');
    expect(reader, fonts.imported.single);
    await tap('App 字型');
    await tap('移除匯入的字型');
    expect(find.text('使用中，請先切換字型'), findsOneWidget);
    await tap('取消');
    await tap('正文');
    await tap('跟隨 App');
    expect(reader, AppFont.followApp);
    await tap('App 字型');
    await tap('移除匯入的字型');
    await tap('試讀');
    await tap('移除');
    await waitForRealWork(
      tester,
      () => fonts.imported.isEmpty,
      limit: const Duration(seconds: 5),
    );
    await tester.pumpAndSettle();
    expect(fonts.imported, isEmpty);
    expect(file.existsSync(), isTrue);
  });
}
