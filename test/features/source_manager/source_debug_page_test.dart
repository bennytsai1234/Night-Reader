import 'package:flutter/gestures.dart';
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

  testWidgets('一口氣補很多行時先畫一般的字，補完換成可以選取的，畫面一點都沒動', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(
      300,
      note: '：取得內容 <div class="list"><a href="/book/1">夜雨聽書</a></div>，再往下找章節清單',
    );
    provider.finish();
    final selectable = find.byType(SelectableText);
    Finder last() => find.textContaining('第 299 行', findRichText: true);
    // 第一行一進來就畫，還沒開始趕。
    await tester.pump(const Duration(milliseconds: 8));
    var frames = 0;
    while (last().evaluate().isEmpty && frames++ < 90) {
      await tester.pump(const Duration(milliseconds: 8));
      if (frames > 3) expect(selectable, findsNothing);
    }
    expect(frames, lessThanOrEqualTo(62), reason: '補完的時間沒有變長');
    await tester.pump(const Duration(milliseconds: 8));
    // 還沒開始換，或才換了兩行。
    expect(selectable.evaluate().length, lessThanOrEqualTo(4));
    Map<String, Rect> lines() => {
      for (final element in find.byType(RichText).evaluate())
        if ((element.widget as RichText).text.toPlainText() case final text
            when text.contains('行：'))
          text: tester.getRect(find.byWidget(element.widget)),
    };
    final list = find.byType(ListView);
    final box = find
        .ancestor(of: list, matching: find.byType(RepaintBoundary))
        .first;
    final image = await tester.runAsync(
      () => captureImage(tester.element(box)),
    );
    final offset = position(tester).pixels;
    final before = lines();
    expect(before, isNotEmpty);
    await tester.pumpAndSettle();

    expect(lines(), isEmpty, reason: '全部換成可以選取的');
    expect(selectable, findsWidgets);
    expect(position(tester).pixels, offset);
    for (final MapEntry(:key, :value) in before.entries) {
      final line = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText && widget.textSpan!.toPlainText() == key,
      );
      expect(tester.getRect(line).topLeft, value.topLeft);
      expect(tester.getRect(line).height, value.height);
    }
    await expectLater(box, matchesReferenceImage(image!));
    image.dispose();
  });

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

  for (final ms in [8, 16, 33, 50, 120]) {
    testWidgets('一格 $ms 毫秒：補行途中畫面上每一格都沒有露空', (tester) async {
      final provider = await open(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      provider.write(300, note: '：往下找章節清單，換行的長度也要試到所以多寫幾個字');
      final blank = <double>[];
      for (var i = 0; i < 160; i++) {
        await tester.pump(Duration(milliseconds: ms));
        final list = find.byType(ListView);
        if (list.evaluate().isEmpty) continue;
        final view = tester.getRect(list).deflate(12);
        final lines = [
          for (final type in [RichText, EditableText])
            for (final element
                in find
                    .descendant(of: list, matching: find.byType(type))
                    .evaluate())
              tester.getRect(find.byWidget(element.widget)),
        ];
        // 還沒滿一個畫面時，下面本來就還沒有日誌。
        if (position(tester).maxScrollExtent == 0 || lines.isEmpty) continue;
        lines.sort((a, b) => a.top.compareTo(b.top));
        var end = view.top;
        var hole = 0.0;
        for (final line in lines) {
          if (line.top - end > 6) hole += line.top - end;
          if (line.bottom > end) end = line.bottom;
        }
        if (view.bottom - end > 6) hole += view.bottom - end;
        blank.add(hole);
      }
      expect(blank.length, greaterThan(100));
      expect(blank, everyElement(0));
      provider.finish();
      await tester.pumpAndSettle();
    });
  }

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

  /// 已經放上來的行數。
  int lines(WidgetTester tester) {
    final list = find.byType(ListView).evaluate();
    if (list.isEmpty) return 0;
    return (list.single.widget as ListView)
        .childrenDelegate
        .estimatedChildCount!;
  }

  Future<void> frames(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
  }

  testWidgets('一次進來 300 行：60 幀內全部放上來，接著就在最底', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(300);
    var count = 0;
    var most = 0;
    while (lines(tester) < 300 && count < 400) {
      final before = lines(tester);
      await frames(tester, 1);
      final added = lines(tester) - before;
      if (added > most) most = added;
      count++;
    }
    // 第一行在日誌一進來時就放，其餘的 60 幀內補完。
    expect(count, lessThanOrEqualTo(61));
    expect(most, 5);
    await frames(tester, 3);
    expect(position(tester).extentAfter, 0);
    provider.finish();
    await tester.pumpAndSettle();
  });

  for (final held in [1, 3, 10]) {
    testWidgets('補行補到一半按住 $held 幀再拖：照手指捲，放手後的慣性也不被拉走', (tester) async {
      final provider = await open(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      provider.write(300);
      await frames(tester, 30);
      final finger = await tester.startGesture(
        tester.getCenter(find.byType(ListView)),
      );
      final from = position(tester).pixels;
      await frames(tester, held);
      expect(position(tester).pixels, from, reason: '按著不動');
      expect(lines(tester), lessThan(300), reason: '按著時還在補');
      for (var i = 0; i < 8; i++) {
        await finger.moveBy(
          const Offset(0, 30),
          timeStamp: Duration(milliseconds: 8 * (held + i + 1)),
        );
        await frames(tester, 1);
      }
      // 開頭認出是在拖的那一段（[kTouchSlop]）不算。
      expect(from - position(tester).pixels, closeTo(240, kTouchSlop));
      await finger.up(timeStamp: Duration(milliseconds: 8 * (held + 9)));
      var last = position(tester).pixels;
      for (var i = 0; i < 200; i++) {
        await frames(tester, 1);
        expect(position(tester).pixels, lessThanOrEqualTo(last));
        last = position(tester).pixels;
      }
      expect(from - last, greaterThan(240 + 50), reason: '放手後滑一段');
      expect(lines(tester), 300);
      provider.finish();
      await tester.pumpAndSettle();
      expect(position(tester).pixels, last);
    });
  }

  testWidgets('補行補到一半按住：看得到的行先換成可以選取的，不等補完', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(300);
    await frames(tester, 20);
    final list = find.byType(ListView);
    expect(find.byType(SelectableText), findsNothing);
    final finger = await tester.startGesture(tester.getCenter(list));
    final box = tester.getRect(list);
    int shown(Finder rows) => rows
        .evaluate()
        .map((row) => tester.getRect(find.byWidget(row.widget)).center)
        .where(box.contains)
        .length;
    final plain = find.descendant(
      of: list,
      matching: find.byWidgetPredicate(
        (w) => w is Text && (w.textSpan?.toPlainText().contains('行') ?? false),
      ),
    );
    final count = shown(plain);
    expect(count, greaterThan(5));
    await frames(tester, count);
    expect(lines(tester), lessThan(300), reason: '還在補');
    expect(shown(plain), 0);
    expect(shown(find.byType(SelectableText)), greaterThanOrEqualTo(count - 1));
    await finger.up();
    provider.finish();
    await tester.pumpAndSettle();
  });

  testWidgets('補行補到一半長按一行：第一次就選到字，放開跳出選單', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(300);
    await frames(tester, 20);
    expect(find.byType(SelectableText), findsNothing);
    final box = tester.getRect(find.byType(ListView));
    final row = find
        .byWidgetPredicate(
          (w) =>
              w is Text && (w.textSpan?.toPlainText().contains('行') ?? false),
        )
        .evaluate()
        .map((row) => tester.getRect(find.byWidget(row.widget)))
        .firstWhere((row) => box.contains(row.topLeft));
    final finger = await tester.startGesture(
      row.centerLeft + const Offset(12, 0),
    );
    await frames(tester, 40);
    await tester.pump(const Duration(milliseconds: 500));
    final chosen = tester
        .stateList<EditableTextState>(find.byType(EditableText))
        .where((text) => !text.textEditingValue.selection.isCollapsed);
    expect(chosen, hasLength(1));
    // 選的是手指底下那一行，畫面沒有被帶走。
    final text = chosen.single.renderEditable;
    expect(
      (text.localToGlobal(Offset.zero) & text.size).contains(
        row.centerLeft + const Offset(12, 0),
      ),
      isTrue,
    );
    await finger.up();
    await frames(tester, 5);
    expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
    provider.finish();
    await tester.pumpAndSettle();
  });

  testWidgets('正在捲到最新一行時按住就停在那裡；點一下放手後接著到底', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(60);
    await run(tester);
    expect(position(tester).extentAfter, 0);
    provider.write(1);
    await frames(tester, 4);
    expect(position(tester).isScrollingNotifier.value, isTrue);
    final finger = await tester.startGesture(
      tester.getCenter(find.byType(ListView)),
    );
    final stopped = position(tester).pixels;
    expect(position(tester).extentAfter, greaterThan(0));
    await frames(tester, 40);
    expect(position(tester).pixels, stopped);
    await finger.up();
    await run(tester);
    expect(position(tester).extentAfter, 0);
    provider.finish();
    await tester.pumpAndSettle();
  });

  testWidgets('按住時日誌繼續進來：畫面不動，手指全部離開後補到最底', (tester) async {
    final provider = await open(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    provider.write(60);
    await run(tester);
    final center = tester.getCenter(find.byType(ListView));
    final first = await tester.startGesture(center);
    final second = await tester.startGesture(center + const Offset(60, 0));
    final stopped = position(tester).pixels;
    for (var i = 0; i < 20; i++) {
      provider.write(1);
      await frames(tester, 3);
      expect(position(tester).pixels, stopped, reason: '第 $i 行');
    }
    expect(lines(tester), 80);
    await first.up();
    await run(tester);
    expect(position(tester).pixels, stopped, reason: '還有一指按著');
    await second.cancel();
    await run(tester);
    expect(position(tester).extentAfter, 0);
    provider.finish();
    await tester.pumpAndSettle();
    expect(find.textContaining('第 79 行').hitTestable(), findsOneWidget);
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

  void write(int count, {String note = ''}) {
    for (var i = 0; i < count; i++) {
      _logs.add(DebugLog(1, '第 ${_logs.length} 行$note', DateTime(2026)));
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
