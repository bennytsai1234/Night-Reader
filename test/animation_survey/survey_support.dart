// 全 App 動畫巡檢的共用工具。
//
// 每一區一個 `<區>_survey_test.dart`，整區在同一個 testWidgets 裡用
// [runSurvey] 依序操作，每個操作呼叫一次 [surveyStep]：先做動作，再用固定的
// 時鐘一幀一幀推到畫面停下來，每幀讀實際畫上去的位置、大小與透明度
// （`survey_samples.dart`）。範例是 `tabs_survey_test.dart`。桌機時間只供比較
// 工作量（ADR 0036）。
//
// 巡檢用 `bash tool/animation_survey/run_all.sh [區 ...]`，淺色、深色各查一次，
// 印出收尾跳變與過程跳變（`JUMP` 開頭的行）。--metrics 不取樣，只量工作量。
// 單跑一區：
// `SURVEY_DRY=1 tool/flutter_test.sh --run-skipped -t animation_survey test/animation_survey/tabs_survey_test.dart`
//
//   SURVEY_MODE=light|dark   淺色或深色（預設 light）
//   SURVEY_DRY=1             不取樣、不寫檔，只把流程跑過、印出每步的結果（寫腳本時用）
//   SURVEY_ONLY=鍵,鍵        只取樣這幾步（例如 `shelf15,shelf18`），其他步照做、不取樣不印
//   SURVEY_GLYPH=1           量動畫中繪製執行緒補建字貼圖的時間（要加
//                            --enable-impeller --enable-vmservice；一次只能量
//                            一個 SURVEY_ONLY 鍵，因為字貼圖整個程序共用，前面
//                            畫過的字後面量不到；不和 FRAME_GC=1 一起開）。
//                            開這個時不做暖身：暖身會先畫過同一段，正式量就
//                            量不到新字。同一行的主執行緒時間是第一次跑的、
//                            偏大，只當參考；看補建字貼圖那一項。
//
// 每一步的逐幀數值（samples.json）與每幀時間（meta.json）寫到 NR_SURVEY_ROOT
// 下的 samples/<步驟>-<淺深>/，單跑一區時寫到系統暫存區（路徑印在輸出）。每步
// 印一行 SURVEY，並附加到同一份 survey-manifest.jsonl。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:night_reader/shared/widgets/book/chapter_scrollbar.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:provider/provider.dart';

import '../../tool/button_shift/measure.dart';
import '../support/animation_io_guard.dart';
import '../support/app_harness.dart';
import '../support/frame_budget.dart';
import '../support/glyph_atlas.dart';
import '../support/navigation_budget.dart';
import '../support/survey_frames.dart';
import 'survey_samples.dart';

export '../support/survey_frames.dart' show surveyMaxFrames;

final String surveyMode = Platform.environment['SURVEY_MODE'] ?? 'light';
final bool surveyDry = Platform.environment['SURVEY_DRY'] == '1';

/// `SURVEY_GLYPH=1` 時量動畫中繪製執行緒補建字貼圖的時間（`glyph_atlas.dart`）。
final bool surveyGlyph = Platform.environment['SURVEY_GLYPH'] == '1';

/// `SURVEY_ONLY` 列的步驟鍵；沒設時每一步都錄。
final Set<String>? _only = Platform.environment['SURVEY_ONLY']
    ?.split(',')
    .map((k) => k.trim())
    .where((k) => k.isNotEmpty)
    .toSet();

/// 開 `SURVEY_GLYPH` 時的檢查：一次只能量一個鍵，要取樣，不和 `FRAME_GC`
/// 一起開（兩個都要改時間軸的設定）。
void _checkSurveyGlyph() {
  if (!surveyGlyph) return;
  if (_only == null || _only!.length != 1) {
    fail(
      'SURVEY_GLYPH=1 要同時給 SURVEY_ONLY 只有一個鍵：字貼圖整個程序共用，'
      '同一程序前面畫過的字，後面再量就沒有新字（一次一個程序量一個鍵）',
    );
  }
  if (surveyDry) fail('SURVEY_GLYPH=1 要取樣，不能同時 SURVEY_DRY=1');
  if (frameGc) fail('SURVEY_GLYPH=1 不能和 FRAME_GC=1 一起開：兩者都要改時間軸的設定');
}

/// 每一區的 `main` 一開始呼叫：一區整個是一個測試，慢的電腦（例如 Linux
/// 筆電）錄書架這種幾十步的區要超過測試預設的 10 分鐘上限，放寬到 1 小時。
void surveyTimeout() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  if (binding is AutomatedTestWidgetsFlutterBinding) {
    binding.defaultTestTimeout = const Timeout(Duration(hours: 1));
  }
}

/// 按巡檢的固定時間步長，取最接近指定時長的格數。
int surveyFrames(Duration duration) =>
    (duration.inMicroseconds / surveyTick.inMicroseconds).round();

/// 每一步的逐幀數值與每幀時間：巡檢時在 NR_SURVEY_ROOT 的 samples 底下，
/// 單跑一區時在系統暫存區開一輪（`collect.py` 用 NR_SURVEY_ROOT 指向它）。
final Directory surveySamplesDir = _samplesDir();

Directory _samplesDir() {
  final env = Platform.environment['NR_SURVEY_ROOT'];
  final root = env != null && env.isNotEmpty
      ? Directory(env)
      : Directory.systemTemp.createTempSync('night-reader-survey.');
  if (env == null || env.isEmpty) {
    stdout.writeln('逐幀數值寫入 ${root.path}（NR_SURVEY_ROOT）');
  }
  return Directory('${root.path}${Platform.pathSeparator}samples')
    ..createSync(recursive: true);
}

final _timeouts = <String>[];

/// 暖身中：[surveyStep] 照做動作、推到停下，但不取樣、不印。
bool _warming = false;
final _requestedSteps = <String>[];

/// 跑一區：開整個 App（淺色或深色照 [surveyMode]，書架有書、有一個假書源
/// 網站），先把 [steps] 整個跑一次暖身（電腦上第一次跑一段程式含編譯時間，
/// 手機上沒有），拆掉 App、偏好設定還原後重開，再跑一次正式錄。
/// [steps] 要能從剛開好 App 的書架開始重跑：改過的設定照常，資料庫裡的書與
/// 書源不要刪。乾跑加 `SURVEY_WARM=1` 才暖身。[launch] 換掉開 App 的方式（錄開
/// App 進場用），預設 [pumpApp]。[seed] 在開 App 前多放的資料（例如書架多幾本）。
Future<void> runSurvey(
  WidgetTester tester, {
  Map<String, Object> prefs = const {},
  required Future<void> Function() steps,
  Future<void> Function()? launch,
  Future<void> Function()? seed,
}) async {
  _checkSurveyGlyph();
  _requestedSteps.clear();
  _timeouts.clear();
  final open = launch ?? () => pumpApp(tester);
  setUpPhone(tester);
  await tester.runAsync(() async {
    await setUpApp(
      prefs: {'themeMode': surveyMode, ...prefs},
      databaseInIsolate: true,
    );
    await seedLibrary();
    await seedSiteSource();
    await installFakeSite();
    await seed?.call();
    if (measureButtons) await seedMarks();
  });
  // SURVEY_WARM=1：乾跑也先暖身（只量時間時，要和巡檢一樣先暖身）。
  // 量字貼圖時不暖身：暖身會把同一段動畫先畫過一次，正式量就量不到新字。
  if (!surveyGlyph &&
      (!surveyDry || Platform.environment['SURVEY_WARM'] == '1')) {
    _warming = true;
    try {
      await open();
      await rest(tester);
      await steps();
    } finally {
      _warming = false;
    }
    await _pauseWarmupDownloads(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester, const Duration(milliseconds: 300));
    await tester.runAsync(
      () => resetPrefs({'themeMode': surveyMode, ...prefs}),
    );
  }
  await open();
  await rest(tester);
  await steps();
  await tearDownApp(tester);
  if (measureButtons) {
    finishButtonReplay();
  } else {
    // 用開始取樣時的清單核對輸出，兩色同時少印一步也要報錯。
    // ignore: avoid_print
    print('SURVEY_DONE ${_requestedSteps.join(' ')}');
  }
  if (_timeouts.isNotEmpty) fail('巡檢逾時：${_timeouts.join('、')}');
}

/// 暖身那次開 App 後，書架補下載排的任務會一直跑進正式錄（每秒排程、抓
/// 章節失敗、寫失敗紀錄），混進每一區的數字。全部暫停、等排程停下；暫停的
/// 任務正式錄那次開 App 也不會被書架補下載排回去（ADR 0008）。
Future<void> _pauseWarmupDownloads(WidgetTester tester) async {
  final downloads = DownloadService();
  final tasks = [...downloads.tasks];
  for (final task in tasks) {
    downloads.pauseTask(task.bookUrl);
  }
  var waited = 0;
  while (downloads.isDownloading && waited < 100) {
    await settle(tester, const Duration(milliseconds: 100));
    waited++;
  }
  // ignore: avoid_print
  print(
    'SURVEY 暖身留下的下載：${tasks.length} 個任務已暫停，'
    '排程${downloads.isDownloading ? '還在跑' : '已停'}（等了 ${waited * 100}ms）',
  );
}

bool _routeMoving() {
  for (final e in find.byType(Navigator).evaluate()) {
    final nav = (e as StatefulElement).state as NavigatorState;
    if (nav.userGestureInProgress) return true;
  }
  // 換頁走 App 的轉場元件（私有類別，照名字找，用 dynamic 讀它的 route）。
  for (final e
      in find
          .byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_AppTransition',
            skipOffstage: false,
          )
          .evaluate()) {
    final route = (e.widget as dynamic).route as ModalRoute<Object?>;
    final a = route.animation;
    final s = route.secondaryAnimation;
    if ((a != null && a.isAnimating) || (s != null && s.isAnimating)) {
      return true;
    }
  }
  return false;
}

bool _tabSwitching() => find
    .byType(AppTransitionSwitch)
    .evaluate()
    .any((e) => (e.widget as AppTransitionSwitch).outgoing != null);

bool _scrolling() {
  for (final e in find.byType(Scrollable).evaluate()) {
    final state = (e as StatefulElement).state as ScrollableState;
    if (state.position.isScrollingNotifier.value) return true;
  }
  return false;
}

/// 這一格畫面在哪一段。
String surveyPhase() {
  if (_routeMoving()) return '換頁';
  if (_tabSwitching()) return '換分頁';
  // 空白的紙排在最後：紙蓋著時別的東西在動（紙淡入、換頁）就是動畫中。
  final veil = veilPhase(distinguishSkeleton: true);
  // 骨架收住（停在最深、沒有動畫在走，例如閱讀器開書的開頭）時畫面靜止。
  final ticking = SchedulerBinding.instance.transientCallbackCount > 0;
  if (veil == '紙上骨架' && !ticking) return '骨架停住';
  if (veil != null && veil != '紙') return veil;
  if (skeletonRevealing()) return '換場';
  if (skeletonShown()) return ticking ? '骨架' : '骨架停住';
  if (_scrolling()) return '捲動';
  if (SchedulerBinding.instance.transientCallbackCount > 0) return '動畫';
  return veil ?? '靜止';
}

/// 畫面停下來了：沒有換頁、骨架、紙、捲動，也沒有任何動畫在走（選單與
/// 面板的滑入、開關這類小動畫都是 ticker）。書架靜止時沒有常駐的 ticker。
bool surveyQuiet() =>
    !_routeMoving() &&
    !_tabSwitching() &&
    visibleVeil() == null &&
    !skeletonRevealing() &&
    !skeletonShown() &&
    !_scrolling() &&
    SchedulerBinding.instance.transientCallbackCount == 0;

/// 做 [action]，再逐格錄到 [until]（預設 [surveyQuiet]）成立後多錄 [surveyTailFrames]
/// 格。[key] 是這步的代號（英數字，不能有 `-`），[label] 是給人看的名稱。
/// [onFrame] 在每格開始前呼叫，拖動這類手勢一格送一步（見 [dragOnFrames]）。
/// [paintFirst] 在量字貼圖時先把目前畫面的字畫進貼圖（手機上早就畫過）；
/// 開 App 這一步還沒有靜止畫面，給 false。
Future<void> surveyStep(
  WidgetTester tester, {
  required String area,
  required String key,
  required String label,
  required Future<void> Function() action,
  bool Function()? until,
  Future<void> Function(int frame)? onFrame,
  bool paintFirst = true,
  // 點下去後要等資料才推頁面的，第一格畫面還沒動；至少錄 20 格（約 0.17 秒）。
  int minFrames = 20,
  int maxFrames = surveyMaxFrames,
}) async {
  assert(!key.contains('-'), '步驟鍵不能有 -：$key');
  final stop = SurveyStop(
    until ?? surveyQuiet,
    minFrames: minFrames,
    maxFrames: maxFrames,
  );
  void checkTimeout() {
    if (stop.timedOut) {
      _timeouts.add('${_warming ? "暖身 " : ""}$area/$key（${stop.frames} 格）');
    }
  }

  if (measureButtons) {
    await measureStep(
      tester,
      area: area,
      key: key,
      label: label,
      action: action,
      stop: stop,
      onFrame: onFrame,
      quiet: surveyQuiet,
    );
    return;
  }

  final recording = !_warming && (_only?.contains(key) ?? true);
  if (recording) _requestedSteps.add('$area/$key');
  final measureGlyph = surveyGlyph && recording && !surveyDry;
  GlyphAtlasClock? glyph;
  if (measureGlyph) {
    glyph = await GlyphAtlasClock.start(tester);
    if (paintFirst) await paintOnce(tester);
    await glyph.reset(tester);
  }
  // 逐幀數值（`survey_samples.dart`）：第 -1 幀是做動作之前。
  final sampler = recording && !surveyDry ? SurveySampler(tester) : null;
  sampler?.sample(-1);
  final clock = Stopwatch()..start();
  try {
    await action();
    final tapMicros = clock.elapsedMicroseconds;
    if (!recording) {
      // 暖身建立的檔案物件在正式量測時仍要能追蹤同步讀寫。不量的步驟每幀
      // 多給一點真實時間：搜尋在書源 isolate 裡照真實時間跑，機器快時只推
      // 假時鐘會推滿上限還沒搜完。
      await SyncIoGuard.run(
        (_) => stop.pump(tester, (i) async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 2)),
          );
          await onFrame?.call(i);
        }),
      );
      checkTimeout();
      await rest(tester);
      return;
    }
    final result = await recordFrames(
      tester,
      frameDuration: surveyTick,
      until: stop.call,
      note: surveyPhase,
      onFrame: onFrame,
      afterFrame: sampler == null && glyph == null
          ? null
          : (i) async {
              sampler?.sample(i);
              if (glyph != null) {
                // 字貼圖只在拍圖時才建：每幀拍一張不存的圖，照手機的畫法建字。
                glyph.mark();
                await paintOnce(tester);
              }
            },
      tailFrames: surveyTailFrames,
      realAsync: true,
    );
    final costs = [for (final c in result) c.total / 1000];
    // 畫面在變的幀（ADR 0037，`frame_budget.dart` 照圖層判斷）。
    final moving = [for (final c in result) c.moving];
    final phases = [for (final c in result) c.note ?? ''];
    // 每格重建幾個元件（`frame_budget.dart`）：動畫自己每格一～十幾個是預期，
    // 上百個是動畫中在重建整頁或整組內容。
    final rebuiltFrames = [for (final c in result) c.rebuilt];
    // ignore: avoid_print
    print(describeFrames('$area/$key', result, tapMicros: tapMicros));
    if (costs.isEmpty) throw StateError('$area/$key 沒有量到任何一幀');
    final glyphFrames = glyph == null
        ? null
        : await glyph.perFrame(tester, costs.length);
    if (sampler != null) {
      final dir = Directory(
        '${surveySamplesDir.path}${Platform.pathSeparator}$key-$surveyMode',
      )..createSync(recursive: true);
      File('${dir.path}${Platform.pathSeparator}meta.json').writeAsStringSync(
        jsonEncode({
          'tapMs': tapMicros / 1000,
          'frameMs': surveyTick.inMicroseconds / 1000,
          'phases': phases,
          ...frameMeta(result),
          if (glyphFrames != null) ...{
            'glyph': glyphFrames.fresh,
            'glyphAtlas': glyphFrames.atlas,
          },
        }),
      );
      sampler.write(
        File('${dir.path}${Platform.pathSeparator}samples.json'),
        phases: phases,
        moving: moving,
      );
    }
    // 照 ADR 0036、0037：操作和第一格合計另列。
    // 換頁最後一幀段落已經是「靜止」、畫面還在變，
    // 所以照圖層量到的畫面變化判斷，不照段落名稱。
    final limit = frameLimit.inMicroseconds / 1000;
    final animatedIndices = [
      for (final (i, _) in costs.indexed)
        if (i > 0 && moving[i]) i,
    ];
    final animated = [for (final i in animatedIndices) costs[i]];
    final peak = animated.fold<double>(0, (a, b) => a > b ? a : b);
    final over = animated.where((c) => c > limit).length;
    double glyphAt(int i) => glyphFrames != null && i < glyphFrames.fresh.length
        ? glyphFrames.fresh[i]
        : 0;
    final glyphTotal = animatedIndices.fold<double>(
      0,
      (sum, i) => sum + glyphAt(i),
    );
    var glyphPeak = 0.0;
    var glyphPeakFrame = animatedIndices.isEmpty ? 0 : animatedIndices.first;
    for (final i in animatedIndices) {
      final value = glyphAt(i);
      if (value > glyphPeak) {
        glyphPeak = value;
        glyphPeakFrame = i;
      }
    }
    var rebuiltTotal = 0;
    var rebuiltPeak = 0;
    var rebuiltPeakFrame = 0;
    for (final i in animatedIndices) {
      if (i >= rebuiltFrames.length) continue;
      rebuiltTotal += rebuiltFrames[i];
      if (rebuiltFrames[i] > rebuiltPeak) {
        rebuiltPeak = rebuiltFrames[i];
        rebuiltPeakFrame = i;
      }
    }
    // ignore: avoid_print
    print(
      'SURVEY $area/$key 「$label」 $surveyMode 格數=${costs.length} '
      '${responseSummary(tapMicros, (costs.first * 1000).round(), frameLimit)} 動畫中最忙=${peak.toStringAsFixed(1)}ms '
      '動畫中超過${limit}ms=$over格'
      '${rebuiltFrames.isEmpty || animatedIndices.isEmpty ? '' : ' 動畫中重建=合計 '
                '$rebuiltTotal 個／最多 $rebuiltPeak 個（第 $rebuiltPeakFrame 格）'}'
      '${measureGlyph ? ' 動畫中補建字貼圖=合計 '
                '${glyphTotal.toStringAsFixed(1)}ms／最重 '
                '${glyphPeak.toStringAsFixed(1)}ms'
                '${animatedIndices.isEmpty ? '' : '（第 $glyphPeakFrame 格）'}' : ''}'
      '${sampler == null || sampler.mismatches == 0 ? '' : ' 畫時位移改讀圖層=${sampler.mismatches}'}'
      '${stop.timedOut ? ' 停不下來' : ''}',
    );
    if (sampler != null) {
      File(
        '${surveySamplesDir.path}${Platform.pathSeparator}survey-manifest.jsonl',
      ).writeAsStringSync(
        '${jsonEncode({'area': area, 'key': key, 'label': label, 'mode': surveyMode, 'timedOut': stop.timedOut})}\n',
        mode: FileMode.append,
      );
    }
    checkTimeout();
    await rest(tester);
  } finally {
    sampler?.dispose();
    if (glyph != null) await glyph.dispose(tester);
  }
}

/// 開 App 這一步：整個 App 從無到有，錄到書架建出來、進場播完（骨架換成
/// 內容、收尾也做完）。和 [pumpApp] 同一套建置，差別只在這一步是錄下來的。
/// 當 [runSurvey] 的 `launch` 用。
Future<void> surveyLaunchStep(
  WidgetTester tester,
  String area,
  String key,
  String label, {
  required int expectedBooks,
}) async {
  await surveyStep(
    tester,
    area: area,
    key: key,
    label: label,
    action: () => startApp(tester),
    paintFirst: false,
    until: () {
      final shelf = find.byType(BookshelfPage).evaluate();
      if (shelf.isEmpty) return false;
      return LaunchEntrance.maybeOf(shelf.first)?.isFinished ?? false;
    },
  );
  // 在量測外核對資料量和真正顯示的內容，不要求懶載入的書卡全數建立。
  final shelf = tester.element(find.byType(BookshelfPage));
  expect(shelf.read<BookshelfProvider>().books, hasLength(expectedBooks));
  expect(find.text('夜雨聽書').hitTestable(), findsOneWidget);
}

/// 把即將點到的列捲離浮動頁首，等位置更新完再按。
Future<void> showSurveyTarget(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pump();
}

/// 連續 [frames] 格「條件成立而且畫面也停了」才算停下（擋住還在動的中途）。
bool Function() surveySteady(bool Function() ok, {int frames = 40}) {
  var run = 0;
  return () {
    run = ok() && surveyQuiet() ? run + 1 : 0;
    return run >= frames;
  };
}

/// 快速捲軸的拖曳鈕（[ChapterScrollbar] 裡有垂直拖動的那一個）。
Finder get chapterThumb => find.descendant(
  of: find.byType(ChapterScrollbar),
  matching: find.byWidgetPredicate(
    (w) => w is GestureDetector && w.onVerticalDragStart != null,
  ),
);

/// 拖動手勢：從 [from] 開始，在 [frames] 格內等速移動 [delta] 後放開，一格
/// 送一步，交給 [surveyStep] 的 `onFrame`。動作本身（`action`）傳空函式，
/// `minFrames` 給 `frames + 2`，不然手勢還沒開始畫面就被當成停了。
Future<void> Function(int frame) dragOnFrames(
  WidgetTester tester, {
  required Offset Function() from,
  required Offset delta,
  int frames = 12,
}) {
  TestGesture? gesture;
  return (frame) async {
    if (frame == 0) {
      gesture = await tester.startGesture(
        from(),
        kind: PointerDeviceKind.touch,
      );
    } else if (frame <= frames) {
      await gesture!.moveBy(delta / frames.toDouble());
    } else if (frame == frames + 1) {
      await gesture!.up();
    }
  };
}
