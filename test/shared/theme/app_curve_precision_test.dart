import 'package:flutter/animation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_poses.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 三次貝茲曲線逐幀照曲線走：每一點和解到浮點精度的同一條曲線差不到
/// 1e-6。Flutter 的 `Cubic` 對時間只逼近到 0.001，整頁的位移每一點最多
/// 偏一兩個像素、而且忽前忽後，120Hz 時相鄰兩格的步幅差到一成，減速曲線
/// 中途會忽快忽慢（`docs/research/motion-audit.md`「曲線本身」）。
void main() {
  /// 同一條貝茲曲線解到浮點精度（對 x 二分 64 次）。
  double exact(double a, double b, double c, double d, double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    double bez(double p, double q, double m) =>
        3 * p * (1 - m) * (1 - m) * m + 3 * q * (1 - m) * m * m + m * m * m;
    var lo = 0.0, hi = 1.0;
    for (var i = 0; i < 64; i++) {
      final mid = (lo + hi) / 2;
      if (bez(a, c, mid) < t) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return bez(b, d, (lo + hi) / 2);
  }

  /// Material 的 emphasized：兩段貝茲在 (0.166666, 0.4) 接起來。
  double emphasized(double t) {
    const mx = 0.166666, my = 0.4;
    if (t < mx) {
      return exact(0.05 / mx, 0 / my, 0.133333 / mx, 0.06 / my, t / mx) * my;
    }
    const sx = 1 - mx, sy = 1 - my;
    return exact(
              (0.208333 - mx) / sx,
              (0.82 - my) / sy,
              (0.25 - mx) / sx,
              (1 - my) / sy,
              (t - mx) / sx,
            ) *
            sy +
        my;
  }

  const points = 1000;
  const tolerance = 1e-6;

  void expectFollows(
    double Function(double t) actual,
    double Function(double t) want,
  ) {
    var worst = 0.0;
    var at = 0.0;
    for (var i = 0; i <= points; i++) {
      final t = i / points;
      final value = actual(t);
      expect(value.isFinite, isTrue, reason: 't=$t 算出 $value');
      final error = (value - want(t)).abs();
      if (error > worst) {
        worst = error;
        at = t;
      }
    }
    expect(worst, lessThan(tolerance), reason: '最大差 $worst 在 t=$at');
  }

  group('節奏表的曲線照貝茲曲線走', () {
    final cubics = <String, (Curve, List<double>)>{
      'fadeCurve': (AppMotion.fadeCurve, [0.42, 0, 0.58, 1]),
      'menuCurve': (AppMotion.menuCurve, [0.215, 0.61, 0.355, 1]),
      'exitCurve': (AppMotion.exitCurve, [0.55, 0.055, 0.675, 0.19]),
      'sheetCurve': (AppMotion.sheetCurve, [0, 0, 0.2, 1]),
      'scrollCurve': (AppMotion.scrollCurve, [0.215, 0.61, 0.355, 1]),
      'readerPageTurnCurve': (
        AppMotion.readerPageTurnCurve,
        [0.215, 0.61, 0.355, 1],
      ),
      'readerLocateCurve': (
        AppMotion.readerLocateCurve,
        [0.215, 0.61, 0.355, 1],
      ),
      'themeRevealCurve': (
        AppMotion.themeRevealCurve,
        [0.645, 0.045, 0.355, 1],
      ),
      'pressDownCurve': (AppMotion.pressDownCurve, [0, 0, 0.58, 1]),
    };
    for (final MapEntry(key: name, value: (curve, p)) in cubics.entries) {
      test(name, () {
        expectFollows(curve.transform, (t) => exact(p[0], p[1], p[2], p[3], t));
      });
    }

    test('exitReverseCurve', () {
      expectFollows(
        AppMotion.exitReverseCurve.transform,
        (t) => 1 - exact(0.55, 0.055, 0.675, 0.19, 1 - t),
      );
    });
  });

  group('換頁的曲線照來源 App 的貝茲曲線走', () {
    const size = Size(400, 800);
    TopPose top(
      AppPageTransition transition,
      double time, {
      bool closing = false,
    }) => TopPose.of(
      transition,
      trip: (closing: closing, time: time),
      size: size,
      origin: null,
    );

    double telegram(double t) => exact(0.23, 1, 0.32, 1, t);

    test('平移：開啟與返回', () {
      expectFollows(
        (t) => 1 - top(AppPageTransition.slide, t).fractionalOffset.dx,
        telegram,
      );
      expectFollows(
        (t) =>
            top(AppPageTransition.slide, t, closing: true).fractionalOffset.dx,
        telegram,
      );
    });

    test('上浮', () {
      expectFollows(
        (t) => top(AppPageTransition.paper, t).opacity,
        (t) => exact(0.215, 0.61, 0.355, 1, t),
      );
    });

    test('推進：開啟 emphasized、返回 emphasizedDecelerate', () {
      expectFollows(
        (t) => 1 - top(AppPageTransition.forward, t).fractionalOffset.dx / 0.25,
        emphasized,
      );
      expectFollows(
        (t) =>
            top(
              AppPageTransition.forward,
              t,
              closing: true,
            ).fractionalOffset.dx /
            0.25,
        (t) => exact(0.05, 0.7, 0.1, 1, t),
      );
    });

    test('覆蓋：開啟 fastOutSlowIn、返回 legacyDecelerate', () {
      expectFollows(
        (t) => 1 - top(AppPageTransition.cover, t).fractionalOffset.dx,
        (t) => exact(0.4, 0, 0.2, 1, t),
      );
      expectFollows(
        (t) => (1 - top(AppPageTransition.cover, t, closing: true).scale) / 0.2,
        (t) => exact(0, 0, 0.2, 1, t),
      );
    });

    test('縮放：底頁淡出 legacyAccelerate', () {
      expectFollows(
        (t) =>
            1 -
            UnderPose.of(
              AppPageTransition.zoom,
              trip: (closing: false, time: t * 0.3),
            ).opacity,
        (t) => exact(0.4, 0, 1, 1, t),
      );
    });
  });
}
