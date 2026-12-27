import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';

const _android = 'http://schemas.android.com/apk/res/android';

String? _attr(XmlElement element, String name) =>
    element.getAttribute(name, namespaceUri: _android);

/// 會收到帶網址 intent（VIEW 加上 scheme）的 activity。
bool _opensLinks(XmlElement activity) => activity
    .findElements('intent-filter')
    .any(
      (filter) =>
          filter
              .findElements('action')
              .any((a) => _attr(a, 'name') == 'android.intent.action.VIEW') &&
          filter.findElements('data').any((d) => _attr(d, 'scheme') != null),
    );

/// 有這個動作與 MIME 的 intent-filter。
bool _hasFilter(XmlElement activity, String action, String mime) => activity
    .findElements('intent-filter')
    .any(
      (filter) =>
          filter
              .findElements('action')
              .any((a) => _attr(a, 'name') == action) &&
          filter.findElements('data').any((d) => _attr(d, 'mimeType') == mime),
    );

void main() {
  // 外部連結（legado://、yuedu://）由 app_links 接手。Flutter 預設也會把同一個
  // 網址當成路由 pushNamed，App 沒有這條路由也沒有 onUnknownRoute，App 開著時
  // 收到連結就丟出 Null check 錯誤。
  test('收外部連結的 activity 關掉 Flutter 的深層連結路由', () {
    final manifest = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    final activities = manifest
        .findAllElements('activity')
        .where(_opensLinks)
        .toList();
    expect(activities, isNotEmpty);

    for (final activity in activities) {
      final flag = activity
          .findElements('meta-data')
          .where((m) => _attr(m, 'name') == 'flutter_deeplinking_enabled')
          .map((m) => _attr(m, 'value'))
          .toList();
      expect(flag, ['false'], reason: _attr(activity, 'name'));
    }
  });

  test('檔案管理器與選字選單的入口都在主 activity 上', () {
    final manifest = XmlDocument.parse(
      File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
    );
    final main = manifest
        .findAllElements('activity')
        .firstWhere((a) => _attr(a, 'name') == '.MainActivity');

    for (final mime in [
      'text/plain',
      'application/epub+zip',
      'application/json',
    ]) {
      expect(
        _hasFilter(main, 'android.intent.action.VIEW', mime),
        isTrue,
        reason: '用夜讀開啟 $mime',
      );
    }
    expect(
      _hasFilter(main, 'android.intent.action.PROCESS_TEXT', 'text/plain'),
      isTrue,
      reason: '系統選字選單',
    );
    expect(
      main
          .findElements('intent-filter')
          .where(
            (filter) => filter
                .findElements('action')
                .any((a) => _attr(a, 'name') == 'android.intent.action.VIEW'),
          )
          .expand((filter) => filter.findElements('data'))
          .any(
            (data) =>
                _attr(data, 'scheme') == 'nightreader' &&
                _attr(data, 'host') == 'receive',
          ),
      isTrue,
      reason: 'PC 書庫傳書深鏈 nightreader://receive',
    );
    final filters = main.findElements('intent-filter').toList();
    expect(
      filters
          .expand((filter) => filter.findElements('data'))
          .any((data) => _attr(data, 'mimeType') == '*/*'),
      isFalse,
      reason: '不用 */* 讓夜讀出現在所有檔案',
    );
    expect(
      filters.any((filter) => _attr(filter, 'priority') != null),
      isFalse,
      reason: '不要搶預設的開啟方式',
    );
  });
}
