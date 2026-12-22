import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/device_network.dart';

import '../../support/device_network.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DateTime now;
  late DeviceNetwork network;
  var changes = 0;
  void onChange() => changes++;

  setUp(() {
    now = DateTime(2026, 12, 23, 8);
    changes = 0;
    network = DeviceNetwork(now: () => now);
  });

  Future<void> tick() => Future<void>.delayed(Duration.zero);

  test('有人聽才向系統登記，最後一個離開就取消並回到查不到', () async {
    final phone = FakeDeviceNetwork(online: false);
    expect(network.state, DeviceNetworkState.unknown);
    void other() {}
    network
      ..addListener(onChange)
      ..addListener(other);
    await tick();
    expect(network.state, DeviceNetworkState.offline);
    expect(changes, 1);
    expect(phone.calls, ['watch']);

    network.removeListener(onChange);
    expect(network.state, DeviceNetworkState.offline);
    network.removeListener(other);
    expect(network.state, DeviceNetworkState.unknown);
    expect(network.wasOfflineAround(now), isFalse);
    expect(phone.calls, ['watch', 'unwatch']);
  });

  test('系統有變才通知；登記途中先到的變化不被較舊的回覆蓋掉', () async {
    final phone = FakeDeviceNetwork();
    network.addListener(onChange);
    await phone.change(false);
    phone.online = true;
    await tick();
    expect(network.state, DeviceNetworkState.offline);
    await phone.change(false);
    expect(changes, 1);
    await phone.change(true);
    expect(network.state, DeviceNetworkState.online);
    expect(changes, 2);
    network.removeListener(onChange);
  });

  test('沒有原生端或系統查不到：一直是查不到，不說沒有網路', () async {
    network.addListener(onChange);
    await tick();
    expect(network.state, DeviceNetworkState.unknown);
    expect(network.wasOfflineAround(now), isFalse);
    network.removeListener(onChange);

    final phone = FakeDeviceNetwork(online: null);
    network.addListener(onChange);
    await tick();
    expect(network.state, DeviceNetworkState.unknown);
    expect(phone.calls, ['watch']);
    network.removeListener(onChange);
  });

  test('斷網前後差兩秒以內的失敗算斷網造成的，更早更晚的不算', () async {
    final phone = FakeDeviceNetwork();
    network.addListener(onChange);
    await tick();
    final start = now = DateTime(2026, 12, 23, 9);
    await phone.change(false);
    now = start.add(const Duration(seconds: 30));
    expect(network.wasOfflineAround(now), isTrue);
    final end = now;
    await phone.change(true);
    bool around(DateTime at) => network.wasOfflineAround(at);
    expect(around(start.subtract(const Duration(seconds: 2))), isTrue);
    expect(around(start.subtract(const Duration(seconds: 3))), isFalse);
    expect(around(end.add(const Duration(seconds: 2))), isTrue);
    expect(around(end.add(const Duration(seconds: 3))), isFalse);
    network.removeListener(onChange);
  });
}
