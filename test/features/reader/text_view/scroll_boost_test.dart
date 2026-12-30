import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/text_view/pump/scroll_boost.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一支手機：放手 0.3 秒後降速，滑行一幀要 [plain] 微秒，有要求時 [held]；
/// 拖動中與剛放手都是 [fresh]。要求一秒沒有續就失效。
class _Phone implements ScrollBoostPlatform {
  _Phone(this._now, {this.held = 5000, this.accepts = true});

  static const int plain = 9000;
  static const int fresh = 4000;
  static const Duration lease = Duration(seconds: 1);

  final Duration Function() _now;
  final int held;
  final bool accepts;
  Duration? _until;
  int holds = 0;

  bool get holding => switch (_until) {
    null => false,
    final until => _now() <= until,
  };

  @override
  Future<bool> supported() async => accepts;

  @override
  void hold() {
    _until = _now() + lease;
    holds++;
  }

  @override
  void release() => _until = null;
}

ui.FrameTiming _timing(int frame, int micros) => ui.FrameTiming(
  vsyncStart: 0,
  buildStart: 0,
  buildFinish: micros ~/ 2,
  rasterStart: micros ~/ 2,
  rasterFinish: micros,
  rasterFinishWallTime: micros,
  frameNumber: frame,
);

void main() {
  const frame = Duration(microseconds: 8333);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Duration Function() clockOf(WidgetTester tester) {
    final clock = tester.binding.clock;
    final start = clock.now();
    return () => clock.now().difference(start);
  }

  ScrollBoost boostOn(
    _Phone phone,
    WidgetTester tester, {
    String system = 'v1',
  }) => ScrollBoost(
    platform: phone,
    preferences: SharedPreferences.getInstance,
    system: () async => system,
    now: clockOf(tester),
  );

  var number = 0;

  /// 拖 [drag] 幀、滑 [fling] 幀再停；傳回滑到最後時有沒有要求著。
  Future<bool> scroll(
    ScrollBoost boost,
    _Phone phone,
    WidgetTester tester, {
    int drag = 40,
    int fling = 110,
  }) async {
    final timings = <ui.FrameTiming>[];
    // 放手後第 36 幀剛滿 0.3 秒。
    final slow = drag + 36;
    for (var i = 0; i < drag + fling; i++) {
      number++;
      boost.moved(flinging: i >= drag, frame: number);
      timings.add(
        _timing(number, switch (i < slow) {
          true => _Phone.fresh,
          false => phone.holding ? phone.held : _Phone.plain,
        }),
      );
      await tester.pump(frame);
    }
    final holding = phone.holding;
    boost.recordFrameTimings(timings);
    await tester.pump(ScrollBoost.idle * 2);
    return holding;
  }

  testWidgets('輪流比過、確實變快就每次捲動都要求，停下就放掉', (tester) async {
    final phone = _Phone(clockOf(tester));
    final boost = boostOn(phone, tester);
    final seen = <bool>[];
    while (boost.verdict == null && seen.length < 40) {
      seen.add(await scroll(boost, phone, tester));
      expect(phone.holding, isFalse, reason: '停下就放掉');
    }
    for (var i = 1; i < seen.length; i++) {
      expect(seen[i], isNot(seen[i - 1]), reason: '輪流');
    }
    expect(boost.verdict, isTrue);
    expect(await scroll(boost, phone, tester), isTrue);
    expect(phone.holding, isFalse);
  });

  testWidgets('一路滑很久，要求不會中途失效', (tester) async {
    final phone = _Phone(clockOf(tester));
    final boost = boostOn(phone, tester)..moved(flinging: false, frame: 0);
    await tester.pump();
    expect(await scroll(boost, phone, tester, fling: 600), isTrue);
  });

  // 拖動與剛放手的幀都一樣快，混進來會讓兩邊看起來沒有差別。
  testWidgets('只比放手一陣子之後的滑行', (tester) async {
    final phone = _Phone(clockOf(tester));
    final boost = boostOn(phone, tester);
    for (var i = 0; i < 40 && boost.verdict == null; i++) {
      await scroll(boost, phone, tester, drag: 200, fling: 60);
    }
    expect(boost.verdict, isTrue);
  });

  for (final (label, held) in [('反而變慢', 12000), ('差不多', 8800)]) {
    testWidgets('有要求時$label，就不再要求', (tester) async {
      final phone = _Phone(clockOf(tester), held: held);
      final boost = boostOn(phone, tester);
      for (var i = 0; i < 20 && boost.verdict == null; i++) {
        await scroll(boost, phone, tester);
      }
      expect(boost.verdict, isFalse);
      final before = phone.holds;
      expect(await scroll(boost, phone, tester), isFalse);
      expect(phone.holds, before);
    });
  }

  testWidgets('比過的結果留著，系統或夜讀更新後重新比', (tester) async {
    final phone = _Phone(clockOf(tester));
    final first = boostOn(phone, tester);
    for (var i = 0; i < 20 && first.verdict == null; i++) {
      await scroll(first, phone, tester);
    }
    final again = boostOn(phone, tester);
    await scroll(again, phone, tester);
    expect(again.verdict, isTrue);
    final updated = boostOn(phone, tester, system: 'v2');
    await scroll(updated, phone, tester);
    expect(updated.verdict, isNull);
  });

  testWidgets('手機不收這種要求就什麼都不做', (tester) async {
    final phone = _Phone(clockOf(tester), accepts: false);
    final boost = boostOn(phone, tester);
    for (var i = 0; i < 12; i++) {
      await scroll(boost, phone, tester);
    }
    expect(boost.verdict, isFalse);
    expect(phone.holds, 0);
  });

  testWidgets('手指按著不動也放掉，再動又要求', (tester) async {
    final phone = _Phone(clockOf(tester));
    final boost = boostOn(phone, tester)..moved(flinging: false, frame: 0);
    await tester.pump();
    boost.moved(flinging: false, frame: 1);
    expect(phone.holding, isTrue);
    await tester.pump(ScrollBoost.idle * 2);
    expect(phone.holding, isFalse, reason: '不等放手');
    boost.moved(flinging: false, frame: 2);
    expect(phone.holding, isTrue);
    boost.rest();
    expect(phone.holding, isFalse);
  });

  test('結果只屬於這台手機，不進備份', () {
    expect(BackupService.deviceOnlyKeys, contains(PreferKey.scrollBoost));
  });
}
