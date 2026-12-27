import 'package:flutter/services.dart';

/// 目前網路是否不計流量（例如 Wi-Fi）。沒有網路、計流量或查詢失敗時一律回
/// false，讓只走 Wi-Fi 的背景工作寧可略過，也不偷用行動數據。
class NetworkAvailability {
  NetworkAvailability._();

  static const MethodChannel _channel = MethodChannel(
    'night_reader/app_installer',
  );

  static Future<bool> isUnmetered() async {
    try {
      final metered = await _channel.invokeMethod<bool>(
        'isActiveNetworkMetered',
      );
      return metered == false;
    } catch (_) {
      return false;
    }
  }
}
