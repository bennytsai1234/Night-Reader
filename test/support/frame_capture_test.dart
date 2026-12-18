import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'frame_capture.dart';

void main() {
  testWidgets('即時分析逐格標記，跨批重畫相同像素也只傳一次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(3, 1);
    addTearDown(tester.view.reset);
    final dir = Directory.systemTemp.createTempSync('nr-stream-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/stream');
    final sink = (await tester.runAsync(() async => file.openWrite()))!;
    final capture = FrameCapture(
      dir,
      direct: true,
      pixels: sink,
      batchBytes: 24,
    );
    try {
      for (final color in [
        0xffff0000,
        0xffff0000,
        0xffff0000,
        0xfffe0000,
        0xffff0000,
        0xff000000,
        0xfe000000,
      ]) {
        await tester.pumpWidget(ColoredBox(color: Color(color)));
        await capture.capture(tester);
      }
      await capture.flush(tester);
      expect(capture.frames, 7);
    } finally {
      capture.close();
      await tester.runAsync(() async {
        await sink.close();
      });
    }
    List<int> frame(int red, [int alpha = 255]) => [
      1,
      for (var i = 0; i < 3; i++) ...[red, 0, 0, alpha],
    ];
    expect(file.readAsBytesSync(), [
      ...'RGBA1 3 1\n'.codeUnits,
      ...frame(255),
      0,
      0,
      ...frame(254),
      ...frame(255),
      ...frame(0),
      ...frame(0, 254),
    ]);
    expect(dir.listSync(), hasLength(1));
  });

  for (final unchanged in [false, true]) {
    testWidgets('等面積轉向也不能接在原來的錄影（沿用 $unchanged）', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final tmp = Platform.isLinux
          ? Directory('/var/tmp')
          : Directory.systemTemp;
      final dir = tmp.createTempSync('nr-rotate-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final capture = FrameCapture(dir, direct: unchanged);
      addTearDown(capture.close);
      tester.view.physicalSize = const Size(3, 2);
      await tester.pumpWidget(const ColoredBox(color: Color(0xffff0000)));
      await capture.capture(tester);
      await capture.flush(tester);
      tester.view.physicalSize = const Size(2, 3);
      await tester.pump();
      await expectLater(
        capture.capture(tester, unchanged: unchanged),
        throwsStateError,
      );
      expect(capture.frames, 1);
    });
  }

  testWidgets('逐格錄影分批寫入，跨批的靜止畫面沿用上一格', (tester) async {
    final tmp = Platform.isLinux ? Directory('/var/tmp') : Directory.systemTemp;
    final dir = tmp.createTempSync('nr-capture-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(3, 2);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const bytes = 3 * 2 * 4;
    final file = File('${dir.path}/frames.rgba');
    final capture = FrameCapture(dir, direct: true, batchBytes: 16 * bytes);
    try {
      await tester.pumpWidget(const ColoredBox(color: Color(0xffff0000)));
      for (var i = 0; i < 16; i++) {
        await capture.capture(tester, unchanged: i != 0);
      }
      expect(file.lengthSync(), 16 * bytes);
      await capture.capture(tester, unchanged: true);
      await tester.pumpWidget(const ColoredBox(color: Color(0xff0000ff)));
      await capture.capture(tester);
      await capture.flush(tester);
    } finally {
      capture.close();
    }
    expect(file.lengthSync(), 18 * bytes);
    final reader = file.openSync();
    addTearDown(reader.closeSync);
    for (var i = 0; i < 18; i++) {
      reader.setPositionSync(i * bytes);
      expect(reader.readSync(4), i == 17 ? [0, 0, 255, 255] : [255, 0, 0, 255]);
    }
  });
}
