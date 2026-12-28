import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';

void main() {
  group('ReaderBrightness', () {
    test('above the dim zone only the backlight changes', () {
      expect(ReaderBrightness.backlightFor(1), 1);
      expect(ReaderBrightness.dimFor(1), 0);
      expect(
        ReaderBrightness.backlightFor(ReaderBrightness.dimZone),
        ReaderBrightness.minBacklight,
      );
      expect(ReaderBrightness.dimFor(ReaderBrightness.dimZone), 0);
      final mid = ReaderBrightness.backlightFor(0.625);
      expect(mid, greaterThan(ReaderBrightness.minBacklight));
      expect(mid, lessThan(1));
    });

    test('inside the dim zone the backlight stays at its lowest', () {
      expect(ReaderBrightness.backlightFor(0.1), ReaderBrightness.minBacklight);
      expect(ReaderBrightness.backlightFor(0), ReaderBrightness.minBacklight);
      expect(ReaderBrightness.dimFor(0), ReaderBrightness.defaultMaxDim);
      final half = ReaderBrightness.dimFor(ReaderBrightness.dimZone / 2);
      expect(half, closeTo(ReaderBrightness.defaultMaxDim / 2, 1e-9));
    });

    test('the bottom of the bar reaches the chosen darkest level', () {
      expect(ReaderBrightness.dimFor(0, maxDim: 0.85), 0.85);
      expect(ReaderBrightness.dimFor(0, maxDim: 2), ReaderBrightness.maxMaxDim);
      expect(ReaderBrightness.dimFor(ReaderBrightness.dimZone), 0);
    });

    test('iOS：不碰背光，整條都是加暗段，最上面不疊黑', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final level in [0.0, 0.5, 1.0]) {
        expect(ReaderBrightness.backlightFor(level), isNull);
      }
      expect(ReaderBrightness.dimFor(1), 0);
      expect(
        ReaderBrightness.dimFor(0.5),
        closeTo(ReaderBrightness.defaultMaxDim / 2, 1e-9),
      );
      expect(ReaderBrightness.dimFor(0), ReaderBrightness.defaultMaxDim);
    });

    test('normalize clamps and falls back to the default', () {
      expect(ReaderBrightness.normalize(null), ReaderBrightness.defaultLevel);
      expect(
        ReaderBrightness.normalize(double.nan),
        ReaderBrightness.defaultLevel,
      );
      expect(ReaderBrightness.normalize(-1), 0);
      expect(ReaderBrightness.normalize(2), 1);
    });
  });
}
