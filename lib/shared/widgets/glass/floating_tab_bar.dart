import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../../layout/readable_width.dart';
import '../../theme/app_chrome.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import 'glass.dart';
import 'lens_motion.dart';
import 'tab_bar_look.dart';
import '../skeleton/launch_entrance.dart';

import 'package:night_reader/core/chinese/ui_language.dart';

class FloatingTabItem {
  const FloatingTabItem({required this.icon, required this.label});

  /// 選中與未選都用同一個圖示（空心），只換顏色：選取膠囊滑過中點時圖示
  /// 的形狀不換。
  final IconData icon;
  final String label;
}

/// 主頁交給各分頁的開關：分頁進入整頁編輯（例如書架多選）時設為 true，
/// 浮動分頁列沉下、主頁鎖住左右換頁，由分頁自己的工具列佔用
/// [FloatingTabBar.slotOf] 的位置。
class FloatingTabBarScope extends InheritedWidget {
  const FloatingTabBarScope({
    super.key,
    required this.hidden,
    required super.child,
  });

  final ValueNotifier<bool> hidden;

  /// 分頁只寫入開關，不需要因開關變化而重建，因此不建立依賴。
  static ValueNotifier<bool>? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<FloatingTabBarScope>()?.hidden;

  @override
  bool updateShouldNotify(FloatingTabBarScope oldWidget) =>
      !identical(hidden, oldWidget.hidden);
}

/// 墊在浮動分頁列（或佔用它位置的編輯工具列）後方、由下往上的顏色漸隱帶：
/// 從螢幕底緣到分頁島上緣再往上 [AppSpacing.sm]（分頁列自己的
/// 上內距）與 [AppGlass.tabBarFadeHeight] 是一整段漸層（[EdgeFade.chrome]），
/// 螢幕底緣實色、往上越來越淡，內容透到分頁島底下。只畫一段漸層，不模糊。
///
/// 貼齊底部放在延伸到分頁列底下（`extendBody: true`）的內容上方；高度取
/// `MediaQuery.paddingOf(context).bottom`，那段已含分頁列與系統手勢區。
/// [hidden] 時跟分頁列一樣沉下。
class FloatingTabBarFade extends StatelessWidget {
  const FloatingTabBarFade({
    super.key,
    required this.color,
    this.hidden = false,
  });

  /// 目前可見頁面的背景色。
  final Color color;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    final height =
        MediaQuery.paddingOf(context).bottom + AppGlass.tabBarFadeHeight;
    return IgnorePointer(
      child: SizedBox(
        height: height,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: hidden ? 0 : 1),
          duration: AppMotion.menu,
          curve: hidden ? AppMotion.exitCurve : AppMotion.menuCurve,
          builder: (context, shown, _) {
            if (shown <= 0) return const SizedBox.shrink();
            // 跟分頁列一樣只滑動，不淡（ADR 0022）。
            return FractionalTranslation(
              translation: Offset(0, 1 - shown),
              child: EdgeFade.chrome(
                edge: AxisDirection.down,
                height: height,
                color: color,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Telegram iOS 26 式浮動膠囊分頁列，右側可附一顆圓形搜尋鈕。
///
/// 選取膠囊跟著 [controller] 的頁面位置連續移動（滑動切頁時同步）。手指一碰
/// 到分頁列，膠囊就浮起、滑到手指下的分頁，跟著手指左右走（[LensMotion]）；
/// 快點放開是點擊（[onTap]），按住 [AppMotion.lensHold] 或橫向移動超過觸控門檻
/// 就進入「拖著切換」，膠囊的位置一直交給 [onDrag]，放手時用 [onDrop] 告訴
/// 主頁停在哪個分頁。
///
/// 放在 [Scaffold.bottomNavigationBar] 並搭配 `extendBody: true`，內容會延伸到
/// 分頁列底下，浮動 SnackBar 也會自動避開分頁列。
class FloatingTabBar extends StatefulWidget {
  const FloatingTabBar({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onTap,
    this.onDrag,
    this.onDrop,
    this.controller,
    this.direct,
    this.onSearch,
    this.searchTooltip = '搜尋',
    this.hidden = false,
  });

  final List<FloatingTabItem> items;
  final int currentIndex;

  /// 點了某個分頁（含點目前的分頁，例如連點兩下回頂端）。
  final ValueChanged<int> onTap;

  /// 拖著切換時膠囊每動一下就給一次它在第幾個分頁（拖到兩個分頁之間是小數）；
  /// 第一次就是拖曳開始。
  final ValueChanged<double>? onDrag;

  /// 拖著切換放手了（或觸控被系統收走），停在這個分頁；沒給時換了分頁才呼叫
  /// [onTap]。
  final ValueChanged<int>? onDrop;

  /// 主頁的 [PageController]；提供時選取膠囊跟著頁面捲動位置（換頁中照
  /// [direct] 改跟 [currentIndex]）。
  final PageController? controller;

  /// 換頁中（值為 true）頁面不代表選取的分頁：點分頁時頁面已經直接到位，拖著
  /// 切換放手後頁面還在路上。膠囊照 [currentIndex] 用彈簧滑過去，不跟頁面的
  /// 捲動位置；換頁結束把值設回 false，不必重建分頁列。
  final ValueListenable<bool>? direct;

  /// 點右側搜尋鈕。
  final VoidCallback? onSearch;
  final String searchTooltip;

  /// 沉到畫面外並停止接收點擊；佔用的高度不變，內容不會跟著跳動。
  final bool hidden;

  /// 分頁列在延伸到其下方的頁面（`extendBody: true`）裡的位置，給取代
  /// 分頁列的工具列與底部浮動膠囊對齊用：左右和清單的卡片切齊（平板上
  /// 收在內容欄裡，[ReadableWidth.cardInsetOf]）。
  ///
  /// 底部系統區直接取螢幕（[View]）的值：有底部列的 Scaffold 會把頁面的
  /// padding 與 viewPadding 底部都扣掉、再只把 padding 加回列的高度，頁面裡
  /// 讀到的 viewPadding 底部是 0，用它會比分頁列低一個系統區。
  static EdgeInsets slotOf(BuildContext context) {
    // 系統區改變時（旋轉、切換手勢導覽）跟著重建：View 本身不通知，頁面裡
    // 的 viewPadding 底部前後都是 0；padding 底部在分頁列裡是系統區、在頁面
    // 裡是含系統區的列高，兩邊都會跟著變。
    MediaQuery.paddingOf(context);
    final view = View.of(context);
    final systemBottom = view.viewPadding.bottom / view.devicePixelRatio;
    return ReadableWidth.cardInsetOf(context)
        .copyWith(bottom: systemBottom + AppGlass.tabBarBottomGap);
  }

  /// 分頁列整列（分頁列與搜尋鈕）上方留的空白：頁面的底部內距是這一段
  /// 加整列高度、底下的距離與系統區。
  static const double topInset = AppSpacing.sm;

  /// 取代分頁列、和它一樣高的工具列（書架多選）放的位置：照 [slotOf]，
  /// 底下再加整列比分頁列高出的一半（搜尋鈕比分頁列大時兩者垂直置中），
  /// 工具列才和被取代的分頁列在同一個位置。
  static EdgeInsets toolbarSlotOf(BuildContext context) {
    final look = TabBarLook.current.value;
    final slot = slotOf(context);
    return slot.copyWith(
      bottom: slot.bottom + (look.rowHeight - look.barHeight) / 2,
    );
  }

  /// 分頁列的寬度：和卡片左右切齊、扣掉右側搜尋鈕。選了置中的樣子
  /// （[TabBarLook.isCentered]）時每個分頁 [TabBarLook.centeredTabWidth] 寬，
  /// 放不下（很窄的分割視窗）就照切齊時的寬度。
  static double barWidthOf(
    BuildContext context, {
    required int count,
    required bool search,
  }) {
    final look = TabBarLook.current.value;
    final inset = ReadableWidth.cardInsetOf(context);
    final searchWidth = search ? look.searchSize + AppGlass.tabBarGap : 0;
    final full = math.max(
      0.0,
      MediaQuery.sizeOf(context).width - inset.left - inset.right - searchWidth,
    );
    if (!look.isCentered) return full;
    return math.min(
      full,
      TabBarLook.centeredTabWidth * count + AppGlass.tabInnerInset * 2,
    );
  }

  /// 搜尋鈕右緣離螢幕右邊多遠（收聽圓鈕疊在它正上方）。
  static double searchRightOf(BuildContext context, {required int tabCount}) {
    final look = TabBarLook.current.value;
    final side = ReadableWidth.cardInsetOf(context).right;
    if (!look.isCentered) return side;
    final group =
        barWidthOf(context, count: tabCount, search: true) +
        AppGlass.tabBarGap +
        look.searchSize;
    final width = MediaQuery.sizeOf(context).width;
    return math.max(side, (width - group) / 2);
  }

  @override
  State<FloatingTabBar> createState() => _FloatingTabBarState();
}

/// 按在分頁列上的那一根手指。
class _Touch {
  _Touch({required this.index, required this.start, required this.slop});

  /// 按下的分頁。
  final int index;

  /// 按下的地方（整個畫面的座標）。
  final Offset start;
  final double slop;

  /// 手指往後面的分頁移動了多少像素。
  double moved = 0;

  /// 離開按下的地方太遠，放開不算點擊。
  bool strayed = false;

  /// 進入拖著切換了。
  bool dragging = false;

  /// 拖曳中膠囊在哪個分頁，跨過中線才換（震一下）。
  int cell = 0;
}

class _FloatingTabBarState extends State<FloatingTabBar>
    with SingleTickerProviderStateMixin {
  late final LensMotion _lens = LensMotion(at: _pagePosition());
  late final Ticker _ticker;
  Duration _tickedAt = Duration.zero;

  _Touch? _touch;
  Timer? _hold;

  /// 剛放手選的分頁；主頁下一幀重建之後 [FloatingTabBar.currentIndex] 才跟上，
  /// 這之前膠囊先往這裡走。
  int? _chosen;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_onTick);
    TabBarLook.current.addListener(_onLookChanged);
    widget.controller?.addListener(_follow);
    widget.direct?.addListener(_follow);
  }

  @override
  void didUpdateWidget(FloatingTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_follow);
      widget.controller?.addListener(_follow);
    }
    if (oldWidget.direct != widget.direct) {
      oldWidget.direct?.removeListener(_follow);
      widget.direct?.addListener(_follow);
    }
    _follow();
    if (widget.hidden && _touch != null) {
      // 按著的時候分頁列沉下去：等這一幀建完再當成放手。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.hidden) _onCancel();
      });
    }
  }

  @override
  void dispose() {
    TabBarLook.current.removeListener(_onLookChanged);
    widget.controller?.removeListener(_follow);
    widget.direct?.removeListener(_follow);
    _hold?.cancel();
    _ticker.dispose();
    _lens.dispose();
    super.dispose();
  }

  void _onLookChanged() => setState(() {});

  bool get _isStill => MediaQuery.disableAnimationsOf(context);

  /// 膠囊現在該不該跟著頁面的捲動位置；換頁中與沒有頁面時照選取的分頁。
  bool get _followsPage {
    final controller = widget.controller;
    return !(widget.direct?.value ?? false) &&
        controller != null &&
        controller.hasClients &&
        controller.position.hasContentDimensions;
  }

  double _pagePosition() => _followsPage
      ? widget.controller!.page ?? widget.currentIndex.toDouble()
      : widget.currentIndex.toDouble();

  bool _onPage = false;

  /// 沒有手指按著時，膠囊跟著頁面，或滑到選取的分頁。
  void _follow() {
    if (_touch != null || _chosen != null) return;
    final onPage = _followsPage;
    final at = _pagePosition();
    if (_isStill) {
      if (_lens.position != at || _lens.lift > 0) _lens.place(at);
    } else if (onPage && _onPage) {
      _lens.track(at, gentle: true);
      _wake();
    } else if (at != _lens.target || onPage != _onPage) {
      _lens.moveTo(at);
      _wake();
    }
    _onPage = onPage;
  }

  void _wake() {
    if (_ticker.isActive) return;
    _tickedAt = Duration.zero;
    _ticker.start();
  }

  void _onTick(Duration elapsed) {
    final passed = elapsed - _tickedAt;
    _tickedAt = elapsed;
    if (passed <= Duration.zero) return;
    final resting = _lens.tick(
      passed.inMicroseconds / Duration.microsecondsPerSecond,
    );
    _report();
    if (resting) _ticker.stop();
  }

  int _cellUnder(double dx) {
    final count = widget.items.length;
    final cell = ((dx - AppGlass.tabInnerInset) / _lens.extent).floor().clamp(
      0,
      count - 1,
    );
    return _mirrored ? count - 1 - cell : cell;
  }

  bool get _mirrored => Directionality.of(context) == TextDirection.rtl;

  void _onDown(PointerDownEvent event, double slop) {
    final index = _cellUnder(event.localPosition.dx);
    _touch = _Touch(index: index, start: event.position, slop: slop)
      ..cell = widget.currentIndex;
    _hold = Timer(AppMotion.lensHold, _startDragging);
    _moveLens(index);
  }

  /// 膠囊離開頁面或手指，改去 [index]：按著時浮起，放手後快到了才落下。系統
  /// 關閉動畫時直接到、不浮起。
  void _moveLens(int index, {double? velocity}) {
    if (_isStill) {
      _lens.place(index.toDouble());
      return;
    }
    if (_touch != null) {
      _lens
        ..lifted = true
        ..moveTo(index.toDouble(), velocity: velocity);
    } else {
      _lens.landAt(index.toDouble(), velocity: velocity);
    }
    _wake();
  }

  void _onMove(PointerMoveEvent event) {
    final touch = _touch;
    if (touch == null) return;
    final offset = event.position - touch.start;
    touch.moved = _mirrored ? -offset.dx : offset.dx;
    if (offset.distance > touch.slop) {
      touch.strayed = true;
      // 往上滑開是反悔，停久了也不算按住；之後橫移仍可以拖著切換。
      _hold?.cancel();
    }
    final wanted = touch.index + touch.moved / _lens.extent;
    final last = widget.items.length - 1.0;
    final at = wanted.clamp(0.0, last);
    if (_isStill) {
      _lens.place(at);
    } else {
      _lens.track(at, pull: (wanted - at) * _lens.extent);
      _wake();
    }
    if (!touch.dragging && offset.dx.abs() > touch.slop) {
      _startDragging();
    } else {
      _report();
    }
  }

  void _startDragging() {
    _hold?.cancel();
    final touch = _touch;
    if (touch == null || touch.dragging) return;
    touch.dragging = true;
    _report();
  }

  /// 拖著切換時把膠囊的位置交給主頁，跨過中線震一下。
  void _report() {
    final touch = _touch;
    if (touch == null || !touch.dragging) return;
    final at = _lens.position.clamp(0.0, widget.items.length - 1.0);
    final cell = LensMotion.cellAt(at, from: touch.cell);
    if (cell != touch.cell) {
      touch.cell = cell;
      AppHaptics.select();
    }
    widget.onDrag?.call(at);
  }

  void _onUp(double velocity) {
    final touch = _touch;
    if (touch == null) return;
    if (touch.dragging) {
      final speed = (_mirrored ? -velocity : velocity) / _lens.extent;
      _drop(
        LensMotion.landing(_lens.target, speed, count: widget.items.length),
        velocity: speed,
      );
    } else if (touch.strayed) {
      _letGo();
    } else {
      if (touch.index != widget.currentIndex) AppHaptics.select();
      _choose(touch.index);
      widget.onTap(touch.index);
    }
  }

  void _onCancel() {
    final touch = _touch;
    if (touch == null) return;
    if (touch.dragging) {
      _drop(LensMotion.landing(_lens.position, 0, count: widget.items.length));
    } else {
      _letGo();
    }
  }

  void _drop(int index, {double velocity = 0}) {
    _choose(index, velocity: velocity);
    if (widget.onDrop case final onDrop?) {
      onDrop(index);
    } else if (index != widget.currentIndex) {
      widget.onTap(index);
    }
  }

  /// 放手：膠囊滑到 [index] 落下。主頁重建之後照它給的狀態走。
  void _choose(int index, {double? velocity}) {
    _hold?.cancel();
    _touch = null;
    _chosen = index;
    _onPage = false;
    _moveLens(index, velocity: velocity);
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        _chosen = null;
        _follow();
      })
      ..ensureVisualUpdate();
  }

  /// 沒有選任何分頁就離開：膠囊回原本的地方。
  void _letGo() {
    _hold?.cancel();
    _touch = null;
    _onPage = false;
    _lens.lifted = false;
    _follow();
    _wake();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    final look = TabBarLook.current.value;
    // 分頁列加搜尋鈕的左右和清單的卡片切齊（平板上收在內容欄裡）。
    final side = ReadableWidth.cardInsetOf(context).left;
    final barWidth = FloatingTabBar.barWidthOf(
      context,
      count: widget.items.length,
      search: widget.onSearch != null,
    );

    final backdrop = Theme.of(context).scaffoldBackgroundColor;
    final bar = Padding(
      padding: EdgeInsets.fromLTRB(
        side,
        FloatingTabBar.topInset,
        side,
        bottom + AppGlass.tabBarBottomGap,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // 開 App 時先是骨架，跟書架一起換成玻璃（LaunchEntrance）。
          LaunchSkeleton(
            backdrop: backdrop,
            child: SizedBox(
              width: barWidth,
              height: look.barHeight,
              child: _buildBar(context, barWidth),
            ),
          ),
          if (widget.onSearch != null) ...[
            const SizedBox(width: AppGlass.tabBarGap),
            LaunchSkeleton(
              backdrop: backdrop,
              child: Semantics(
                button: true,
                label: UiLanguageText.convertNullable(
                  context,
                  widget.searchTooltip,
                ),
                child: PressScale(
                  onTap: widget.onSearch,
                  child: SizedBox.square(
                    dimension: look.searchSize,
                    child: GlassSurface(
                      shape: BoxShape.circle,
                      child: Icon(
                        Icons.search_rounded,
                        size: look.searchIconSize,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    // 只滑動不淡（ADR 0022）；bar 本身已含到螢幕底緣的內距。
    return IgnorePointer(
      ignoring: widget.hidden,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: widget.hidden ? 0 : 1),
        duration: AppMotion.menu,
        curve: widget.hidden ? AppMotion.exitCurve : AppMotion.menuCurve,
        child: bar,
        builder: (context, shown, child) =>
            GlassSlide(shown: shown, edge: AxisDirection.down, child: child!),
      ),
    );
  }

  Widget _buildBar(BuildContext context, double barWidth) {
    final chrome = AppChrome.of(context);
    final count = widget.items.length;
    final itemWidth = (barWidth - AppGlass.tabInnerInset * 2) / count;

    _lens.extent = itemWidth;

    // 每個分頁的圖示與字在這裡建好一次（未選的用未選色、選取的用選取色），
    // 膠囊滑動的每一幀沿用同一份，只換染色與大小（[_TabItem]）。
    final scheme = Theme.of(context).colorScheme;
    final glyphs = [
      for (final item in widget.items)
        (
          idle: _TabGlyph(
            icon: item.icon,
            label: item.label,
            color: scheme.onSurfaceVariant,
          ),
          selected: _TabGlyph(
            icon: item.icon,
            label: item.label,
            color: scheme.primary,
          ),
        ),
    ];

    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      // 讀屏的點擊沒有位置，交給各分頁自己的語意動作。
      excludeFromSemantics: true,
      gestures: {
        _LensTouchRecognizer:
            GestureRecognizerFactoryWithHandlers<_LensTouchRecognizer>(
              _LensTouchRecognizer.new,
              (recognizer) => recognizer
                ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                ..velocityTrackerBuilder = ScrollConfiguration.of(context)
                    .velocityTrackerBuilder(context)
                ..onDown = _onDown
                ..onMove = _onMove
                ..onUp = _onUp
                ..onCancel = _onCancel,
            ),
      },
      child: GlassSurface(
        borderRadius: AppRadius.pillShape,
        // 膠囊與圖示聽 [_lens] 自己重畫，移動的每一幀都不重建。
        child: CustomPaint(
          painter: _LensPainter(
            lens: _lens,
            color: chrome.selectionLens,
            mirrored: _mirrored,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppGlass.tabInnerInset),
            child: Row(
              children: [
                for (var i = 0; i < count; i++)
                  Expanded(
                    child: _TabItem(
                      lens: _lens,
                      index: i,
                      selected: i == widget.currentIndex,
                      label: widget.items[i].label,
                      glyph: glyphs[i],
                      onActivate: () => widget.onTap(i),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 分頁列上的觸控：手指一碰到就接手，只認第一根，移出分頁列仍繼續跟。
class _LensTouchRecognizer extends OneSequenceGestureRecognizer {
  _LensTouchRecognizer()
    : super(allowedButtonsFilter: (buttons) => buttons == kPrimaryButton);

  late GestureVelocityTrackerBuilder velocityTrackerBuilder;
  late void Function(PointerDownEvent event, double slop) onDown;
  late void Function(PointerMoveEvent event) onMove;

  /// 放開，帶著橫向的速度（每秒幾像素）。
  late void Function(double velocity) onUp;
  late VoidCallback onCancel;

  int? _pointer;
  VelocityTracker? _velocity;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_pointer != null) return;
    super.addAllowedPointer(event);
    _pointer = event.pointer;
    _velocity = velocityTrackerBuilder(event)
      ..addPosition(event.timeStamp, event.position);
    resolve(GestureDisposition.accepted);
    onDown(event, computeHitSlop(event.kind, gestureSettings));
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    switch (event) {
      case PointerMoveEvent():
        _velocity!.addPosition(event.timeStamp, event.position);
        onMove(event);
      case PointerUpEvent():
        final velocity = _velocity!.getVelocity().pixelsPerSecond.dx;
        _pointer = null;
        onUp(velocity);
      case PointerCancelEvent():
        _pointer = null;
        onCancel();
    }
    stopTrackingIfPointerNoLongerDown(event);
  }

  @override
  void rejectGesture(int pointer) {
    if (pointer == _pointer) {
      _pointer = null;
      onCancel();
    }
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) => _pointer = null;

  @override
  String get debugDescription => 'tab bar lens';
}

/// 畫選取膠囊；位置與形變跟著 [lens] 重畫，不重建。
class _LensPainter extends CustomPainter {
  _LensPainter({
    required this.lens,
    required this.color,
    required this.mirrored,
  }) : super(repaint: lens);

  final LensMotion lens;
  final Color color;
  final bool mirrored;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = lens.rectIn(
      size,
      inset: AppGlass.tabInnerInset,
      rise: AppMotion.lensLift,
      mirrored: mirrored,
    );
    canvas.drawRRect(AppRadius.pillShape.toRRect(rect), Paint()..color = color);
  }

  @override
  bool shouldRepaint(_LensPainter oldDelegate) =>
      oldDelegate.lens != lens ||
      oldDelegate.color != color ||
      oldDelegate.mirrored != mirrored;
}

class _TabItem extends StatefulWidget {
  const _TabItem({
    required this.lens,
    required this.index,
    required this.selected,
    required this.label,
    required this.glyph,
    required this.onActivate,
  });

  final LensMotion lens;
  final int index;
  final bool selected;
  final String label;
  final ({_TabGlyph idle, _TabGlyph selected}) glyph;

  /// 讀屏的點擊動作；手指點擊由外層依位置判斷，讀屏沒有位置可用。
  final VoidCallback onActivate;

  @override
  State<_TabItem> createState() => _TabItemState();
}

class _TabItemState extends State<_TabItem> {
  /// 膠囊離這個分頁不到半格：用選取色畫好的那一份。只有跨過一半時才重建。
  late bool _near = _isNear;

  bool get _isNear => (widget.lens.position - widget.index).abs() < 0.5;

  @override
  void initState() {
    super.initState();
    widget.lens.addListener(_onLens);
  }

  @override
  void dispose() {
    widget.lens.removeListener(_onLens);
    super.dispose();
  }

  void _onLens() {
    if (_near != _isNear) setState(() => _near = !_near);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: widget.selected,
      label: UiLanguageText.convert(context, widget.label),
      onTap: widget.onActivate,
      excludeSemantics: true,
      // 圖示與字照字形的透明度染色；換顏色與大小只重畫這一層，圖示與字
      // 不重建。染的是用未選色或選取色畫好的那一份：字的反鋸齒照字的顏色調
      // （白字的邊比深色字實，染回深色後看起來變粗），用端點的顏色畫，靜止時
      // 染回同一個顏色，和直接用那個顏色畫的一模一樣。
      child: _UnderLens(
        lens: widget.lens,
        index: widget.index,
        idle: scheme.onSurfaceVariant,
        selected: scheme.primary,
        child: _near ? widget.glyph.selected : widget.glyph.idle,
      ),
    );
  }
}

/// 膠囊底下的圖示與字：離膠囊越近越接近選取色，膠囊浮起時跟著放大。只在
/// 膠囊動的時候重畫，不重建、不重新排版。
class _UnderLens extends SingleChildRenderObjectWidget {
  const _UnderLens({
    required this.lens,
    required this.index,
    required this.idle,
    required this.selected,
    super.child,
  });

  final LensMotion lens;
  final int index;
  final Color idle;
  final Color selected;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderUnderLens(lens, index, idle, selected);

  @override
  void updateRenderObject(BuildContext context, _RenderUnderLens renderObject) {
    renderObject
      ..lens = lens
      ..index = index
      ..idle = idle
      ..selected = selected
      ..markNeedsPaint();
  }
}

class _RenderUnderLens extends RenderProxyBox {
  _RenderUnderLens(this._lens, this.index, this.idle, this.selected);

  LensMotion _lens;
  set lens(LensMotion value) {
    if (value == _lens) return;
    if (attached) _lens.removeListener(markNeedsPaint);
    _lens = value;
    if (attached) _lens.addListener(markNeedsPaint);
  }

  int index;
  Color idle;
  Color selected;

  /// 膠囊離這個分頁多近，正中是 1、一格以外是 0。
  double get _closeness => (1 - (_lens.position - index).abs()).clamp(0.0, 1.0);

  Matrix4? get _magnified {
    final scale = 1 + AppMotion.lensMagnify * _lens.lift * _closeness;
    if (scale == 1) return null;
    final center = size.center(Offset.zero);
    return Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _lens.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _lens.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_magnified case final magnified?) transform.multiply(magnified);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final color = Color.lerp(idle, selected, _closeness)!;
    final magnified = _magnified;
    layer = context.pushColorFilter(
      offset,
      ColorFilter.mode(color, BlendMode.srcIn),
      magnified == null
          ? super.paint
          : (context, offset) => context.pushTransform(
              needsCompositing,
              offset,
              magnified,
              super.paint,
            ),
      oldLayer: layer as ColorFilterLayer?,
    );
  }
}

/// 分頁的圖示與名稱，用 [color] 畫。
class _TabGlyph extends StatelessWidget {
  const _TabGlyph({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  // 系統字級很大時（例如 200%）圖示加字會比分頁高，整組等比縮小放進去，
  // 不裁字。
  Widget build(BuildContext context) => FittedBox(
    fit: BoxFit.scaleDown,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: TabBarLook.current.value.tabIconSize, color: color),
        const SizedBox(height: 2),
        UiText(
          label,
          maxLines: 1,
          style: AppTextStyles.micro.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    ),
  );
}
