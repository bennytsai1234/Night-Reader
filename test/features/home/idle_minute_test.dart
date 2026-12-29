import 'dart:async';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';

import '../../support/app_harness.dart';
import '../../support/heavy.dart';
import '../../support/navigation_budget.dart';

/// 沒有人碰畫面的一分鐘：只在 App 自己要求時才畫，傳回畫了幾幀、寫了幾次
/// 資料庫。[eachTenSeconds] 模擬系統自己送來的通知。
Future<({int frames, int writes})> _idleMinute(
  WidgetTester tester,
  String label, {
  VoidCallback? eachTenSeconds,
}) async {
  var frames = 0;
  var writes = 0;
  final db = getIt<AppDatabase>();
  final updates = db
      .tableUpdates(const TableUpdateQuery.any())
      .listen((_) => writes++);
  for (var i = 0; i < 600; i++) {
    if (i % 100 == 50) eachTenSeconds?.call();
    await tester.binding.delayed(const Duration(milliseconds: 100));
    if (tester.binding.hasScheduledFrame) {
      frames++;
      await tester.pump();
    }
  }
  // 不等它收完：假時鐘下 drift 的收尾沒有人推動，會一直等。
  unawaited(updates.cancel());
  // ignore: avoid_print
  print('$label放著一分鐘：畫 $frames 幀，寫資料庫 $writes 次');
  return (frames: frames, writes: writes);
}

/// 放著不動時 App 不自己找事做，手機才省電。閱讀頁的時鐘照真實時間每分鐘跳
/// 一次，假時鐘下會多跳幾次，所以頁首只放電量來量。
void main() {
  testWidgets('放著不動一分鐘，不重畫、不寫資料庫', (tester) async {
    setUpPhone(tester);
    late MockStreamHandlerEventSink battery;
    await tester.runAsync(() async {
      await setUpApp(
        prefs: {
          PreferKey.readerHeaderInfo: const ReaderInfoSlots(
            left: ReaderInfoItem.none,
            right: ReaderInfoItem.battery,
          ).encode(),
        },
      );
      await seedLibrary();
    });
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('night_reader/battery'),
      MockStreamHandler.inline(
        onListen: (_, events) {
          battery = events;
          events.success({'percent': 82, 'charging': false});
        },
      ),
    );
    await pumpApp(tester);
    await settle(tester, const Duration(seconds: 20));
    for (final tab in ['書架', '發現', '我的']) {
      await tester.tap(find.text(tab).last);
      await settle(tester, const Duration(seconds: 5));
      expect(await _idleMinute(tester, tab), (frames: 0, writes: 0));
    }

    await tester.tap(find.text('書架').last);
    await settle(tester, const Duration(seconds: 5));
    await openReader(tester);
    await settle(tester, const Duration(seconds: 20));
    // 系統在電壓、溫度變了時也會報，電量沒變就不重畫。
    final reading = await _idleMinute(
      tester,
      '閱讀',
      eachTenSeconds: () => battery.success({'percent': 82, 'charging': false}),
    );
    expect(reading, (frames: 0, writes: 0));
    await goBack(tester);
    await settle(tester, const Duration(seconds: 3));
    await tearDownApp(tester);
  }, skip: !heavyTests);
}
