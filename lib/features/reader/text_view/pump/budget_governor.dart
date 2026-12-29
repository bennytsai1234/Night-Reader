import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 以實測幀餘裕分配排版時間片的排程器。
///
/// 取代二元 gate（EWMA 超過固定門檻即全關）：gate 震盪會與 deficit 摩擦
/// 形成正反饋（gate 關→領先量流失→強制補片＋高摩擦→幀更重→gate 續關），
/// 是 fling「一頓一頓」的來源之一。這裡改為：
/// `本幀預算 = 幀週期 − 安全邊際 − 非 pump 工作量`，連續縮放、永不長期
/// 歸零；幀週期由 FrameTiming 的 vsync 間隔實測（120Hz 裝置自動得到
/// ~8.3ms，不依賴平台 refreshRate API 的正確性）。
final class BudgetGovernor {
  BudgetGovernor({
    this.ballisticSliceBudget = const Duration(milliseconds: 2),
    this.safetyMarginMicros = 1200,
    this.defaultFramePeriodMicros = 8333,
  });

  /// Target cost of one bounded layout transaction. Even an active gesture
  /// must allow forward progress; frame credit remains shared by LayoutPump.
  final Duration ballisticSliceBudget;

  /// 每幀留給輸入處理／合成的固定安全邊際。
  final int safetyMarginMicros;

  /// 尚無 vsync 實測值時的幀週期假設（120Hz）。
  final int defaultFramePeriodMicros;

  static const int _scrollCapMicros = 4000;
  static const int _rebuildingCapMicros = 6000;
  static const double _periodTolerance = 0.15;

  double _framePeriodMicros = 0;
  double _averageWorkMicros = 0;
  // 引擎會一批一批交付幀時間。只保留尚未收到對應回報的排版耗時。
  final _pumpMicros = <int, int>{};
  int? _lastVsyncStartMicros;

  double get averageWorkMicros => _averageWorkMicros;
  double get framePeriodMicros => _framePeriodMicros > 0
      ? _framePeriodMicros
      : defaultFramePeriodMicros.toDouble();

  void recordFrameTimings(List<ui.FrameTiming> timings) {
    for (final timing in timings) {
      final layout = _pumpMicros.remove(timing.frameNumber) ?? 0;
      // UI 和繪製可同時處理前後幀。排版只佔 UI，不能拿來抵扣繪製耗時。
      final micros = math
          .max(
            timing.buildDuration.inMicroseconds - layout,
            timing.rasterDuration.inMicroseconds,
          )
          .toDouble();
      _averageWorkMicros = _averageWorkMicros == 0
          ? micros
          : _averageWorkMicros * 0.9 + micros * 0.1;
      // 幀週期取相鄰 vsyncStart 差值。漏掉一個或多個 vsync 時，delta 會
      // 變成實際週期的整數倍；這種間隔不能拿來放大後續排版預算。
      final vsyncStart = timing.timestampInMicroseconds(
        ui.FramePhase.vsyncStart,
      );
      final last = _lastVsyncStartMicros;
      _lastVsyncStartMicros = vsyncStart;
      if (last != null) {
        final delta = (vsyncStart - last).toDouble();
        if (delta >= 4000 && delta <= 40000 && _isSingleFramePeriod(delta)) {
          _framePeriodMicros = _framePeriodMicros == 0
              ? delta
              : _framePeriodMicros * 0.9 + delta * 0.1;
        }
      }
    }
    if (timings.isNotEmpty && _pumpMicros.isNotEmpty) {
      // 沒有送去繪製的幀不會收到回報。
      _pumpMicros.removeWhere((frame, _) => frame <= timings.last.frameNumber);
    }
  }

  bool _isSingleFramePeriod(double delta) {
    final period = framePeriodMicros;
    final multiple = (delta / period).round();
    if (multiple < 1) return false;
    final expected = period * multiple;
    final tolerance = math.max(500.0, period * _periodTolerance);
    // 只接受接近一個目前週期的間隔；2x、3x… 都是漏幀，不更新 EWMA。
    return multiple == 1 && (delta - expected).abs() <= tolerance;
  }

  /// 同一幀可由排程或手動接續多次，收到該幀的時間後才結算一次。
  void recordPumpWork(int frameNumber, int micros) {
    _pumpMicros[frameNumber] = (_pumpMicros[frameNumber] ?? 0) + micros;
    // 引擎暫停回報時也不能無限累積。超過兩秒的 120 Hz 歷史只少扣預算。
    if (_pumpMicros.length > 240) _pumpMicros.remove(_pumpMicros.keys.first);
  }

  /// Input state adjusts available credit, never content validity. A loaded
  /// frame still permits one bounded transaction rather than stopping supply.
  int frameBudgetMicros(PumpState state, {bool urgent = false}) {
    final slice = ballisticSliceBudget.inMicroseconds;
    // 上限是為了畫面上的動畫不掉幀。載入時正文蓋著、紙上的骨架靜止
    // （[ReaderOpening.loadingFillsFrame]），排版用掉這一幀剩下的時間；紙
    // 上有動畫時和快追上正文的捲動一樣用 [_scrollCapMicros]（ADR 0018、0097）。
    final cap = switch (state) {
      // 捲動中正文自己就要用掉大半幀，前面排好的還夠時只補一小片，
      // 快追上已排好的正文才用到上限。處理器在放手後會降速，甩動也一樣。
      PumpState.dragging ||
      PumpState.ballistic => urgent ? _scrollCapMicros : slice,
      PumpState.loading =>
        AppMotion.readerOpening.loadingFillsFrame
            ? _rebuildingCapMicros
            : _scrollCapMicros,
      PumpState.rebuilding || PumpState.idle => _rebuildingCapMicros,
    };
    return math.max(slice, _headroomMicros(capMicros: cap));
  }

  int _headroomMicros({required int capMicros}) {
    final headroom =
        framePeriodMicros - safetyMarginMicros - _averageWorkMicros;
    if (!headroom.isFinite || headroom <= 0) return 0;
    return math.min(headroom, capMicros.toDouble()).round();
  }
}
