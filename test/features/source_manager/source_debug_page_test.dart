import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/source_debug_service.dart';
import 'package:night_reader/features/source_manager/source_debug_page.dart';
import 'package:night_reader/features/source_manager/source_debug_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/opener.dart';
import '../../test_helper.dart';

/// 除錯頁：換頁播完才開始跑，日誌一口氣進來時一格補一行（ADR 0018、0037）。
void main() {
  setupTestDI();

  Future<_FakeDebug> open(WidgetTester tester) async {
    final provider = _FakeDebug();
    await pumpOpener(
      tester,
      (context) => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SourceDebugPage(
            source: provider.source,
            debugKey: provider.key,
            provider: provider,
          ),
        ),
      ),
      label: '除錯',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('除錯'));
    await tester.pump();
    return provider;
  }

  testWidgets('換頁播完才開始除錯，播放中寫著準備除錯', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(milliseconds: 100));
    expect(provider.starts, 0);
    expect(find.text('準備除錯…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    expect(provider.starts, 1);
    provider.finish();
    await tester.pumpAndSettle();
    expect(find.text('沒有除錯日誌'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('一口氣進來的日誌一格最多多一行，最後一行不漏，停在底部', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    provider.write(30);
    var built = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is SelectableText) built++;
    };
    final perFrame = <int>[];
    try {
      do {
        built = 0;
        await tester.pump(const Duration(milliseconds: 8));
        perFrame.add(built);
      } while (perFrame.length < 30);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(perFrame.where((n) => n > 0), isNotEmpty);
    expect(perFrame, everyElement(lessThanOrEqualTo(1)));

    provider.finish();
    await tester.pumpAndSettle();
    expect(find.textContaining('第 29 行').hitTestable(), findsOneWidget);
  });

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  testWidgets('一次進來 300 行：每一格都停在最底，最後停在最後一行', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(300);
    for (var i = 0; i < 90; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      if (find.byType(ListView).evaluate().isEmpty) continue;
      // 剛補上的那幾行下一格才跟到。
      expect(position(tester).extentAfter, lessThan(200), reason: '第 $i 格');
    }
    provider.finish();
    await tester.pumpAndSettle();
    expect(position(tester).extentAfter, 0);
    expect(find.textContaining('第 299 行').hitTestable(), findsOneWidget);
  });

  /// 還在除錯時進度線一直在動，不能等停下。
  Future<void> run(WidgetTester tester) async {
    for (var i = 0; i < 120; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  testWidgets('補行補到一半往上捲就停止跟隨，捲回底部又接著跟', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(300);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    final finger = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    for (var i = 0; i < 10; i++) {
      await finger.moveBy(const Offset(0, 30));
      await tester.pump(const Duration(milliseconds: 8));
    }
    await finger.up();
    await run(tester);
    expect(position(tester).extentAfter, greaterThan(200));
    final held = position(tester).pixels;
    provider.write(5);
    await run(tester);
    expect(position(tester).pixels, held, reason: '看著前面的不打斷');

    await tester.drag(find.byType(ListView), const Offset(0, -9000));
    await run(tester);
    provider.write(5);
    await run(tester);
    expect(position(tester).extentAfter, 0);
    provider.finish();
    await tester.pumpAndSettle();
    expect(find.textContaining('第 309 行').hitTestable(), findsOneWidget);
  });

  testWidgets('往上捲著看時不拉回底部；重新除錯只留新的', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(80);
    provider.finish();
    await tester.pumpAndSettle();

    await tester.drag(find.byType(ListView), const Offset(0, 5000));
    await tester.pumpAndSettle();
    expect(find.textContaining('第 0 行').hitTestable(), findsOneWidget);
    provider.write(5);
    await tester.pumpAndSettle();
    expect(find.textContaining('第 0 行').hitTestable(), findsOneWidget);

    provider.restart();
    await tester.pump();
    expect(find.text('準備除錯…'), findsOneWidget);
    provider.write(1);
    provider.finish();
    await tester.pumpAndSettle();
    expect(find.textContaining('行'), findsOneWidget);
  });
}

class _FakeDebug extends SourceDebugProvider {
  _FakeDebug()
    : super(
        BookSource(bookSourceUrl: 'https://debug.test', bookSourceName: '夜雨聽書'),
        '星羅',
      );

  int starts = 0;
  List<DebugLog> _logs = [];
  bool _finished = false;

  @override
  List<DebugLog> get logs => List.unmodifiable(_logs);

  @override
  bool get hasLogs => _logs.isNotEmpty;

  @override
  bool get isFinished => _finished;

  @override
  bool get isRunning => !_finished;

  @override
  Future<void> startDebug() async => starts++;

  void write(int count) {
    for (var i = 0; i < count; i++) {
      _logs.add(DebugLog(1, '第 ${_logs.length} 行', DateTime(2026)));
      notifyListeners();
    }
  }

  void finish() {
    _finished = true;
    notifyListeners();
  }

  void restart() {
    _logs = [];
    _finished = false;
    notifyListeners();
  }
}
