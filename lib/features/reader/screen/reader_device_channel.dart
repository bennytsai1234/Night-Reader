import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 電量與充電狀態。
final class ReaderBattery {
  const ReaderBattery({required this.percent, required this.charging});

  final int percent;
  final bool charging;

  @override
  bool operator ==(Object other) =>
      other is ReaderBattery &&
      other.percent == percent &&
      other.charging == charging;

  @override
  int get hashCode => Object.hash(percent, charging);
}

/// `MainActivity` 攔下音量鍵時的通知對象，見 [ReaderDeviceChannel.volumeKeyListener]。
abstract interface class ReaderVolumeKeyListener {
  /// 攔下的音量鍵，參數 true 是音量下。
  void onVolumeKey(bool forward);

  /// `MainActivity` 重新建立、接上原本的 Flutter 引擎，攔不攔已回到不攔；
  /// 要再告訴它一次。
  void onVolumeKeyReset();
}

/// 閱讀頁需要、但 Flutter 沒有直接提供的 Android 裝置資訊。
///
/// 原生端在 `MainActivity`；iOS 的 `AppDelegate` 只實作電量與螢幕常亮。
/// 沒有對應 handler 的平台，查詢回傳 null、設定不做事、電量串流不發出資料。
abstract final class ReaderDeviceChannel {
  static const MethodChannel _device = MethodChannel(
    'night_reader/reader_device',
  );
  static const EventChannel _battery = EventChannel('night_reader/battery');

  static Future<void> watchScroll(int downMillis) =>
      _invokeIgnoringMissing('watchScroll', downMillis);

  static Future<void> firstScroll(int startMicros) =>
      _invokeIgnoringMissing('firstScroll', startMicros);

  /// 閱讀器開著時保持螢幕常亮；離開閱讀器時傳 false。
  static Future<void> setKeepScreenOn(bool on) =>
      _invokeIgnoringMissing('setKeepScreenOn', on);

  /// 閱讀器視窗自己的背光亮度（0–1），不改系統設定；null 恢復跟隨系統。
  /// 只有 Android 支援（見 [supportsWindowBrightness]）。
  static Future<void> setWindowBrightness(double? value) =>
      _invokeIgnoringMissing('setWindowBrightness', value);

  /// iOS 只能改整台裝置的亮度、離開 App 也不會恢復，所以只在 Android 調。
  static bool get supportsWindowBrightness =>
      defaultTargetPlatform == TargetPlatform.android;

  /// 開著時 `MainActivity` 攔下音量鍵、不讓系統調音量，改交給
  /// [volumeKeyListener]；關掉時音量鍵照常調音量。
  static Future<void> setVolumeKeyPaging(bool on) =>
      _invokeIgnoringMissing('setVolumeKeyPaging', on);

  /// iOS 不把音量鍵交給 App，音量鍵翻頁只在 Android。
  static bool get supportsVolumeKeys =>
      defaultTargetPlatform == TargetPlatform.android;

  static ReaderVolumeKeyListener? _volumeKeyListener;

  /// 收 `MainActivity` 的音量鍵通知；同一時間只有一個（目前的閱讀器）。
  static ReaderVolumeKeyListener? get volumeKeyListener => _volumeKeyListener;
  static set volumeKeyListener(ReaderVolumeKeyListener? listener) {
    _volumeKeyListener = listener;
    _device.setMethodCallHandler(
      listener == null
          ? null
          : (call) async {
              switch (call.method) {
                case 'volumeKey':
                  _volumeKeyListener?.onVolumeKey(call.arguments as bool);
                case 'volumeKeyReset':
                  _volumeKeyListener?.onVolumeKeyReset();
              }
            },
    );
  }

  static Future<void> _invokeIgnoringMissing(
    String method,
    Object? arguments,
  ) async {
    try {
      await _device.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      return;
    } on PlatformException {
      return;
    }
  }

  static ReaderBattery? _latestBattery;

  /// 最近一次收到的電量；新訂閱者先以它顯示，不必等下一次變化。
  static ReaderBattery? get latestBattery => _latestBattery;

  /// 所有訂閱者共用同一個原生訂閱；最後一個訂閱者取消時原生端停止監聽。
  static final Stream<ReaderBattery> battery = _battery
      .receiveBroadcastStream()
      .map((event) {
        final data = event as Map<Object?, Object?>;
        return _latestBattery = ReaderBattery(
          percent: data['percent']! as int,
          charging: data['charging']! as bool,
        );
      });
}
