import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 從外層主題算出一層自己的主題：底部面板墊高一階（[sheetThemeOf]）、
/// 閱讀選單的配色。
typedef ThemeDerivation = ThemeData Function(ThemeData base);

/// 彈出層從哪裡打開、裡面套什麼主題。
///
/// 彈出層的路由會把打開處到 Navigator 之間的主題複製一份定住
/// （[InheritedTheme.capture]）。從 [DerivedTheme] 底下打開時，複製到的是
/// 那一層主題在它打開當下的樣子，之後系統切換深淺也不跟著換。所以改從那一層
/// 的外面（[DerivedThemeScope.base]）打開，進了新的路由再照當下的主題算出
/// 那一層（[wrap]）。頁面留著配色的那一層（[ThemeWhenShown]）同樣從外面打開。
@immutable
class PopupOrigin {
  const PopupOrigin._(this.context, this.derive);

  factory PopupOrigin.of(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<DerivedThemeScope>();
    BuildContext outside(BuildContext context) {
      final outer = ThemeWhenShown.outsideOf(context);
      return Navigator.maybeOf(outer) == Navigator.maybeOf(context)
          ? outer
          : context;
    }

    // 那一層和打開處之間隔著另一個 Navigator 時，從外面打開會推到別的
    // Navigator 上，照原本的位置打開。
    if (scope == null ||
        Navigator.maybeOf(context) != Navigator.maybeOf(scope.base)) {
      return PopupOrigin._(outside(context), null);
    }
    return PopupOrigin._(outside(scope.base), scope.derive);
  }

  /// 拿來找 Navigator、複製主題的位置。
  final BuildContext context;

  /// 打開處那一層主題怎麼從 [context] 的主題算出來；null 是不用另外算。
  final ThemeDerivation? derive;

  /// 把彈出層的內容包在打開處的主題裡。
  Widget wrap(Widget child) {
    final derive = this.derive;
    return derive == null ? child : DerivedTheme(derive: derive, child: child);
  }
}

/// 照外層當下的主題算出這一層的主題（[derive]），系統切換深淺時跟著換；
/// 底下打開的彈出層從這一層外面打開、再照當下的主題算一次
/// （[PopupOrigin]）。
class DerivedTheme extends StatelessWidget {
  const DerivedTheme({super.key, required this.derive, required this.child});

  final ThemeDerivation derive;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 同一個路由裡疊了好幾層時，從最外層外面打開、依序算每一層。
    final outer = context.getInheritedWidgetOfExactType<DerivedThemeScope>();
    return DerivedThemeScope(
      base: outer?.base ?? context,
      derive: outer == null ? derive : (base) => derive(outer.derive(base)),
      child: Theme(data: derive(Theme.of(context)), child: child),
    );
  }
}

/// 記住 [DerivedTheme] 套上之前的位置（[base]）與怎麼算出那一層（[derive]）。
class DerivedThemeScope extends InheritedWidget {
  const DerivedThemeScope({
    super.key,
    required this.base,
    required this.derive,
    required super.child,
  });

  final BuildContext base;
  final ThemeDerivation derive;

  @override
  bool updateShouldNotify(DerivedThemeScope oldWidget) => false;
}

/// 彈出層的遮罩照當下主題取色（[AppChrome.barrier]），系統切換深淺時跟著
/// 換；[themes] 是打開處複製的主題，[derive] 是打開處那一層，取到的顏色和
/// 在打開處取的一樣。
///
/// 路由的遮罩色本來在打開時就定住；這裡在建遮罩時先照當下主題記下顏色，
/// 再交給路由原本的遮罩（淡入淡出照舊）。
Widget _liveBarrier(
  CapturedThemes themes,
  ThemeDerivation? derive,
  void Function(Color color) remember,
  Widget Function() build,
) => themes.wrap(
  Builder(
    builder: (context) {
      final theme = Theme.of(context);
      final derived = derive?.call(theme).extension<AppChrome>();
      remember((derived ?? AppChrome.of(context)).barrier);
      return build();
    },
  ),
);

/// 底部面板的路由：遮罩跟著當下主題（[_liveBarrier]），其餘照
/// [showModalBottomSheet]。時長與曲線照節奏表的 [AppMotion.sheetIn]、
/// [AppMotion.sheetOut]、[AppMotion.sheetCurve]（數字同 Flutter 預設）。
class _AppSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _AppSheetRoute({
    required super.builder,
    required CapturedThemes super.capturedThemes,
    required super.isScrollControlled,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.backgroundColor,
    super.elevation,
    super.shape,
    super.clipBehavior,
    super.constraints,
    super.isDismissible,
    super.useSafeArea,
    required this._barrier,
    required this.liveBarrier,
    required this.derive,
    required this.noticeTheme,
  }) : super(
         // 往下拉由 [_SheetDragRelay] 接，路由自己的那一份關掉。
         enableDrag: false,
         sheetAnimationStyle: const AnimationStyle(
           duration: AppMotion.sheetIn,
           reverseDuration: AppMotion.sheetOut,
           curve: AppMotion.sheetCurve,
           reverseCurve: AppMotion.sheetCurve,
         ),
       );

  /// 打開處那一層主題（[PopupOrigin.derive]）。
  final ThemeDerivation? derive;

  /// 面板那一層的主題，底部提示照它浮在面板上（[NoticeLayer]）。
  final ThemeDerivation? noticeTheme;

  /// 遮罩照主題取色（[AppChrome.barrier]）；呼叫端自己指定顏色時是 false，
  /// 一直用那個顏色。
  final bool liveBarrier;

  Color _barrier;

  @override
  Color get barrierColor => _barrier;

  // 提示原本畫在頁面的 Scaffold 上，被面板蓋住；面板上再蓋一層提示。
  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Stack(
    fit: StackFit.expand,
    children: [
      super.buildPage(context, animation, secondaryAnimation),
      capturedThemes!.wrap(NoticeLayer(surfaceTheme: noticeTheme)),
    ],
  );

  @override
  Widget buildModalBarrier() {
    if (!liveBarrier) return super.buildModalBarrier();
    return _liveBarrier(
      capturedThemes!,
      derive,
      (color) => _barrier = color,
      super.buildModalBarrier,
    );
  }
}

/// 照 [showModalBottomSheet] 打開底部面板，但從 [PopupOrigin] 打開、遮罩
/// 跟著當下主題（[_AppSheetRoute]）。[builder] 拿到的位置在面板路由裡，
/// 內容要自己包 [PopupOrigin.wrap]。
///
/// [isDismissible] 為 true 時面板上任何地方往下拉都能收起（[_SheetDragRelay]）；
/// 不能點外面關掉的面板也不能往下拉掉。
Future<T?> pushAppSheet<T>({
  required PopupOrigin origin,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool useRootNavigator = false,
  bool useSafeArea = false,
  bool isDismissible = true,
  String? barrierLabel,
  Color? backgroundColor,
  Color? barrierColor,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  ThemeDerivation? noticeTheme,
}) {
  final context = origin.context;
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final localizations = MaterialLocalizations.of(context);
  return navigator.push(
    _AppSheetRoute<T>(
      builder: (context) => _SheetDragRelay(
        enabled: isDismissible,
        // 全部面板只在這一層讓出鍵盤，拖曳仍照看得到的高度判斷。
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Builder(builder: builder),
        ),
      ),
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: isScrollControlled,
      barrierLabel: barrierLabel ?? localizations.scrimLabel,
      barrierOnTapHint: localizations.scrimOnTapHint(
        localizations.bottomSheetLabel,
      ),
      backgroundColor: backgroundColor,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      isDismissible: isDismissible,
      useSafeArea: useSafeArea,
      barrier: barrierColor ?? AppChrome.of(context).barrier,
      liveBarrier: barrierColor == null,
      derive: origin.derive,
      noticeTheme: noticeTheme ?? origin.derive,
    ),
  );
}

/// 底部面板的往下拉：手指放在面板任何地方往下拉，面板都跟手走；放開後照
/// [BottomSheet] 的門檻決定收起或彈回（拉過一半或往下甩超過每秒 700 px 收起）。
///
/// 放在 [BottomSheet] 的內容裡，借它的動畫控制器與 `onDragStart`、
/// `onDragEnd`（面板的位置才和手指一比一，放開後接得上收起或彈回）。
/// 手勢從兩條路進來，做的事一樣：
///
/// - 不會捲的地方（頁首、把手、內容比面板矮）：這裡自己的垂直拖曳。
/// - 會捲的內容：內容捲到頂後，同一次手勢繼續往下多出來的量
///   （[OverscrollNotification]）才帶動面板；往上拉不動面板。拉下去之後把
///   手指往回收，內容照常捲、面板留在原處，放開時照那刻的位置決定。
///
/// 「一半」是看得到的那一半：鍵盤開著時，面板在鍵盤後面的那一截（有輸入框
/// 的面板為了鍵盤墊高的部分）不算進去。照整個面板的高度算的話，看得到的
/// 部分拉過一半放開還會彈回（例如替換規則面板打著字往下拉）。
///
/// 收起走 [Navigator.maybePop]：用 [PopScope] 擋住返回的面板（例如儲存中）
/// 拉過一半放開也會彈回，不會被關掉。
///
/// 內容區的捲動手感也在這裡定：不畫拉伸或發光、一律夾住不彈跳（iOS 也
/// 一樣），面板在動時內容不會同時被拉長。
class _SheetDragRelay extends StatefulWidget {
  const _SheetDragRelay({required this.enabled, required this.child});

  /// false 時只設內容區的捲動手感，面板不能往下拉掉。
  final bool enabled;
  final Widget child;

  @override
  State<_SheetDragRelay> createState() => _SheetDragRelayState();
}

class _SheetDragRelayState extends State<_SheetDragRelay> {
  /// 照 [BottomSheet]：放開時往下甩得比這個快（px/s）就收起。
  static const double _minFlingVelocity = 700;

  /// 照 [BottomSheet]：面板被拉到只剩這個比例以下就收起。
  static const double _closeProgressThreshold = 0.5;

  /// 這一次手勢正在帶動面板。
  bool _dragging = false;
  BottomSheet? _sheet;
  double _height = 0;

  /// 放開時面板的位置（動畫控制器的值）低於這個就收起：看得到的部分只剩
  /// 不到一半（[_closeProgressThreshold]），鍵盤後面的那一截不算。
  double _closeBelow = _closeProgressThreshold;

  /// 手指的速度，放開時內容區沒送出結束通知（內容往上滑出去）也有值可用。
  VelocityTracker? _tracker;

  @override
  Widget build(BuildContext context) {
    final behavior = ScrollConfiguration.of(context).copyWith(
      overscroll: false,
      physics: const ReleaseFlingPhysics(
        parent: ClampingScrollPhysics(parent: RangeMaintainingScrollPhysics()),
      ),
    );
    final content = ScrollConfiguration(
      behavior: behavior,
      child: widget.child,
    );
    if (!widget.enabled) return content;
    return Listener(
      onPointerDown: (event) =>
          _tracker = VelocityTracker.withKind(event.kind)
            ..addPosition(event.timeStamp, event.position),
      onPointerMove: (event) =>
          _tracker?.addPosition(event.timeStamp, event.position),
      onPointerUp: (event) {
        _tracker?.addPosition(event.timeStamp, event.position);
        _end(TouchRelease.velocityOr(_tracker?.getVelocity() ?? Velocity.zero));
      },
      onPointerCancel: (_) => _end(Velocity.zero),
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: RawGestureDetector(
          excludeFromSemantics: true,
          gestures: <Type, GestureRecognizerFactory>{
            VerticalDragGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<
                  VerticalDragGestureRecognizer
                >(() => VerticalDragGestureRecognizer(debugOwner: this), (
                  instance,
                ) {
                  instance.onStart = _begin;
                  instance.onUpdate = (details) {
                    _update(details.primaryDelta ?? 0);
                  };
                  instance.onEnd = (details) {
                    _end(TouchRelease.velocityOr(details.velocity));
                  };
                  instance.onCancel = () {
                    _end(Velocity.zero);
                  };
                  instance.onlyAcceptDragOnThreshold = true;
                }),
          },
          child: content,
        ),
      ),
    );
  }

  bool _onScroll(ScrollNotification notification) {
    // 只看最外層的垂直內容區：裡面再包的輸入框、清單不帶動面板。
    if (notification.depth != 0 ||
        notification.metrics.axisDirection != AxisDirection.down) {
      return false;
    }
    if (notification is OverscrollNotification) {
      final drag = notification.dragDetails;
      // 手指拉的、拉過了頂端；慣性滑到頂端的那一下不算。
      if (drag == null || notification.overscroll >= 0) return false;
      if (!_dragging) {
        _begin(
          DragStartDetails(
            sourceTimeStamp: drag.sourceTimeStamp,
            globalPosition: drag.globalPosition,
            localPosition: drag.localPosition,
          ),
        );
      }
      _update(-notification.overscroll);
    } else if (notification is ScrollEndNotification) {
      final drag = notification.dragDetails;
      if (drag != null) _end(drag.velocity);
    }
    return false;
  }

  void _begin(DragStartDetails details) {
    if (_dragging) return;
    final sheet = context.findAncestorWidgetOfExactType<BottomSheet>();
    final controller = sheet?.animationController;
    final box = context
        .findAncestorStateOfType<State<BottomSheet>>()
        ?.context
        .findRenderObject();
    if (sheet == null ||
        controller == null ||
        box is! RenderBox ||
        controller.status == AnimationStatus.reverse) {
      return;
    }
    _sheet = sheet;
    _height = box.size.height;
    // 面板底下被鍵盤蓋住的那一截看不到，門檻只照鍵盤上面看得到的高度算。
    final hidden = MediaQuery.viewInsetsOf(context).bottom;
    final visible = _height - hidden;
    _closeBelow = hidden > 0 && visible > 0
        ? 1 - (1 - _closeProgressThreshold) * visible / _height
        : _closeProgressThreshold;
    _dragging = true;
    sheet.onDragStart?.call(details);
  }

  void _update(double delta) {
    final controller = _sheet?.animationController;
    if (!_dragging ||
        controller == null ||
        _height <= 0 ||
        controller.status == AnimationStatus.reverse) {
      return;
    }
    controller.value -= delta / _height;
  }

  void _end(Velocity velocity) {
    if (!_dragging) return;
    _dragging = false;
    final sheet = _sheet!;
    final controller = sheet.animationController!;
    if (controller.status == AnimationStatus.reverse) return;
    final closing =
        velocity.pixelsPerSecond.dy > _minFlingVelocity ||
        controller.value < _closeBelow;
    if (!closing) controller.forward();
    final dy = velocity.pixelsPerSecond.dy;
    sheet.onDragEnd?.call(
      DragEndDetails(
        velocity: Velocity(pixelsPerSecond: Offset(0, dy)),
        primaryVelocity: dy,
      ),
      isClosing: closing,
    );
    if (closing) _close(controller);
  }

  /// 收起；被 [PopScope] 擋住時彈回原位。
  Future<void> _close(AnimationController controller) async {
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route == null || !route.isCurrent) {
      controller.forward();
      return;
    }
    await navigator.maybePop();
    if (mounted &&
        route.isActive &&
        controller.status != AnimationStatus.reverse) {
      controller.forward();
    }
  }
}

/// 提示框這類對話框路由的遮罩跟著當下主題（[_liveBarrier]）；[barrierThemes]
/// 是打開處的主題。
///
/// 遮罩色在打開時先記成打開處的顏色（[RawDialogRoute] 的 `barrierColor`）。
mixin LiveDialogBarrier<T> on RawDialogRoute<T> {
  CapturedThemes get barrierThemes;

  /// 打開處那一層主題（[PopupOrigin.derive]）。
  ThemeDerivation? get barrierDerive;

  late Color? _barrier = super.barrierColor;

  @override
  Color? get barrierColor => _barrier;

  @override
  Widget buildModalBarrier() => _liveBarrier(
    barrierThemes,
    barrierDerive,
    (color) => _barrier = color,
    super.buildModalBarrier,
  );
}

/// 照 [showDialog] 打開 Material 對話框，但從 [PopupOrigin] 打開、遮罩
/// 跟著當下主題（[AppChrome.barrier]）。
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) {
  final origin = PopupOrigin.of(context);
  final navigator = Navigator.of(origin.context, rootNavigator: true);
  final themes = InheritedTheme.capture(
    from: origin.context,
    to: navigator.context,
  );
  return navigator.push<T>(
    _AppDialogRoute<T>(
      context: origin.context,
      builder: (context) => origin.wrap(Builder(builder: builder)),
      themes: themes,
      barrierThemes: themes,
      barrierDerive: origin.derive,
      barrierColor: AppChrome.of(context).barrier,
      barrierDismissible: barrierDismissible,
    ),
  );
}

class _AppDialogRoute<T> extends DialogRoute<T> with LiveDialogBarrier<T> {
  _AppDialogRoute({
    required super.context,
    required super.builder,
    required super.themes,
    required this.barrierThemes,
    required this.barrierDerive,
    required Color super.barrierColor,
    required super.barrierDismissible,
  }) : super(
         traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
         animationStyle: const AnimationStyle(duration: AppMotion.menu),
       );

  @override
  final CapturedThemes barrierThemes;

  @override
  final ThemeDerivation? barrierDerive;
}
