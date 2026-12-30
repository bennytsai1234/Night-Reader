import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/navigation/still_work.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/pixel_translation.dart';
import 'package:night_reader/shared/widgets/text/steady_text_style.dart';

/// 開關 [ReaderSidePanel] 的遙控器，由閱讀頁建立與釋放。
class ReaderSidePanelController {
  _ReaderSidePanelState? _state;

  final ValueNotifier<bool> _shown = ValueNotifier(false);

  /// 面板在畫面上：從準備打開（或手指按在左緣）到收完為止。面板內容聽它，
  /// 變成 true 時重設成剛打開的樣子；收著時不理會目前章這類變化。
  ValueListenable<bool> get shown => _shown;

  final ValueNotifier<bool> _settled = ValueNotifier(false);

  /// 面板全開、停著：滑出的動畫播完為 true，一開始拖或收起就是 false。
  ValueListenable<bool> get settled => _settled;

  final ValueNotifier<bool> _preparing = ValueNotifier(false);

  /// 還在左邊外面準備（要求打開之後，或手指按在左緣還沒拉動）：面板的內容可以
  /// 分好幾格建。手指一拉動就是 false，面板這一格就會露出來，內容要當下建好。
  ValueListenable<bool> get preparing => _preparing;

  Future<void>? _content;

  /// 面板的內容要分好幾格才建得好（`DrawerRowPace`）：這次打開等 [ready]
  /// 才滑出來。
  void waitFor(Future<void> ready) => _content = ready;

  /// 打開中：從要求打開到開始收起為止（同 Scaffold 抽屜的 isDrawerOpen）。
  bool get isOpen => _state?._phase.open ?? false;

  /// 面板佔著畫面：打開中，或手指正拉著、正在收起而還在畫面上。返回鍵
  /// 這時只收面板。
  bool get isOnScreen => _state?._phase.covering ?? false;

  void open() => _state?._requestOpen();

  void close() => _state?._requestClose();

  void dispose() {
    _shown.dispose();
    _settled.dispose();
    _preparing.dispose();
  }
}

/// 閱讀器左側的面板（目錄），蓋在 [child] 上：暗幕、拖曳、點旁邊收起與
/// 速度都照 Flutter 的 Scaffold 抽屜。
///
/// 和 Scaffold 抽屜不同的是面板一直掛著：第一次要用時才建，之後收著時留在
/// 元件樹裡、不畫，也不跟著閱讀頁重建（沿用上一次的 [panel]）。收著時換了配色，
/// 等畫面靜止就把面板拆掉，下次打開照第一次那樣分格建；整份目錄重換一次顏色
/// 會佔掉好幾幀，而面板每次打開本來就從頭來。
///
/// 打開時先在畫面靜止的那一幀把面板更新好，那一幀很重時再停
/// [AppMotion.stillGap]，滑出的每一幀只平移面板、改暗幕的濃淡（ADR 0037
/// 策略一、二）。手指按在左緣時就先準備，往右拖時面板已經建好，只跟著手指走
/// （策略四）。
class ReaderSidePanel extends StatefulWidget {
  const ReaderSidePanel({
    super.key,
    required this.controller,
    required this.panel,
    required this.child,
    this.onOpenChanged,
    this.onClosed,
  });

  final ReaderSidePanelController controller;

  /// 面板本身（[Drawer]）。
  final Widget panel;
  final Widget child;

  /// 開始打開（true）與開始收起（false）時呼叫。
  final ValueChanged<bool>? onOpenChanged;

  /// 收到底、面板離開畫面時呼叫。
  final VoidCallback? onClosed;

  @override
  State<ReaderSidePanel> createState() => _ReaderSidePanelState();
}

class _ReaderSidePanelState extends State<ReaderSidePanel>
    with SingleTickerProviderStateMixin {
  /// 照 Flutter 的抽屜：甩動算數的最低速度與左緣的感應寬度（收放的基準時間
  /// 在 [AppMotion.sidePanelSettle]）。
  static const double _minFlingVelocity = 365;
  static const double _edgeDragWidth = 20;

  /// 從要求打開到那一幀畫完超過這麼久，就是準備面板的工作很重（同按鈕
  /// 回彈的 `PressScale`）。
  static const Duration _heavyFrame = Duration(milliseconds: 16);

  late final AnimationController _position = AnimationController(
    vsync: this,
    duration: AppMotion.sidePanelSettle,
  )..addStatusListener(_onStatus);

  final GlobalKey _panelKey = GlobalKey();

  /// 面板自己的焦點範圍：打開時焦點移進來，不留在被蓋住的閱讀頁（同系統
  /// 抽屜）。
  final FocusScopeNode _focusScope = FocusScopeNode(
    debugLabel: 'ReaderSidePanel',
  );

  _Phase _phase = const _Hidden();

  /// 面板收著過幾次，和按下時記的 [_touchClosings] 對照：按著的途中面板
  /// 收著過（例如按了返回），這次觸控之後就不再動面板，面板又被打開了也
  /// 一樣。和階段同時成立，所以另記。
  int _closings = 0;
  int _touchClosings = 0;

  /// 收著時沿用的面板元件；第一次準備時才有，之後掛到換配色為止。
  Widget? _panel;

  /// 掛著的面板用的配色；和現在的不同就不再沿用（[_isStale]）。
  ThemeData? _panelTheme;

  /// 面板掛上過幾次：配色過時的那一份不更新，換一份新的。
  int _mounts = 0;

  /// 上一次建畫面時面板在不在畫面上。
  bool _wasShown = false;

  /// 收著時換了配色：這一份不再打開。
  bool _isStale(BuildContext context) =>
      _panel != null && !_phase.shown && _panelTheme != Theme.of(context);

  ValueNotifier<bool> get _shown => widget.controller._shown;

  @override
  void initState() {
    super.initState();
    widget.controller._state = this;
    // 收著時面板裡不能取得焦點；打開中才能（[_go]）。
    _focusScope.descendantsAreFocusable = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 排在面板自己補換配色（[ThemeWhenShown]）的前面，拆掉就不必補了。
    if (_isStale(context)) {
      StillWork.instance.add(_drop, atMost: AppMotion.latencySettle);
    }
  }

  void _drop() {
    if (_isStale(context)) setState(() => _panel = null);
  }

  @override
  void didUpdateWidget(ReaderSidePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller._state == this) {
        oldWidget.controller._state = null;
      }
      widget.controller._state = this;
    }
  }

  @override
  void dispose() {
    StillWork.instance.remove(_drop);
    if (_phase case _Preparing(:final hold)) hold?.cancel();
    if (widget.controller._state == this) widget.controller._state = null;
    _position.dispose();
    _focusScope.dispose();
    super.dispose();
  }

  double get _width {
    final box = _panelKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.width : 304;
  }

  /// 換到下一個階段：對外的通知與要不要重建都只在這裡，照前後兩個階段算。
  /// 先換好階段再動 [_position]，動畫的狀態通知是同步的。傳回 [next] 還是
  /// 不是現在的階段：開關的通知裡又要求打開或收起，就已經換成別的（剩下的
  /// 通知由那一次發），呼叫的地方不再動畫。
  bool _go(_Phase next) {
    final before = _phase;
    if (identical(before, next)) return true;
    if (before case _Preparing(:final hold)) hold?.cancel();
    _phase = next;
    if (next is _Hidden) _closings++;
    // 建畫面只讀這三件，沒變就不重建：
    // 開始滑出、拖著打開的面板、放手彈回都落在畫面正在動的幀（ADR 0037
    // 策略二）。從左緣開始拖（佔著畫面）時要重建，遮擋才跟上；開始收起時
    // 重建，把讀屏在點下去那一幀還給閱讀頁（ADR 0036 第 1 條），收到底那
    // 一幀就不必重算整頁讀屏資料。面板沿用同一個元件，不跟著重建。
    if (before.shown != next.shown ||
        before.covering != next.covering ||
        before.shieldsSemantics != next.shieldsSemantics) {
      setState(() {});
    }
    if (before.open != next.open) {
      // 面板裡能不能取得焦點直接改在焦點範圍上，不等建畫面：焦點的變動在
      // 這一下（點下去、放手）就套用，跟著重建的元件落在這一幀，不落在收起
      // 動畫的第一格（ADR 0036 第 1 條）。收起時焦點回到打開前在閱讀頁的地方。
      _focusScope.descendantsAreFocusable = next.open;
      if (next.open) FocusScope.of(context).setFirstFocus(_focusScope);
      widget.onOpenChanged?.call(next.open);
      if (!identical(_phase, next)) return false;
    }
    _shown.value = next.shown;
    _syncPreparing();
    _syncSettled();
    if (next is _Hidden && before.opened) widget.onClosed?.call();
    return identical(_phase, next);
  }

  void _requestOpen() {
    switch (_phase) {
      case _Hidden() || _AtEdge():
        _prepareOpening();
      case _Closing() || _Dragging():
        // 收起途中、或手指拉著時要求打開：從這裡滑過去，這次拖曳剩下的不理。
        if (_go(const _Open())) _position.fling();
      case _Preparing() || _Open():
        return;
    }
  }

  /// 把面板放上畫面（還在左邊外面）、換成最新的面板元件，等這一幀畫完才
  /// 滑；內容要分好幾格建時等它建好（[ReaderSidePanelController.waitFor]）。
  /// 第一幀很重時，離那一幀至少停 [AppMotion.stillGap]（ADR 0037 策略一）。
  void _prepareOpening() {
    final preparing = _Preparing();
    if (!_go(preparing)) return;
    final started = Stopwatch()..start();
    unawaited(
      SchedulerBinding.instance.endOfFrame.then((_) async {
        final heavy = started.elapsed > _heavyFrame;
        started.reset();
        final content = widget.controller._content;
        widget.controller._content = null;
        if (content != null) await content;
        if (!mounted || _phase != preparing) return;
        final gap = AppMotion.stillGap - started.elapsed;
        if (!heavy || gap <= Duration.zero) {
          _slideOpen();
          return;
        }
        preparing.hold = Timer(gap, () {
          if (mounted && _phase == preparing) _slideOpen();
        });
      }),
    );
  }

  void _slideOpen() {
    if (_go(const _Open())) _position.fling();
  }

  void _requestClose() {
    switch (_phase) {
      case _Hidden() || _AtEdge():
        return;
      case _Preparing():
        // 還沒開始滑：面板沒出現過，直接收著。
        _go(const _Hidden());
      case _Open() || _Closing() || _Dragging():
        // 手指拉著時被要求收起（例如按返回）：這次拖曳剩下的不理。
        _slideClosed();
    }
  }

  /// 滑回左邊外面；已經在左緣就直接收著。
  void _slideClosed() {
    if (_position.isDismissed) {
      _go(const _Hidden());
      return;
    }
    if (_go(_Closing(opened: _phase.opened))) _position.fling(velocity: -1);
  }

  /// 放手時過了一半：滑到全開。已經全開就不動，不播一段原地的動畫（那幾幀
  /// 暗幕會跟著重畫）。
  void _settleOpen() {
    if (_go(const _Open()) && !_position.isCompleted) _position.fling();
  }

  void _syncPreparing() =>
      widget.controller._preparing.value = switch (_phase) {
        _Preparing() || _AtEdge() => true,
        _Dragging() => _position.isDismissed,
        _Hidden() || _Open() || _Closing() => false,
      };

  void _syncSettled() => widget.controller._settled.value =
      _phase is _Open && _position.isCompleted;

  /// 收到底：只在收起時算數，手指拉回左緣時還是拉著。
  void _onStatus(AnimationStatus status) {
    _syncSettled();
    if (status.isDismissed && _phase is _Closing) _go(const _Hidden());
  }

  /// 手指按下：動畫停在原處，等手勢判定是不是左右拖。收著時先把面板準備
  /// 好，往右拖時面板已經建好，只跟著手指走（策略四）。
  void _handleDragDown(DragDownDetails details) {
    _touchClosings = _closings;
    _position.stop();
    if (_phase is _Hidden) _go(const _AtEdge());
  }

  /// 這次觸控按下之後面板收著過：剩下的都不理。
  bool get _touchOutlived => _touchClosings != _closings;

  /// 手指真的開始左右拖：面板交給手指，還沒開始的滑出作廢，按著時才開始
  /// 的滑出停在這裡。
  void _handleDragStart(DragStartDetails details) {
    if (_touchOutlived) return;
    final from = _phase;
    if (_go(_Dragging(open: from.open, opened: from.opened))) _position.stop();
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_phase is! _Dragging) return;
    _position.value += details.primaryDelta! / _width;
    _syncPreparing();
  }

  void _handleDragEnd(DragEndDetails details) {
    final dragging = _phase;
    if (dragging is! _Dragging) return;
    // 放手時面板已經在左邊外面：拉一點就推回去，或打開後一路拖到底，都算
    // 收完。
    if (_position.isDismissed) {
      _go(const _Hidden());
      return;
    }
    final velocity = TouchRelease.velocityOr(details.velocity)
        .pixelsPerSecond
        .dx;
    if (velocity.abs() >= _minFlingVelocity) {
      final visualVelocity = velocity / _width;
      final next = visualVelocity > 0
          ? const _Open()
          : _Closing(opened: dragging.opened);
      if (_go(next)) _position.fling(velocity: visualVelocity);
    } else if (_position.value < 0.5) {
      _slideClosed();
    } else {
      _settleOpen();
    }
  }

  /// 按下之後沒有左右拖（點一下，或在目錄裡上下捲）：照面板停在哪一半定。
  void _handleDragCancel() {
    if (_touchOutlived || _position.isAnimating) return;
    switch (_phase) {
      case _AtEdge():
        _go(const _Hidden());
      case _Open() || _Closing():
        if (_position.value < 0.5) {
          _slideClosed();
        } else {
          _settleOpen();
        }
      case _Hidden() || _Preparing() || _Dragging():
        // 準備打開時按下又放開、沒有拖：照原本的打開繼續（點旁邊的那一下
        // 由暗幕收起）。
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final phase = _phase;
    if (phase.shown) {
      final theme = Theme.of(context);
      if (!_wasShown && _panelTheme != theme) _mounts++;
      _panelTheme = theme;
      _panel = widget.panel;
    }
    _wasShown = phase.shown;
    final panel = _panel;
    final scrim = ReaderMenuStyle.of(context).scrim;
    final edge = _edgeDragWidth + MediaQuery.paddingOf(context).left;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 面板打開與拉著時讀屏不讀被蓋住的閱讀頁；一開始收起就和焦點一起
        // 還給閱讀頁，收到底那一幀不重算整頁讀屏資料，也沒有任何一幀兩邊
        // 都讀不到。只改這一層的排除，閱讀頁不重建。
        ExcludeSemantics(
          excluding: phase.shieldsSemantics,
          child: widget.child,
        ),
        // 同一個手勢偵測一直掛在這裡：從左緣拖出來的那一下，面板出現後
        // 照樣跟著手指。
        _EdgeHitRegion(
          edgeWidth: edge,
          covering: () => _phase.covering,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            excludeFromSemantics: true,
            onHorizontalDragDown: _handleDragDown,
            onHorizontalDragStart: _handleDragStart,
            onHorizontalDragUpdate: _handleDragUpdate,
            onHorizontalDragEnd: _handleDragEnd,
            onHorizontalDragCancel: _handleDragCancel,
            child: panel != null
                // ExcludeSemantics 與 RepaintBoundary 包在 Offstage 外面：
                // 開始收起時面板已排除出讀屏，收到底把 Offstage 設成 true 時
                // 讀屏更新與重畫都停在這裡，不會往上波及整頁閱讀畫面。
                ? ExcludeSemantics(
                    excluding: !phase.shieldsSemantics,
                    child: RepaintBoundary(
                      child: Offstage(
                        offstage: !phase.shown,
                        child: TickerMode(
                          enabled: phase.shown,
                          child: _buildPanel(context, scrim, panel),
                        ),
                      ),
                    ),
                  )
                : const SizedBox.expand(),
          ),
        ),
      ],
    );
  }

  Widget _buildPanel(BuildContext context, Color scrim, Widget panel) {
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedBuilder(
          animation: _position,
          builder: (context, _) => IgnorePointer(
            ignoring: !_phase.covering,
            child: GestureDetector(
              onTap: _requestClose,
              child: Semantics(
                label: MaterialLocalizations.of(context)
                    .modalBarrierDismissLabel,
                child: ColoredBox(
                  color: Color.lerp(
                    scrim.withValues(alpha: 0),
                    scrim,
                    _position.value,
                  )!,
                ),
              ),
            ),
          ),
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: AnimatedBuilder(
            animation: _position,
            // 平移對齊整數實體像素：滑入時目錄的字不必每到新位置就補建
            // 字的貼圖。
            builder: (context, child) => PixelTranslation(
              fraction: Offset(_position.value - 1, 0),
              child: child,
            ),
            child: FocusScope(
              node: _focusScope,
              child: RepaintBoundary(
                key: _panelKey,
                // 面板量字寬時也讀外面的預設字樣，和配色一起留著。
                child: ThemeWhenShown(
                  key: ValueKey(_mounts),
                  child: SteadyTextStyle(child: panel),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 面板現在在哪一段。面板的
/// 位置是 [_ReaderSidePanelState._position] 的值，不是階段。
sealed class _Phase {
  const _Phase();

  /// 面板在畫面上（可能還在左邊外面）：遙控器的 `shown`。
  bool get shown => true;

  /// 面板佔著畫面：暗幕與面板接走整個畫面的觸控、返回鍵只收面板。
  bool get covering => true;

  /// 讀屏看面板、不讀底下的閱讀頁：準備打開、打開與手指拉著時為 true，
  /// 收起時和焦點一起還給閱讀頁。
  bool get shieldsSemantics => covering;

  /// 打開中：要求打開到開始收起（`isOpen`、`onOpenChanged`）。
  bool get open => false;

  /// 這一趟打開過：進入收著時才通知 `onClosed`。只是手指按在左緣、或拉
  /// 一點就放掉彈回去，不算打開過。
  bool get opened => open;
}

/// 收著：不在畫面上，只有左緣接得到觸控。
final class _Hidden extends _Phase {
  const _Hidden();

  @override
  bool get shown => false;

  @override
  bool get covering => false;
}

/// 手指按在左緣、還沒往右拖：面板在左邊外面準備好，不佔畫面。
final class _AtEdge extends _Phase {
  const _AtEdge();

  @override
  bool get covering => false;
}

/// 準備打開：面板在左邊外面換上最新的，等這一幀畫完（很重時再停一下）才
/// 滑出。每次要求打開是新的一個，等待回來時看現在還是不是它。
final class _Preparing extends _Phase {
  _Preparing();

  /// 準備那一幀很重時，停頓後才滑出的計時器。
  Timer? hold;

  @override
  bool get open => true;
}

/// 打開：滑向全開或已經全開。
final class _Open extends _Phase {
  const _Open();

  @override
  bool get open => true;
}

/// 收起：滑回左邊外面，到左緣就收著。
final class _Closing extends _Phase {
  const _Closing({required this.opened});

  @override
  final bool opened;

  @override
  bool get shieldsSemantics => false;
}

/// 拉著：面板跟著手指。打開中照拉之前。
final class _Dragging extends _Phase {
  const _Dragging({required this.open, required this.opened});

  @override
  final bool open;

  @override
  final bool opened;
}

/// 面板收著時只有左緣接得到觸控（往右拖拉出面板），其他地方直接穿過去給
/// 正文；面板在畫面上時整個畫面都歸面板。
class _EdgeHitRegion extends SingleChildRenderObjectWidget {
  const _EdgeHitRegion({
    required this.edgeWidth,
    required this.covering,
    required super.child,
  });

  final double edgeWidth;
  final bool Function() covering;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderEdgeHitRegion(edgeWidth: edgeWidth, covering: covering);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderEdgeHitRegion renderObject,
  ) {
    renderObject
      ..edgeWidth = edgeWidth
      ..covering = covering;
  }
}

class _RenderEdgeHitRegion extends RenderProxyBox {
  _RenderEdgeHitRegion({required this.edgeWidth, required this.covering});

  double edgeWidth;
  bool Function() covering;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!covering()) {
      if (position.dx > edgeWidth) return false;
      return super.hitTest(result, position: position);
    }
    // 佔著畫面時觸控一律不穿到底下：從左緣開始拖的那一幀，暗幕還沒重建、
    // 不接觸控，這時按下的另一根手指也歸面板。
    super.hitTest(result, position: position);
    return true;
  }
}
