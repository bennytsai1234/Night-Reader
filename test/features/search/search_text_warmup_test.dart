import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/search/widgets/search_text_warmup.dart';
import 'package:night_reader/shared/navigation/root_navigator.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

void main() {
  Future<bool Function()> start(WidgetTester tester) async {
    var done = false;
    unawaited(
      SearchTextWarmup.run(
        finds: ['找一本慢慢讀的書'],
        keywords: [for (var i = 0; i < 50; i++) '關鍵字$i'],
      ).then((_) => done = true),
    );
    await tester.idle();
    return () => done;
  }

  testWidgets('畫面靜止時一格排一段，有動畫在跑就等，做完不再要求畫面', (tester) async {
    final spinning = ValueNotifier(true);
    addTearDown(spinning.dispose);
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: rootNavigatorKey,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: ValueListenableBuilder(
            valueListenable: spinning,
            builder: (_, value, _) =>
                value ? const CircularProgressIndicator() : const SizedBox(),
          ),
        ),
      ),
    );
    final done = await start(tester);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(done(), isFalse, reason: '動畫播著時不排');

    spinning.value = false;
    var frames = 0;
    while (!done() && frames < 60) {
      await tester.pump(const Duration(milliseconds: 8));
      frames++;
    }
    expect(done(), isTrue);
    // 膠囊與提示字三段、紀錄十四列，不管紀錄有幾筆。
    expect(frames, inInclusiveRange(17, 22));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('畫面還沒建好時什麼都不做', (tester) async {
    final done = await start(tester);
    expect(done(), isTrue);
  });
}
