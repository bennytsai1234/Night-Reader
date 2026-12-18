// 逐格錄影：做成動畫儀表板放進對話（`animation-dashboard` 技能）。一格一格推進（預設 8.3ms，使用者手機 120Hz 的一格），每格記下畫面、這格在哪一段、主執行緒花了
// 多久（同 `frame_budget.dart`），之後用 `tool/frame_viewer/build.py` 做成
// 頁面。
//
// 在 `test/_screens/`（git 忽略）寫一個臨時測試，每個候選、淺色深色各錄一段，
// 名稱用「<候選>-<變化>-<light|dark>」（沒有變化就省略那一段，例如
// `beta-light`）：
//
//   testWidgets('launch', (tester) async {
//     setUpPhone(tester);
//     await tester.runAsync(() => setUpApp(databaseInIsolate: true));
//     ...
//     await recordAnimation(
//       tester,
//       name: 'b1200-g100-light',
//       phase: () => ...,           // 這格在哪一段，例如「長出」「呼吸」
//       until: () => finished,      // 動畫播完
//       realAsync: true,            // 整個 App（資料庫在另一個 isolate）
//     );
//   });
//
// 跑法：`tool/flutter_test.sh test/_screens/<檔名>_test.dart`。檔案寫在
// [frameRecordingDir]/<名稱>/：`frames.rgba`（每格原始像素接在一起，手機邏輯
// 尺寸）與 `meta.json`。量到的是電腦上 debug 模式的時間，看的是尖峰落在哪
// 一段，不是手機上的毫秒數；存畫面時讓出了真實時間，資料庫回應落在哪一格
// 會和只量成本時差一兩格。第一次開整個 App 含 debug 的編譯成本，先開一次
// 暖身再錄。加 `FRAME_GC=1` 與 `--enable-vmservice` 時另外記下每格裡回收
// 記憶體停住多久（`frame_budget.dart` 的 FRAME_GC），頁面上多一排「回收記憶體」；
// 每格也記下重建了幾個元件（`rebuilt`），頁面上多一排「重建元件數」。
// 資料庫和 App 一樣在另一個 isolate（`setUpApp` 的 `databaseInIsolate`），每格
// 的時間裡沒有 SQL，只有送查詢、收結果；每格只讓出一次真實時間，回覆落在哪
// 一格和手機不完全一樣。每格存畫面要對整棵圖層重新組一次、多畫一張整個畫面，
// 之後每一格量到的時間比只量時間（`test/frame_budget/`）多 0.3–0.5ms；貼著
// 上限的格子要不要修，照 `test/frame_budget/` 的數字。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'frame_budget.dart';
import 'frame_capture.dart';

/// 整批錄影共用當輪清單。Linux 單獨錄影時每次建立新目錄，讓回放工具找到它。
final Directory frameRecordingDir = _recordingRoot();

Directory _recordingRoot() {
  if (!Platform.isLinux) {
    return Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}night-reader-frames',
    );
  }
  final survey = Platform.environment['NR_SURVEY_ROOT'];
  if (survey != null && survey.isNotEmpty) {
    return recordingDirectory(Directory('$survey/tmp/night-reader-frames'));
  }
  final dir = recordingDirectory(
    Directory('/var/tmp').createTempSync('night-reader-frames-'),
  );
  Directory('.local').createSync(recursive: true);
  File('.local/last-recording').writeAsStringSync(dir.path);
  stdout.writeln('逐格錄影寫入 ${dir.path}');
  return dir;
}

/// 錄一段動畫，直到 [until] 成立後再多 [tailFrames] 格。[phase] 在每格畫完
/// 時回答畫面在哪一段（頁面上的色條與說明照它分段）。[onFrame]、
/// [realAsync] 同 [recordFrames]。[scale] 是存下的畫面相對邏輯尺寸的比例：
/// 平板這類大畫面一格就有好幾 MB，錄一段動畫上 GB，存成一半大小；設定檔
/// 裡要畫深淺的位置照存下的大小給。
Future<void> recordAnimation(
  WidgetTester tester, {
  required String name,
  required String Function() phase,
  required bool Function() until,
  int tailFrames = 30,
  bool realAsync = false,
  Future<void> Function(int frame)? onFrame,
  Duration frameDuration = const Duration(microseconds: 8333),
  double scale = 1,
  String? pixelAnalyzer,
  double? tapMs,
}) async {
  final dir = Directory(
    '${frameRecordingDir.path}${Platform.pathSeparator}$name',
  );
  Process? analyzer;
  Future<String>? result;
  if (pixelAnalyzer != null) {
    dir.createSync(recursive: true);
    await tester.runAsync(() async {
      final process = await Process.start(pixelAnalyzer, [
        'tool/animation_survey/jumps.py',
        '--stream',
      ]);
      analyzer = process;
      process.stderr.listen(stderr.add);
      result = process.stdout.transform(utf8.decoder).join();
    });
    if (analyzer == null) throw StateError('無法啟動像素判讀');
  }
  final capture = FrameCapture(dir, pixels: analyzer?.stdin, scale: scale);
  final phases = <String>[];
  try {
    final costs = await recordFrames(
      tester,
      until: until,
      tailFrames: tailFrames,
      realAsync: realAsync,
      onFrame: onFrame,
      frameDuration: frameDuration,
      afterFrame: (_) async {
        phases.add(phase());
        await capture.capture(tester);
      },
    );
    await capture.flush(tester);
    if (frameCpu || frameGc) {
      // ignore: avoid_print
      print(
        describeFrames(
          name,
          costs,
          tapMicros: tapMs == null ? null : (tapMs * 1000).round(),
        ),
      );
    }
    Map<String, dynamic>? metrics;
    if (analyzer case final process?) {
      metrics = await tester.runAsync(() async {
        await process.stdin.close();
        final code = await process.exitCode;
        if (code != 0) throw StateError('像素判讀失敗 ($code)');
        return jsonDecode(await result!) as Map<String, dynamic>;
      });
      if (metrics == null) throw StateError('缺少像素判讀結果');
      analyzer = null;
    }
    File('${capture.dir.path}${Platform.pathSeparator}meta.json')
        .writeAsStringSync(
          jsonEncode({
            'pixelMetrics': ?metrics,
            'tapMs': ?tapMs,
            'width': capture.width,
            'height': capture.height,
            'frameMs': frameDuration.inMicroseconds / 1000,
            'phases': phases,
            ...frameMeta(costs),
          }),
        );
  } finally {
    analyzer?.kill();
    capture.close();
  }
}
