import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 手機有沒有網路。
enum DeviceNetworkState {
  /// 還沒問到，或系統查不到：什麼都不說，照一般失敗處理。
  unknown,

  /// 沒有任何連得上網際網路的網路（飛航模式、離開 Wi-Fi 又沒有行動網路、
  /// 進電梯訊號中斷）。
  offline,

  /// 有網路。不代表網站連得上：需要登入的 Wi-Fi、網站壞掉都算有網路。
  online,
}

/// 手機現在有沒有網路，整個 App 只在這裡問系統。
///
/// 系統有變才通知，不連任何網站去試。有人聽才向系統登記，最後一個離開就
/// 取消、回到 [DeviceNetworkState.unknown]。原生端在 `DeviceNetwork.kt` 與
/// `AppDelegate.swift`；沒有原生端的平台一直是查不到。
class DeviceNetwork extends ChangeNotifier {
  DeviceNetwork({this._now = DateTime.now});

  static final DeviceNetwork instance = DeviceNetwork();

  static const MethodChannel channel = MethodChannel(
    'night_reader/device_network',
  );

  /// 連線斷掉和系統說沒有網路，先後會差一點：這麼近的算同一件事。
  static const Duration grace = Duration(seconds: 2);

  final DateTime Function() _now;

  DeviceNetworkState get state => _state;
  DeviceNetworkState _state = DeviceNetworkState.unknown;

  /// 最近一次沒有網路的起迄；還沒回來時 [_offlineEnd] 是 null。
  DateTime? _offlineStart;
  DateTime? _offlineEnd;

  /// 現在的時間，給 [wasOfflineAround] 用。
  DateTime now() => _now();

  /// [at] 那時手機沒有網路，前後差 [grace] 以內也算。查不到時是 false。
  bool wasOfflineAround(DateTime at) {
    final start = _offlineStart;
    if (start == null || at.isBefore(start.subtract(grace))) return false;
    final end = _offlineEnd;
    return end == null || !at.isAfter(end.add(grace));
  }

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) unawaited(_watch());
  }

  @override
  void removeListener(VoidCallback listener) {
    final had = hasListeners;
    super.removeListener(listener);
    if (had && !hasListeners) _unwatch();
  }

  /// 登記過幾次；離開後才到的回覆不算。
  int _watching = 0;

  Future<void> _watch() async {
    final watching = ++_watching;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'changed') _update(call.arguments as bool?);
    });
    // 登記途中系統先通知了變化時，那一次比較新，不拿回覆蓋掉。
    final before = _updates;
    final online = await _invoke('watch');
    if (watching == _watching && before == _updates) _update(online);
  }

  void _unwatch() {
    _watching++;
    channel.setMethodCallHandler(null);
    unawaited(_invoke('unwatch'));
    _state = DeviceNetworkState.unknown;
    _offlineStart = _offlineEnd = null;
  }

  Future<bool?> _invoke(String method) async {
    try {
      return await channel.invokeMethod<bool>(method);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  int _updates = 0;

  void _update(bool? online) {
    _updates++;
    final next = switch (online) {
      null => DeviceNetworkState.unknown,
      true => DeviceNetworkState.online,
      false => DeviceNetworkState.offline,
    };
    if (next == _state) return;
    if (next == DeviceNetworkState.offline) {
      _offlineStart = _now();
      _offlineEnd = null;
    } else if (_state == DeviceNetworkState.offline) {
      _offlineEnd = _now();
    }
    _state = next;
    notifyListeners();
  }
}
