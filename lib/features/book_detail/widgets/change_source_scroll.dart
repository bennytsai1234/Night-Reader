import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 捲了 [pixels] 的地方；結果的開頭在捲了 [above] 時接到篩選框下緣。
typedef _Spot = ({double pixels, double above});

/// 換源清單的捲動。
///
/// 矮的面板把頁首到狀態列放進清單和結果一起捲、篩選框停在最上面
/// （`AppBottomSheet.isCompact`），轉向時清單上面的那一截會多、會少、會變高
/// 變矮。
///
/// - **只有畫面大小或字級改變時才換位置**：讀者沒捲過就回到自動捲動之前的
///   地方，捲過就從現在的地方接著同一筆結果。
/// - 鍵盤升降不往回移。正在輸入、手指沒按著清單，篩選框會被鍵盤遮住時才往前
///   捲到露出來。直拿開著鍵盤轉成橫拿，鍵盤反而變矮，輸入框不會自己捲到游標
///   （它只在鍵盤變高時捲）。
///
/// 都在排版的同一格算好（[ScrollPosition.applyContentDimensions]），不會先畫
/// 一格錯的位置。
class ChangeSourceScrollController extends ScrollController {
  /// 停在最上面的篩選框，只有矮的版面有。
  final GlobalKey pinned = GlobalKey();

  /// 結果，兩種版面都有。
  final GlobalKey results = GlobalKey();

  /// 這一格的畫面大小與字級、是不是矮的版面、系統鍵盤是不是開著。
  Object? screen;
  bool compact = false;
  bool keyboard = false;

  /// 上一次排的 [screen]、[compact] 與清單高度。
  Object? _screen;
  bool _compact = false;
  double _viewport = 0;

  /// 上一次排的 [_Spot.above]，篩選框不在清單裡就是 0。
  double _above = 0;

  /// 自動捲動之前在哪裡；讀者一捲動就作廢。
  _Spot? _origin;

  /// 篩選字改了：結果換了一批，轉向後從頭看起。
  void filterChanged() => _origin = (pixels: 0, above: 0);

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    // 剛打開、或從借源的目錄回來：清單從頭開始。
    if (oldPosition == null) {
      _origin = null;
      _viewport = double.infinity;
    }
    return _ChangeSourcePosition(
      physics: physics,
      context: context,
      oldPosition: oldPosition,
      controller: this,
    );
  }
}

class _ChangeSourcePosition extends ScrollPositionWithSingleContext {
  _ChangeSourcePosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    required this.controller,
  });

  final ChangeSourceScrollController controller;

  /// 正在捲到游標：[_revealing] 是當下，[_reveal] 是還在播的動畫。
  bool _revealing = false;
  ScrollActivity? _reveal;

  _Spot get _here => (pixels: pixels, above: controller._above);

  /// [scroll] 是為了露出篩選框、游標而捲，不是讀者捲的。
  void _revealField(VoidCallback scroll) {
    controller._origin ??= _here;
    _revealing = true;
    scroll();
    _revealing = false;
    _reveal = activity is DrivenScrollActivity ? activity : null;
  }

  @override
  void didUpdateScrollPositionBy(double delta) {
    if (!_revealing && activity != _reveal) controller._origin = null;
    super.didUpdateScrollPositionBy(delta);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = clampDouble(_settle(), minScrollExtent, maxScrollExtent);
    if (target != pixels) {
      correctBy(target - pixels);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }

  /// 清單剛排好，該捲到哪裡。
  double _settle() {
    final c = controller;
    final here = _here;
    final resized = c.screen != c._screen;
    final changed = resized || c.compact != c._compact;
    final shrunk = viewportDimension < c._viewport;
    c._screen = c.screen;
    c._compact = c.compact;
    c._viewport = viewportDimension;

    RenderSliver sliver(GlobalKey key) =>
        key.currentContext!.findRenderObject()! as RenderSliver;
    final field = c.compact ? sliver(c.pinned) : null;
    final top = field?.constraints.precedingScrollExtent ?? 0;
    final height = field?.geometry!.scrollExtent ?? 0;
    c._above = sliver(c.results).constraints.precedingScrollExtent - height;

    var target = pixels;
    if (changed) {
      if (resized && activity == _reveal) goIdle();
      final from = resized ? c._origin ??= here : here;
      target = from.pixels <= 0
          ? 0
          : math.max(0, from.pixels - from.above + c._above);
    }
    if ((changed || shrunk) && c.keyboard && _typing && !_held) {
      target = math.max(
        target,
        math.min(top, top + height - viewportDimension),
      );
    }
    if (target != pixels) c._origin ??= here;
    return target;
  }

  bool get _held =>
      activity is HoldScrollActivity || activity is DragScrollActivity;

  /// 面板裡能輸入的只有篩選框。
  static bool get _typing =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;
}

/// 包住篩選框：從裡面要求露出來的捲動（輸入框捲到游標）都是自動捲動。
class ChangeSourceFieldReveal extends SingleChildRenderObjectWidget {
  const ChangeSourceFieldReveal({
    super.key,
    required this.controller,
    required super.child,
  });

  final ChangeSourceScrollController controller;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderFieldReveal(controller);
}

class _RenderFieldReveal extends RenderProxyBox {
  _RenderFieldReveal(this.controller);

  final ChangeSourceScrollController controller;

  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = AppMotion.scrollCurve,
  }) => (controller.position as _ChangeSourcePosition)._revealField(
    () => super.showOnScreen(
      descendant: descendant,
      rect: rect,
      duration: duration,
      curve: curve,
    ),
  );
}
