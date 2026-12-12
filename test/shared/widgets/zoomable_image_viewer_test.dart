// 全螢幕大圖（插圖、封面共用）：點一下、往下拖都關掉，放大時拖是移動圖。

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/zoomable_image_viewer.dart';

final _pixel = MemoryImage(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA'
    '60e6kgAAAABJRU5ErkJggg==',
  ),
);

Future<void> open(WidgetTester tester, {bool showBackButton = false}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            ZoomableImageViewer.route(_pixel, showBackButton: showBackButton),
          ),
          child: const Text('開'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('開'));
  await tester.pumpAndSettle();
  expect(find.byType(ZoomableImageViewer), findsOneWidget);
}

void main() {
  testWidgets('a tap closes it', (tester) async {
    await open(tester);
    await tester.tapAt(const Offset(400, 300));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageViewer), findsNothing);
  });

  testWidgets('dragging down past a bit closes it, a short drag springs back', (
    tester,
  ) async {
    await open(tester);
    await tester.dragFrom(const Offset(400, 200), const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageViewer), findsOneWidget, reason: '拖得不夠遠');

    await tester.dragFrom(const Offset(400, 200), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(find.byType(ZoomableImageViewer), findsNothing);
  });

  testWidgets('the back button is only there when asked for', (tester) async {
    await open(tester);
    expect(find.byType(GlassNavHeader), findsNothing);
    await tester.tapAt(const Offset(400, 300));
    await tester.pumpAndSettle();

    await open(tester, showBackButton: true);
    expect(find.byType(GlassNavHeader), findsOneWidget);
  });
}
