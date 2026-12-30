import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';

import '../../layout/readable_width.dart';
import '../../navigation/app_page_transition.dart';
import '../../navigation/transition_settled.dart';
import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../../theme/context_ext.dart';
import '../fade_switch.dart';
import '../hit_slop.dart';
import '../skeleton/launch_entrance.dart';
import '../skeleton/skeleton_text.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

/// 霧面紙材質：紙／墨色調加輕度背景模糊，不畫陰影，靠底色與頁面分開。
///
/// 色調本身約 84% 不透明，即使模糊被降級仍像一張紙面，不會變成透明。
/// 模糊走 [BackdropFilter.grouped]，同一 [BackdropGroup] 下的多塊玻璃共用
/// 一次背景取樣。
///
/// 不要包在 [Opacity]、[FadeTransition] 或 [AnimatedOpacity] 裡（ADR 0022）：
/// 透明度不到 1 時模糊取不到底下的畫面，到 1 的那一幀才突然糊上去。玻璃
/// 進出場用 [GlassSlide] 滑動；要淡入淡出時包 [GlassReveal]。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius,
    this.shape = BoxShape.rectangle,
    this.tint,
    this.blur = true,
    this.grouped = true,
  });

  final Widget child;
  final BorderRadius? borderRadius;
  final BoxShape shape;

  /// 覆寫色調（例如閱讀器選單用選單主題色）；需自帶透明度。
  final Color? tint;

  final bool blur;

  /// 與同一頁的其他玻璃共用背景取樣。疊在其他玻璃上方的元件（選單、
  /// 面板）要設為 false，重疊區域共用取樣會只模糊一次。
  final bool grouped;

  @override
  Widget build(BuildContext context) {
    // 在 [GlassMorph] 裡：玻璃由外面那塊共用，這裡只畫內容。
    if (_GlassMorphContent._inside(context)) {
      return _GlassMorphContent._reset(child: child);
    }
    final reveal = GlassReveal._of(context);
    final chrome = AppChrome.of(context);
    // 裡面的玻璃不再跟著淡：內容已經整塊淡入，再淡一次會變成平方。
    if (reveal == null) return _build(chrome, 1, child);
    final inner = GlassReveal._reset(child: child);
    return AnimatedBuilder(
      animation: reveal,
      // 內容跟著淡入。只在淡入的玻璃包 Opacity：透明度 1 時它仍會多開一層
      // 圖層，平常的玻璃不必付這個成本。
      builder: (context, _) => _build(
        chrome,
        reveal.value,
        Opacity(opacity: reveal.value, child: inner),
      ),
    );
  }

  /// [shown] 0→1：色調與模糊強度一起從無到有；每個 [shown]
  /// 建出的元件樹相同，進出場中內容的狀態不會丟。
  Widget _build(AppChrome chrome, double shown, Widget child) {
    final radius = shape == BoxShape.circle ? null : borderRadius;
    final color = tint ?? chrome.glassTint;
    final decoration = BoxDecoration(
      color: color.withValues(alpha: color.a * shown),
      shape: shape,
      borderRadius: radius,
    );
    Widget content = DecoratedBox(decoration: decoration, child: child);
    final sigma = chrome.glassStrength.blur * shown;
    if (blur && chrome.glassStrength.blur > 0) {
      final filter = ImageFilter.blur(sigmaX: sigma, sigmaY: sigma);
      content = grouped
          ? BackdropFilter.grouped(filter: filter, child: content)
          : BackdropFilter(filter: filter, child: content);
    }
    return shape == BoxShape.circle
        ? ClipOval(child: content)
        : ClipRRect(borderRadius: radius ?? BorderRadius.zero, child: content);
  }
}

/// 按鈕、膠囊上的一行字自然排版多寬。
///
/// 字都畫在 [Material] 裡，疊在內文字樣上。[context] 是頁面自己的時還在
/// [Material] 外面，那裡的預設字樣是 [MaterialApp] 提醒漏放 [Material] 用的
/// 錯誤字樣（另一套字型）：量出來和畫的不一樣寬，還多找一次字型，所以改疊
/// 內文字樣。
double barLabelWidth(BuildContext context, String label, TextStyle style) {
  final inMaterial = context.findAncestorWidgetOfExactType<Material>() != null;
  final painter = TextPainter(
    text: skeletonTextSpan(
      context,
      text: label,
      style: inMaterial
          ? style
          : Theme.of(context).textTheme.bodyMedium!.merge(style),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    locale: Localizations.maybeLocaleOf(context),
  );
  try {
    painter.layout();
    return painter.width;
  } finally {
    painter.dispose();
  }
}

/// 讓底下最近的一塊 [GlassSurface] 隨 [animation]（0→1）淡入淡出：色調、
/// 亮邊與模糊強度一起變，內容跟著淡，最後一幀就是靜止的玻璃
/// （ADR 0022）。用在原地出現、不從畫面外滑進來的玻璃（提示框）。
class GlassReveal extends InheritedWidget {
  const GlassReveal({
    super.key,
    required Animation<double> this.animation,
    required super.child,
  });

  const GlassReveal._reset({required super.child}) : animation = null;

  final Animation<double>? animation;

  static Animation<double>? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<GlassReveal>()?.animation;

  @override
  bool updateShouldNotify(GlassReveal oldWidget) =>
      animation != oldWidget.animation;
}

/// 同一個位置換按鈕時（例如頁首進出多選：「整理」圓鈕換成「完成」膠囊），
/// 玻璃留著不動、只改大小，裡面的圖示或文字交叉淡換（ADR 0022：玻璃只動、
/// 內容只淡）。
///
/// [child] 是一顆玻璃按鈕（[GlassIconButton]、[GlassTextButton]、
/// `GlassMenuButton`）：它自己的那塊玻璃交給這裡共用，只畫內容。換成不同
/// 的按鈕（種類、圖示或文字不同）時交叉淡換，玻璃的寬度在同一段時間裡
/// 連續變到新按鈕的寬度；圓鈕就是最窄的膠囊，兩者共用同一塊膠囊形玻璃。
/// 不要放非玻璃的元件：它背後也會多出一塊玻璃。其他玻璃元件（[GlassCapsule]）
/// 照 `key` 認是不是換了一顆。
///
/// [child] 為 null 時這個位置沒有按鈕：玻璃縮成一個點。換成有按鈕時玻璃從
/// 那個點長大，拿掉時縮回去，不淡（ADR 0022）。
class GlassMorph extends StatelessWidget {
  const GlassMorph({
    super.key,
    required this.child,
    this.tint,
    this.blur = true,
    this.alignment = Alignment.center,
  });

  final Widget? child;

  /// 共用的那塊玻璃的底色與取樣，同 [GlassSurface]。
  final Color? tint;
  final bool blur;

  /// 變寬變窄時不動的那一邊。
  final Alignment alignment;

  /// 判斷是不是換了一顆按鈕：同種類但圖示或文字不同也算。
  static Object _identityOf(Widget child) => switch (child) {
    GlassTextButton(:final label, :final emphasized) => (
      GlassTextButton,
      label,
      emphasized,
    ),
    GlassIconButton(:final icon, :final label) => (
      GlassIconButton,
      icon,
      label,
    ),
    _ => (child.runtimeType, child.key),
  };

  @override
  Widget build(BuildContext context) {
    const duration = AppMotion.fade;
    final content = switch (child) {
      final child? => _GlassMorphContent(
        key: ValueKey(_identityOf(child)),
        child: child,
      ),
      null => const SizedBox.shrink(key: ValueKey(GlassMorph)),
    };
    return GlassSurface(
      borderRadius: AppRadius.pillShape,
      tint: tint,
      blur: blur,
      // 關閉動畫時直接換：[AnimatedSize] 的時間是零時，排版途中就要求再排一次。
      child: MediaQuery.disableAnimationsOf(context)
          ? content
          : AnimatedSize(
              duration: duration,
              curve: AppMotion.fadeCurve,
              alignment: alignment,
              child: AnimatedSwitcher(
                duration: duration,
                switchInCurve: AppMotion.fadeCurve,
                switchOutCurve: AppMotion.fadeCurve,
                // 大小只照新按鈕：舊的縮成 0×0 的錨點、從 [alignment] 溢出畫，外面的
                // AnimatedSize 一開始淡換就往新寬度走，不會等舊的淡完才縮。淡出
                // 中的舊按鈕不接點擊、不給讀屏念。
                layoutBuilder: (current, previous) => Stack(
                  alignment: alignment,
                  clipBehavior: Clip.none,
                  children: [
                    for (final child in previous) _layer(child, gone: true),
                    if (current != null) _layer(current, gone: false),
                  ],
                ),
                child: content,
              ),
            ),
    );
  }

  /// 新舊包同一種外層、用同一個 key：開始淡出的那一格沿用原本那顆按鈕，
  /// 不重建一顆。
  Widget _layer(Widget child, {required bool gone}) => SizedBox(
    key: child.key,
    width: gone ? 0 : null,
    height: gone ? 0 : null,
    child: OverflowBox(
      alignment: alignment,
      maxWidth: gone ? double.infinity : null,
      maxHeight: gone ? double.infinity : null,
      fit: OverflowBoxFit.deferToChild,
      child: IgnorePointer(
        ignoring: gone,
        child: ExcludeSemantics(excluding: gone, child: child),
      ),
    ),
  );
}

/// 標出 [GlassMorph] 的內容：底下最近的一塊 [GlassSurface] 不畫自己的玻璃。
class _GlassMorphContent extends InheritedWidget {
  const _GlassMorphContent({super.key, required super.child}) : inside = true;

  const _GlassMorphContent._reset({required super.child}) : inside = false;

  final bool inside;

  static bool _inside(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_GlassMorphContent>()
          ?.inside ??
      false;

  @override
  bool updateShouldNotify(_GlassMorphContent oldWidget) =>
      inside != oldWidget.inside;
}

/// 玻璃從畫面 [edge] 那一側滑進滑出，不淡（ADR 0022）。
///
/// [shown] 為 0 時完全在畫面外：移開自身大小，再加上離螢幕邊緣的 [gap] 與
/// [AppGlass.shadowReach]；這時不畫、不接點擊也不進讀屏，
/// 裡面的動畫也停著（[TickerMode]）：收起的選單仍留在元件樹裡，按鈕從
/// 停用變成可按這類漸變不在畫面外每格重算。推動 [shown] 的動畫要放在
/// 這一層外面。
///
/// 停著的動畫打開後要到下一格才追上經過的時間。從收起直接到位（[shown]
/// 由 0 跳到 1，系統關閉動畫時）的那一格先不畫，下一格才出現，不然會先
/// 露出一格收起前的樣子；滑進來時第一格大半還在畫面外、正在移動，照常畫，
/// 不讓滑入晚一格開始。
class GlassSlide extends StatefulWidget {
  const GlassSlide({
    super.key,
    required this.shown,
    required this.edge,
    this.gap = 0,
    required this.child,
  });

  /// [AnimatedSwitcher] 換上的內容從畫面下方滑進來、滑出去。
  static AnimatedSwitcherTransitionBuilder fromBottom(double gap) =>
      (child, animation) => AnimatedBuilder(
        animation: animation,
        child: child,
        builder: (context, child) => GlassSlide(
          shown: animation.value,
          edge: AxisDirection.down,
          gap: gap,
          child: child!,
        ),
      );

  final double shown;
  final AxisDirection edge;
  final double gap;
  final Widget child;

  @override
  State<GlassSlide> createState() => _GlassSlideState();
}

class _GlassSlideState extends State<GlassSlide> {
  /// 剛從收起直接到位、動畫還在追上的那一格。
  bool _waking = false;

  @override
  void didUpdateWidget(GlassSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown > 0 || widget.shown < 1) return;
    _waking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _waking) setState(() => _waking = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final shown = widget.shown;
    final away = 1 - shown;
    final unit = switch (widget.edge) {
      AxisDirection.up => const Offset(0, -1),
      AxisDirection.down => const Offset(0, 1),
      AxisDirection.left => const Offset(-1, 0),
      AxisDirection.right => const Offset(1, 0),
    };
    // Visibility 要保留大小就得保留動畫（maintainSize 需要
    // maintainAnimation），停動畫另外包一層。
    return Visibility(
      visible: shown > 0 && !_waking,
      maintainState: true,
      maintainAnimation: true,
      maintainSize: true,
      child: TickerMode(
        enabled: shown > 0,
        child: Transform.translate(
          offset: unit * ((widget.gap + AppGlass.shadowReach) * away),
          child: FractionalTranslation(
            translation: unit * away,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 按下時微縮的回饋（Telegram 玻璃按鈕的按壓感）。
class PressScale extends StatefulWidget {
  const PressScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.scale = 0.92,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> with _PressRelease {
  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _set(true) : null,
      onTapUp: enabled ? (_) => _releaseAfterTapFrame() : null,
      onTapCancel: enabled ? () => _set(false) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: _scaled(widget.scale, widget.child),
    );
  }
}

/// 系統的按鈕（[IconButton]、[TextButton]、[FilledButton]）改用和玻璃按鈕一樣
/// 的微縮回饋，不畫按下的底色；大小、位置與讀屏都照原本的按鈕。
///
/// [builder] 把收到的 `states` 交給按鈕的 `statesController`，樣式用
/// [PressScaleButton.style]；另有自己的樣式時寫 `PressScaleButton.style.merge(…)`
/// （反過來合，字色帶出的按下底色會蓋過來）。
class PressScaleButton extends StatefulWidget {
  const PressScaleButton({super.key, required this.builder});

  final Widget Function(BuildContext context, WidgetStatesController states)
  builder;

  /// 按下時不畫底色；鍵盤焦點等其他狀態照按鈕預設。
  static final ButtonStyle style = ButtonStyle(
    overlayColor: WidgetStateProperty.resolveWith(
      (states) =>
          states.contains(WidgetState.pressed) ? Colors.transparent : null,
    ),
  );

  @override
  State<PressScaleButton> createState() => _PressScaleButtonState();
}

class _PressScaleButtonState extends State<PressScaleButton> {
  final WidgetStatesController _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _PressScaled(states: _states, child: widget.builder(context, _states));
}

/// 聽 [states] 縮放：按下與回彈只更新這一層，按鈕本身不重建。
class _PressScaled extends StatefulWidget {
  const _PressScaled({required this.states, required this.child});

  final WidgetStatesController states;
  final Widget child;

  @override
  State<_PressScaled> createState() => _PressScaledState();
}

class _PressScaledState extends State<_PressScaled> with _PressRelease {
  bool _down = false;

  @override
  void initState() {
    super.initState();
    widget.states.addListener(_sync);
  }

  void _sync() {
    final down = widget.states.value.contains(WidgetState.pressed);
    if (down == _down) return;
    _down = down;
    down ? _set(true) : _releaseAfterTapFrame();
  }

  @override
  void dispose() {
    widget.states.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _scaled(0.92, widget.child);
}

/// 按下縮小、放開後等點擊那一幀做完才回彈。
mixin _PressRelease<T extends StatefulWidget> on State<T> {
  bool _pressed = false;

  /// 放開後等點擊那一幀做完才回彈（[_releaseAfterTapFrame]）；再按下或
  /// 拆掉時作廢。
  int _release = 0;
  Timer? _releaseTimer;

  /// 從放開到那一幀畫完超過這麼久，就是點擊做了重的工作（例如推入閱讀器）。
  /// 一般的一幀含等下一次刷新也不到 12ms。
  static const Duration _heavyTapFrame = Duration(milliseconds: 16);

  void _set(bool value) {
    _release++;
    _releaseTimer?.cancel();
    if (_pressed == value) return;
    setState(() => _pressed = value);
  }

  /// 點擊常在放開的同一刻做重的工作（推入新頁、開面板），那一幀很重。回彈
  /// 不和它擠在一起：停在按下的大小，那一幀畫完才回彈；那一幀很重時再停
  /// [AppMotion.stillGap]，做工作的那幾幀畫面都不動（ADR 0037 策略一；
  /// 2026-11-05 手機上點書，回彈和建閱讀器的 18.6ms 擠在一起掉了 3 幀）。
  ///
  /// 點擊推入了新頁、這一頁正被蓋住時，等完全蓋住才回彈（策略三：等靜止
  /// 再放）：蓋住的頁不畫，回彈看不到也不花時間；原本停 0.1 秒就回彈，回
  /// 彈落在換頁中，底下這一頁每一幀都跟著重畫。
  void _releaseAfterTapFrame() {
    final release = ++_release;
    // 真機照實計時，元件測試跟著手勢的模擬時間走。
    final tapped = WidgetsBinding.instance.samplingClock.stopwatch()..start();
    SchedulerBinding.instance.endOfFrame.then((_) {
      if (!mounted || release != _release) return;
      if (tapped.elapsed <= _heavyTapFrame) {
        _set(false);
        return;
      }
      final covering = pageRouteOf(context)?.secondaryAnimation;
      if (covering != null && covering.status == AnimationStatus.forward) {
        TransitionSettled.until(covering, (status) => !status.isAnimating).then(
          (_) {
            if (mounted && release == _release) _set(false);
          },
        );
        return;
      }
      _releaseTimer = Timer(AppMotion.stillGap, () {
        if (mounted && release == _release) _set(false);
      });
    });
  }

  @override
  void dispose() {
    _releaseTimer?.cancel();
    super.dispose();
  }

  // 縮放自成一層：按下與回彈的每一幀只重畫這顆按鈕，不連帶重畫外面
  // 整條選單或頁首（閱讀選單一起重畫的有 11 塊玻璃與進度條）。
  Widget _scaled(double scale, Widget child) => RepaintBoundary(
    child: AnimatedScale(
      scale: _pressed ? scale : 1,
      duration: _pressed ? AppMotion.pressDown : AppMotion.spring,
      curve: _pressed ? AppMotion.pressDownCurve : AppMotion.springCurve,
      child: child,
    ),
  );
}

/// 面板頁首裡的玻璃鈕（圓鈕、文字鈕、選單鈕）照這一層畫：看得到的大小 32、
/// 觸控範圍維持 44；面板不透明，所以不取樣背景、底色不透明。面板頁首包這一層，呼叫的地方照
/// 平常的寫法放按鈕，不各自傳大小。
class PanelButtons extends InheritedWidget {
  const PanelButtons({super.key, required super.child});

  /// 看得到的大小與圖示大小。
  static const double size = 32.0;
  static const double iconSize = 18.0;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PanelButtons>() != null;

  /// 面板上按鈕的底色：玻璃那一階，不透明。閱讀選單配色的玻璃就是面板底，
  /// 改取面板裡卡片的顏色，鈕才看得出來。
  static Color tintOf(BuildContext context) {
    final chrome = AppChrome.of(context);
    final glass = chrome.glassTint.withValues(alpha: 1);
    return glass == chrome.groupedBackground ? chrome.groupedSurface : glass;
  }

  @override
  bool updateShouldNotify(PanelButtons oldWidget) => false;
}

/// 圓形玻璃按鈕，44×44；導航頁首兩側與閱讀器選單使用。在面板頁首裡
/// （[PanelButtons]）看得到的圓是 32。
class GlassIconButton extends StatelessWidget {
  const GlassIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.color,
    this.tint,
    this.size,
    this.iconSize,
    this.onLongPress,
    this.longPressLabel,
    this.label,
    this.blur = true,
  });

  final IconData icon;

  /// 放在不透明底上、跟著內容淡入時傳 false：不取樣背景，淡入中也沒有
  /// 模糊會在最後一幀才糊上（ADR 0022）。
  final bool blur;

  /// 有值時在圓鈕中央顯示這段短字，取代圖示（例如倒數的剩餘分鐘）。
  final String? label;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;

  /// 長按做的事的名稱；讀屏的自訂動作列出它，只用讀屏的人不必找長按手勢。
  final String? longPressLabel;
  final String? tooltip;
  final Color? color;
  final Color? tint;

  /// 不給時是 44；在面板頁首裡是 [PanelButtons.size]。
  final double? size;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final foreground = context.actionColor(
      color ?? scheme.onSurface,
      enabled: enabled,
    );
    final inPanel = PanelButtons.of(context);
    final size =
        this.size ?? (inPanel ? PanelButtons.size : AppGlass.buttonSize);
    final iconSize = this.iconSize ?? (inPanel ? PanelButtons.iconSize : 22.0);
    Widget button = PressScale(
      onTap: onPressed,
      onLongPress: onLongPress,
      child: _PanelHitBox(
        inPanel: inPanel,
        child: SizedBox.square(
          dimension: size,
          child: GlassSurface(
            shape: BoxShape.circle,
            tint: tint ?? (inPanel ? PanelButtons.tintOf(context) : null),
            blur: blur && !inPanel,
            child: Center(
              child: switch (label) {
                // 系統字級很大時字比圓鈕寬，縮到放得下。
                final text? => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: UiText(
                    text,
                    maxLines: 1,
                    style: AppTextStyles.uiSm.copyWith(
                      color: foreground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                null => Icon(icon, size: iconSize, color: foreground),
              },
            ),
          ),
        ),
      ),
    );
    button = Semantics(
      button: true,
      enabled: enabled,
      label: UiLanguageText.convertNullable(context, tooltip),
      customSemanticsActions: switch ((longPressLabel, onLongPress)) {
        (final name?, final action?) => {
          CustomSemanticsAction(label: UiLanguageText.convert(context, name)):
              action,
        },
        _ => null,
      },
      child: button,
    );
    if (tooltip == null) return button;
    // 名稱已由上面的 Semantics 提供；Tooltip 再提供一次，讀屏會念兩遍。
    return Tooltip(
      message: UiLanguageText.convert(context, tooltip!),
      excludeFromSemantics: true,
      child: button,
    );
  }
}

/// 膠囊形玻璃文字按鈕（例如頁首的「完成」「編輯」）。
class GlassTextButton extends StatelessWidget {
  const GlassTextButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.emphasized = false,
    this.destructive = false,
    this.blur = true,
  });

  final String label;
  final VoidCallback? onPressed;

  /// 主要動作用主色字並加粗。
  final bool emphasized;

  /// 危險動作（刪除）用危險色字並加粗。
  final bool destructive;

  /// 見 [GlassIconButton.blur]。
  final bool blur;

  static TextStyle _styleOf({required bool strong}) => AppTextStyles.uiMd
      .copyWith(fontWeight: strong ? FontWeight.w600 : FontWeight.w500);

  /// 頁首裡寫 [label] 時多寬。
  static double _widthOf(
    BuildContext context,
    String label, {
    bool emphasized = false,
  }) =>
      barLabelWidth(context, label, _styleOf(strong: emphasized)) +
      AppSpacing.lg * 2;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final color = destructive
        ? context.danger
        : emphasized
        ? scheme.primary
        : scheme.onSurface;
    final inPanel = PanelButtons.of(context);
    return Semantics(
      button: true,
      enabled: enabled,
      child: PressScale(
        onTap: onPressed,
        child: _PanelHitBox(
          inPanel: inPanel,
          sideInset: true,
          // 面板頁首裡高 32；系統字級放大、字比 32 高時跟著字長高，不裁字。
          child: ConstrainedBox(
            constraints: inPanel
                ? const BoxConstraints(minHeight: PanelButtons.size)
                : const BoxConstraints.tightFor(height: AppGlass.buttonSize),
            child: GlassSurface(
              borderRadius: AppRadius.pillShape,
              tint: inPanel ? PanelButtons.tintOf(context) : null,
              blur: blur && !inPanel,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Center(
                  widthFactor: 1,
                  heightFactor: inPanel ? 1 : null,
                  child: UiText(
                    label,
                    style: _styleOf(strong: emphasized || destructive).copyWith(
                      color: context.actionColor(color, enabled: enabled),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 面板頁首裡的鈕看得到的部分比較小：外面留 44 高（圓鈕也 44 寬）的觸控範圍，
/// 看得到的部分置中。
class _PanelHitBox extends StatelessWidget {
  const _PanelHitBox({
    required this.inPanel,
    required this.child,
    this.sideInset = false,
  });

  final bool inPanel;
  final Widget child;

  /// 比 44 寬的鈕（文字鈕）左右也各讓出圓鈕那 6，看得到的邊和圓鈕、底下的
  /// 卡片切齊。
  final bool sideInset;

  @override
  Widget build(BuildContext context) {
    if (!inPanel) return child;
    const inset = (AppGlass.buttonSize - PanelButtons.size) / 2;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: AppGlass.buttonSize,
        minHeight: AppGlass.buttonSize,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: sideInset ? inset : 0),
        child: Center(widthFactor: 1, heightFactor: 1, child: child),
      ),
    );
  }
}

/// 頁首或面板上的純文字動作（Telegram 的「取消」「清除」）。
class PlainTextAction extends StatelessWidget {
  const PlainTextAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.emphasized = false,
    this.destructive = false,
    this.small = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool emphasized;
  final bool destructive;

  /// 組標題旁的小字動作。
  final bool small;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onPressed != null;
    final base = destructive ? context.danger : scheme.primary;
    final style = (small ? AppTextStyles.uiSm : AppTextStyles.bodyBase)
        .copyWith(
          height: 1.2,
          color: context.actionColor(base, enabled: enabled),
          fontWeight: emphasized ? FontWeight.w600 : FontWeight.w400,
        );
    // 兩個字的動作不到 44 寬，左右補到 44 的點擊範圍。
    return HitSlop.toMinSize(
      const Size(AppGlass.buttonSize, 0),
      child: Semantics(
        button: true,
        enabled: enabled,
        child: PressScale(
          scale: 0.95,
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: small ? 28 : AppGlass.buttonSize,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: small ? 0 : AppSpacing.xs,
              ),
              child: Center(widthFactor: 1, child: UiText(label, style: style)),
            ),
          ),
        ),
      ),
    );
  }
}

/// 小型玻璃膠囊（分類標籤、搜尋範圍等可點的小選項）。
///
/// 放在卡片等不透明底上時傳 `blur: false`，省下背景取樣。
class GlassCapsule extends StatelessWidget {
  const GlassCapsule({
    super.key,
    required this.label,
    this.onTap,
    this.icon,
    this.trailingIcon,
    this.selected = false,
    this.foregroundColor,
    this.blur = true,
    this.tint,
    this.maxLines = 1,
    this.contentRise = 0,
    this.tooltip,
    this.count,
    this.translate = true,
    this.iconOnly = false,
  }) : assert(!iconOnly || icon != null);

  static const double height = 34.0;

  /// 一行字的膠囊實際多高：字放大到比 [height] 高時跟著長高。固定高度的
  /// 一列放膠囊時照這個高度留位置，不然膠囊的下半會被裁掉。
  static double heightOf(BuildContext context) => math.max(
    height,
    AppTextStyles.lineHeightOf(context, AppTextStyles.uiSm) +
        verticalPadding * 2,
  );

  /// 膠囊文字左右各留的空間。
  static const double horizontalPadding = AppSpacing.md + 2;

  /// 膠囊上下的內距。
  static const double verticalPadding = AppSpacing.xs + 2;

  /// 量出一般膠囊標籤在目前字型、粗體與系統字級下完整顯示所需的寬度，
  /// 包含膠囊內距。發現分類用它保留短詞，不必另猜一套字型樣式。
  static double preferredLabelWidth(
    BuildContext context,
    String label, {
    bool selected = false,
  }) {
    // RenderParagraph can otherwise wrap at the exact floating point edge
    // returned by TextPainter (for example 39.0 measured vs. 39.5 laid out).
    return measuredLabelWidth(context, label, selected: selected) + 1;
  }

  /// 量出膠囊文字自然排版的精確寬度，包含左右內距，不加防止邊界換行的
  /// 額外餘量。用於需要和實際膠囊保持相同換列位置的分類排版。
  static double measuredLabelWidth(
    BuildContext context,
    String label, {
    bool selected = false,
  }) =>
      barLabelWidth(context, label, _labelStyle(selected: selected)) +
      horizontalPadding * 2;

  /// 整顆膠囊不被壓縮時的寬度，連同左右的圖示。
  static double widthOf(
    BuildContext context,
    String label, {
    bool selected = false,
    bool icon = false,
    bool trailingIcon = false,
  }) =>
      measuredLabelWidth(context, label, selected: selected) +
      (icon ? _iconSize + _iconGap : 0) +
      (trailingIcon ? _trailingIconGap + _trailingIconSize : 0);

  static const double _iconSize = 15;
  static const double _iconGap = AppSpacing.xs;
  static const double _trailingIconSize = 16;
  static const double _trailingIconGap = 2;

  static TextStyle _labelStyle({required bool selected, Color? color}) =>
      AppTextStyles.uiSm.copyWith(
        color: color,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
      );

  /// 選取中的淡主色底。字也是主色，主色比例壓低才維持 4.5:1 的文字對比。
  /// [opacity] 是底色的不透明度：有模糊時略透，沒有模糊時完全不透明。
  static Color selectedTintOf(ColorScheme scheme, {required double opacity}) =>
      Color.alphaBlend(
        scheme.primary.withValues(alpha: 0.06),
        scheme.surface.withValues(alpha: opacity),
      );

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final IconData? trailingIcon;

  /// 開啟中的選項：主色字與淡主色底。
  final bool selected;

  /// 覆寫文字與圖示顏色（例如錯誤項目）。
  final Color? foregroundColor;
  final bool blur;

  /// 覆寫未選取時的底色（例如放在卡片上時改用分組底色，與卡片區隔）。
  final Color? tint;
  final int maxLines;

  /// 文字筆畫向下偏時，讓內容上移，膠囊高度照舊。
  final double contentRise;
  final String? tooltip;

  /// 標籤後方的小字數量（例如分組內的書源數）。
  final int? count;

  /// [label] 是分組名稱、發現分類這類書源的資料時給 false，不跟介面語言
  /// 轉換（ADR 0066）。
  final bool translate;

  /// 放不下字時收成一顆圓的，只留 [icon]；[label] 照樣給讀屏。
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = onTap != null;
    final color = context.actionColor(
      foregroundColor ?? (selected ? scheme.primary : scheme.onSurface),
      enabled: enabled,
    );
    final style = _labelStyle(color: color, selected: selected);

    Widget capsule = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: height),
      child: GlassSurface(
        borderRadius: AppRadius.pillShape,
        blur: blur,
        tint: selected
            ? selectedTintOf(
                scheme,
                opacity: blur
                    ? AppChrome.of(context).glassStrength.overBlur(0.9)
                    : 1,
              )
            : tint,
        child: iconOnly
            ? SizedBox.square(
                dimension: height,
                child: Icon(icon, size: 18, color: color),
              )
            : Padding(
                padding: contentRise == 0
                    ? const EdgeInsets.symmetric(
                        horizontal: horizontalPadding,
                        vertical: verticalPadding,
                      )
                    : EdgeInsets.fromLTRB(
                        horizontalPadding,
                        verticalPadding - contentRise,
                        horizontalPadding,
                        verticalPadding + contentRise,
                      ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: _iconSize, color: color),
                      const SizedBox(width: _iconGap),
                    ],
                    Flexible(
                      child: DragOverflowText(
                        // 名稱放不下時膠囊收到最後一個完整的字，裁切邊不切在半個字上。
                        wholeGlyphEdge: true,
                        child: UiText(
                          label,
                          translate: translate,
                          maxLines: maxLines,
                          textAlign: TextAlign.center,
                          style: style,
                        ),
                      ),
                    ),
                    if (count != null) ...[
                      const SizedBox(width: AppSpacing.xs),
                      UiText(
                        '$count',
                        style: AppTextStyles.uiXs.copyWith(
                          color: color.withValues(alpha: color.a * 0.6),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                    if (trailingIcon != null) ...[
                      const SizedBox(width: _trailingIconGap),
                      Icon(trailingIcon, size: _trailingIconSize, color: color),
                    ],
                  ],
                ),
              ),
      ),
    );
    capsule = Semantics(
      // 停用時照樣是按鈕，報停用（同選單項目）。
      button: true,
      enabled: enabled,
      selected: selected,
      label: UiLanguageText.convertNullable(
        context,
        tooltip ?? (iconOnly ? label : null),
      ),
      child: PressScale(scale: 0.95, onTap: onTap, child: capsule),
    );
    if (tooltip == null) return capsule;
    return Tooltip(
      message: UiLanguageText.convert(context, tooltip!),
      excludeFromSemantics: true,
      child: capsule,
    );
  }
}

/// 浮在清單底部的膠囊玻璃工具列（編輯模式的批次動作列）。寬度與底部安全
/// 區由呼叫端的外距決定（照 `FloatingTabBar.slotOf`，和卡片左右切齊）。
class FloatingGlassToolbar extends StatelessWidget {
  const FloatingGlassToolbar({
    super.key,
    required this.child,
    this.height = AppGlass.toolbarHeight,
    this.slidesIn = false,
  });

  final Widget child;
  final double height;

  /// 按下去才從畫面外滑進來（進多選）：第一格整條還看不到，只建玻璃，裡面的
  /// 按鈕下一格才建，不和按下去的那一格擠在一起。
  final bool slidesIn;

  @override
  Widget build(BuildContext context) {
    return Center(
      heightFactor: 1,
      child: SizedBox(
        height: height,
        child: GlassSurface(
          borderRadius: AppRadius.pillShape,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
            child: slidesIn ? _NextFrame(child: child) : child,
          ),
        ),
      ),
    );
  }
}

/// 掛上的那一格先空著、佔滿位置，下一格才建 [child]。系統關閉動畫時一出現就
/// 看得到，馬上建。
class _NextFrame extends StatefulWidget {
  const _NextFrame({required this.child});

  final Widget child;

  @override
  State<_NextFrame> createState() => _NextFrameState();
}

class _NextFrameState extends State<_NextFrame> {
  bool? _ready;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready != null) return;
    _ready = MediaQuery.disableAnimationsOf(context);
    if (_ready!) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  Widget build(BuildContext context) =>
      _ready! ? widget.child : const SizedBox.expand();
}

/// 內容捲到浮動列底下時的邊緣漸隱。
class EdgeFade extends StatelessWidget {
  /// 正文上下緣與導航頁首：從邊緣起 [solidFraction] 是實色，之後到另一端
  /// 的這一段在 45% 處剩 72%、到另一端透明。
  const EdgeFade({
    super.key,
    required this.edge,
    required this.height,
    this.color,
    this.solidFraction = 0,
  }) : _chrome = false;

  /// 分頁列後方：沒有實色段，整條一段漸層，從螢幕邊緣的實色等速淡到透明，
  /// 內容透到分頁列底下。
  const EdgeFade.chrome({
    super.key,
    required this.edge,
    required this.height,
    this.color,
  }) : _chrome = true,
       solidFraction = 0;

  /// [AxisDirection.up] 表示貼在上緣（由上往下淡出）。
  final AxisDirection edge;
  final double height;
  final Color? color;

  /// 從邊緣起算保持實色的比例。
  final double solidFraction;
  final bool _chrome;

  @override
  Widget build(BuildContext context) {
    final base = color ?? Theme.of(context).scaffoldBackgroundColor;
    final top = edge == AxisDirection.up;
    // 透明度以底色本身的透明度為準：呼叫端可以整條淡出，半透明的底色
    // （例如書籍詳情頁頂透出封面氛圍時）漸隱時也不會比邊緣更深。
    Color at(double opacity) => base.withValues(alpha: base.a * opacity);
    return IgnorePointer(
      child: SizedBox(
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: top ? Alignment.topCenter : Alignment.bottomCenter,
              end: top ? Alignment.bottomCenter : Alignment.topCenter,
              colors: _chrome ? [base, at(0)] : [base, base, at(0.72), at(0)],
              stops: _chrome
                  ? const [0, 1]
                  : [
                      0,
                      solidFraction,
                      solidFraction + (1 - solidFraction) * 0.45,
                      1,
                    ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Telegram 式導航頁首：置中標題、兩側圓形玻璃按鈕，後面是實色加下緣淡出的
/// 遮罩（ADR 0075），沒有分隔線。
///
/// 作為 [Scaffold.appBar] 使用。頁面搭配 `extendBodyBehindAppBar: true` 時，
/// 內容會捲到頁首底下並在下緣淡出；此時清單需讓出
/// `MediaQuery.paddingOf(context).top`（未指定 padding 的 ScrollView 會自動
/// 處理）。不延伸時頁首就是一段與背景同色的平整區域。
///
/// 標題、兩側按鈕都沒有、也不自動放返回鈕時，不留工具列的高度，只剩狀態列
/// 與下緣漸隱（例如「我的」分頁）。標題一律置中，不用靠左的大標題（ADR 0011）。
class GlassNavHeader extends StatelessWidget implements PreferredSizeWidget {
  const GlassNavHeader({
    super.key,
    this.title,
    this.titleWidget,
    this.search,
    this.leading,
    this.actions = const [],
    this.automaticallyImplyLeading = true,
    this.bottom,
    this.bottomHeight = 0,
    this.bottomReveal = 1,
    this.bottomHitSlop,
    this.backgroundColor,
    this.foregroundColor,
    this.systemOverlayStyle,
    this.morph = false,
    this.readable = true,
    this.translateTitle = true,
  }) : assert(search == null || (title == null && titleWidget == null));

  /// 有固定搜尋框的頁面進了多選：搜尋框是同一個、留在原位，可以邊勾邊換
  /// 關鍵字；兩側換成「全選」與「完成」，選了幾個寫在底部工具列
  /// （`SelectionCount`）。平常那一種頁首也要設 [morph]。
  ///
  /// 窄螢幕、字放大到搜尋框剩不到幾個字時，兩側收成圖示。照最長的字算，
  /// 「全選」「全不選」互換時不會跟著變。
  factory GlassNavHeader.selecting(
    BuildContext context, {
    required Widget search,
    required bool allSelected,
    required VoidCallback? onSelectAll,
    required VoidCallback onDone,
    Widget? bottom,
    double bottomHeight = 0,
    double bottomReveal = 1,
  }) {
    final size = MediaQuery.sizeOf(context);
    final room =
        size.width -
        (ReadableWidth.headerInsetOf(size) + _HeaderRowLayout._gap) * 2 -
        GlassTextButton._widthOf(context, '全不選') -
        GlassTextButton._widthOf(context, '完成', emphasized: true);
    // 放大鏡、清除鈕和四個字。
    final compact =
        room <
        AppGlass.buttonSize * 2 +
            MediaQuery.textScalerOf(context)
                    .scale(AppTextStyles.bodyBase.fontSize!) *
                4;
    final selectAll = allSelected ? '全不選' : '全選';
    return GlassNavHeader(
      morph: true,
      search: search,
      leading: compact
          ? GlassIconButton(
              icon: allSelected
                  ? Icons.remove_done_rounded
                  : Icons.done_all_rounded,
              tooltip: selectAll,
              onPressed: onSelectAll,
            )
          : GlassTextButton(label: selectAll, onPressed: onSelectAll),
      actions: [
        compact
            ? GlassIconButton(
                icon: Icons.check_rounded,
                tooltip: '完成',
                color: Theme.of(context).colorScheme.primary,
                onPressed: onDone,
              )
            : GlassTextButton(label: '完成', emphasized: true, onPressed: onDone),
      ],
      bottom: bottom,
      bottomHeight: bottomHeight,
      bottomReveal: bottomReveal,
    );
  }

  /// [title] 是書名、發現分類這類資料時給 false，不跟介面語言轉換（ADR 0066）。
  final bool translateTitle;

  /// 這一頁是清單頁、在平板上有置中的內容欄（[ReadableWidth]）：按鈕照
  /// [ReadableWidth.headerInsetOf] 往內收，[bottom] 跟著內容欄。書源除錯
  /// 日誌、網頁登入這類鋪滿畫面的頁面設 false。
  final bool readable;

  /// 同一頁在兩種頁首之間切換（例如進出多選）時連續過渡：標題交叉淡換，
  /// 左右兩側每個位置的按鈕包在 [GlassMorph] 裡，玻璃留著只改大小、內容
  /// 淡換。兩種頁首都要設 true，兩側也都只能放玻璃按鈕。一側在其中一種頁首
  /// 沒有按鈕時，那個位置的玻璃從一個點長大或縮回去；右側兩種頁首都有按鈕
  /// 時，按鈕數要一樣。
  final bool morph;

  final String? title;
  final Widget? titleWidget;

  /// 這一頁固定的搜尋框（`SearchField`，不用玻璃底），放在標題的位置：頁首只有
  /// 一行，左鈕、搜尋框、右鈕。高度（[AppGlass.buttonSize]，和兩側的圓鈕一樣
  /// 高）與兩側的間距由頁首給，每一頁都一樣；平板直拿時左右和底下的卡片
  /// 切齊（[ReadableWidth.cardInsetOf]）。進出多選時也一直在
  /// （[GlassNavHeader.selecting]）。
  final Widget? search;

  /// 覆寫左側按鈕；為 null 且可返回時自動放返回鈕。
  final Widget? leading;
  final List<Widget> actions;
  final bool automaticallyImplyLeading;

  /// 標題列下方附加的內容（例如分段控制、搜尋框、橫向分頁）。
  final Widget? bottom;
  final double bottomHeight;

  /// 附加列拉開了多少（0 到 1）：附加列停在原位，頁首的下緣往下拉開，0 時
  /// 不佔位置。進出場的那幾格由放頁首的頁面照動畫給。
  final double bottomReveal;

  /// 附加列可點的範圍往外多出多少。不給時，比 44 矮的附加列上下各補到 44；
  /// 附加列由好幾列疊成、最後一列比 44 矮時（書源管理的校驗狀態列）給它。
  final EdgeInsets? bottomHitSlop;

  /// 漸隱底色；預設為 scaffold 背景色。
  final Color? backgroundColor;
  final Color? foregroundColor;
  final SystemUiOverlayStyle? systemOverlayStyle;

  bool get _hasToolbar =>
      title != null ||
      titleWidget != null ||
      search != null ||
      leading != null ||
      actions.isNotEmpty ||
      automaticallyImplyLeading;

  double get _toolbarHeight => _hasToolbar ? AppGlass.headerToolbarHeight : 0;

  /// 附加列連同它和圓鈕列之間的那一段 [AppGlass.headerGap]（上下一樣）。
  double get _bottomExtent => (_bottomGap + bottomHeight) * bottomReveal;

  double get _bottomGap =>
      _hasToolbar && bottomHeight > 0 ? AppGlass.headerGap : 0;

  /// 頁首從狀態列的字下面量起（[AppGlass.statusBarSlack]），比狀態列下緣
  /// 高出的那段由 [Scaffold] 給的狀態列高度扣掉。
  @override
  Size get preferredSize => Size.fromHeight(
    _toolbarHeight +
        _bottomExtent +
        AppGlass.headerFadeHeight -
        AppGlass.statusBarSlack,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // 狀態列的字的下緣：頁首從這裡往下排。
    final topPadding =
        MediaQuery.paddingOf(context).top - AppGlass.statusBarSlack;
    final bg = backgroundColor ?? theme.scaffoldBackgroundColor;
    final fg = foregroundColor ?? theme.colorScheme.onSurface;
    // 只在能不能返回改變時重建：`ModalRoute.of` 會讓頁首在每次從這一頁推入、
    // 返回時跟著重建。
    ModalRoute.canPopOf(context);
    final route = pageRouteOf(context);
    final canPop = route?.impliesAppBarDismissal ?? false;
    final effectiveLeading =
        leading ??
        (automaticallyImplyLeading && canPop
            ? GlassIconButton(
                icon: route is PageRoute && route.fullscreenDialog
                    ? Icons.close_rounded
                    : Icons.arrow_back_ios_new_rounded,
                iconSize: 20,
                tooltip: '返回',
                color: fg,
                onPressed: () => Navigator.maybePop(context),
              )
            : null);
    // 清單頁在平板上有內容欄（[ReadableWidth]）：按鈕位置照
    // [ReadableWidth.headerInsetOf]，頁首下方的搜尋框、分頁跟著內容欄。
    final size = MediaQuery.sizeOf(context);
    final contentSide = readable ? ReadableWidth.sideOf(size.width) : 0.0;
    final buttonInset = readable
        ? ReadableWidth.headerInsetOf(size)
        : AppGrouped.margin;
    // 狀態列、工具列與附加列是實色；再往下 [AppGlass.headerFadeHeight] 淡出，
    // 第一個內容接在淡出的下面。
    final barHeight = topPadding + _toolbarHeight + _bottomExtent;
    final totalHeight = barHeight + AppGlass.headerFadeHeight;
    final toolbarTop = topPadding + AppGlass.headerGap;
    // 附加列比 44 矮時，上下各補到 44 的點擊範圍；夾在圓鈕列與它之間的
    // [AppGlass.headerGap] 兩邊補的加起來不能超過這一段。
    final bottomSlop = math.max(
      (AppGlass.buttonSize - bottomHeight) / 2,
      bottomHitSlop?.top ?? 0,
    );
    final brightness = ThemeData.estimateBrightnessForColor(bg);
    // 開 App 的進場：標題與按鈕先是骨架，跟書架一起換成真的。
    // 左側位置的高度是撐滿工具列的；置中讓玻璃照按鈕自己的大小，不被拉高，
    // 左右兩側的鈕才一樣大。
    Widget slot(Widget? button) => Center(
      widthFactor: 1,
      child: LaunchSkeleton(child: morph ? GlassMorph(child: button) : button!),
    );
    // 連續過渡時沒有按鈕的一側也留著位置，按鈕才能從一個點長出來。
    final hasLeading = effectiveLeading != null || morph;
    final trailing = morph && actions.isEmpty ? const <Widget?>[null] : actions;
    Widget? middle =
        titleWidget ??
        (title == null
            ? null
            : NavHeaderTitle(
                title!,
                key: morph ? ValueKey(title) : null,
                color: fg,
                translate: translateTitle,
              ));
    final field = search == null
        ? null
        : SizedBox.expand(child: LaunchSkeleton(child: search!));
    if (morph && search == null) {
      middle = SwapSwitcher(
        value: title ?? titleWidget?.key,
        child: middle ?? const SizedBox.shrink(),
      );
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          systemOverlayStyle ??
          (brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark),
      child: SizedBox(
        height: totalHeight,
        child: Stack(
          children: [
            Positioned.fill(
              child: EdgeFade(
                edge: AxisDirection.up,
                height: totalHeight,
                color: bg,
                solidFraction: barHeight / totalHeight,
              ),
            ),
            if (_hasToolbar)
              Positioned(
                top: toolbarTop,
                left: 0,
                right: 0,
                height: AppGlass.buttonSize,
                // 頁首往狀態列拉上去（ADR 0075），圓鈕上緣有一段在狀態列裡，
                // 那一條的觸控被系統的狀態列收走、App 收不到；往下補同樣多，
                // 可點的高度才還是 44。
                child: HitSlop(
                  inflate: EdgeInsets.only(
                    bottom: math.min(
                      math.max(
                        0.0,
                        MediaQuery.paddingOf(context).top - toolbarTop,
                      ),
                      bottom == null
                          ? double.infinity
                          : AppGlass.headerGap - bottomSlop,
                    ),
                  ),
                  child: CustomMultiChildLayout(
                    delegate: _HeaderRowLayout(
                      searchInset: readable
                          ? ReadableWidth.cardInsetOf(context).left
                          : 0,
                      searchGap:
                          readable && ReadableWidth.headerInMarginOf(context)
                          ? AppSpacing.sm
                          : _HeaderRowLayout._gap,
                    ),
                    children: [
                      if (hasLeading)
                        LayoutId(
                          id: _HeaderSlot.leading,
                          child: Padding(
                            padding: EdgeInsets.only(left: buttonInset),
                            child: IconTheme.merge(
                              data: IconThemeData(color: fg),
                              child: slot(effectiveLeading),
                            ),
                          ),
                        ),
                      if (middle != null)
                        LayoutId(
                          id: _HeaderSlot.title,
                          child: LaunchSkeleton.text(
                            textStyle: AppTextStyles.titleSm,
                            child: middle,
                          ),
                        ),
                      if (field != null)
                        LayoutId(id: _HeaderSlot.search, child: field),
                      if (trailing.isNotEmpty)
                        LayoutId(
                          id: _HeaderSlot.trailing,
                          child: Padding(
                            padding: EdgeInsets.only(right: buttonInset),
                            child: IconTheme.merge(
                              data: IconThemeData(color: fg),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (var i = 0; i < trailing.length; i++) ...[
                                    if (i > 0)
                                      const SizedBox(width: AppSpacing.sm),
                                    slot(trailing[i]),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (bottom != null && _bottomExtent > _bottomGap)
              Positioned(
                top: topPadding + _toolbarHeight + _bottomGap,
                left: contentSide,
                right: contentSide,
                height: _bottomExtent - _bottomGap,
                child: HitSlop(
                  inflate: bottomHitSlop ?? EdgeInsets.zero,
                  minSize: const Size(0, AppGlass.buttonSize),
                  // 拉開途中附加列照完整的高度排、停在原位，只露出上面那一截。
                  child: ClipRect(
                    clipBehavior: bottomReveal < 1 ? Clip.hardEdge : Clip.none,
                    child: OverflowBox(
                      alignment: Alignment.topCenter,
                      minHeight: bottomHeight,
                      maxHeight: bottomHeight,
                      child: bottom!,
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

enum _HeaderSlot { leading, title, search, trailing }

/// 頁首那一行：標題置中在整個頁首（兩側的鈕太寬時讓開），搜尋框填滿兩側的鈕
/// 之間，但不超出底下的卡片；兩側的玻璃變寬變窄時跟著讓。
class _HeaderRowLayout extends MultiChildLayoutDelegate {
  _HeaderRowLayout({required this.searchInset, required this.searchGap});

  /// 底下的卡片離頁首兩端多遠：平板直拿時兩側的鈕放在卡片外面的留白裡，
  /// 搜尋框只到這裡，和卡片左右切齊。
  final double searchInset;

  /// 搜尋框和兩側的鈕至少隔多少。平板直拿時隔 sm：小平板的留白剛好放得下
  /// 圓鈕，隔 md 會比卡片窄一點點，看起來像沒對齊。
  final double searchGap;

  /// 兩側的鈕和中間的標題、搜尋框之間。
  static const double _gap = AppSpacing.md;

  @override
  void performLayout(Size size) {
    final loose = BoxConstraints.loose(size);
    double place(_HeaderSlot id, double Function(Size child) left) {
      if (!hasChild(id)) return 0;
      final child = layoutChild(id, loose);
      positionChild(id, Offset(left(child), (size.height - child.height) / 2));
      return child.width;
    }

    final leading = place(_HeaderSlot.leading, (_) => 0);
    final trailing = place(
      _HeaderSlot.trailing,
      (child) => size.width - child.width,
    );
    final start = leading + _gap;
    final room = math.max(0.0, size.width - start - trailing - _gap);
    if (hasChild(_HeaderSlot.title)) {
      final title = layoutChild(
        _HeaderSlot.title,
        BoxConstraints(maxWidth: room, maxHeight: size.height),
      );
      positionChild(
        _HeaderSlot.title,
        Offset(
          math.max(
            start,
            math.min(
              (size.width - title.width) / 2,
              start + room - title.width,
            ),
          ),
          (size.height - title.height) / 2,
        ),
      );
    }
    if (hasChild(_HeaderSlot.search)) {
      final left = math.max(leading + searchGap, searchInset);
      final right = size.width - math.max(trailing + searchGap, searchInset);
      layoutChild(
        _HeaderSlot.search,
        BoxConstraints.tight(Size(math.max(0.0, right - left), size.height)),
      );
      positionChild(_HeaderSlot.search, Offset(left, 0));
    }
  }

  @override
  bool shouldRelayout(_HeaderRowLayout oldDelegate) =>
      oldDelegate.searchInset != searchInset ||
      oldDelegate.searchGap != searchGap;
}

/// 頁首置中的小標題（18／w600）。系統字級放大後放不下時，縮到不小於一般字級
/// 就放得下的整句縮小（「已選 12 本」看得到數字），否則照原本的大小淡出、可拖。
///
/// [visible] 為 false 時透明且讀屏略過，切換時以 [AppMotion.fade] 淡入淡出：
/// 頁面頂端已經有書名（書籍詳情的封面區）時先藏起來，那一區捲進頁首底下
/// 後才由它接手。
class NavHeaderTitle extends StatelessWidget {
  const NavHeaderTitle(
    this.title, {
    super.key,
    this.visible = true,
    this.color,
    this.translate = true,
  });

  final String title;
  final bool visible;

  /// [title] 是書名這類資料時給 false，不跟介面語言轉換（ADR 0066）。
  final bool translate;

  /// 預設為主要文字色。
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final style =
        AppTextStyles.fitLine(
          context,
          AppTextStyles.titleSm,
          height: AppGlass.buttonSize,
        ).copyWith(
          fontWeight: FontWeight.w600,
          color: color ?? Theme.of(context).colorScheme.onSurface,
        );
    final text = UiText(title, translate: translate, maxLines: 1, style: style);
    return ExcludeSemantics(
      excluding: !visible,
      child: Semantics(
        header: true,
        child: AnimatedOpacity(
          opacity: visible ? 1 : 0,
          duration: AppMotion.fade,
          curve: AppMotion.fadeCurve,
          child: LayoutBuilder(
            builder: (context, box) => _shrinks(context, style, box.maxWidth)
                ? FittedBox(fit: BoxFit.scaleDown, child: text)
                : DragOverflowText(child: text),
          ),
        ),
      ),
    );
  }

  /// 照 [style] 放不進 [room]，縮到一般字級的大小就放得下。
  bool _shrinks(BuildContext context, TextStyle style, double room) {
    final scaler = MediaQuery.textScalerOf(context);
    final smallest =
        AppTextStyles.titleSm.fontSize! / scaler.scale(style.fontSize!);
    if (smallest >= 1) return false;
    final width = barLabelWidth(
      context,
      translate ? UiLanguageText.convert(context, title) : title,
      style,
    );
    return width > room && width * smallest <= room;
  }
}
