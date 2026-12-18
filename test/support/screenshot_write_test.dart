import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'picture_bytes.dart';
import 'screenshot.dart';

class _Image extends Fake implements ui.Image {
  _Image(this.data);
  final ByteData? data;
  int releases = 0;

  @override
  Future<ByteData?> toByteData({
    ui.ImageByteFormat format = ui.ImageByteFormat.rawRgba,
  }) async {
    if (data == null) throw StateError('編碼失敗');
    return data;
  }

  @override
  void dispose() {
    releases++;
  }
}

void main() {
  test('只取有效切片，編碼成功或失敗均釋放一次', () async {
    final image = _Image(
      ByteData.sublistView(Uint8List.fromList([7, 1, 2, 8]), 1, 3),
    );
    expect(await imageBytesAndDispose(image, format: ui.ImageByteFormat.png), [
      1,
      2,
    ]);
    expect(image.releases, 1);
    final broken = _Image(null);
    await expectLater(
      imageBytesAndDispose(broken, format: ui.ImageByteFormat.png),
      throwsStateError,
    );
    expect(broken.releases, 1);
  });

  testWidgets('寫入失敗不能回傳沒有寫出的截圖路徑', (tester) async {
    final dir = Directory.systemTemp.createTempSync('nr-shot-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final occupied = File('${dir.path}/occupied')..createSync();
    await tester.pumpWidget(const ColoredBox(color: Color(0xff336699)));
    Object? error;
    File? result;
    try {
      result = await saveScreenshot(
        tester,
        'shot',
        dir: Directory(occupied.path),
      );
    } catch (e) {
      error = e;
    }
    expect(tester.takeException(), isA<FileSystemException>());
    expect(result, isNull);
    expect(error, isA<StateError>());
  });

  testWidgets('截圖保留整張 PNG 和原色', (tester) async {
    final dir = Directory.systemTemp.createTempSync('nr-shot-');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(3, 2);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ColoredBox(color: Color(0xff336699)));
    final file = await saveScreenshot(tester, 'shot', dir: dir);
    final data = file.readAsBytesSync();
    expect(data.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final pixels = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(data);
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          expect(image.width, 3);
          expect(image.height, 2);
          return Uint8List.sublistView((await image.toByteData())!);
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    });
    expect(pixels, [
      for (var i = 0; i < 6; i++) ...[51, 102, 153, 255],
    ]);
  });
}
