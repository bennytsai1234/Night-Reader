import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/transfer/local_network_permission.dart';

class _FakeLocalNetworkPlatform implements LocalNetworkPermissionPlatform {
  _FakeLocalNetworkPlatform({
    this.sdkInt = 37,
    this.currentStatus = LocalNetworkPermissionStatus.denied,
    this.requestResult = LocalNetworkPermissionStatus.granted,
  });

  final int? sdkInt;
  final LocalNetworkPermissionStatus currentStatus;
  final LocalNetworkPermissionStatus requestResult;
  int sdkCalls = 0;
  int statusCalls = 0;
  int requestCalls = 0;

  @override
  Future<int?> androidSdkInt() async {
    sdkCalls++;
    return sdkInt;
  }

  @override
  Future<LocalNetworkPermissionStatus> status() async {
    statusCalls++;
    return currentStatus;
  }

  @override
  Future<LocalNetworkPermissionStatus> request() async {
    requestCalls++;
    return requestResult;
  }
}

void main() {
  final lanUrl = Uri.parse('http://192.168.1.2:8765/api/transfer/abc');

  test('AndroidManifest 宣告 ACCESS_LOCAL_NETWORK', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();
    expect(
      manifest,
      contains(
        '<uses-permission android:name="android.permission.ACCESS_LOCAL_NETWORK" />',
      ),
    );
  });

  test('MainActivity 透過 MethodChannel 處理區域網路權限', () {
    final activity = File(
      'android/app/src/main/kotlin/com/inkpage/reader/MainActivity.kt',
    ).readAsStringSync();
    expect(activity, contains('night_reader/local_network'));
    expect(activity, contains('Manifest.permission.ACCESS_LOCAL_NETWORK'));
    expect(activity, contains('requestPermissions('));
  });

  test('Android 17 已允許時直接放行，不重複要求', () async {
    final platform = _FakeLocalNetworkPlatform(
      currentStatus: LocalNetworkPermissionStatus.granted,
    );
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(lanUrl),
      LocalNetworkPermissionStatus.granted,
    );
    expect(platform.sdkCalls, 1);
    expect(platform.statusCalls, 1);
    expect(platform.requestCalls, 0);
  });

  test('Android 17 尚未允許時要求權限，允許後放行', () async {
    final platform = _FakeLocalNetworkPlatform(
      currentStatus: LocalNetworkPermissionStatus.denied,
      requestResult: LocalNetworkPermissionStatus.granted,
    );
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(lanUrl),
      LocalNetworkPermissionStatus.granted,
    );
    expect(platform.statusCalls, 1);
    expect(platform.requestCalls, 1);
  });

  test('Android 17 權限被拒絕時回報 denied', () async {
    final platform = _FakeLocalNetworkPlatform(
      currentStatus: LocalNetworkPermissionStatus.denied,
      requestResult: LocalNetworkPermissionStatus.denied,
    );
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(lanUrl),
      LocalNetworkPermissionStatus.denied,
    );
    expect(platform.requestCalls, 1);
  });

  test('Android 17 權限要求被取消時回報 cancelled', () async {
    final platform = _FakeLocalNetworkPlatform(
      currentStatus: LocalNetworkPermissionStatus.denied,
      requestResult: LocalNetworkPermissionStatus.cancelled,
    );
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(lanUrl),
      LocalNetworkPermissionStatus.cancelled,
    );
    expect(platform.requestCalls, 1);
  });

  test('Android 16 以下不要求權限', () async {
    final platform = _FakeLocalNetworkPlatform(sdkInt: 36);
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(lanUrl),
      LocalNetworkPermissionStatus.granted,
    );
    expect(platform.sdkCalls, 1);
    expect(platform.statusCalls, 0);
    expect(platform.requestCalls, 0);
  });

  test('非 Android 不要求權限', () async {
    final platform = _FakeLocalNetworkPlatform(sdkInt: null);
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(lanUrl),
      LocalNetworkPermissionStatus.granted,
    );
    expect(platform.statusCalls, 0);
    expect(platform.requestCalls, 0);
  });

  test('loopback 不要求權限，即使 Android 17', () async {
    for (final host in [
      'localhost',
      '127.0.0.1',
      '127.1',
      '0177.0.0.1',
      '[::1]',
    ]) {
      final platform = _FakeLocalNetworkPlatform();
      final gate = LocalNetworkPermissionGate(platform: platform);

      expect(
        await gate.ensureGranted(
          Uri.parse('http://$host:8765/api/transfer/abc'),
        ),
        LocalNetworkPermissionStatus.granted,
        reason: host,
      );
      expect(platform.sdkCalls, 0, reason: host);
      expect(platform.statusCalls, 0, reason: host);
      expect(platform.requestCalls, 0, reason: host);
    }
  });

  test('非區域網路網址不要求權限', () async {
    final platform = _FakeLocalNetworkPlatform();
    final gate = LocalNetworkPermissionGate(platform: platform);

    expect(
      await gate.ensureGranted(
        Uri.parse('https://example.com/api/transfer/abc'),
      ),
      LocalNetworkPermissionStatus.granted,
    );
    expect(platform.sdkCalls, 0);
    expect(platform.requestCalls, 0);
  });

  test('isLoopbackUri 分辨 loopback 與區域網路', () {
    for (final url in [
      'http://localhost:8765/',
      'http://app.localhost:8765/',
      'http://127.0.0.1:8765/',
      'http://127.1:8765/',
      'http://[::1]:8765/',
      'http://[::ffff:127.0.0.1]:8765/',
    ]) {
      expect(isLoopbackUri(Uri.parse(url)), isTrue, reason: url);
    }
    for (final url in [
      'http://192.168.1.2:8765/',
      'http://10.0.2.2:8765/',
      'http://example.com/',
      'http://127.example.com/',
    ]) {
      expect(isLoopbackUri(Uri.parse(url)), isFalse, reason: url);
    }
  });
}
