import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/diagnostics/crash_handler.dart';
import 'package:night_reader/features/about/crash_log_page.dart';
import 'package:night_reader/features/about/log_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/crash_logs.dart';
import '../../support/clipboard.dart';

/// 畫面上排過版的每一段字有幾個字。
List<int> _laidOutTextLengths(WidgetTester tester) => [
  for (final element in find.byType(RichText).evaluate())
    (element.renderObject! as RenderParagraph).text.toPlainText().length,
  for (final element in find.byType(EditableText).evaluate())
    (element.widget as EditableText).controller.text.length,
];

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('crash_log_page');
    CrashHandler.logDirectoryForTesting = () async => directory;
  });

  tearDown(() async {
    CrashHandler.resetLogDirectoryForTesting();
    await directory.delete(recursive: true);
  });

  Future<void> openPage(
    WidgetTester tester, {
    Future<void> Function(String text)? writeClipboard,
    Future<void> Function(String path)? shareFile,
  }) async {
    // 頁面一掛上就開始讀檔：在真實時間裡掛上，讀檔才跑得完。
    await tester.runAsync(
      () => tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: CrashLogPage(
            writeClipboard: writeClipboard,
            shareFile: shareFile,
          ),
        ),
      ),
    );
    for (var i = 0; i < 200; i++) {
      if (find.byType(LogTextView).evaluate().isNotEmpty) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    // 內容先在底下備好才淡入，播完舊的轉圈才收掉。
    for (var i = 0; i < 8; i++) {
      await tester.pump(AppMotion.fade);
    }
    expect(find.byType(CircularProgressIndicator), findsNothing);
  }

  testWidgets('a full folder of crash logs is laid out a little at a time, '
      'and copying still takes every log', (tester) async {
    await tester.runAsync(() => seedFullCrashLogs(directory));
    String? copied;
    await openPage(tester, writeClipboard: (text) async => copied = text);

    // 最新的一份在最上面。
    expect(find.textContaining('錯誤 #49'), findsOneWidget);
    // 一次排版的字有上限：50 份約 100 萬字放在同一段字裡，排一次要好幾秒。
    final lengths = _laidOutTextLengths(tester);
    expect(lengths, isNotEmpty);
    expect(lengths.reduce((a, b) => a > b ? a : b), lessThanOrEqualTo(2000));

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('複製日誌'));
    await tester.pump();
    expect(copied!.length, greaterThanOrEqualTo(fullCrashLogsMinChars));
    expect(copied, contains('錯誤 #49'));
    expect(copied, contains('錯誤 #0\n'));
    expect(
      copied!.indexOf('錯誤 #49'),
      lessThan(copied!.indexOf('錯誤 #0\n')),
      reason: '從新到舊',
    );
  });

  testWidgets('sharing writes every log into one text file', (tester) async {
    await tester.runAsync(() => seedFullCrashLogs(directory, count: 3));
    String? shared;
    await openPage(
      tester,
      shareFile: (path) async => shared = File(path).readAsStringSync(),
    );

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享日誌檔'));
    for (var i = 0; i < 100 && shared == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(shared, isNotNull);
    expect(shared, contains('錯誤 #2'));
    expect(shared, contains('錯誤 #0\n'));
    expect(
      shared,
      (await tester.runAsync(CrashHandler.readLogs))!.join(),
      reason: '和頁面上的整份一樣',
    );
  });

  for (final fails in [false, true]) {
    testWidgets('leaving during export suppresses sharing (failure=$fails)', (
      tester,
    ) async {
      final written = Completer<String>();
      String? writing;
      var shared = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: LogPage(
            title: '崩潰日誌',
            emptyTitle: '目前沒有崩潰日誌',
            fileName: 'crash',
            readLogs: () async => ['錯誤'],
            clearLogs: () async {},
            writeExport: (name, text) {
              writing = text;
              return written.future;
            },
            shareFile: (_) async => shared++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('分享日誌檔'));
      await tester.pumpAndSettle();
      expect(writing, '錯誤');
      await tester.pumpWidget(const SizedBox.shrink());
      if (fails) {
        written.completeError(const FileSystemException('write failed'));
      } else {
        written.complete('crash.txt');
      }
      await tester.pump();
      expect(shared, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('copying a selection across pieces keeps their line breaks', (
    tester,
  ) async {
    final clipboard = useClipboard(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const Scaffold(
          body: LogTextView(chunks: ['alpha\n', '\nbeta\n', 'gamma']),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 片尾的換行不畫成多出來的一行。
    expect(find.byType(RichText), findsNWidgets(3));
    expect(
      tester.getSize(find.text('alpha')).height,
      tester.getSize(find.text('gamma')).height,
    );

    await tester.tap(find.text('alpha'));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.control);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.control);
    await tester.pump();
    expect(clipboard.text, 'alpha\n\nbeta\ngamma');
  });

  testWidgets('logs already in hand still wait for the page to finish '
      'sliding in', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const Scaffold(),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              CrashLogPage(readLogs: () => SynchronousFuture(const ['現成的日誌'])),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('現成的日誌'), findsNothing, reason: '換頁還在播');
    await tester.pumpAndSettle();
    expect(find.text('現成的日誌'), findsOneWidget);
  });

  for (final ms in [8, 16, 33, 50, 120]) {
    testWidgets('一格 $ms 毫秒：讀好的日誌分幾格排字，露出來時整個畫面都有字', (tester) async {
      // 一個畫面要好幾段才蓋得滿。
      tester.view
        ..physicalSize = const Size(1000, 2400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final text = [
        for (var i = 0; i < 400; i++) '2026-12-01 21:00:$i 書源回應逾時，稍後再試 #$i\n',
      ].join();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: CrashLogPage(
            readLogs: () async => CrashHandler.logChunks(text),
          ),
        ),
      );
      final perFrame = <int>[];
      final blank = <double>[];
      var seen = <Element>{};
      for (var spent = 0; spent < 600; spent += ms) {
        await tester.pump(Duration(milliseconds: ms));
        final view = find.byType(LogTextView);
        if (view.evaluate().isEmpty) continue;
        final texts = find
            .descendant(of: view, matching: find.byType(RichText))
            .evaluate()
            .toSet();
        perFrame.add(
          texts
              .difference(seen)
              .map((e) => (e.widget as RichText).text.toPlainText().length)
              .fold(0, (a, b) => a + b),
        );
        seen = texts;
        final shown = tester
            .widget<FadeTransition>(
              find
                  .ancestor(of: view, matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
        if (shown == 0) continue;
        // 露出來的這一格，畫面裡有幾點高沒有字。
        final filled = [
          for (final element in texts)
            if (element.renderObject! case final RenderBox box)
              box.localToGlobal(Offset.zero) & box.size,
        ].map((r) => r.intersect(const Rect.fromLTRB(0, 0, 1000, 2400)).height);
        final top = seen
            .map((e) => (e.renderObject! as RenderBox))
            .map((box) => box.localToGlobal(Offset.zero).dy)
            .reduce((a, b) => a < b ? a : b);
        blank.add(
          2400 - top - filled.where((h) => h > 0).fold(0, (a, b) => a + b),
        );
      }
      expect(blank, isNotEmpty);
      expect(blank, everyElement(closeTo(0, 0.5)), reason: '露出但沒有字的高度');
      // 一格一段（約 800 字）；手機忙到超過上限時，剩下的一次補完。
      if (ms == 8) {
        expect(
          perFrame,
          everyElement(lessThanOrEqualTo(CrashHandler.displayChunkChars)),
        );
      }
      expect(seen.length, greaterThan(3));
    });
  }
}
