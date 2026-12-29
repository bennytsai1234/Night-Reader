import 'dart:math' as math;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/lens_motion.dart';

void main() {
  const frame = 1 / 60;
  const island = Size(278, 64);
  Rect rect(LensMotion lens, {bool mirrored = false}) =>
      lens.rectIn(island, inset: 4, rise: 3, mirrored: mirrored);
  LensMotion lensAt(double at) => LensMotion(at: at)..extent = 90;

  /// 一格一格走到靜止，傳回每一格的位置。
  List<double> settle(LensMotion lens) {
    final path = <double>[lens.position];
    for (var i = 0; i < 300; i++) {
      final resting = lens.tick(frame);
      path.add(lens.position);
      if (resting) return path;
    }
    fail('300 格還沒靜止');
  }

  test('彈簧一格走完和拆成八格走到同一個地方', () {
    for (final damping in [0.56, 0.88, 1.0]) {
      final whole = LensSpring(1)..velocity = -3;
      final split = LensSpring(1)..velocity = -3;
      whole.step(0, 0.08, omega: 22.5, damping: damping);
      for (var i = 0; i < 8; i++) {
        split.step(0, 0.01, omega: 22.5, damping: damping);
      }
      expect(split.value, closeTo(whole.value, 1e-9));
      expect(split.velocity, closeTo(whole.velocity, 1e-9));
    }
  });

  test('靜止時剛好是那一格的方框，動過之後也是', () {
    final lens = lensAt(1);
    final still = rect(lens);
    expect(still, const Rect.fromLTWH(94, 4, 90, 56));

    lens
      ..lifted = true
      ..moveTo(2);
    settle(lens);
    expect(rect(lens), const Rect.fromLTRB(181, 1, 277, 63));
    lens
      ..lifted = false
      ..moveTo(1);
    settle(lens);
    expect(rect(lens), still);
  });

  test('換目標、換來源與放手都不跳，速度接著走', () {
    final lens = lensAt(0)
      ..lifted = true
      ..moveTo(2);
    for (var i = 0; i < 5; i++) {
      lens.tick(frame);
    }
    var before = lens.position;
    lens.moveTo(0);
    expect(lens.position, closeTo(before, 1e-9));
    // 正往右走，掉頭前先順著走一點。
    lens.tick(0.001);
    expect(lens.position, greaterThan(before));

    settle(lens);
    for (var i = 1; i <= 20; i++) {
      lens
        ..track(i * 0.05)
        ..tick(frame);
    }
    before = lens.position;
    expect(before, closeTo(1, 1e-9));
    lens.moveTo(2, velocity: 3);
    expect(lens.position, closeTo(before, 1e-9));
    lens.tick(0.001);
    expect(lens.position - before, closeTo(0.003, 0.0005));
    settle(lens);
    expect(lens.position, 2);
  });

  test('放手的速度再快，也只比目標多出一點點', () {
    for (final velocity in [0.0, 5.0, 40.0, 400.0]) {
      final lens = lensAt(0)..track(0.4);
      lens.moveTo(1, velocity: velocity);
      expect(settle(lens).reduce(math.max), lessThan(1.05));
    }
  });

  test('拉長不超過一成二、壓扁不超過百分之八，任何時候都在島裡', () {
    final lens = lensAt(0)..lifted = true;
    var widest = 0.0;
    var flattest = 100.0;
    for (var i = 0; i < 240; i++) {
      final at = 1 - math.cos(i / 9);
      lens
        ..track(at.clamp(0, 2))
        ..tick(frame);
      final now = rect(lens);
      expect(now.left, greaterThanOrEqualTo(1));
      expect(now.top, greaterThanOrEqualTo(1));
      expect(now.right, lessThanOrEqualTo(island.width - 1));
      expect(now.bottom, lessThanOrEqualTo(island.height - 1));
      widest = math.max(widest, now.width - 6 * lens.lift);
      flattest = math.min(flattest, now.height - 6 * lens.lift);
    }
    expect(widest, inInclusiveRange(94, 90 * 1.12 + 0.01));
    expect(flattest, inInclusiveRange(56 * 0.92 - 0.01, 54));
  });

  test('拉過頭時貼著邊壓扁，越拉越費力；放手彈回', () {
    final lens = lensAt(2)..lifted = true;
    settle(lens);
    final edge = rect(lens);
    var before = edge.width;
    var gave = double.infinity;
    for (final pull in [30.0, 60.0, 90.0, 120.0]) {
      lens.track(2, pull: pull);
      final now = rect(lens);
      expect(now.right, edge.right);
      expect(before - now.width, inExclusiveRange(0, gave));
      gave = before - now.width;
      before = now.width;
    }
    lens
      ..lifted = false
      ..moveTo(2);
    settle(lens);
    expect(rect(lens), const Rect.fromLTWH(184, 4, 90, 56));
  });

  test('從右到左排版是左右對調的同一個樣子', () {
    final lens = lensAt(0)
      ..lifted = true
      ..moveTo(1);
    for (var i = 0; i < 6; i++) {
      lens.tick(frame);
    }
    final normal = rect(lens);
    final mirrored = rect(lens, mirrored: true);
    expect(mirrored.left, island.width - normal.right);
    expect(mirrored.right, island.width - normal.left);
    expect(mirrored.top, normal.top);
  });

  test('往前估 0.1 秒決定停在哪，最多比最近的多一格', () {
    int landing(double at, double velocity) =>
        LensMotion.landing(at, velocity, count: 3);
    expect(landing(0.4, 0), 0);
    expect(landing(0.4, 2), 1);
    expect(landing(0.6, -2), 0);
    expect(landing(0, 100), 1);
    expect(landing(2, 100), 2);
    expect(landing(0.1, -100), 0);
  });

  test('跨過中線還要再多一點才算換格，停在線上抖動不來回跳', () {
    var cell = 0;
    final cells = [
      for (final at in [0.49, 0.52, 0.48, 0.57, 0.5, 0.45, 0.43, 0.56, 2.0])
        cell = LensMotion.cellAt(at, from: cell),
    ];
    expect(cells, [0, 0, 0, 1, 1, 1, 0, 0, 2]);
  });
}
