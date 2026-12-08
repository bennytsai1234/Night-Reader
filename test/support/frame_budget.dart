// 量動畫期間每一幀主執行緒忙多久（ADR 0018）：宣稱工作已離開主執行緒、
// 或要拿掉一段等待之前，用 test/frame_budget/ 的情境實際量一次。
//
//   flutter test --run-skipped -t frame_budget test/frame_budget
//   FRAME_ATTRIBUTE=1 flutter test --run-skipped -t frame_budget test/frame_budget
//
// 比對改動前後用 `bash tool/frame_budget_compare.sh <改前的提交> <測試檔>`：它把
// 改前開在暫時的 worktree、兩邊各跑一次，並讓同一台電腦上的量測排隊。
//
// 量到的是電腦上 debug 模式的時間，判斷看動畫在動的每一幀有沒有超過
// [frameLimit]（ADR 0036、0037）：最大一幀降了但還超過，一樣是掉幀。畫面
// 有沒有在變，是每一幀量完讀一次畫面的圖層（[_ScreenPrint]）和前一幀比，
// 不拍畫面：拍畫面要對整棵圖層重新組一次、多畫一張整個畫面，之後每一幀
// 都多花 0.3–0.5ms（2026-10-29 開書量測）。
// FRAME_ATTRIBUTE=1 時另外列出尖峰幀裡自己耗時最多（扣掉包在
// 裡面的）的 widget 與 render object，以及重建從哪些 widget 開始（誰呼叫了
// setState）；打開這些紀錄本身會讓數字變大（每排一次重建就印一段堆疊，整棵
// 子樹被搬動、一次排上百個重建時會大上幾十倍），只拿來找是誰。
// FRAME_ATTRIBUTE=2 只列耗時、不記重建起點，數字接近實際。測試環境
// 沒有開書源 isolate（`SourceIsolate.enabled`），書源工作在原地執行，會算進
// 主執行緒。資料庫和 App 一樣在另一個 isolate（`setUpApp` 的
// `databaseInIsolate`）：每一幀的時間裡沒有 SQL；每幀只讓出一次真實時間，
// 接連好幾次查詢的工作會攤在幾幀裡，回覆落在哪一幀和手機不完全一樣。
//
// 摘要另外列出動畫中重建了幾個元件（[debugOnRebuildDirtyWidget]）：動畫
// 自己的 AnimatedBuilder、SlideTransition 每幀一～十幾個是預期，整頁或整組
// 內容重建是上百個。只計數，不記是哪些元件；要看重建起點用
// FRAME_ATTRIBUTE=1。每段摘要另印一行 `FRAME_WORK`：動畫中單幀最多重建、
// 重畫（[debugOnProfilePaint]）幾個；設了 FRAME_GATE 時再加排版幾個
// （[debugPrintLayouts]，每排一個要組一段字，不常開），並和上限檔比
// （[expectWorkWithin]、`work_limits.dart`）。量測從點下去那一下起包在
// `animation_io_guard.dart` 的 zone 裡，動畫中的同步讀寫檔記在
// [FrameCost.syncIo]。要看排版落在哪一段用 FRAME_PHASES=1（或
// FRAME_ATTRIBUTE=2）。
//
//   FRAME_GATE=1 flutter test --run-skipped -t frame_budget test/frame_budget/<檔>
//
//   FRAME_GC=1 flutter test --enable-vmservice …
//   FRAME_CPU=1 flutter test --enable-vmservice …
//
// FRAME_CPU=1 時對動畫中超過上限的幀取 CPU 取樣，列出那一幀裡最花時間的
// 函式（[frameCpu]），查「幀前」這類不在重建裡的工作。
//
// FRAME_GC=1 時另外記下每一幀裡 Dart 回收記憶體幾次、主執行緒因此停住多久：
// 時間已經算在當時那一段裡，這裡標出多出來的是回收。摘要另外數動畫中舊生區
// 回收停頓幾次（只算 CollectOldGeneration，背景標記開始不算）。測試是一幀
// 接一幀直接推進，引擎不會在兩幀之間通知 Dart「有空檔」，手機上趁空檔做的
// 回收（#130 換場途中那 12～13ms）在這裡不會發生，只有新生區滿了才回收。
//
// FRAME_RECORD=<資料夾> 時每段量測順便存下每一幀的畫面（`frame_capture.dart`，
// FRAME_RECORD_SCALE 是畫質，預設 2 倍邏輯像素），一段一個子資料夾：
// `frames.rgba`、`meta.json`（每幀的成本、在不在動、這段的名稱、手指在哪幾格按在哪裡）；
// `tool/frame_budget_compare.sh` 的 FRAME_VIEW=1 用它做改前改後並排的頁面。
// 要加 `--enable-vmservice`：讀像素要讓出真實時間，讀的時候透過 VM service
// 暫停其他 isolate（資料庫），它們的進度才和不錄影時一樣。存畫面每幀多
// 0.3–0.5ms，判斷照不錄影的那次數字。
//
// 第一次量測時（Linux）讀機器的 CPU 頻率上限與加速：上限被壓低或加速關閉
// 時印一行 `FRAME_ENV …`。這種電腦上超過 4.2ms 的幀數會偏高，只比同一時段
// 的改前改後，不跨時段比。

import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:vm_service/vm_service.dart' hide Isolate, Timeline;
import 'package:vm_service/vm_service_io.dart';

import 'animation_io_guard.dart';
import 'frame_capture.dart';
import 'slice_clock.dart';
import 'work_limits.dart';

/// 一幀的成本，單位微秒。
class FrameCost {
  const FrameCost({
    required this.index,
    required this.beforeFrame,
    required this.frame,
    required this.afterFrame,
    required this.async,
    required this.top,
    required this.dirty,
    this.note,
    this.rebuilt = 0,
    this.painted = 0,
    this.laidOut = 0,
    this.syncIo = const [],
    this.moving = false,
    this.scavenges = 0,
    this.scavengeMicros = 0,
    this.oldCollections = 0,
    this.oldGcMicros = 0,
    this.sliceMicros = 0,
    this.cpu = const [],
  });

  final int index;

  /// [frameCpu] 開著時，這一幀（動畫中超過上限的）CPU 取樣的摘要。
  final List<String> cpu;

  /// 這一幀開始前的計時器與 microtask（資料工作多半在這裡）。
  final int beforeFrame;

  /// 動畫、build、layout、paint。
  final int frame;

  /// 這一幀之後的 post-frame callback 與 microtask。
  final int afterFrame;

  /// 讓出真實時間給資料庫等 isolate 時，回到主執行緒的後續工作。
  final int async;

  /// [FRAME_ATTRIBUTE] 開著時，這一幀耗時最多的區塊。
  final List<AggregatedTimedBlock> top;

  /// [FRAME_ATTRIBUTE] 開著時，這一幀被標成要重建的 widget（重建從哪裡
  /// 開始，誰呼叫了 setState 或 markNeedsBuild）與次數。
  final Map<String, int> dirty;

  /// 這一幀畫完時畫面在哪一段（[recordFrames] 的 `note`），例如換頁中、
  /// 骨架、換場。
  final String? note;

  /// 這一幀重建了幾個元件（[debugOnRebuildDirtyWidget]）。動畫自己的
  /// AnimatedBuilder、SlideTransition 每幀一～十幾個是預期，整頁或整組
  /// 內容重建是上百個。
  final int rebuilt;

  /// 這一幀畫了幾個 render object（[debugOnProfilePaint]，每次 `paintChild`
  /// 算一個）。只改圖層透明度、位置的動畫不重畫，可以是 0。
  final int painted;

  /// 這一幀實際重新排版了幾個 render object（[debugPrintLayouts] 印的每一行
  /// 算一個；不用重排、直接回傳的不算）。只在 [frameGate] 或 [frameRecord] 開著時數。
  final int laidOut;

  /// 這一幀裡的同步讀寫檔（`animation_io_guard.dart`）；落在動畫中的是違規。
  final List<SyncIoCall> syncIo;

  /// 畫面在變（ADR 0037 掉幀的定義）：這一幀畫出來的畫面和前一幀或下一幀
  /// 不同（[_ScreenPrint]）。這種幀超過上限，畫面上看得到頓一下；
  /// 下一幀才開始動的那一幀也算，因為它晚了，動畫起步那一下會跳（所以預留
  /// 停頓做完工作要再隔 0.1 秒才開始動）。前後都沒變的是靜止的一幀，再重
  /// 也只是畫面晚一點變，有沒有計時器在跑都一樣。預留停頓裡畫面本來就
  /// 停著（[recordFrames] 的 `visuallyStill`），底下重建再多也看不到，不
  /// 算。
  final bool moving;

  /// [frameGc] 開著時，這一幀裡回收新生區（新建的物件放的地方，回收時把
  /// 還活著的搬走）幾次、共停住多久。
  final int scavenges;
  final int scavengeMicros;

  /// [frameGc] 開著時，這一幀裡回收舊生區幾次、共停住多久（並行標記與清掃
  /// 在別的執行緒上做，不算）。
  final int oldCollections;
  final int oldGcMicros;

  int get gcMicros => scavengeMicros + oldGcMicros;

  /// 這一幀裡閱讀器排版照時間切的那幾片（`slice_clock.dart`）：每格做到
  /// 預算就停，手機上一樣長，不照 2 倍換算（ADR 0036）。
  final int sliceMicros;

  int get total => beforeFrame + frame + afterFrame + async;

  /// 判斷動畫中的幀有沒有超過 [frameLimit] 看這個（ADR 0036）：排版切片照實
  /// 算、其他工作照 2 倍換算到手機，再折回電腦的尺度和 4.2ms 比，也就是
  /// 扣掉排版切片的一半。
  int get judged => total - sliceMicros ~/ 2;

  FrameCost _withMoving(bool value, List<SyncIoCall> io) => FrameCost(
    index: index,
    beforeFrame: beforeFrame,
    frame: frame,
    afterFrame: afterFrame,
    async: async,
    top: top,
    dirty: dirty,
    note: note,
    rebuilt: rebuilt,
    painted: painted,
    laidOut: laidOut,
    syncIo: io,
    moving: value,
    scavenges: scavenges,
    scavengeMicros: scavengeMicros,
    oldCollections: oldCollections,
    oldGcMicros: oldGcMicros,
    sliceMicros: sliceMicros,
    cpu: cpu,
  );

  FrameCost _withCpu(List<String> lines) => FrameCost(
    index: index,
    beforeFrame: beforeFrame,
    frame: frame,
    afterFrame: afterFrame,
    async: async,
    top: top,
    dirty: dirty,
    note: note,
    rebuilt: rebuilt,
    painted: painted,
    laidOut: laidOut,
    syncIo: syncIo,
    moving: moving,
    scavenges: scavenges,
    scavengeMicros: scavengeMicros,
    oldCollections: oldCollections,
    oldGcMicros: oldGcMicros,
    sliceMicros: sliceMicros,
    cpu: lines,
  );

  FrameCost _withGc(Iterable<_GcPause> pauses) => FrameCost(
    index: index,
    beforeFrame: beforeFrame,
    frame: frame,
    afterFrame: afterFrame,
    async: async,
    top: top,
    dirty: dirty,
    note: note,
    rebuilt: rebuilt,
    painted: painted,
    laidOut: laidOut,
    syncIo: syncIo,
    moving: moving,
    scavenges: pauses.where((p) => p.young).length,
    scavengeMicros: pauses
        .where((p) => p.young)
        .fold(0, (sum, p) => sum + p.micros),
    oldCollections: pauses.where((p) => !p.young).length,
    oldGcMicros: pauses
        .where((p) => !p.young)
        .fold(0, (sum, p) => sum + p.micros),
    sliceMicros: sliceMicros,
    cpu: cpu,
  );
}

/// 電腦上動畫中一幀的上限：手機 120Hz 一幀 8.3ms，照 2 倍換算（ADR 0029、0036）。
const Duration frameLimit = Duration(microseconds: 4200);

/// 環境變數 `FRAME_ATTRIBUTE=1` 時列出尖峰幀裡耗時最多的區塊，以及重建從
/// 哪裡開始；`FRAME_ATTRIBUTE=2` 只列耗時、不記重建從哪裡開始。記重建起點
/// 要框架每排一次重建就印一段堆疊，排得多的幀（setState 很多、整棵子樹被
/// 搬動）時間會被灌大好幾毫秒，看哪個元件自己花多少時用 2。
final bool frameAttribution = const {
  '1',
  '2',
}.contains(Platform.environment['FRAME_ATTRIBUTE']);
final bool _rebuildStarts = Platform.environment['FRAME_ATTRIBUTE'] == '1';

/// 環境變數 `FRAME_PHASES=1` 時只列尖峰幀各大階段（BUILD、LAYOUT、PAINT、
/// COMPOSITING、SEMANTICS…）各花多久：不開逐個元件的紀錄，數字幾乎不變大，
/// 看得出多出來的時間落在哪一段。
final bool framePhases = Platform.environment['FRAME_PHASES'] == '1';

/// 環境變數 `FRAME_GC=1` 時記下每一幀的記憶體回收（要加 `--enable-vmservice`）。
final bool frameGc = Platform.environment['FRAME_GC'] == '1';

/// 環境變數 `FRAME_CPU=1` 時，對動畫中超過 [frameLimit] 的幀向 VM 取 CPU
/// 取樣，列出那一幀裡自己花時間最多的函式，以及樣本落在 App 程式（`lib/`）
/// 的哪個函式裡（要加 `--enable-vmservice`）。看「幀前」這類不在重建裡的
/// 工作是誰。每 0.25ms 取一次樣，一幀幾毫秒只有十幾個樣本，看大宗不看細節。
final bool frameCpu = Platform.environment['FRAME_CPU'] == '1';

/// 環境變數 `FRAME_GATE`：`1` 時每段摘要的工作量和上限檔比（[expectWorkWithin]），
/// `update`、`widen` 時寫上限檔（`work_limits.dart`）。沒設是 null。
final String? frameGate = switch (Platform.environment['FRAME_GATE']) {
  final value? when value.isNotEmpty => value,
  _ => null,
};

/// 環境變數 `FRAME_RECORD`：每段量測存下畫面的資料夾（見檔頭）。沒設是 null。
final String? frameRecord = switch (Platform.environment['FRAME_RECORD']) {
  final value? when value.isNotEmpty => value,
  _ => null,
};

/// FRAME_RECORD 存下的畫面相對手機邏輯尺寸的比例（`FRAME_RECORD_SCALE`，預設 2）。
final double frameRecordScale =
    double.tryParse(Platform.environment['FRAME_RECORD_SCALE'] ?? '') ?? 2;

/// FRAME_RECORD 讀像素時用的 VM service 連線（整個測試程序共用一條）。
Future<(VmService, String)>? _recordVm;
var _recordPauseReported = false;
List<String>? _recordOthers;
var _recordCalls = 0;

/// 剛量完的這一幀畫面和前一幀比有沒有變（[_ScreenPrint]），FRAME_RECORD
/// 的錄影照它決定要不要重拍。
var _frameChanged = true;

/// 在 [body] 期間暫停這個測試以外的 isolate（資料庫、書源），結束再恢復；
/// 只恢復自己暫停的。在 [WidgetTester.runAsync] 裡呼叫。
Future<void> _withOthersPaused(Future<void> Function() body) async {
  final (vm, self) = await (_recordVm ??= _connectVm('FRAME_RECORD'));
  // isolate 清單每 60 次才重查一次，不必每幀都問 VM。
  if (_recordOthers == null || ++_recordCalls % 60 == 0) {
    _recordOthers = [
      for (final ref in (await vm.getVM()).isolates ?? const <IsolateRef>[])
        if (ref.id != null && ref.id != self) ref.id!,
    ];
  }
  final others = _recordOthers!;
  // 送出暫停就好，不等它回報停下：閒著的 isolate 本來就沒在跑，處理下一則
  // 訊息前就會先停；在跑的下一次中斷檢查（微秒內）就停。
  Future<void> each(Future<void> Function(String id) call) => Future.wait([
    for (final id in others)
      call(id).catchError((Object _) {
        // 短命的 isolate 剛好結束了；下次重查清單時拿掉。
        _recordOthers = null;
      }),
  ]);
  await each((id) => vm.pause(id));
  if (!_recordPauseReported) {
    _recordPauseReported = true;
    // ignore: avoid_print
    print('FRAME_RECORD 讀像素時暫停其他 isolate ${others.length} 個');
  }
  try {
    await body();
  } finally {
    await each((id) => vm.resume(id));
  }
}

/// FRAME_RECORD 時記下手指按下的位置，頁面在那幾格的畫面上畫圈，看得出按了
/// 什麼。量測輔助在點下去那一下之前呼叫 [watchTaps]；那時按下的記在第 0 幀
/// （點下去之後畫出的第一幀），量測中按下的（拖動這類一幀送一步的手勢）記在
/// 那一幀。位置是畫面寬高的比例。
final _pendingTaps = <Offset>[];
List<Map<String, Object>>? _recordingTaps;
var _tapFrame = 0;
var _watchingTaps = false;

/// 開始記手指按下的位置（[_pendingTaps]）；沒開 FRAME_RECORD 時什麼都不做。
/// [recordFrames] 結束時停。
void watchTaps() {
  if (frameRecord == null || _watchingTaps) return;
  _watchingTaps = true;
  _pendingTaps.clear();
  GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
}

void _stopWatchingTaps() {
  if (!_watchingTaps) return;
  _watchingTaps = false;
  GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
}

void _onPointer(PointerEvent event) {
  if (event is! PointerDownEvent) return;
  final view = WidgetsBinding.instance.platformDispatcher.implicitView!;
  final size = view.physicalSize / view.devicePixelRatio;
  final at = Offset(
    event.position.dx / size.width,
    event.position.dy / size.height,
  );
  final taps = _recordingTaps;
  if (taps == null) {
    _pendingTaps.add(at);
  } else {
    taps.add(_tapAt(_tapFrame, at));
  }
}

Map<String, Object> _tapAt(int frame, Offset at) => {
  'frame': frame,
  'x': (at.dx * 1000).round() / 1000,
  'y': (at.dy * 1000).round() / 1000,
};

/// 逐格錄影與 FRAME_RECORD 的 `meta.json` 共用的每幀量測（毫秒取一位小數）。
Map<String, Object> frameMeta(List<FrameCost> costs) {
  double ms(int micros) => (micros / 100).round() / 10;
  return {
    'limitMs': ms(frameLimit.inMicroseconds),
    'costs': [for (final cost in costs) ms(cost.total)],
    'slice': [for (final cost in costs) ms(cost.sliceMicros)],
    // 排版切片照實算後的時間（[FrameCost.judged]），和上限比的就是它。
    'judged': [for (final cost in costs) ms(cost.judged)],
    // 畫面在變的幀（ADR 0037，照圖層判斷），頁面只在這些幀標出掉幀。
    'moving': [for (final cost in costs) cost.moving],
    // 每格重建了幾個元件；舊的錄影沒有這個欄位，頁面不畫那一排。
    'rebuilt': [for (final cost in costs) cost.rebuilt],
    // 診斷用（`tool/frame_viewer/diagnose.py`）：幀前（計時器、資料回來後的
    // 處理）與讓出真實時間回來後的工作、重畫與排版幾個、同步讀寫檔幾次。
    'before': [for (final cost in costs) ms(cost.beforeFrame + cost.async)],
    'painted': [for (final cost in costs) cost.painted],
    'laidOut': [for (final cost in costs) cost.laidOut],
    'syncIo': [for (final cost in costs) cost.syncIo.length],
    if (frameGc) ...{
      'gcNew': [for (final cost in costs) ms(cost.scavengeMicros)],
      'gcOld': [for (final cost in costs) ms(cost.oldGcMicros)],
    },
  };
}

/// FRAME_RECORD 時每段量測存下的畫面，等 [describeFrames] 給它名稱。照
/// 每一幀對回去：量測輔助常把幾段接起來、前面補一幀「點下去」或切成兩段
/// 才交給摘要，清單本身不是 [recordFrames] 傳回的那一份。
final _recordings = Expando<_Recording>();
var _recordingCount = 0;

class _Recording {
  _Recording(this.capture, this.test, this.frameMs, this.costs);
  final FrameCapture capture;
  final String test;
  final double frameMs;
  final List<FrameCost> costs;

  /// [describeFrames] 給的名稱；一段錄影被切成幾段摘要時用「、」接起來。
  String? label;

  /// 手指按下的幀與位置（[watchTaps]）。
  List<Map<String, Object>> taps = const [];

  /// 點下去那一下（量測輔助補在最前面、第 -1 幀）主執行緒花的時間；
  /// 直接逐幀量、沒有點的段落是 null。
  int? tapMicros;

  /// 寫 `meta.json`；量完還沒有摘要時 [label] 是 null。
  void write() {
    File('${capture.dir.path}${Platform.pathSeparator}meta.json')
        .writeAsStringSync(
          jsonEncode({
            'test': test,
            'label': label,
            'width': capture.width,
            'height': capture.height,
            'frameMs': frameMs,
            'phases': [for (final cost in costs) cost.note ?? ''],
            if (tapMicros case final tap?) 'tapMs': (tap / 100).round() / 10,
            if (taps.isNotEmpty) 'taps': taps,
            ...frameMeta(costs),
          }),
        );
  }
}

var _frameEnvironmentReported = false;

/// 第一次量測時讀 CPU 的頻率上限與加速，受限時印一行 `FRAME_ENV …`。
/// 只讀 `/sys`，不改系統設定；讀不到就不印。同一台機器上超過 4.2ms 的
/// 幀數會跟著負載與頻率跳動，受限時只比同一時段的改前改後。
void _reportFrameEnvironmentOnce() {
  if (_frameEnvironmentReported) return;
  _frameEnvironmentReported = true;
  if (!Platform.isLinux) return;
  String? read(String path) {
    try {
      return File(path).readAsStringSync().trim();
    } on FileSystemException {
      return null;
    }
  }

  final online = read('/sys/devices/system/cpu/online');
  final cpus = <int>{};
  for (final part in (online ?? '').split(',')) {
    final bounds = part.split('-');
    final from = int.tryParse(bounds.first);
    final to = bounds.length > 1 ? int.tryParse(bounds.last) : from;
    if (from == null || to == null || to < from) continue;
    for (var cpu = from; cpu <= to && cpu - from < 1024; cpu++) {
      cpus.add(cpu);
    }
  }
  int? bestCap;
  int? bestInfo;
  var bestRatio = -1;
  for (final cpu in cpus) {
    final base = '/sys/devices/system/cpu/cpu$cpu/cpufreq';
    final cap = int.tryParse(read('$base/scaling_max_freq') ?? '');
    final info = int.tryParse(read('$base/cpuinfo_max_freq') ?? '');
    if (cap == null || info == null || info <= 0) continue;
    final ratio = cap * 1000000 ~/ info;
    if (ratio > bestRatio) {
      bestRatio = ratio;
      bestCap = cap;
      bestInfo = info;
    }
  }
  final boost = read('/sys/devices/system/cpu/cpufreq/boost');
  final frequencyLimited = bestCap != null && bestCap < bestInfo!;
  if (!frequencyLimited && boost != '0') return;
  final parts = [
    if (frequencyLimited)
      '頻率上限 $bestCap／$bestInfo（${bestCap * 100 ~/ bestInfo}%）',
    if (boost == '0') '加速關閉' else if (boost == '1') '加速開啟',
  ];
  // ignore: avoid_print
  print(
    'FRAME_ENV ${parts.join('、')}：超過 '
    '${frameLimit.inMicroseconds / 1000}ms 的幀數會偏高，只比同一時段的改前改後',
  );
}

/// 連上這個測試自己的 VM service（[FRAME_GC]、[FRAME_CPU] 共用）。
Future<(VmService, String)> _connectVm(String flag) async {
  final http = (await Service.getInfo()).serverUri;
  if (http == null) {
    throw StateError(
      '$flag=1 要加 --enable-vmservice：flutter test --enable-vmservice …',
    );
  }
  final path = http.path.endsWith('/') ? http.path : '${http.path}/';
  final vm = await vmServiceConnectUri(
    http.replace(scheme: 'ws', path: '${path}ws').toString(),
  );
  return (vm, Service.getIsolateId(Isolate.current)!);
}

/// [frameCpu]：錄完後照每一幀的時間區間取回 CPU 取樣。
class _CpuProfile {
  _CpuProfile._(this._vm, this._isolate);

  final VmService _vm;
  final String _isolate;

  static Future<_CpuProfile> start() async {
    final (vm, isolate) = await _connectVm('FRAME_CPU');
    await vm.setFlag('profile_period', '250');
    await vm.clearCpuSamples(isolate);
    return _CpuProfile._(vm, isolate);
  }

  /// 每個 [windows]（[Timeline.now] 的時鐘的起訖）裡的樣本：自己花最多的前
  /// 6 個函式，與最靠近堆疊頂端的 App 函式前 6 個（各附樣本數）。整段只向
  /// VM 要一次：每要一次 VM 都要把整個 App 的函式表整理一遍，逐幀要的話
  /// 幾十幀就要好幾分鐘。
  Future<List<List<String>>> top(List<(int, int)> windows) async {
    if (windows.isEmpty) return const [];
    final from = windows.map((w) => w.$1).reduce(math.min);
    final to = windows.map((w) => w.$2).reduce(math.max);
    final samples = await _vm
        .getCpuSamples(_isolate, from, to - from)
        .timeout(
          const Duration(minutes: 2),
          onTimeout: () => throw StateError('FRAME_CPU：VM 兩分鐘內沒交回取樣'),
        );
    final functions = samples.functions ?? const <ProfileFunction>[];
    final all = samples.samples ?? const <CpuSample>[];
    return [
      for (final (start, end) in windows)
        _summarize(
          functions,
          all.where((s) {
            final t = s.timestamp ?? -1;
            return t >= start && t < end;
          }),
        ),
    ];
  }

  static List<String> _summarize(
    List<ProfileFunction> functions,
    Iterable<CpuSample> list,
  ) {
    String nameOf(int index) {
      final function = functions[index].function;
      final name = function is FuncRef
          ? [
              if (function.owner case ClassRef(:final name?)) name,
              function.name,
            ].join('.')
          : (function is NativeFunction ? function.name : '$function');
      return name ?? '?';
    }

    bool isApp(int index) =>
        (functions[index].resolvedUrl ?? '').contains('night_reader/');
    final self = <String, int>{};
    final app = <String, int>{};
    var count = 0;
    for (final sample in list) {
      count++;
      final stack = sample.stack ?? const <int>[];
      if (stack.isEmpty) continue;
      final top = nameOf(stack.first);
      self[top] = (self[top] ?? 0) + 1;
      final inApp = stack.where(isApp).firstOrNull;
      if (inApp != null) {
        final name = nameOf(inApp);
        app[name] = (app[name] ?? 0) + 1;
      }
    }
    String rank(Map<String, int> counts) {
      final sorted = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return sorted.take(6).map((e) => '${e.key}×${e.value}').join('、');
    }

    return [
      if (self.isNotEmpty) '樣本 $count，自己花最多：${rank(self)}',
      if (app.isNotEmpty) '落在 App 程式：${rank(app)}',
    ];
  }

  Future<void> dispose() => _vm.dispose();
}

/// 一次讓主執行緒停住的回收：開始時間（[Timeline.now] 的時鐘）、多久、是
/// 新生區還是舊生區。
typedef _GcPause = ({int start, int micros, bool young});

/// 從 VM 的時間軸讀每次回收的起訖。不逐幀向 VM 查詢：查詢的回應在主執行緒
/// 上組出來，每幀查一次產生的物件本身就讓回收變多。同一個 isolate group
/// 共用記憶體，資料庫 isolate 引發的回收也會讓主執行緒停住，所以不分是哪
/// 條執行緒觸發的。
class _GcTimeline {
  _GcTimeline._(
    this._vm,
    this._isolate,
    this._group,
    this._start,
    this._scavengesAtStart,
    this._counted,
  ) : _origin = _start;

  final VmService _vm;
  final String _isolate;

  /// 時間軸也記著別的 isolate group 的回收（例如 VM service 自己的），那些
  /// 不會讓 App 停住。
  final String _group;

  /// 開始記錄的時間；之前的事件不算。
  final int _start;

  /// 開始時 VM 數到的新生區回收次數，在 [_start] 之後、[_counted] 之前讀的：
  /// 這段時間裡的回收可能算進了這個數，也可能沒有。
  final int _scavengesAtStart;
  final int _counted;

  /// 下次取回從哪裡開始。
  int _origin;
  final _open = <String, List<int>>{};
  final _seen = <String>{};
  final _pauses = <_GcPause>[];

  /// 停住主執行緒的整段回收（值是否為新生區）。`StartConcurrentMarking`
  /// 只是背景標記開始，不讓主執行緒停住，不算。
  static const _kinds = {
    'CollectNewGeneration': true,
    'EvacuateNewGeneration': true,
    'CollectOldGeneration': false,
  };

  static Future<_GcTimeline> start() async {
    final (vm, isolate) = await _connectVm('FRAME_GC');
    await vm.setVMTimelineFlags(['GC']);
    final info = (await vm.getIsolate(isolate)).json!;
    final start = Timeline.now;
    final scavenges = await _scavenges(vm, isolate);
    return _GcTimeline._(
      vm,
      isolate,
      info['isolateGroupId'] as String,
      start,
      scavenges,
      Timeline.now,
    );
  }

  static Future<int> _scavenges(VmService vm, String isolate) async {
    final heaps = (await vm.getIsolate(isolate)).json!['_heaps'] as Map;
    return (heaps['new'] as Map)['collections'] as int;
  }

  /// 取回上次之後的事件。時間軸的緩衝區有上限，錄得久要中途取；在幀與幀
  /// 之間呼叫，不算進任何一幀。每次往前多取 0.1 秒：事件寫進時間軸會晚一點，
  /// 只照時間切會漏掉剛好在交界之前發生、取的時候還沒寫進去的那筆。
  Future<void> drain() async {
    final now = Timeline.now;
    final from = math.max(_start, _origin - 100000);
    final timeline = await _vm.getVMTimeline(
      timeOriginMicros: from,
      timeExtentMicros: now - from,
    );
    _origin = now;
    for (final event in timeline.traceEvents ?? const <TimelineEvent>[]) {
      final e = event.json!;
      final young = _kinds[e['name']];
      if (young == null || (e['args'] as Map?)?['isolateGroupId'] != _group) {
        continue;
      }
      final ts = e['ts'] as int;
      if (ts < _start) continue;
      final key = '${e['tid']}/${e['name']}';
      // 重疊的那 0.1 秒裡的事件兩次都會拿到。
      if (!_seen.add('$key/${e['ph']}/$ts')) continue;
      switch (e['ph']) {
        case 'X':
          _pauses.add((start: ts, micros: e['dur'] as int, young: young));
        case 'B':
          (_open[key] ??= []).add(ts);
        case 'E':
          final begins = _open[key];
          if (begins == null || begins.isEmpty) continue;
          final begin = begins.removeLast();
          _pauses.add((start: begin, micros: ts - begin, young: young));
      }
    }
  }

  /// 收尾：拿 VM 自己數的新生區回收次數核對，緩衝區滿了掉事件時直接失敗；
  /// 頭尾讀次數那一小段裡的回收算不算得到說不準，不列入核對。包在舊生區
  /// 回收裡的那次新生區回收不重複算。
  Future<List<_GcPause>> stop() async {
    final reading = Timeline.now;
    final counted = await _scavenges(_vm, _isolate) - _scavengesAtStart;
    await drain();
    await dispose();
    final young = _pauses.where((p) => p.young);
    final unsure = young
        .where((p) => p.start < _counted || p.start >= reading)
        .length;
    final seen = young.length;
    if (counted > seen || counted < seen - unsure) {
      throw StateError(
        '時間軸記到 $seen 次新生區回收（頭尾 $unsure 次說不準），VM 數到 '
        '$counted 次：緩衝區滿了，drain 要更常呼叫',
      );
    }
    _pauses.sort((a, b) => a.start.compareTo(b.start));
    final outer = <_GcPause>[];
    var end = -1;
    for (final pause in _pauses) {
      if (pause.start + pause.micros <= end) continue;
      outer.add(pause);
      end = math.max(end, pause.start + pause.micros);
    }
    return outer;
  }

  Future<void> dispose() async {
    await _vm.setVMTimelineFlags([]);
    await _vm.dispose();
  }
}

/// 這一幀畫面的指紋：照圖層由上而下，記下每一張畫（[PictureLayer.picture]，
/// 重畫了就是另一個物件）與每一層的位置、透明度、裁切、變形與濾鏡。兩幀的
/// 指紋一樣，畫面就一樣。只讀圖層、不畫圖，不影響下一幀；內容重畫了但畫出
/// 來一模一樣時也算變了，只會多算、不會漏算。
class _ScreenPrint {
  _ScreenPrint() {
    for (final view in RendererBinding.instance.renderViews) {
      final root = view.debugLayer;
      if (root != null) _visit(root);
    }
  }

  final List<Object?> _parts = [];

  void _visit(Layer layer) {
    _parts.add(layer.runtimeType);
    switch (layer) {
      case PictureLayer():
        _parts.add(layer.picture);
      case TextureLayer():
        _parts
          ..add(layer.textureId)
          ..add(layer.rect);
      case OpacityLayer():
        _parts
          ..add(layer.alpha)
          ..add(layer.offset);
      case TransformLayer():
        _parts
          ..add(layer.offset)
          ..addAll(layer.transform?.storage ?? const <double>[]);
      case ImageFilterLayer():
        _parts
          ..add(layer.imageFilter)
          ..add(layer.offset);
      case OffsetLayer():
        _parts.add(layer.offset);
      case ClipRectLayer():
        _parts.add(layer.clipRect);
      case ClipRRectLayer():
        _parts.add(layer.clipRRect);
      case ClipRSuperellipseLayer():
        _parts.add(layer.clipRSuperellipse);
      case ClipPathLayer():
        _parts.add(layer.clipPath);
      case ColorFilterLayer():
        _parts.add(layer.colorFilter);
      case ShaderMaskLayer():
        _parts
          ..add(layer.shader)
          ..add(layer.maskRect)
          ..add(layer.blendMode);
      case BackdropFilterLayer():
        _parts
          ..add(layer.filter)
          ..add(layer.blendMode);
      case LeaderLayer():
        _parts.add(layer.offset);
      case FollowerLayer():
        _parts.addAll(layer.getLastTransform()?.storage ?? const <double>[]);
      default:
    }
    if (layer is ContainerLayer) {
      for (
        var child = layer.firstChild;
        child != null;
        child = child.nextSibling
      ) {
        _visit(child);
      }
      _parts.add(null); // 一層的孩子到這裡為止，換了階層也分得出來。
    }
  }

  bool sameAs(_ScreenPrint other) {
    if (_parts.length != other._parts.length) return false;
    for (var i = 0; i < _parts.length; i++) {
      if (_parts[i] != other._parts[i]) return false;
    }
    return true;
  }
}

/// 一幀一幀推進（每幀 [frameDuration]），直到 [until] 成立後再多 [tailFrames]
/// 幀，記下每一幀的成本。[realAsync] 時每幀之間讓出真實時間，給跑在真的
/// isolate 裡的資料庫與正文轉換回應（`app_harness.dart` 的整個 App 需要）。
/// 有資料庫時它要和 App 一樣在另一個 isolate（`setUpApp` 的
/// `databaseInIsolate`），不然 SQL 算進主執行緒，直接失敗。[note] 在
/// 每一幀畫完時記下畫面在哪一段，摘要裡跟著尖峰幀列出。[onFrame] 在每一幀
/// 開始前呼叫（帶幀序號），拖動這類手勢一幀送一步；它花的時間算在幀前。
/// 每一幀量完之後讀一次畫面的圖層（[_ScreenPrint]），和前一幀比，定出
/// [FrameCost.moving]。[visuallyStill] 在每一幀量完時呼叫，回傳 true 代表
/// 這一幀畫面上沒有在變（例如整個畫面被一張拍好的圖蓋住，或拍好圖停在骨架
/// 等換場，ADR 0035 的長完停）：底下重建、重畫再多都看不到，不算在動。
/// [afterFrame] 在每一幀量完之後呼叫，不算進任何一幀（逐格錄影存畫面用）。
/// 量測期間接上 [debugOnRebuildDirtyWidget] 數每一幀重建幾個元件
/// （[FrameCost.rebuilt]），結束還原；原本掛著的迴呼照樣收到。
Future<List<FrameCost>> recordFrames(
  WidgetTester tester, {
  required bool Function() until,
  String? Function()? note,
  bool Function()? visuallyStill,
  Future<void> Function(int frame)? onFrame,
  Future<void> Function(int frame)? afterFrame,
  int tailFrames = 0,
  int maxFrames = 1200,
  Duration frameDuration = const Duration(milliseconds: 16),
  bool realAsync = false,
}) async {
  final root = frameRecord;
  final capture = root == null
      ? null
      : FrameCapture(
          Directory(
            '$root${Platform.pathSeparator}'
            '${(++_recordingCount).toString().padLeft(3, '0')}',
          ),
          scale: frameRecordScale,
          around: _withOthersPaused,
          // 這裡的頁面不逐格比像素，直接照存的大小畫；逐格錄影的儀表板要比。
          direct: true,
        );
  if (capture != null) {
    watchTaps();
    _recordingTaps = [for (final at in _pendingTaps) _tapAt(0, at)];
    _pendingTaps.clear();
  }
  try {
    final costs = await SyncIoGuard.run(
      (guard) => _recordFrames(
        tester,
        guard,
        until: until,
        note: note,
        visuallyStill: visuallyStill,
        onFrame: capture == null
            ? onFrame
            : (frame) async {
                _tapFrame = frame;
                if (onFrame != null) await onFrame(frame);
              },
        afterFrame: capture == null
            ? afterFrame
            : (frame) async {
                if (afterFrame != null) await afterFrame(frame);
                await capture.capture(tester, unchanged: !_frameChanged);
              },
        tailFrames: tailFrames,
        maxFrames: maxFrames,
        frameDuration: frameDuration,
        realAsync: realAsync,
      ),
    );
    if (capture != null) {
      await capture.flush(tester);
      final recording = _Recording(
        capture,
        tester.testDescription,
        frameDuration.inMicroseconds / 1000,
        costs,
      )..taps = _recordingTaps ?? const [];
      recording.write();
      for (final cost in costs) {
        _recordings[cost] = recording;
      }
    }
    return costs;
  } finally {
    capture?.close();
    _recordingTaps = null;
    _stopWatchingTaps();
  }
}

/// 這個測試的名稱（[WidgetTester.testDescription]），[expectWorkWithin] 用來
/// 對上限檔。
String? _measuredTest;

Future<List<FrameCost>> _recordFrames(
  WidgetTester tester,
  SyncIoGuard guard, {
  required bool Function() until,
  required String? Function()? note,
  required bool Function()? visuallyStill,
  required Future<void> Function(int frame)? onFrame,
  required Future<void> Function(int frame)? afterFrame,
  required int tailFrames,
  required int maxFrames,
  required Duration frameDuration,
  required bool realAsync,
}) async {
  _measuredTest = tester.testDescription;
  // 量測開始前（點下去那一下）記成第 -1 幀；之後每一幀開始前換成那一幀。
  final ioBefore = guard.calls.length;
  if (getIt.isRegistered<AppDatabase>() &&
      getIt<AppDatabase>().executor is NativeDatabase) {
    fail(
      '量幀時資料庫在主執行緒，SQL 會算進每一幀；App 的資料庫在另一個 '
      'isolate，用 setUpApp(databaseInIsolate: true)',
    );
  }
  final previous = (
    FlutterTimeline.debugCollectionEnabled,
    debugProfileBuildsEnabled,
    debugProfileLayoutsEnabled,
    debugProfilePaintsEnabled,
    debugPrintScheduleBuildForStacks,
    debugPrint,
    debugOnRebuildDirtyWidget,
    debugOnProfilePaint,
    debugPrintLayouts,
  );
  var dirty = <String, int>{};
  var rebuilt = 0;
  var painted = 0;
  var laidOut = 0;
  // 只計數，接在原本的回呼前面：測試自己掛的回呼照樣收到每一次重建。
  debugOnRebuildDirtyWidget = (element, builtOnce) {
    rebuilt++;
    previous.$7?.call(element, builtOnce);
  };
  debugOnProfilePaint = (renderObject) {
    painted++;
    previous.$8?.call(renderObject);
  };
  if (framePhases) FlutterTimeline.debugCollectionEnabled = true;
  if (frameAttribution) {
    FlutterTimeline.debugCollectionEnabled = true;
    debugProfileBuildsEnabled = true;
    debugProfileLayoutsEnabled = true;
    debugProfilePaintsEnabled = true;
  }
  // 排版數：框架每真的排一個 render object 就印一行「Laying out …」。
  final countLayouts = frameGate != null || frameRecord != null;
  if (countLayouts) debugPrintLayouts = true;
  if (_rebuildStarts) {
    // 框架每次排重建都印一段堆疊，只留第一行的 widget 名稱。
    debugPrintScheduleBuildForStacks = true;
  }
  if (_rebuildStarts || countLayouts) {
    const prefix = 'scheduleBuildFor() called for ';
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == null) return;
      if (countLayouts && message.startsWith('Laying out ')) {
        laidOut++;
        return;
      }
      if (!_rebuildStarts) {
        previous.$6(message, wrapWidth: wrapWidth);
        return;
      }
      if (!message.startsWith(prefix)) return;
      final name = message
          .substring(prefix.length)
          .split(RegExp(r'[(-]'))
          .first;
      dirty[name] = (dirty[name] ?? 0) + 1;
    };
  }
  var costs = <FrameCost>[];
  _reportFrameEnvironmentOnce();
  // 排版切片照實算（ADR 0036），每一段量測都要記；不靠各個測試自己記得開。
  sliceWork.clear();
  startSliceClock();
  var gc = frameGc ? await tester.runAsync(_GcTimeline.start) : null;
  final cpu = frameCpu ? await tester.runAsync(_CpuProfile.start) : null;
  // 每一幀從開始到量完的區間（[Timeline.now] 的時鐘），回收照開始時間歸到
  // 這些區間；afterFrame（存畫面）的回收不算進任何一幀。
  final windows = <(int, int)>[];
  // 每一幀的畫面和前一幀比有沒有變；第 0 幀和開始量之前的畫面比。
  final changed = <bool>[];
  // 每一幀是不是預留停頓（畫面本來就停著，底下做什麼都看不到）。
  final still = <bool>[];
  final clock = Stopwatch()..start();
  try {
    var previous = _ScreenPrint();
    var tail = -1;
    for (var index = 0; index < maxFrames; index++) {
      final windowStart = Timeline.now;
      guard.frame = index;
      var asyncCost = 0;
      if (realAsync) {
        final start = clock.elapsedMicroseconds;
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        asyncCost = clock.elapsedMicroseconds - start;
      }
      var begin = -1;
      var end = -1;
      final timing = SchedulerBinding.instance.scheduleFrameCallback((_) {
        begin = clock.elapsedMicroseconds;
      }, scheduleNewFrame: false);
      SchedulerBinding.instance.addPostFrameCallback((_) {
        end = clock.elapsedMicroseconds;
      });
      if (frameAttribution || framePhases) FlutterTimeline.debugReset();
      final start = clock.elapsedMicroseconds;
      rebuilt = 0;
      painted = 0;
      laidOut = 0;
      if (onFrame != null) await onFrame(index);
      await tester.pump(frameDuration);
      final stop = clock.elapsedMicroseconds;
      windows.add((windowStart, Timeline.now));
      final top = frameAttribution || framePhases
          ? _exclusive(FlutterTimeline.debugCollect().timedBlocks)
          : const <AggregatedTimedBlock>[];
      // 沒有排到幀（畫面靜止）時整段都算在幀前；量時間的回呼沒跑到，撤掉。
      if (begin < 0 || end < 0) {
        SchedulerBinding.instance.cancelFrameCallbackWithId(timing);
        begin = end = stop;
      }
      final (from, to) = windows.last;
      costs.add(
        FrameCost(
          index: index,
          beforeFrame: begin - start,
          frame: end - begin,
          afterFrame: stop - end,
          async: asyncCost,
          top: top,
          dirty: dirty,
          note: note?.call(),
          rebuilt: rebuilt,
          painted: painted,
          laidOut: laidOut,
          sliceMicros: sliceWork
              .where((w) => w.start >= from && w.start < to)
              .fold(0, (sum, w) => sum + w.micros),
        ),
      );
      dirty = <String, int>{};
      // 讀畫面、存畫面、取回收紀錄是量測自己的工作，不算進任何一幀。
      guard.frame = null;
      final screen = _ScreenPrint();
      changed.add(!screen.sameAs(previous));
      _frameChanged = changed.last;
      still.add(visuallyStill?.call() ?? false);
      previous = screen;
      if (afterFrame != null) await afterFrame(index);
      if (gc != null && index % 30 == 29) await tester.runAsync(gc.drain);
      if (tail < 0 && until()) tail = 0;
      if (tail >= 0 && tail++ >= tailFrames) break;
    }
    final io = [
      for (final call in guard.calls.skip(ioBefore))
        if (!call.byTestAssets) call,
    ];
    costs = [
      for (final (i, cost) in costs.indexed)
        cost._withMoving(
          // 預留停頓裡被量成在變的幀不算；下一幀開始真的動時，這一幀照舊
          // 算（晚了，動畫起步會跳）。
          (changed[i] && !still[i]) ||
              (i + 1 < changed.length && changed[i + 1] && !still[i + 1]),
          io.where((call) => call.frame == i).toList(),
        ),
    ];
    if (gc != null) {
      final timeline = gc;
      gc = null; // stop 自己會斷線，失敗時 finally 不再斷一次。
      // runAsync 把例外交給測試框架、回傳 null；沒拿到就照原樣回傳，失敗已經報了。
      final pauses = await tester.runAsync(timeline.stop) ?? const [];
      costs = [
        for (final (i, cost) in costs.indexed)
          cost._withGc(
            pauses.where(
              (p) => p.start >= windows[i].$1 && p.start < windows[i].$2,
            ),
          ),
      ];
    }
    if (cpu != null) {
      final over = [
        for (final (i, cost) in costs.indexed)
          if (cost.moving && cost.judged > frameLimit.inMicroseconds) i,
      ];
      final lines = await tester.runAsync(
        () => cpu.top([for (final i in over) windows[i]]),
      );
      for (final (k, i) in over.indexed) {
        costs[i] = costs[i]._withCpu(lines?[k] ?? const []);
      }
    }
  } finally {
    guard.frame = null;
    if (cpu != null) await tester.runAsync(cpu.dispose);
    FlutterTimeline.debugCollectionEnabled = previous.$1;
    debugProfileBuildsEnabled = previous.$2;
    debugProfileLayoutsEnabled = previous.$3;
    debugProfilePaintsEnabled = previous.$4;
    debugPrintScheduleBuildForStacks = previous.$5;
    debugPrint = previous.$6;
    debugOnRebuildDirtyWidget = previous.$7;
    debugOnProfilePaint = previous.$8;
    debugPrintLayouts = previous.$9;
    if (gc != null) await tester.runAsync(gc.dispose);
  }
  return costs;
}

/// 每一種區塊自己花的時間（扣掉包在裡面的區塊），由多到少取前 15 個。
/// 直接加總的時間會把外層（Stack、Semantics 這類一路包到底的 widget）算得
/// 最多，看不出是誰在做事。
List<AggregatedTimedBlock> _exclusive(List<TimedBlock> blocks) {
  final sorted = [...blocks]..sort((a, b) => a.start.compareTo(b.start));
  final self = <String, double>{};
  final counts = <String, int>{};
  // 還沒結束的區塊，與它裡面的區塊已經花掉的時間。
  final open = <(TimedBlock, double)>[];
  void close() {
    final (block, inner) = open.removeLast();
    self[block.name] = (self[block.name] ?? 0) + block.duration - inner;
    counts[block.name] = (counts[block.name] ?? 0) + 1;
    if (open.isNotEmpty) {
      final (outer, spent) = open.removeLast();
      open.add((outer, spent + block.duration));
    }
  }

  for (final block in sorted) {
    while (open.isNotEmpty && open.last.$1.end <= block.start) {
      close();
    }
    open.add((block, 0));
  }
  while (open.isNotEmpty) {
    close();
  }
  return [
      for (final MapEntry(:key, :value) in self.entries)
        // 計時的誤差會讓幾乎沒有自己工作的區塊算出一點負值。
        AggregatedTimedBlock(
          name: key,
          duration: math.max(0, value),
          count: counts[key]!,
        ),
    ]
    ..sort((a, b) => b.duration.compareTo(a.duration))
    ..length = math.min(15, self.length);
}

/// 摘要：幀數、中位數、最大值、所有幀的主執行緒時間合計（比較工作有沒有
/// 離開主執行緒），以及超過 [over] 的每一幀各段成本。動畫中
/// 另外列出排版切片照實算（[FrameCost.judged]）後仍超過的幀數（那些才是
/// 手機上也會超過的，ADR 0036）、最忙一幀（judged）與重建元件數。
String describeFrames(
  String label,
  List<FrameCost> costs, {
  Duration over = frameLimit,
}) {
  final recording = costs
      .map((cost) => _recordings[cost])
      .firstWhere((r) => r != null, orElse: () => null);
  if (recording != null) {
    final tap = costs.where((cost) => cost.index < 0).firstOrNull;
    recording
      ..label = [?recording.label, label].join('、')
      ..tapMicros ??= tap?.total
      ..write();
  }
  String ms(int us) => (us / 1000).toStringAsFixed(1);
  final limit = ms(over.inMicroseconds);
  final totals = [for (final cost in costs) cost.total]..sort();
  final spikes = costs.where((c) => c.total > over.inMicroseconds);
  // 動畫中與靜止時各自最忙的一幀：重活該落在靜止的時候。
  String peak(bool moving) {
    // 第 0 幀是點下去（或手指按下）後的第一幀，可以重（ADR 0036 第 1 條），
    // 不算進動畫中。
    final frames = costs.where(
      (c) => moving ? c.moving && c.index > 0 : !c.moving,
    );
    if (frames.isEmpty) return ' 0 幀';
    final top = frames.reduce((a, b) => b.total > a.total ? b : a);
    final judgedTop = frames.reduce((a, b) => b.judged > a.judged ? b : a);
    final overLimit = frames.where((c) => c.total > over.inMicroseconds).length;
    final overApp = frames.where((c) => c.judged > over.inMicroseconds).length;
    return ' ${frames.length} 幀，最大 ${ms(top.total)}ms（第 ${top.index} 幀）'
        '${moving ? '、最忙一幀（judged）${ms(judgedTop.judged)}ms'
                  '（第 ${judgedTop.index} 幀）' : ''}'
        '、超過 ${limit}ms 的 $overLimit 幀'
        '${moving ? '（排版切片照實算後 $overApp 幀）' : ''}';
  }

  String gc(FrameCost cost) => cost.gcMicros == 0
      ? ''
      : '，其中回收記憶體 ${ms(cost.gcMicros)}ms（新生區 ${cost.scavenges} 次'
            '${cost.oldCollections == 0 ? '' : '、舊生區 ${cost.oldCollections} 次'}）';
  final collected = costs.where((c) => c.gcMicros > 0).toList();
  // 動畫中（不含點下去那一幀）重建幾個元件；整頁或整組重建是上百個。
  final animated = costs.where((c) => c.moving && c.index > 0).toList();
  final rebuiltTotal = animated.fold<int>(0, (sum, c) => sum + c.rebuilt);
  final rebuiltTop = animated.isEmpty
      ? null
      : animated.reduce((a, b) => b.rebuilt > a.rebuilt ? b : a);
  final rebuilt = animated.isEmpty
      ? ''
      : '、重建元件合計 $rebuiltTotal 個、最多 ${rebuiltTop!.rebuilt} 個'
            '（第 ${rebuiltTop.index} 幀）';
  final work = workOf(costs);
  final animatedIo = [
    for (final cost in costs)
      if (cost.moving && cost.index > 0)
        for (final call in cost.syncIo) (cost.index, call),
  ];
  final oldPauses = [
    for (final cost in costs)
      if (cost.moving && cost.index > 0 && cost.oldCollections > 0) cost,
  ];

  final lines = [
    '$label：${costs.length} 幀，中位數 ${ms(totals[totals.length ~/ 2])}ms，'
        '最大 ${ms(totals.last)}ms，超過 ${limit}ms 的 ${spikes.length} 幀，'
        '主執行緒合計 ${ms(totals.fold(0, (sum, us) => sum + us))}ms',
    '  動畫中（不含點下去後的第 0 幀）${peak(true)}$rebuilt；靜止時${peak(false)}',
    '  FRAME_WORK $label：${work.describe()}',
    if (animatedIo.isNotEmpty)
      '  動畫中同步讀寫檔 ${animatedIo.length} 次：'
          '${animatedIo.map((e) => '第 ${e.$1} 幀 ${e.$2.operation} ${e.$2.path}').join('、')}',
    if (frameGc)
      '  回收記憶體的 ${collected.length} 幀（動畫中 '
          '${collected.where((c) => c.moving).length} 幀）：'
          '${collected.map((c) => '第 ${c.index} 幀${c.moving ? '［動］' : '［靜］'} ${ms(c.gcMicros)}ms').join('、')}',
    if (frameGc)
      '  動畫中舊生區回收停頓 '
          '${oldPauses.fold<int>(0, (sum, c) => sum + c.oldCollections)} 次'
          '${oldPauses.isEmpty ? '' : '：${oldPauses.map((c) => '第 ${c.index} 幀 ${c.oldCollections} 次 ${ms(c.oldGcMicros)}ms').join('、')}'}',
    for (final cost in spikes) ...[
      '  第 ${cost.index} 幀${cost.moving ? '［動］' : '［靜］'}'
          '${cost.note == null ? '' : '（${cost.note}）'} '
          '${ms(cost.total)}ms：幀前 ${ms(cost.beforeFrame)}、'
          '幀 ${ms(cost.frame)}、幀後 ${ms(cost.afterFrame)}、'
          '非同步 ${ms(cost.async)}${gc(cost)}'
          '${cost.sliceMicros == 0 ? '' : '，其中排版切片 ${ms(cost.sliceMicros)}ms'
                    '（判斷用 ${ms(cost.judged)}ms）'}',
      if (cost.top.isNotEmpty)
        '    耗時：${cost.top.map((b) => '${b.name} ${(b.duration / 1000).toStringAsFixed(1)}×${b.count}').join('、')}',
      if (cost.dirty.isNotEmpty)
        '    重建起點：${cost.dirty.entries.map((e) => '${e.key}×${e.value}').join('、')}',
      for (final line in cost.cpu) '    CPU：$line',
    ],
  ];
  expectWorkWithin(label, costs);
  return lines.join('\n');
}

/// 一段量測的工作量：動畫中（`moving && index > 0`，點下去那一幀與預留停頓
/// 不算）每一項的單幀最大值。排版只在 [layouts] 時列（[frameGate] 開著才數）。
FrameWork workOf(List<FrameCost> costs, {bool? layouts}) {
  final animated = [
    for (final cost in costs)
      if (cost.moving && cost.index > 0) cost,
  ];
  int read(FrameCost cost, String item) => switch (item) {
    'rebuilt' => cost.rebuilt,
    'painted' => cost.painted,
    _ => cost.laidOut,
  };
  final items = [
    'rebuilt',
    'painted',
    if (layouts ?? frameGate != null) 'laidOut',
  ];
  return FrameWork(
    frames: animated.length,
    peaks: {
      if (animated.isNotEmpty)
        for (final item in items)
          item: animated
              .map((c) => (read(c, item), c.index))
              .reduce((a, b) => b.$1 > a.$1 ? b : a),
    },
    totals: {
      for (final item in items)
        item: costs
            .where((c) => c.index >= 0)
            .fold(0, (sum, c) => sum + read(c, item)),
    },
  );
}

/// 動畫中的同步讀寫檔（`animation_io_guard.dart`），扣掉 [syncIoExceptions]
/// 明列放行的，每一筆一段訊息（含堆疊）。
List<String> syncIoFailures(String test, String label, List<FrameCost> costs) {
  final allowed = syncIoExceptions['$test／$label'];
  return [
    for (final cost in costs)
      if (cost.moving && cost.index > 0)
        for (final call in cost.syncIo)
          if (allowed == null || !allowed.$1.hasMatch(call.path))
            '「$test／$label」：動畫中第 ${cost.index} 幀同步讀寫檔 '
                '${call.describe()}',
  ];
}

/// 這一段量測的工作量和上限檔比（[frameGate]），動畫中的同步讀寫檔也在這裡
/// 擋；[describeFrames] 每印一段摘要就呼叫一次。失敗先記著，測試結束時一次
/// 列出：同一個測試裡每一段都量完，上限檔缺的、多出的也一起列。上限檔裡
/// 這一段的名稱是 [label]，同一個測試裡第二次出現的加上「（第 2 次）」。
void expectWorkWithin(String label, List<FrameCost> costs) {
  final mode = frameGate;
  final test = _measuredTest;
  if (mode == null || test == null) return;
  if (!const {'1', 'update', 'widen'}.contains(mode)) {
    fail('FRAME_GATE 只能是 1、update、widen，收到 $mode');
  }
  final session = _gateSession ??= _GateSession(test, mode);
  if (session.test != test) {
    fail('上一個測試「${session.test}」的工作量還沒比完，「$test」就開始量了');
  }
  // 同一個測試裡同名的摘要（來回量同一段）照出現順序加上「（第 n 次）」。
  var key = label;
  for (var n = 2; session.observed.containsKey(key); n++) {
    key = '$label（第 $n 次）';
  }
  final work = workOf(costs);
  session.observed[key] = work;
  session.failures.addAll(syncIoFailures(test, key, costs));
}

_GateSession? _gateSession;

/// 一個測試裡量到的每一段，測試結束時（[addTearDown]）和上限檔比或寫回。
class _GateSession {
  _GateSession(this.test, this.mode) {
    addTearDown(_finish);
  }

  final String test;
  final String mode;
  final observed = <String, FrameWork>{};
  final failures = <String>[];

  void _finish() {
    _gateSession = null;
    final limits = readWorkLimits();
    failures.addAll(hookFailures(test, observed.values));
    if (mode == '1') {
      final section = limits[test];
      failures.addAll(keyFailures(test, observed.keys.toList(), section));
      if (section != null) {
        for (final MapEntry(key: label, value: work) in observed.entries) {
          final entry = section[label];
          failures.addAll(
            workFailures(
              '「$test／$label」',
              work,
              entry is Map ? entry.cast<String, Object?>() : null,
            ),
          );
        }
      }
    } else {
      for (final MapEntry(key: label, value: work) in observed.entries) {
        final entry = limits[test]?[label];
        if (entry is Map && entry[unguardedKey] != null) continue;
        if (entry is Map && entry[staticKey] != null && work.frames == 0) {
          continue;
        }
        failures.addAll(unmeasuredFailures('「$test／$label」', work));
      }
      writeWorkSection(
        test,
        updatedSection(limits[test], {
          for (final MapEntry(key: label, value: work) in observed.entries)
            label: {
              for (final MapEntry(key: item, value: (count, _))
                  in work.peaks.entries)
                item: count,
            },
        }, widen: mode == 'widen'),
      );
    }
    if (failures.isNotEmpty) {
      fail(
        '工作量檢查（FRAME_GATE=$mode）沒過，${failures.length} 項：\n'
        '${failures.join('\n')}',
      );
    }
  }
}
