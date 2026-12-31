import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 讀者的位置：排成 [pixels] 時，結果的開頭在捲了 [above] 的地方接到篩選框
/// 下緣；[row] 是那時看不看得到結果。
typedef _Spot = ({double pixels, double above, bool row});

/// 換源清單的捲動。
///
/// 矮的面板把頁首到狀態列放進清單和結果一起捲、篩選框停在最上面
/// （`AppBottomSheet.isCompact`），轉向時清單上面的那一截會多、會少、會變高
/// 變矮。只有一條規則：**讀者的位置只由讀者自己捲動改變**，為了露出篩選框、
/// 游標而自動捲的都不算。畫面大小、版面或鍵盤一變，就從讀者的位置重算：
///
/// - 停在開頭的還是開頭；捲過的接著同一筆結果。
/// - 開著鍵盤時，再多捲到整個篩選框露在鍵盤上方。直拿開著鍵盤轉成橫拿，鍵盤
///   反而變矮，輸入框不會自己捲到游標（它只在鍵盤變高時捲）。
///
/// 都在排版的同一格算好（[ScrollPosition.applyContentDimensions]），不會先畫
/// 一格錯的位置。
class ChangeSourceScrollController extends ScrollController {
  /// 停在最上面的篩選框，只有矮的版面有。
  final GlobalKey pinned = GlobalKey();

  /// 結果，兩種版面都有。
  final GlobalKey results = GlobalKey();

  /// 這一格的畫面大小。
  Size screen = Size.zero;

  /// 這一格是不是矮的版面。
  bool compact = false;

  /// 系統鍵盤是不是開著。
  bool keyboard = false;

  /// 自動捲動之前，讀者的位置；null 是讀者捲過之後還沒自動捲過，現在的位置
  /// 就是。
  _Spot? _spot;

  /// 讀者捲過之後又改了篩選字。
  bool _filtered = false;

  /// 上一次排的畫面大小與版面；null 是還沒排過。
  (Size, bool)? _laid;
  bool _laidKeyboard = false;

  double _viewport = 0;

  /// 停在最上面的篩選框多高，沒有就是 0。
  double _field = 0;

  /// 結果的開頭接到篩選框下緣時捲了多少，篩選框不在清單裡就是 0。
  double _above = 0;

  /// 篩選字改了：結果換了一批，原來看到的那一筆不算數。
  void filterChanged() {
    _filtered = true;
    if (_spot != null) _spot = (pixels: 0, above: 0, row: false);
  }

  void _readerScrolled() {
    _spot = null;
    _filtered = false;
  }

  _Spot _spotAt(double pixels) => (
    pixels: pixels,
    above: _above,
    row: _above - pixels + _field < _viewport,
  );

  /// [spot] 在這一格的版面是捲了多少。
  double _pixelsOf(_Spot spot) {
    if (spot.pixels <= 0) return 0;
    if (spot.row) return math.max(0, spot.pixels - spot.above + _above);
    return math.min(spot.pixels, _above);
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    // 剛打開、或從借源的目錄回來：清單從頭開始。
    if (oldPosition == null) {
      _laid = null;
      _readerScrolled();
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
    final before = _spotAt(pixels);
    final laid = (screen, compact);
    final turned = _laid != null && _laid != laid;
    final first = _laid == null;
    final grown = viewport - _viewport;
    final same = !turned && grown == 0 && keyboard == _laidKeyboard;
    _laid = laid;
    _laidKeyboard = keyboard;
    _viewport = viewport;
    var reveal = 0.0;
    if (compact) {
      final field = _sliverOf(pinned);
      final top = field.constraints.precedingScrollExtent;
      _field = field.geometry!.scrollExtent;
      _above = _sliverOf(results).constraints.precedingScrollExtent - _field;
      if (keyboard) reveal = math.min(top, top + _field - viewport);
    } else {
      _field = 0;
      _above = 0;
    }
    if (same) return pixels;
    // 讀者自己捲過的，鍵盤收起時不動他的。
    if (_spot == null && !first && !turned && grown >= 0) return pixels;

    var target = math.max(_pixelsOf(_spot ?? before), reveal);
    if (keyboard && !first && !turned) {
      // 鍵盤升降途中跟著它的上緣走，不來回跳。
      target = math.max(target, grown < 0 ? pixels : pixels - grown);
    }
    if (turned || target != pixels) _spot ??= before;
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
    controller._readerScrolled();
    super.applyUserOffset(delta);
  }

  @override
  void pointerScroll(double delta) {
    controller._readerScrolled();
    super.pointerScroll(delta);
  }

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    _autoScrolls();
    return super.animateTo(to, duration: duration, curve: curve);
  }

  @override
  void jumpTo(double value) {
    _autoScrolls();
    super.jumpTo(value);
  }

  /// 要自動捲到游標了，先記住讀者的位置。改了篩選字才捲的例外：回到篩選框
  /// 就是讀者要的。
  void _autoScrolls() {
    if (!controller._filtered) controller._spot ??= controller._spotAt(pixels);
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
