// 解碼好的插圖留到最後一個閱讀器真的拆掉：兩個閱讀頁疊著、返回動畫途中、
// 換書與跳章都還在用。

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui show Image;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/illustration/illustration_images.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';

import '../../support/picture_bytes.dart';
import '../../support/reader_interaction.dart';

void main() {
  final images = IllustrationImages.instance;
  late String path;

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('illustration_readers');
    addTearDown(() => dir.deleteSync(recursive: true));
    path = '${dir.path}/a.png';
  });

  Future<ui.Image> decode(WidgetTester tester) async =>
      (await tester.runAsync(() async {
        await File(path).writeAsBytes(await solidPng(120, 180));
        return images.load(path, 120);
      }))!;

  ReaderRuntime makeRuntime() {
    final runtime = makeReaderRuntime();
    addTearDown(() => disposeReaderRuntime(runtime));
    return runtime;
  }

  Widget readerOf(ReaderRuntime runtime) => ReaderTextView(
    runtime: runtime,
    backgroundColor: Colors.white,
    textColor: Colors.black,
    style: readerTestStyle,
    enableDiskCache: false,
    preprocessor: const TextPreprocessor(useIsolate: false),
  );

  Future<void> frames(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('疊著的兩頁關掉一頁、換書、跳章都留著，最後一頁拆掉才放掉', (tester) async {
    useFixedLayoutCost(2);
    final navigator = GlobalKey<NavigatorState>();
    final first = makeRuntime();
    final second = makeRuntime();
    final other = makeRuntime();
    Widget app(ReaderRuntime runtime) =>
        MaterialApp(navigatorKey: navigator, home: readerOf(runtime));

    await tester.pumpWidget(app(first));
    unawaited(first.openBook());
    await frames(tester, 88);
    final image = await decode(tester);
    void expectKept(String reason) {
      expect(images.peek(path, 120), same(image), reason: reason);
      expect(image.debugDisposed, isFalse, reason: reason);
    }

    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => readerOf(second)),
      ),
    );
    await frames(tester, 30);
    unawaited(second.openBook());
    await frames(tester, 88);
    expect(find.byType(ReaderTextView, skipOffstage: false), findsNWidgets(2));
    navigator.currentState!.pop();
    await frames(tester, 3);
    expectKept('上面那頁返回途中');
    await frames(tester, 40);
    expect(find.byType(ReaderTextView, skipOffstage: false), findsOneWidget);
    expectKept('只剩下面那頁');

    await tester.pumpWidget(app(other));
    unawaited(other.openBook());
    await frames(tester, 88);
    expectKept('同一頁換書');
    unawaited(other.jumpToChapter(2));
    await frames(tester, 90);
    expectKept('跳章');

    await tester.pumpWidget(const SizedBox.shrink());
    expect(images.peek(path, 120), isNull);
    expect(image.debugDisposed, isTrue);
  });

  testWidgets('最後一頁返回途中還畫得出圖，動畫播完才放掉', (tester) async {
    useFixedLayoutCost(2);
    final navigator = GlobalKey<NavigatorState>();
    final runtime = makeRuntime();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const SizedBox.shrink()),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => readerOf(runtime)),
      ),
    );
    await frames(tester, 30);
    unawaited(runtime.openBook());
    await frames(tester, 88);
    final image = await decode(tester);
    navigator.currentState!.pop();
    await frames(tester, 3);
    expect(images.peek(path, 120), same(image));
    await frames(tester, 40);
    expect(images.peek(path, 120), isNull);
    expect(image.debugDisposed, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
