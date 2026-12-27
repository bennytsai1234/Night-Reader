import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/core/fonts/phone_font.dart';

void main() {
  final font = File('test/fixtures/fonts/mixed_width_test.ttf');

  test('換手機字型、恢復預設，跟隨 App 的正文一起變；同一套不重載', () async {
    Map<Object?, Object?>? active;
    final registered = <String>[];
    final fonts = FontLibrary(
      readPhoneFont: (known) async =>
          known != null && active?['key'] == known ? {'key': known} : active,
      register: (family, bytes) async {
        expect(bytes, await font.readAsBytes());
        registered.add(family);
      },
    );
    await fonts.refreshPhoneFont();
    expect(fonts.familyOf(AppFont.system), isNull);
    active = {'key': 'a', 'path': font.path, 'index': 0};
    await fonts.refreshPhoneFont();
    final first = fonts.familyOf(AppFont.system);
    expect(first, isNotNull);
    expect(fonts.familyOf(AppFont.followApp), first);
    await fonts.refreshPhoneFont();
    expect(registered, [first]);
    active = null;
    await fonts.refreshPhoneFont();
    expect(fonts.familyOf(AppFont.followApp), isNull);
    active = {'key': 'b', 'bytes': await font.readAsBytes(), 'index': 0};
    await fonts.refreshPhoneFont();
    expect(fonts.familyOf(AppFont.system), first);
    expect(registered, [first]);
  });

  test('正在讀取時手機又換字型，只留下最後一次的結果', () async {
    final started = Completer<void>();
    final first = Completer<Map<Object?, Object?>?>();
    final fonts = FontLibrary(
      readPhoneFont: (_) async {
        if (started.isCompleted) return null;
        started.complete();
        return first.future;
      },
      register: (_, _) async {},
    );
    final pending = fonts.refreshPhoneFont();
    await started.future;
    final latest = fonts.refreshPhoneFont();
    first.complete({'key': 'a', 'path': font.path, 'index': 0});
    await Future.wait([pending, latest]);
    expect(fonts.familyOf(AppFont.system), isNull);
  });

  test('手機未提供可用的字型資料，仍有平台字型', () async {
    final phone = PhoneFont(
      (_, _) async => fail('不該載入'),
      read: (_) async => {'key': 'invalid', 'index': 2, 'path': font.path},
    );
    await phone.refresh();
    expect(phone.family, isNull);
  });
}
