import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'frame_capture.dart';

void main() {
  testWidgets('逐格錄影分批寫入，跨批的靜止畫面沿用上一格', (tester) async {
    final tmp = Platform.isLinux ? Directory('/var/tmp') : Directory.systemTemp;
    final dir = tmp.createTempSync('nr-capture-test-');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(1024, 1024);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const bytes = 1024 * 1024 * 4;
    final file = File('${dir.path}/frames.rgba');
    final capture = FrameCapture(dir, direct: true);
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
