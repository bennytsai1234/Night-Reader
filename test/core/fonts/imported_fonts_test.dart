import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_data.dart';
import 'package:night_reader/core/fonts/font_library.dart';

// 用同一份測試字型排兩個目錄，表格位置從集合開頭算起。
Uint8List _collection(Uint8List sample) {
  final bytes = Uint8List(20 + 2 * sample.length);
  final data = ByteData.sublistView(bytes)
    ..setUint32(0, 0x74746366)
    ..setUint32(4, 0x00010000)
    ..setUint32(8, 2);
  for (var i = 0; i < 2; i++) {
    final start = 20 + i * sample.length;
    data.setUint32(12 + i * 4, start);
    bytes.setAll(start, sample);
    for (var j = 0; j < data.getUint16(start + 4); j++) {
      final offset = start + 12 + 16 * j + 8;
      data.setUint32(offset, start + data.getUint32(offset));
    }
  }
  return bytes;
}

void main() {
  final sample = File('test/fixtures/fonts/mixed_width_test.ttf');
  late Directory dir;
  late File picked;
  late List<String> registered;
  FontLibrary open() => FontLibrary(
    directoryLoader: () async => dir,
    register: (family, bytes) async {
      expect(bytes, await sample.readAsBytes());
      registered.add(family);
    },
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nr-import-font');
    picked = await sample.copy('${dir.path}/霧港.TTF');
    registered = [];
    addTearDown(() => dir.delete(recursive: true));
  });

  test('匯入後能離線重開，不依賴選檔器的暫存檔或檔名', () async {
    final fonts = open();
    await fonts.start([]);
    final selected = (await fonts.importFont(picked.path))!;
    expect(selected.id, isNot(contains('霧港')));
    expect(fonts.nameOf(selected), '霧港');
    expect(fonts.familyOf(selected), isNotNull);
    final another = await sample.copy('${dir.path}/另一個名字.ttf');
    expect(await fonts.importFont(another.path), selected);
    expect(fonts.imported, [selected]);
    expect(registered, hasLength(1));
    await picked.delete();
    await another.delete();

    final reopened = open();
    final stored = AppFont.fromStorage(selected.id);
    await reopened.start([stored]);
    expect(reopened.familyOf(stored), fonts.familyOf(selected));
    expect(reopened.nameOf(stored), '霧港');
    expect(registered, hasLength(2));
  });

  test('舊版匯入的思源黑體和新增的下載選項可區分，原選擇仍能離線使用', () async {
    final selected = (await open().importFont(picked.path))!;
    final folder = Directory('${dir.path}/imported');
    final original = await folder.list().first;
    final saved = await original.rename('${folder.path}/${selected.id}_思源黑體');

    final reopened = open();
    await reopened.start([selected]);
    expect(reopened.nameOf(selected), '思源黑體 (2)');
    expect(reopened.nameOf(AppFont.notoSansTc), '思源黑體');
    expect(reopened.familyOf(selected), isNotNull);
    expect(await saved.exists(), isTrue);

    final other = File('assets/fonts/NightReaderPunct-Regular.ttf');
    final otherFont = AppFont.imported((await FontData.read(other)).digest);
    await other.copy('${folder.path}/${otherFont.id}_思源黑體 (2)');
    final both = open();
    await both.start([selected]);
    expect(both.nameOf(otherFont), '思源黑體 (2)');
    expect(both.nameOf(selected), '思源黑體 (3)');
    await both.removeImported(selected);
    expect(await saved.exists(), isFalse);
    expect(both.imported, [otherFont]);
  });

  test('壞檔不會套用或混進清單，已選字型不受影響', () async {
    final fonts = open();
    final good = (await fonts.importFont(picked.path))!;
    fonts.setAppFont(good);
    final previous = fonts.familyOf(AppFont.followApp);
    await picked.writeAsBytes([0, 1, 0, 0, 0, 5, 0]);
    await expectLater(fonts.importFont(picked.path), throwsFormatException);
    expect(fonts.imported, [good]);
    expect(fonts.familyOf(AppFont.followApp), previous);
    expect(registered, hasLength(1));
  });

  test('移除後同一套再匯入，檔案恢復且不用重複註冊', () async {
    final fonts = open();
    final first = (await fonts.importFont(picked.path))!;
    await fonts.removeImported(first);
    expect(fonts.familyOf(first), isNull);
    expect(fonts.imported, isEmpty);
    expect(await fonts.importFont(picked.path), first);
    expect(registered, hasLength(1));
    expect(fonts.familyOf(first), registered.single);
    final reopened = open();
    await reopened.start([first]);
    expect(reopened.familyOf(first), fonts.familyOf(first));
  });

  test('字型集合取消不匯入，選第二套後重開仍是第二套', () async {
    final original = await sample.readAsBytes();
    await picked.writeAsBytes(_collection(original));
    final storedOffsets = <int>[];
    FontLibrary fromCollection() => FontLibrary(
      directoryLoader: () async => dir,
      register: (_, bytes) async =>
          storedOffsets.add(ByteData.sublistView(bytes).getUint32(12)),
    );
    final fonts = fromCollection();
    expect(
      await fonts.importFont(picked.path, chooseFace: (_) async => null),
      isNull,
    );
    expect(fonts.imported, isEmpty);
    final chosen = (await fonts.importFont(
      picked.path,
      chooseFace: (faces) async {
        expect(faces, hasLength(2));
        return 1;
      },
    ))!;
    await fromCollection().start([chosen]);
    expect(storedOffsets, [20 + original.length, 20 + original.length]);
  });

  test('同名不同內容可區分，重複選同一套不重排', () async {
    final fonts = FontLibrary(
      directoryLoader: () async => dir,
      register: (_, _) async {},
    );
    var changes = 0;
    fonts.changes.addListener(() => changes++);
    final first = (await fonts.importFont(picked.path))!;
    await fonts.importFont(picked.path);
    expect(changes, 1);
    await File('assets/fonts/NightReaderPunct-Regular.ttf').copy(picked.path);
    final second = (await fonts.importFont(picked.path))!;
    expect(first, isNot(second));
    expect(fonts.nameOf(second), isNot(fonts.nameOf(first)));
    expect(fonts.imported, hasLength(2));
  });

  test('匯入清單暫時讀不到，仍能開啟並稍後重試', () async {
    var offline = true;
    final fonts = FontLibrary(
      directoryLoader: () async {
        if (offline) throw const FileSystemException('暫時無法讀取');
        return dir;
      },
      register: (_, _) async {},
    );
    await fonts.start([AppFont.system]);
    offline = false;
    expect(await fonts.importFont(picked.path), isNotNull);
  });

  test('過大、損毀的檔案在註冊前擋下，註冊失敗清掉暫存', () async {
    final fonts = open();
    final input = await picked.open(mode: FileMode.write);
    await input.truncate(FontData.maxBytes + 1);
    await input.close();
    await expectLater(fonts.importFont(picked.path), throwsFormatException);
    final bytes = await sample.readAsBytes();
    ByteData.sublistView(bytes).setUint32(20, 0xffffffff);
    await picked.writeAsBytes(bytes);
    await expectLater(fonts.importFont(picked.path), throwsFormatException);
    expect(registered, isEmpty);
    final rejecting = FontLibrary(
      directoryLoader: () async => dir,
      register: (_, _) async => throw StateError('載入失敗'),
    );
    await expectLater(rejecting.importFont(sample.path), throwsStateError);
    expect(rejecting.imported, isEmpty);
    expect(dir.listSync(recursive: true).whereType<File>().map((f) => f.path), [
      picked.path,
    ]);
  });

  test('同步過來的字型缺檔或已損壞，先用手機字型；重新匯入原檔即可復原', () async {
    final original = open();
    final selected = (await original.importFont(picked.path))!;
    final local = Directory('${dir.path}/imported')
        .listSync()
        .whereType<File>()
        .single;
    await File('assets/fonts/NightReaderPunct-Regular.ttf').copy(local.path);
    for (final missing in [false, true]) {
      if (missing) await local.delete();
      final fonts = FontLibrary(
        directoryLoader: () async => dir,
        readPhoneFont: (_) async => {
          'key': 'kai',
          'path': sample.path,
          'index': 0,
        },
        register: (_, _) async {},
      )..setAppFont(selected);
      await fonts.start([selected, AppFont.followApp]);
      expect(fonts.status(selected).value, isA<FontFailed>());
      final phone = fonts.familyOf(AppFont.system);
      expect(phone, isNotNull);
      expect(fonts.familyOf(AppFont.followApp), phone);
      expect(await fonts.importFont(picked.path), selected);
      expect(fonts.status(selected).value, isA<FontReady>());
      expect(fonts.familyOf(AppFont.followApp), isNot(phone));
    }
  });
}
