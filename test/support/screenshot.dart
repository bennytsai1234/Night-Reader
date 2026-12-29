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
// 中文用系統字型代替手機字型，字形會跟手機略有不同；網路圖片在測試裡不會載入。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/font_data.dart';
import 'package:night_reader/features/reader/layout/reader_typography.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

import 'picture_bytes.dart';

/// Linux 各工作目錄的截圖與網站短片存到專案忽略的硬碟目錄。
Directory visualOutputDirectory(String name) => Platform.isLinux
    ? _onDisk(Directory('.local/$name').absolute)
    : Directory('${Directory.systemTemp.path}${Platform.pathSeparator}$name');

/// 在實際寫入處檢查輸出資料夾在硬碟上，涵蓋指向記憶體檔案系統的連結。
Directory _onDisk(Directory dir) {
  dir.createSync(recursive: true);
  final result = Process.runSync('stat', ['-f', '-c', '%T', '--', dir.path]);
  final type = result.stdout.toString().trim();
  if (result.exitCode != 0 || type == 'tmpfs' || type == 'ramfs') {
    throw FileSystemException('截圖與短片要寫到硬碟，請更換輸出資料夾', dir.path);
  }
  return dir;
}

final Directory screenshotDir = visualOutputDirectory('night-reader-screens');

/// - [twFace]：`FontLoader` 只讀字型集合的第一套，思源黑體的第一套是日文。
///   介面不宣告中文語系、正文的繁中語系也不是每個字都換得到，第一套會畫出
///   日文字形；手機（繁中系統）選的是繁中那套，所以兩個字族都把它排到第一個。
/// - [westernNoFwid]：只用在正文回退字族（手機上英數字是 Roboto、中文是
///   思源黑體）。測試裡兩者是同一套字型，正文整段又開著 `fwid`
///   （[kReaderCjkFontFeatures]），思源黑體的英數字有半形→全形對映，不處理
///   的話正文英數字會排成全形。載入時讓英數字不吃 `fwid`，中文與全形標點
///   照舊。
///
/// 微軟正黑體只有繁中、英數字不受 `fwid` 影響，照原樣載入。
const _cjkFontCandidates =
    <({List<String> paths, int? twFace, bool westernNoFwid})>[
      (
        paths: ['C:/Windows/Fonts/msjh.ttc', 'C:/Windows/Fonts/msjhbd.ttc'],
        twFace: null,
        westernNoFwid: false,
      ),
      (
        paths: [
          '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
          '/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc',
        ],
        // 0 日文、1 韓文、2 簡中、3 繁中（臺灣）。
        twFace: 3,
        westernNoFwid: true,
      ),
    ];

/// 載入真的字型，取代測試預設把每個字畫成方塊的字型。放在 `setUpAll`。
///
/// - 介面預設字族（Roboto）與正文回退字族（sans-serif）：系統的中文字型。
/// - 正文標點字型：App 內建的 `assets/fonts/NightReaderPunct-*.ttf`。
/// - 圖示：Flutter SDK 內附的 Material Icons。
Future<void> loadScreenshotFonts({
  void Function(String family, Uint8List bytes)? onFont,
}) async {
  Future<void> load(
    String family,
    List<String> paths, {
    void Function(Uint8List font)? transform,
  }) async {
    final loader = FontLoader(family);
    for (final path in paths) {
      final bytes = File(path).readAsBytesSync();
      transform?.call(bytes);
      onFont?.call(family, bytes);
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  }

  final cjk = _cjkFontCandidates.firstWhere(
    (c) => File(c.paths.first).existsSync(),
    orElse: () => throw StateError(
      '找不到中文字型，試過：'
      '${_cjkFontCandidates.map((c) => c.paths.first).join('、')}',
    ),
  );
  final existing = cjk.paths.where((path) => File(path).existsSync()).toList();
  void useTwFace(Uint8List font) {
    if (cjk.twFace case final face?) FontData.selectFace(font, face);
  }

  await load('Roboto', existing, transform: useTwFace);
  for (final family in kReaderFontFamilyFallback) {
    await load(
      family,
      existing,
      transform: (font) {
        useTwFace(font);
        if (cjk.westernNoFwid) keepWesternOutOfFwid(font);
      },
    );
  }
  await load(AppTextStyles.punctuationFontFamily, [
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
    await load('MaterialIcons', [
      icons.firstWhere(
        (path) => File(path).existsSync(),
        orElse: () => icons.first,
      ),
    ]);
  }
}

/// 讓字型（`.ttf`／`.otf`，或 `.ttc` 裡的每一套）的 `fwid` 不改英數字：
/// `fwid` 的單一替換裡，輸入是非中日文碼位（[isReaderCjkRune] 以外）的
/// 字形改成換成自己。中日文字、全形標點與沒有碼位的變體字形（例如繁中
/// `locl` 換出來的標點）照舊換成全形。回傳改了幾個字形。只改傳進來的這份
/// 記憶體，不動檔案。
int keepWesternOutOfFwid(Uint8List font) {
  final data = ByteData.sublistView(font);
  String tagAt(int at) => String.fromCharCodes(font.sublist(at, at + 4));
  final faces = <int>[
    if (tagAt(0) == 'ttcf')
      for (var i = 0; i < data.getUint32(8); i++) data.getUint32(12 + 4 * i)
    else
      0,
  ];
  final done = <int>{};
  var changed = 0;
  for (final face in faces) {
    final tables = <String, int>{
      for (var i = 0; i < data.getUint16(face + 4); i++)
        tagAt(face + 12 + 16 * i): data.getUint32(face + 12 + 16 * i + 8),
    };
    final cmap = tables['cmap'];
    final gsub = tables['GSUB'];
    if (cmap == null || gsub == null) continue;
    final western = _westernGlyphs(data, cmap);
    final features = gsub + data.getUint16(gsub + 6);
    final lookups = gsub + data.getUint16(gsub + 8);
    for (var k = 0; k < data.getUint16(features); k++) {
      final record = features + 2 + 6 * k;
      if (tagAt(record) != 'fwid') continue;
      final feature = features + data.getUint16(record + 4);
      for (var j = 0; j < data.getUint16(feature + 2); j++) {
        final lookup =
            lookups +
            data.getUint16(
              lookups + 2 + 2 * data.getUint16(feature + 4 + 2 * j),
            );
        final type = data.getUint16(lookup);
        for (var t = 0; t < data.getUint16(lookup + 4); t++) {
          var table = lookup + data.getUint16(lookup + 6 + 2 * t);
          if (type == 7) {
            if (data.getUint16(table + 2) != 1) continue;
            table += data.getUint32(table + 4);
          } else if (type != 1) {
            continue;
          }
          // 同一份子表可能被幾套字共用；格式 1（整批位移）無法逐字改，略過。
          if (!done.add(table) || data.getUint16(table) != 2) continue;
          final covered = _coverage(data, table + data.getUint16(table + 2));
          for (final (index, glyph) in covered.indexed) {
            if (!western.contains(glyph)) continue;
            final at = table + 6 + 2 * index;
            if (data.getUint16(at) == glyph) continue;
            data.setUint16(at, glyph);
            changed++;
          }
        }
      }
    }
  }
  return changed;
}

/// `cmap`（格式 12，沒有時用格式 4）裡由非中日文碼位對到的字形。
Set<int> _westernGlyphs(ByteData data, int cmap) {
  int? format4;
  for (var i = 0; i < data.getUint16(cmap + 2); i++) {
    final sub = cmap + data.getUint32(cmap + 4 + 8 * i + 4);
    switch (data.getUint16(sub)) {
      case 12:
        return {
          for (var g = 0; g < data.getUint32(sub + 12); g++)
            for (
              var cp = data.getUint32(sub + 16 + 12 * g);
              cp <= data.getUint32(sub + 20 + 12 * g);
              cp++
            )
              if (!isReaderCjkRune(cp))
                data.getUint32(sub + 24 + 12 * g) +
                    cp -
                    data.getUint32(sub + 16 + 12 * g),
        };
      case 4:
        format4 ??= sub;
    }
  }
  final sub = format4;
  if (sub == null) return {};
  final segments = data.getUint16(sub + 6) ~/ 2;
  final ends = sub + 14;
  final starts = ends + 2 * segments + 2;
  final deltas = starts + 2 * segments;
  final ranges = deltas + 2 * segments;
  final result = <int>{};
  for (var s = 0; s < segments; s++) {
    final start = data.getUint16(starts + 2 * s);
    final end = data.getUint16(ends + 2 * s);
    final delta = data.getUint16(deltas + 2 * s);
    final range = data.getUint16(ranges + 2 * s);
    for (var cp = start; cp <= end && cp != 0xFFFF; cp++) {
      if (isReaderCjkRune(cp)) continue;
      var glyph = cp;
      if (range != 0) {
        glyph = data.getUint16(ranges + 2 * s + range + 2 * (cp - start));
        if (glyph == 0) continue;
      }
      result.add((glyph + delta) & 0xFFFF);
    }
  }
  return result;
}

/// OpenType 覆蓋表依序列出的字形（第 i 個對到子表的第 i 筆）。
List<int> _coverage(ByteData data, int coverage) {
  final count = data.getUint16(coverage + 2);
  return switch (data.getUint16(coverage)) {
    1 => [for (var i = 0; i < count; i++) data.getUint16(coverage + 4 + 2 * i)],
    2 => [
      for (var r = 0; r < count; r++)
        for (
          var g = data.getUint16(coverage + 4 + 6 * r);
          g <= data.getUint16(coverage + 6 + 6 * r);
          g++
        )
          g,
    ],
    _ => const [],
  };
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

/// 把整棵繪圖樹重畫一次，不推進時鐘、不排新的一格。
void _repaint(WidgetTester tester) {
  void visit(RenderObject object) {
    object.markNeedsPaint();
    object.visitChildren(visit);
  }

  for (final view in tester.binding.renderViews) {
    visit(view);
  }
  tester.binding.rootPipelineOwner.flushPaint();
}

/// 把 [of] 所在的畫面（預設整個畫面，含對話框）存成 [dir]（預設
/// [screenshotDir]）裡的 `<name>.png`，回傳檔案。
///
/// 陰影照手機上的樣子畫：元件測試預設把陰影畫成實心黑線（滑桿圓鈕、浮起的
/// 工具列一圈黑框），只在拍的這一下換回真的陰影。
Future<File> saveScreenshot(
  WidgetTester tester,
  String name, {
  Finder? of,
  Directory? dir,
}) async {
  final shadowsOff = debugDisableShadows;
  debugDisableShadows = false;
  final File? saved;
  try {
    _repaint(tester);
    var renderObject = tester.renderObject(of ?? find.byType(View).first);
    while (!renderObject.isRepaintBoundary) {
      renderObject = renderObject.parent!;
    }
    final layer = renderObject.debugLayer! as OffsetLayer;
    final folder = dir ?? screenshotDir;
    final file = File('${folder.path}${Platform.pathSeparator}$name.png');
    saved = await tester.runAsync(() async {
      final image = await layer.toImage(renderObject.paintBounds);
      final bytes = await imageBytesAndDispose(
        image,
        format: ui.ImageByteFormat.png,
      );
      await folder.create(recursive: true);
      return file.writeAsBytes(bytes);
    });
  } finally {
    // 測試結束時會檢查這個值沒被改過。
    debugDisableShadows = shadowsOff;
    _repaint(tester);
  }
  if (saved == null) throw StateError('截圖未寫入 $name');
  return saved;
}
