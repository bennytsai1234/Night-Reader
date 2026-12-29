import 'dart:io';
import 'dart:isolate';

import 'package:flutter/services.dart';

import '../diagnostics/app_log_service.dart';
import 'font_data.dart';

typedef ReadPhoneFont = Future<Map<Object?, Object?>?> Function(String? known);

/// Android 原生文字實際使用的字型。手機主題換字型後仍可能叫同一個名字，
/// 用內容區分排版快取。只從手機讀，不把系統字型另存到 App。
class PhoneFont {
  PhoneFont(this._register, {ReadPhoneFont? read}) : _read = read ?? _current;

  final Future<void> Function(String, Uint8List) _register;
  final ReadPhoneFont _read;
  static const _channel = MethodChannel('night_reader/phone_font');

  static Future<Map<Object?, Object?>?> _current(String? known) async {
    if (!Platform.isAndroid) return null;
    return _channel.invokeMapMethod<Object?, Object?>('current', known);
  }

  String? _key;
  String? _family;
  String? get family => _family;
  final _registered = <String>{};

  Future<void> refresh() async {
    try {
      final source = await _read(_key);
      if (source == null) {
        _key = null;
        _family = null;
        return;
      }
      final key = source['key'] as String;
      if (key == _key) return;
      final index = source['index'] as int;
      final data = switch (source['path']) {
        final String path => await FontData.read(
          File(path),
          index: index,
          ofPhone: true,
        ),
        _ => await _parse(source['bytes'] as Uint8List, index),
      };
      final name = 'NightReaderPhone-${data.digest}';
      if (!_registered.contains(name)) {
        await _register(name, data.bytes);
        _registered.add(name);
      }
      _key = key;
      _family = name;
    } on MissingPluginException {
      // 沒有手機字型介面的版本，沿用平台字型。
    } catch (error, stack) {
      _key = null;
      _family = null;
      AppLog.e('無法載入手機字型', error: error, stackTrace: stack);
    }
  }

  static Future<FontData> _parse(Uint8List bytes, int index) =>
      Isolate.run(() => FontData.parse(bytes, index: index, ofPhone: true));
}
