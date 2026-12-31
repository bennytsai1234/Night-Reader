import 'dart:async';
import 'dart:math' as math;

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

  /// 捲到清單尾端時鍵盤收起、清單變高，為了留在原地，最後一筆下面空出多少；
  /// 往回捲多少就少多少。
  double _slack = 0;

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

  /// 正在露出篩選框：[_revealing] 是當下，[_reveal] 是還在播的動畫。
  bool _revealing = false;
  ScrollActivity? _reveal;

  _Spot get _here => (pixels: pixels, above: controller._above);

  static RenderSliver _sliver(GlobalKey key) =>
      key.currentContext!.findRenderObject()! as RenderSliver;

  /// 至少要捲到哪裡，篩選框才整個看得見；它停在最上面，再往後捲也都看得見。
  double get _fieldVisibleFrom {
    final field = _sliver(controller.pinned);
    final top = field.constraints.precedingScrollExtent;
    return math.min(
      top,
      top + field.geometry!.scrollExtent - viewportDimension,
    );
  }

  /// 輸入框要求露出來：看得見就不動，手指按著清單也不動。這不算讀者捲的。
  void _revealField(Duration duration, Curve curve) {
    final target = _fieldVisibleFrom;
    if (_held || pixels >= target) return;
    controller._origin ??= _here;
    _revealing = true;
    unawaited(moveTo(target, duration: duration, curve: curve));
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
    final target = _settle(maxScrollExtent);
    if (target != pixels) {
      correctBy(target - pixels);
      return false;
    }
    return super.applyContentDimensions(
      minScrollExtent,
      maxScrollExtent + controller._slack,
    );
  }

  /// 清單剛排好、最多捲到 [end]，該捲到哪裡。
  double _settle(double end) {
    final c = controller;
    final here = _here;
    final resized = c.screen != c._screen;
    final changed = resized || c.compact != c._compact;
    final grown = viewportDimension - c._viewport;
    c._screen = c.screen;
    c._compact = c.compact;
    c._viewport = viewportDimension;

    c._above =
        _sliver(c.results).constraints.precedingScrollExtent -
        (c.compact ? _sliver(c.pinned).geometry!.scrollExtent : 0);

    var target = pixels;
    if (changed) {
      if (resized && activity == _reveal) goIdle();
      final from = resized ? c._origin ??= here : here;
      target = from.pixels <= 0
          ? 0
          : math.max(0, from.pixels - from.above + c._above);
    }
    if (c.compact &&
        (changed || grown < 0) &&
        c.keyboard &&
        _typing &&
        !_held) {
      target = math.max(target, _fieldVisibleFrom);
    }
    final over = math.max(0.0, target - end);
    if (!changed && grown == 0) {
      c._slack = math.min(over, c._slack);
    } else {
      c._slack = resized ? 0 : over;
    }
    target = math.min(target, end + c._slack);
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

/// 包住篩選框：輸入框要求捲到游標時，只在篩選框沒有整個看得見時才捲。Flutter
/// 會捲到它在清單裡原本的位置，不管它是不是已經停在最上面，捲到中段的結果
/// 就跳回開頭。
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
    duration,
    curve,
  );
}
