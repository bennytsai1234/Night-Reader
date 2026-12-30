import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import 'app_tokens.dart';
import 'theme_cover.dart';

/// 切換深淺或風格時的墨暈轉場：新配色從觸發點像墨水一樣暈開，取代瞬間換色。
///
/// 掛在 App 根部（`MaterialApp.builder`），包住所有路由、對話框與選單。
/// 切換的那一下把目前畫面擷取成一張圖蓋在最上層，套用新主題後，圖上由小到
/// 大挖出一個邊緣柔和的圓，露出底下已經是新配色的畫面；轉場結束就移除並
/// 釋放這張圖。只在切換那一下擷取一次，之後每一幀只重畫這層蓋圖。
///
/// 系統動畫關閉（`MediaQuery.disableAnimations`）或擷取失敗時直接換色。
/// 呼叫端不必擔心目前有沒有掛這個元件：找不到時 [of] 回傳直接換色的版本。
class ThemeRevealScope extends StatefulWidget {
  const ThemeRevealScope({super.key, required this.child});

  final Widget child;

  /// 取得最近的墨暈轉場；不在 [ThemeRevealScope] 之下時回傳直接換色的版本。
  static ThemeReveal of(BuildContext context) {
    return context.findAncestorStateOfType<_ThemeRevealScopeState>() ??
        const _ImmediateThemeReveal();
  }

  @override
  State<ThemeRevealScope> createState() => _ThemeRevealScopeState();
}

/// 以墨暈轉場套用一次外觀變更。
abstract interface class ThemeReveal {
  /// 執行 [change]（例如 `setThemeMode`），新配色從觸發這次切換的那一下點擊
  /// 位置暈開，沒有點擊時從螢幕中心。沒在暈開時 [change] 同步執行；暈開中又
  /// 切換時不打斷正在暈開的圓，只記下最後一次，這段播完才執行並暈開（和分頁列
  /// 連點一樣）。
  ///
  /// [current] 表示要換成的就是現在的設定：不換，暈開中則取消記下的那一次
  /// （例如換到 B、又點 C、再點回 B，停在 B）。
  void run({required VoidCallback change, bool current = false});

  /// 不暈開、直接存的外觀變更（例如改另一個深淺的風格）也算一次操作：
  /// 暈開中記下的那一次比它舊，作廢，暈完不會把這次存的蓋回去。
  void discardPending();
}

class _ImmediateThemeReveal implements ThemeReveal {
  const _ImmediateThemeReveal();

  @override
  void run({required VoidCallback change, bool current = false}) {
    if (!current) change();
  }

  @override
  void discardPending() {}
}

/// 墨暈邊緣由濃轉淡的寬度。太窄就只是一個硬邊的圓；太寬則新舊配色在一大片
/// 範圍內混在一起，看起來像整頁淡入。約半個拇指寬，在手機上看得出暈開。
const double _kFeather = 36;

class _ThemeRevealScopeState extends State<ThemeRevealScope>
    with SingleTickerProviderStateMixin
    implements ThemeReveal, ThemeCover {
  final GlobalKey _boundaryKey = GlobalKey();
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: AppMotion.themeReveal)
        ..addStatusListener((status) {
          if (status == AnimationStatus.completed) _clear();
        });
  late final CurvedAnimation _progress = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.themeRevealCurve,
  );

  /// 舊畫面的擷取圖；不為 null 時代表轉場進行中。
  ui.Image? _snapshot;
  Offset _origin = Offset.zero;

  /// 蓋圖整張蓋著時，已經放行到第幾批（[ThemeCover]）；圓開始暈開後與平常是
  /// null，誰都不留舊配色。
  int? _released;

  /// 這一格還留著舊配色的批次。
  final Set<int> _waiting = {};

  @override
  bool holds(int batch) {
    final released = _released;
    if (released == null || batch <= released) return false;
    _waiting.add(batch);
    return true;
  }

  final Set<RecolorWork> _works = {};

  ThemeCoverStage _stage = ThemeCoverStage.idle;

  /// 換色的第一格與最近一格的時間；還沒畫第一格是 null。
  Duration? _firstFrame;
  Duration? _lastFrame;

  /// 都換完之後已經多留了幾格。
  int _lingered = 0;

  @override
  ThemeCoverStage get stage => _stage;

  @override
  void attach(RecolorWork work) => _works.add(work);

  @override
  void detach(RecolorWork work) => _works.remove(work);

  void _enter(ThemeCoverStage stage) {
    if (_stage == stage) return;
    _stage = stage;
    for (final work in _works.toList(growable: false)) {
      work.onThemeCover(stage);
    }
  }

  /// 最近一次按下的位置（螢幕座標）；呼叫端沒給圓心時用它。
  Offset? _lastPointerDown;

  @override
  void dispose() {
    _progress.dispose();
    _controller.dispose();
    _snapshot?.dispose();
    super.dispose();
  }

  /// 暈開中又要切換的最後一次，這段播完才執行（[_clear]）。
  ({Offset? origin, VoidCallback change})? _pending;

  @override
  void discardPending() => _pending = null;

  @override
  void run({
    Offset? origin,
    required VoidCallback change,
    bool current = false,
  }) {
    if (_snapshot != null) {
      // 重拍一張、整個 App 換色重建、圓從零重來，都會落在正在暈開的這段
      // 裡，畫面停一下再跳。
      _pending = current
          ? null
          : (origin: origin ?? _lastPointerDown, change: change);
      return;
    }
    if (current) return;
    final boundary = _boundaryKey.currentContext?.findRenderObject();
    if (!mounted ||
        MediaQuery.disableAnimationsOf(context) ||
        boundary is! RenderRepaintBoundary) {
      change();
      return;
    }
    ui.Image? snapshot;
    try {
      // 擷取的是上一幀已經畫好的圖層，就是使用者按下時看到的畫面。
      snapshot = boundary.toImageSync(
        pixelRatio: View.of(context).devicePixelRatio,
      );
    } catch (_) {
      // 圖層還沒畫好等情況拿不到圖，就直接換色，不擋使用者。
      snapshot = null;
    }
    try {
      change();
    } catch (_) {
      snapshot?.dispose();
      rethrow;
    }
    if (snapshot == null) return;

    final size = boundary.size;
    final point = origin ?? _lastPointerDown;
    final local = point == null
        ? size.center(Offset.zero)
        : boundary.globalToLocal(point);
    setState(() {
      _snapshot = snapshot;
      _origin = Offset(
        local.dx.clamp(0, size.width),
        local.dy.clamp(0, size.height),
      );
      _released = 0;
      _waiting.clear();
    });
    _firstFrame = _lastFrame = null;
    _lingered = 0;
    _enter(ThemeCoverStage.changing);
    // 換色會讓整個 App 重建，這一幀可能很久；圓從換完的那一幀畫完才開始
    // 計時，不然一開始就跳一段（ADR 0018）。這幾幀蓋圖整張蓋著，看起來沒動。
    _controller.value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) => _release(snapshot!));
  }

  /// 上一批換完畫好了：還有在等的就放行下一批，都換完了再替看得到的重工作
  /// 多留幾格，圓才開始暈開。整段以 [AppMotion.themeCoverAtMost] 封頂：快到了
  /// 就把剩下的一次放行、不再多留，圓開始時看到的仍然都是新顏色。
  void _release(ui.Image snapshot) {
    if (!mounted || !identical(_snapshot, snapshot)) return;
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    final elapsed = now - (_firstFrame ??= now);
    // 下一格要多久，照剛過的這一格估；第一格還沒得估。
    final gap = now - (_lastFrame ?? now);
    _lastFrame = now;
    if (_waiting.isNotEmpty) {
      final last = elapsed + gap * 2 >= AppMotion.themeCoverAtMost;
      final next = _waiting.reduce(last ? math.max : math.min);
      _waiting.clear();
      setState(() => _released = next);
    } else if (_lingered < AppMotion.themeCoverLinger &&
        elapsed + gap < AppMotion.themeCoverAtMost &&
        _works.any((work) => work.visiblePending)) {
      _lingered += 1;
      _enter(ThemeCoverStage.lingering);
      SchedulerBinding.instance.scheduleFrame();
    } else {
      _released = null;
      _enter(ThemeCoverStage.revealing);
      unawaited(_controller.forward(from: 0));
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _release(snapshot));
  }

  void _clear() {
    final snapshot = _snapshot;
    if (snapshot == null) return;
    setState(() => _snapshot = null);
    _enter(ThemeCoverStage.idle);
    // 等這一幀不再畫這張圖後再釋放。
    WidgetsBinding.instance.addPostFrameCallback((_) => snapshot.dispose());
    // 暈開中記下的那一次：這段的最後一幀畫完之後才拍下一張、換色，和播完
    // 後再點一下一樣，不擠在最後一幀裡。
    if (_pending == null) return;
    Timer.run(() {
      final pending = _pending;
      _pending = null;
      if (!mounted || pending == null) return;
      run(origin: pending.origin, change: pending.change);
    });
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) => _lastPointerDown = event.position,
      child: RepaintBoundary(
        key: _boundaryKey,
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            ThemeCoverScope(
              cover: this,
              released: _released,
              child: widget.child,
            ),
            if (snapshot != null)
              Positioned.fill(
                // 轉場中照常操作：點擊穿過蓋圖落在底下的新畫面。
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _InkRevealPainter(
                        snapshot: snapshot,
                        origin: _origin,
                        progress: _progress,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 畫舊畫面的擷取圖，並從 [origin] 挖掉一個隨 [progress] 長大、邊緣柔和的圓。
class _InkRevealPainter extends CustomPainter {
  _InkRevealPainter({
    required this.snapshot,
    required this.origin,
    required this.progress,
  }) : super(repaint: progress);

  final ui.Image snapshot;
  final Offset origin;
  final Animation<double> progress;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    // 到最遠的角再加上邊緣寬度，結束時整片蓋圖都已挖空。
    final farthest = [
      bounds.topLeft,
      bounds.topRight,
      bounds.bottomLeft,
      bounds.bottomRight,
    ].map((corner) => (corner - origin).distance).reduce(math.max);
    final radius = (farthest + _kFeather) * progress.value;

    canvas.saveLayer(bounds, Paint());
    canvas.drawImageRect(
      snapshot,
      Rect.fromLTWH(
        0,
        0,
        snapshot.width.toDouble(),
        snapshot.height.toDouble(),
      ),
      bounds,
      Paint()..filterQuality = FilterQuality.low,
    );
    if (radius > 0) {
      final solid = math.max(0.0, radius - _kFeather) / radius;
      canvas.drawCircle(
        origin,
        radius,
        Paint()
          ..blendMode = BlendMode.dstOut
          ..shader = ui.Gradient.radial(
            origin,
            radius,
            const [Color(0xFF000000), Color(0xFF000000), Color(0x00000000)],
            [0, solid, 1],
          ),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_InkRevealPainter oldDelegate) =>
      oldDelegate.snapshot != snapshot ||
      oldDelegate.origin != origin ||
      oldDelegate.progress != progress;
}
