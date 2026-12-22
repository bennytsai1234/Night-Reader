import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/offline_failures.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';

import '../../../support/device_network.dart';

void main() {
  late FakeDeviceNetwork phone;
  late OfflineFailures failures;
  late int retries;

  Widget failure() => OfflineRetry(
    failures: failures,
    place: 'a',
    onRetry: () => retries++,
    builder: (_, offline) =>
        SizedBox(height: 200, child: Text(offline ? '沒有網路' : '一般失敗')),
  );

  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));
    await tester.pump();
  }

  /// 沒有網路時打開、失敗。
  void open({bool online = false}) {
    phone = FakeDeviceNetwork(online: online);
    retries = 0;
    failures = OfflineFailures();
    addTearDown(failures.dispose);
  }

  const settle = OfflineRetry.settle;

  testWidgets('連上、穩定一下才重試，只試一次', (tester) async {
    open();
    await tester.pump();
    failures.failed('a', network: true);
    await pump(tester, failure());
    expect(find.text('沒有網路'), findsOneWidget);
    await tester.pump(settle * 5);
    expect(retries, 0, reason: '還沒連上');

    await phone.change(true);
    await tester.pump(settle ~/ 2);
    expect(retries, 0);
    await tester.pump(settle);
    expect(retries, 1);

    // 重試後又失敗：照一般失敗，之後網路怎麼變都不再試。
    failures.failed('a', network: true);
    await pump(tester, failure());
    expect(find.text('一般失敗'), findsOneWidget);
    for (final online in [false, true, false, true]) {
      await phone.change(online);
      await tester.pump(settle * 2);
    }
    expect(retries, 1);
  });

  testWidgets('網路斷斷續續、每次都連不久：不用掉那一次，穩定了才試一次', (tester) async {
    open();
    await tester.pump();
    failures.failed('a', network: true);
    await pump(tester, failure());
    for (var i = 0; i < 5; i++) {
      await phone.change(true);
      await tester.pump(settle ~/ 2);
      await phone.change(false);
      await tester.pump(settle * 2);
    }
    expect(retries, 0);
    await phone.change(true);
    await tester.pump(settle * 2);
    expect(retries, 1);
    for (var i = 0; i < 5; i++) {
      await phone.change(false);
      await tester.pump(settle * 2);
      await phone.change(true);
      await tester.pump(settle * 2);
    }
    expect(retries, 1);
  });

  testWidgets('有網路但網站壞掉、或查不到網路狀態：不說沒有網路，也不重試', (tester) async {
    open(online: true);
    await tester.pump();
    failures.failed('a', network: true);
    await pump(tester, failure());
    expect(find.text('一般失敗'), findsOneWidget);
    await phone.change(null);
    failures.failed('a', network: true);
    await phone.change(true);
    await pump(tester, failure());
    expect(find.text('一般失敗'), findsOneWidget);
    await tester.pump(settle * 5);
    expect(retries, 0);
  });

  testWidgets('恢復時已經離開：不重試', (tester) async {
    open();
    await tester.pump();
    failures.failed('a', network: true);
    await pump(tester, failure());
    await phone.change(true);
    await tester.pump(settle ~/ 2);
    await pump(tester, const SizedBox());
    await tester.pump(settle * 5);
    expect(retries, 0);
  });

  testWidgets('在背景時連上：回到前景才重試；分割畫面沒有焦點照樣重試', (tester) async {
    open();
    await tester.pump();
    failures.failed('a', network: true);
    await pump(tester, failure());
    void to(AppLifecycleState state) =>
        tester.binding.handleAppLifecycleStateChanged(state);
    addTearDown(() => to(AppLifecycleState.resumed));
    to(AppLifecycleState.inactive);
    to(AppLifecycleState.hidden);
    to(AppLifecycleState.paused);
    await phone.change(true);
    await tester.pump(settle * 5);
    expect(retries, 0);
    to(AppLifecycleState.hidden);
    to(AppLifecycleState.inactive);
    await tester.pump(settle * 2);
    expect(retries, 1);
  });

  testWidgets('上面蓋著面板時連上：面板收起才重試', (tester) async {
    open();
    await tester.pump();
    failures.failed('a', network: true);
    await pump(tester, failure());
    final context = tester.element(find.text('沒有網路'));
    final sheet = showModalBottomSheet<void>(
      context: context,
      builder: (_) => const SizedBox(height: 100),
    );
    await tester.pumpAndSettle();
    await phone.change(true);
    await tester.pump(settle * 5);
    expect(retries, 0);
    Navigator.of(context).pop();
    await sheet;
    await tester.pumpAndSettle();
    await tester.pump(settle * 2);
    expect(retries, 1);
  });

  testWidgets('建好但還沒捲到的不重試，捲進畫面才試', (tester) async {
    open();
    await tester.pump();
    failures.failed('a', network: true);
    await pump(
      tester,
      SingleChildScrollView(
        child: Column(children: [const SizedBox(height: 900), failure()]),
      ),
    );
    await phone.change(true);
    await tester.pump(settle * 5);
    expect(retries, 0);
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -400),
    );
    await tester.pump(settle * 2);
    expect(retries, 1);
  });
}
