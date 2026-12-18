// 給使用者看畫面用的截圖工具：把元件測試畫出來的畫面存成 PNG。
//
// 本機不建置 App，要讓使用者看介面時，在 `test/_screens/`（git 忽略）寫一個
// 臨時測試：
//
//   setUpAll(loadScreenshotFonts);
//   testWidgets('about', (tester) async {
//     setUpScreenshot(tester);
//     await tester.pumpWidget(MaterialApp(theme: ..., home: const AboutPage()));
//     await tester.pumpAndSettle();
//     await saveScreenshot(tester, 'about_light');
//   });
//
// 用 `tool/flutter_test.sh test/_screens/<檔名>_test.dart` 跑，圖檔寫在
// [screenshotDir]，看完把臨時測試刪掉。
//
// 要拍整個 App（記憶體資料庫加假的書與書源）的固定一組畫面、改介面前後
// 對照，用 `test/screens/app_screens_test.dart`（用法寫在該檔檔頭）。
//
// 中文用系統字型代替手機字型，字形會跟手機略有不同；網路圖片在測試裡不會載入。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/layout/reader_typography.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

import 'frame_capture.dart';

/// Linux 各工作目錄的截圖與網站短片存到專案忽略的硬碟目錄。
Directory visualOutputDirectory(String name) => Platform.isLinux
    ? recordingDirectory(Directory('.local/$name').absolute)
    : Directory('${Directory.systemTemp.path}${Platform.pathSeparator}$name');

final Directory screenshotDir = visualOutputDirectory('night-reader-screens');

/// [dropFwid]：正文回退字族（手機上是 Roboto，沒有 `fwid`）載入這套字型時
/// 拿掉它的 `fwid`。正文整段開著 `fwid`（[kReaderCjkFontFeatures]），思源黑體
/// 的英數字有半形→全形對映，不拿掉的話正文英數字會排成全形。微軟正黑體的
/// 英數字不受影響，照原樣載入。
const _cjkFontCandidates = <({List<String> paths, bool dropFwid})>[
  (
    paths: ['C:/Windows/Fonts/msjh.ttc', 'C:/Windows/Fonts/msjhbd.ttc'],
    dropFwid: false,
  ),
  (
    paths: [
      '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
      '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
    ],
    dropFwid: true,
  ),
];

/// 載入真的字型，取代測試預設把每個字畫成方塊的字型。放在 `setUpAll`。
///
/// - 介面預設字族（Roboto）與正文回退字族（sans-serif）：系統的中文字型。
/// - 正文標點字型：App 內建的 `assets/fonts/NightReaderPunct-*.ttf`。
/// - 圖示：Flutter SDK 內附的 Material Icons。
Future<void> loadScreenshotFonts() async {
  final cjk = _cjkFontCandidates.firstWhere(
    (c) => File(c.paths.first).existsSync(),
    orElse: () => throw StateError(
      '找不到中文字型，試過：'
      '${_cjkFontCandidates.map((c) => c.paths.first).join('、')}',
    ),
  );
  final existing = cjk.paths.where((path) => File(path).existsSync()).toList();
  await _loadFont('Roboto', existing);
  for (final family in kReaderFontFamilyFallback) {
    await _loadFont(
      family,
      existing,
      transform: cjk.dropFwid ? disableGsubFeature : null,
    );
  }
  await _loadFont(AppTextStyles.punctuationFontFamily, [
    'assets/fonts/NightReaderPunct-Regular.ttf',
    'assets/fonts/NightReaderPunct-Bold.ttf',
  ]);

  final flutterRoot = Platform.environment['FLUTTER_ROOT'];
  if (flutterRoot != null) {
    // Windows 的 SDK 是小寫檔名，Linux 的是大寫；Linux 分大小寫。
    final icons = [
      'materialicons-regular.otf',
      'MaterialIcons-Regular.otf',
    ].map((name) => '$flutterRoot/bin/cache/artifacts/material_fonts/$name');
    await _loadFont('MaterialIcons', [
      icons.firstWhere(
        (path) => File(path).existsSync(),
        orElse: () => icons.first,
      ),
    ]);
  }
}

Future<void> _loadFont(
  String family,
  List<String> paths, {
  void Function(Uint8List font)? transform,
}) async {
  final loader = FontLoader(family);
  for (final path in paths) {
    final bytes = File(path).readAsBytesSync();
    transform?.call(bytes);
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
}

/// 在字型（`.ttf`／`.otf`，或 `.ttc` 裡的每一套）的 GSUB 功能清單裡，把
/// [tag] 改名成排序位置不變的另一個標籤，讓排版引擎找不到它；其他功能與
/// 字形照舊。回傳改了幾筆。只改傳進來的這份記憶體，不動檔案。
int disableGsubFeature(Uint8List font, {String tag = 'fwid'}) {
  assert(tag.length == 4);
  final data = ByteData.sublistView(font);
  final target = tag.codeUnits;
  // 最後一個字元減一：排序仍在原位（功能清單依標籤排序），且不是已知標籤。
  final renamed = [...target.take(3), target[3] - 1];
  final faces = <int>[];
  if (String.fromCharCodes(font.sublist(0, 4)) == 'ttcf') {
    final count = data.getUint32(8);
    for (var i = 0; i < count; i++) {
      faces.add(data.getUint32(12 + 4 * i));
    }
  } else {
    faces.add(0);
  }
  final seen = <int>{};
  var changed = 0;
  for (final face in faces) {
    final tables = data.getUint16(face + 4);
    for (var i = 0; i < tables; i++) {
      final record = face + 12 + 16 * i;
      if (String.fromCharCodes(font.sublist(record, record + 4)) != 'GSUB') {
        continue;
      }
      final gsub = data.getUint32(record + 8);
      // 同一個集合裡的幾套字可能共用同一份 GSUB。
      if (!seen.add(gsub)) continue;
      final list = gsub + data.getUint16(gsub + 6);
      final count = data.getUint16(list);
      for (var k = 0; k < count; k++) {
        final at = list + 2 + 6 * k;
        var match = true;
        for (var j = 0; j < 4; j++) {
          if (font[at + j] != target[j]) {
            match = false;
            break;
          }
        }
        if (!match) continue;
        font.setRange(at, at + 4, renamed);
        changed++;
      }
    }
  }
  return changed;
}

/// 把測試畫面設成手機尺寸（預設 393×852 邏輯像素、3 倍），並讓 path_provider
/// 指向這個測試自己的空資料夾，避免畫面裡用到它的元件拋錯。測試結束時
/// 還原並刪掉那個資料夾：閱讀器的換行與段落尺寸快取寫在這裡，留下來的話
/// 下一次（可能換了字型或排版程式）會照舊快取排，換行對不上。
void setUpScreenshot(
  WidgetTester tester, {
  Size size = const Size(393, 852),
  double devicePixelRatio = 3,
}) {
  tester.view.physicalSize = size * devicePixelRatio;
  tester.view.devicePixelRatio = devicePixelRatio;
  addTearDown(tester.view.reset);
  // 測試裡的 MaterialApp 預設畫右上角的 DEBUG 斜角標籤（App 本身關掉了），
  // 截圖不要它。
  WidgetsApp.debugAllowBannerOverride = false;
  addTearDown(() => WidgetsApp.debugAllowBannerOverride = true);

  final previous = PathProviderPlatform.instance;
  final dir = Directory.systemTemp.createTempSync('night-reader-test-');
  PathProviderPlatform.instance = _TempPathProvider(dir.path);
  addTearDown(() {
    PathProviderPlatform.instance = previous;
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // 還有檔案開著（Windows）就留給系統暫存區清理。
    }
  });
}

class _TempPathProvider extends PathProviderPlatform {
  _TempPathProvider(this._path);

  final String _path;

  @override
  Future<String?> getTemporaryPath() async => _path;

  @override
  Future<String?> getApplicationSupportPath() async => _path;

  @override
  Future<String?> getApplicationDocumentsPath() async => _path;

  @override
  Future<String?> getApplicationCachePath() async => _path;

  @override
  Future<String?> getExternalStoragePath() async => _path;
}

/// 把 [of] 所在的畫面（預設整個畫面，含對話框）存成 [dir]（預設
/// [screenshotDir]）裡的 `<name>.png`，回傳檔案。
Future<File> saveScreenshot(
  WidgetTester tester,
  String name, {
  Finder? of,
  Directory? dir,
}) async {
  var renderObject = tester.renderObject(of ?? find.byType(View).first);
  while (!renderObject.isRepaintBoundary) {
    renderObject = renderObject.parent!;
  }
  final layer = renderObject.debugLayer! as OffsetLayer;
  final folder = dir ?? screenshotDir;
  final file = File('${folder.path}${Platform.pathSeparator}$name.png');
  await tester.runAsync(() async {
    final image = await layer.toImage(renderObject.paintBounds);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    await folder.create(recursive: true);
    await file.writeAsBytes(bytes!.buffer.asUint8List());
  });
  return file;
}
