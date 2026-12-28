import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart' show immutable;

/// 從哪裡、多近看地圖。[zoom] 是 1 時和正文一樣大；[center] 是畫面正中央
/// 對到的地圖座標。
@immutable
final class BookMapCamera {
  const BookMapCamera(this.center, this.zoom);

  final Offset center;
  final double zoom;

  Offset toScreen(Offset world, Size screen) =>
      (world - center) * zoom + screen.center(Offset.zero);

  Offset toWorld(Offset point, Size screen) =>
      (point - screen.center(Offset.zero)) / zoom + center;

  Rect viewOf(Size screen) => Rect.fromCenter(
    center: center,
    width: screen.width / zoom,
    height: screen.height / zoom,
  );

  /// 從 [a] 到 [b] 走了 [t]（0 到 1）。倍率每一步放大同樣多，兩端都看得到的
  /// 那一點在畫面上走直線，不會先衝出去再拉回來。
  static BookMapCamera lerp(BookMapCamera a, BookMapCamera b, double t) {
    if (t <= 0) return a;
    if (t >= 1) return b;
    final zoom = math.exp(lerpDouble(math.log(a.zoom), math.log(b.zoom), t)!);
    final span = 1 / b.zoom - 1 / a.zoom;
    final along = (span * a.zoom).abs() < 1e-3
        ? t
        : (1 / zoom - 1 / a.zoom) / span;
    return BookMapCamera(Offset.lerp(a.center, b.center, along)!, zoom);
  }
}
