import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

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

  group('App 與正文都用別的字型', () {
    late Directory dir;
    late AppFont imported;
    late int reads;
    late Completer<void> gate;
    late List<String> registered;

    FontLibrary open() => FontLibrary(
      directoryLoader: () async => dir,
      register: (family, _) async => registered.add(family),
      readPhoneFont: (_) async {
        reads++;
        await gate.future;
        return {'key': 'a', 'path': font.path, 'index': 0};
      },
      fileOf: (font) => font == AppFont.system || font.isImported
          ? null
          : const AppFontFile(
              family: 'Downloaded',
              fileName: 'down.ttf',
              url: 'https://fonts.example/down.ttf',
              bytes: 1,
              sha256: '',
            ),
    );

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nr-phone-font');
      addTearDown(() => dir.delete(recursive: true));
      reads = 0;
      registered = [];
      gate = Completer()..complete();
      imported = (await open().importFont(font.path))!;
      await File('${dir.path}/down.ttf').writeAsBytes([1]);
      registered.clear();
    });

    test('開 App 不讀手機字型，回到前景也不讀', () async {
      final fonts = open()..setAppFont(imported);
      await fonts.start([imported, AppFont.wenkaiTc]);
      await fonts.recheckPhoneFont();
      expect(reads, 0);
      expect(registered, hasLength(2));
      expect(fonts.familyOf(AppFont.followApp), contains(imported.id));
      expect(fonts.familyOf(AppFont.wenkaiTc), 'Downloaded');
    });

    test('App 換成手機字型：讀好才換上，之後又選別的不會被蓋掉', () async {
      for (final changedAgain in [false, true]) {
        final fonts = open()..setAppFont(imported);
        await fonts.start([imported]);
        final before = fonts.familyOf(imported);
        gate = Completer();
        var changes = 0;
        fonts.setAppFont(AppFont.system);
        final ready = fonts.ensure(AppFont.system);
        fonts.changes.addListener(() => changes++);
        await pumpEventQueue();
        expect(fonts.familyOf(AppFont.system), before);
        expect(fonts.familyOf(AppFont.followApp), before);
        expect(changes, 0);
        if (changedAgain) fonts.setAppFont(imported);
        gate.complete();
        await ready;
        expect(changes, greaterThan(0));
        expect(
          fonts.familyOf(AppFont.followApp),
          changedAgain ? before : startsWith('NightReaderPhone-'),
        );
        expect(fonts.familyOf(AppFont.system), startsWith('NightReaderPhone-'));
      }
    });

    test('只有正文換成手機字型：讀好以前照正文原本的，不變成 App 的', () async {
      final fonts = open()..setAppFont(imported);
      await fonts.start([imported, AppFont.wenkaiTc]);
      expect(fonts.familyOf(AppFont.wenkaiTc), 'Downloaded');
      expect(fonts.familyOf(imported), contains(imported.id));
      gate = Completer();
      final ready = fonts.ensure(AppFont.system);
      expect(fonts.familyOf(AppFont.system), 'Downloaded');
      gate.complete();
      await ready;
      expect(fonts.familyOf(AppFont.system), startsWith('NightReaderPhone-'));
      expect(fonts.familyOf(AppFont.followApp), contains(imported.id));
    });

    test('選的字型遺失、損壞或還沒下載，開 App 時等手機字型頂替', () async {
      final file = Directory('${dir.path}/imported')
          .listSync()
          .whereType<File>()
          .single;
      final bytes = await file.readAsBytes();
      bytes[bytes.length ~/ 2] ^= 1;
      await file.writeAsBytes(bytes);
      for (final step in ['損壞', '遺失', '還沒下載']) {
        if (step == '遺失') await file.delete();
        final chosen = step == '還沒下載' ? AppFont.wenkaiTc : imported;
        if (step == '還沒下載') await File('${dir.path}/down.ttf').delete();
        final fonts = open()..setAppFont(chosen);
        await fonts.start([chosen]);
        expect(
          fonts.familyOf(AppFont.followApp),
          startsWith('NightReaderPhone-'),
          reason: step,
        );
      }
    });
  });

  test('大小與表格目錄都一樣、字寬不同的兩套，換了就是另一套', () async {
    final bytes = await font.readAsBytes();
    final data = ByteData.sublistView(bytes);
    final hmtx = [
      for (var at = 12; at < 12 + data.getUint16(4) * 16; at += 16)
        if (String.fromCharCodes(bytes, at, at + 4) == 'hmtx')
          data.getUint32(at + 8),
    ].single;
    // 對調兩個字的寬度，表格的檢查碼（各欄相加）不變。
    final (i, a) = (hmtx + 46 * 4, hmtx + 38 * 4);
    final other = Uint8List.fromList(bytes);
    ByteData.sublistView(other)
      ..setUint32(i, data.getUint32(a))
      ..setUint32(a, data.getUint32(i));
    expect(other, isNot(bytes));
    var active = {'key': 'a', 'bytes': bytes, 'index': 0};
    final fonts = FontLibrary(
      readPhoneFont: (_) async => active,
      register: (_, _) async {},
    );
    await fonts.refreshPhoneFont();
    final first = fonts.familyOf(AppFont.system);
    active = {'key': 'b', 'bytes': other, 'index': 0};
    await fonts.refreshPhoneFont();
    expect(fonts.familyOf(AppFont.system), isNot(first));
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
