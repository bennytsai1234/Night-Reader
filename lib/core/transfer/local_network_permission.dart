import 'dart:io';

import 'package:flutter/services.dart';
import 'package:night_reader/core/network/local_network.dart';

/// Android 17（API 37）起，targetSdk 37 的 App 連區域網路要
/// `ACCESS_LOCAL_NETWORK` 執行期權限，不然連線會被系統擋掉。
const int localNetworkPermissionMinSdk = 37;

enum LocalNetworkPermissionStatus { granted, denied, cancelled }

/// 平台端查詢與要求區域網路權限；測試時換成假實作。
abstract interface class LocalNetworkPermissionPlatform {
  /// 目前 Android API 等級；不是 Android 或拿不到時回 null。
  Future<int?> androidSdkInt();

  Future<LocalNetworkPermissionStatus> status();

  Future<LocalNetworkPermissionStatus> request();
}

class MethodChannelLocalNetworkPermissionPlatform
    implements LocalNetworkPermissionPlatform {
  const MethodChannelLocalNetworkPermissionPlatform();

  static const MethodChannel _channel = MethodChannel(
    'night_reader/local_network',
  );

  @override
  Future<int?> androidSdkInt() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<int>('sdkInt');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<LocalNetworkPermissionStatus> status() async {
    try {
      return _parseStatus(await _channel.invokeMethod<String>('status'));
    } on MissingPluginException {
      return LocalNetworkPermissionStatus.granted;
    } on PlatformException {
      return LocalNetworkPermissionStatus.denied;
    }
  }

  @override
  Future<LocalNetworkPermissionStatus> request() async {
    try {
      return _parseStatus(await _channel.invokeMethod<String>('request'));
    } on MissingPluginException {
      return LocalNetworkPermissionStatus.granted;
    } on PlatformException {
      return LocalNetworkPermissionStatus.denied;
    }
  }

  LocalNetworkPermissionStatus _parseStatus(String? raw) => switch (raw) {
    'granted' => LocalNetworkPermissionStatus.granted,
    'cancelled' => LocalNetworkPermissionStatus.cancelled,
    _ => LocalNetworkPermissionStatus.denied,
  };
}

/// 接收 PC 傳書前的區域網路權限閘門。
///
/// 只在連到區域網路的非 loopback 位址、且 Android API 37 以上時才會查詢或
/// 要求權限；其他情況（舊版 Android、模擬器的 loopback、非 Android）直接放行。
class LocalNetworkPermissionGate {
  LocalNetworkPermissionGate({
    LocalNetworkPermissionPlatform? platform,
    bool Function(Uri url)? isLoopback,
  }) : _platform =
           platform ?? const MethodChannelLocalNetworkPermissionPlatform(),
       _isLoopback = isLoopback ?? isLoopbackUri;

  final LocalNetworkPermissionPlatform _platform;
  final bool Function(Uri url) _isLoopback;

  Future<LocalNetworkPermissionStatus> ensureGranted(Uri url) async {
    if (_isLoopback(url) || !isLocalNetworkSourceUrl(url.toString())) {
      return LocalNetworkPermissionStatus.granted;
    }
    final sdkInt = await _platform.androidSdkInt();
    if (sdkInt == null || sdkInt < localNetworkPermissionMinSdk) {
      return LocalNetworkPermissionStatus.granted;
    }
    if (await _platform.status() == LocalNetworkPermissionStatus.granted) {
      return LocalNetworkPermissionStatus.granted;
    }
    return _platform.request();
  }
}
