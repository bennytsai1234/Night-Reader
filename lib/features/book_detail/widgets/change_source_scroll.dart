import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 換源清單的捲動。
///
/// 矮的面板把頁首到狀態列放進清單和結果一起捲、篩選框停在最上面
/// （`AppBottomSheet.isCompact`）；兩種版面換來換去時，同一份清單上面多了或
/// 少了一截，捲動的位置跟著換算：
///
/// - 換成矮的：原本停在開頭就從頁首開始；捲過的話接著同一筆結果。
/// - 換回來：讀者沒有自己拖過就回到換之前的位置；拖過就接著看到的那一筆。
/// - 開著鍵盤時篩選框整個留在鍵盤上方。直拿開著鍵盤轉成橫拿，鍵盤反而變矮，
///   輸入框不會自己捲到游標（它只在鍵盤變高時捲）。
///
/// 都在排版的同一格算好（[ScrollPosition.applyContentDimensions]），不會先畫
/// 一格錯的位置。
class ChangeSourceScrollController extends ScrollController {
  /// 停在最上面的篩選框，只有矮的版面有。
  final GlobalKey pinned = GlobalKey();

  /// 結果，兩種版面都有。
  final GlobalKey results = GlobalKey();

  /// 這一格是不是矮的版面。
  bool compact = false;

  /// 系統鍵盤是不是開著。
  bool keyboard = false;

  /// 上一次排的是不是矮的版面；null 是還沒排過。
  bool? _laidCompact;

  /// 矮的版面裡，結果的開頭接到篩選框下緣時捲了多少。
  double _above = 0;

  /// 換成矮的版面前的位置。
  double _before = 0;

  /// 換成矮的版面後，讀者自己捲過。
  bool _moved = false;

  double _viewport = 0;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    // 剛打開、或從借源的目錄回來：清單從頭開始。
    if (oldPosition == null) {
      _laidCompact = null;
      _before = 0;
      _moved = false;
    }
    return _ChangeSourcePosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
      controller: this,
    );
  }

  static RenderSliver _sliverOf(GlobalKey key) =>
      key.currentContext!.findRenderObject()! as RenderSliver;

  /// 清單剛排好，[pixels] 該換成多少。
  double _settle(double pixels, double viewport) {
    final wasCompact = _laidCompact;
    final switched = compact != wasCompact;
    final shrunk = viewport < _viewport;
    _laidCompact = compact;
    _viewport = viewport;
    if (!compact) {
      if (wasCompact != true) return pixels;
      return _moved ? math.max(0, pixels - _above) : _before;
    }
    final field = _sliverOf(pinned);
    final top = field.constraints.precedingScrollExtent;
    final height = field.geometry!.scrollExtent;
    _above = _sliverOf(results).constraints.precedingScrollExtent - height;
    var target = pixels;
    if (switched) {
      _before = pixels;
      _moved = false;
      if (pixels > 0) target += _above;
    }
    if (keyboard && (switched || shrunk)) {
      target = math.max(target, math.min(top, top + height - viewport));
    }
    return target;
  }
}

class _ChangeSourcePosition extends ScrollPositionWithSingleContext {
  _ChangeSourcePosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
    required this.controller,
  });

  final ChangeSourceScrollController controller;

  @override
  void applyUserOffset(double delta) {
    controller._moved = true;
    super.applyUserOffset(delta);
  }

  @override
  void pointerScroll(double delta) {
    controller._moved = true;
    super.pointerScroll(delta);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = controller._settle(pixels, viewportDimension);
    if (target != pixels) {
      final settled = clampDouble(target, minScrollExtent, maxScrollExtent);
      if (settled != pixels) {
        correctBy(settled - pixels);
        return false;
      }
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
