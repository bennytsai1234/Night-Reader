import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/fake_ai.dart';
import '../../support/opener.dart';

/// 刪存檔要等 [gate]。
class _File extends PausedWorkFile {
  _File([this.gate]) : super('repair');
  final Completer<void>? gate;
  bool closed = false;

  @override
  bool get isClosed => closed;
  @override
  Future<void> save(String text) async {}
  @override
  Future<void> close() async {
    await gate?.future;
    closed = true;
  }
}

BookSource _source() =>
    BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '示範書源');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _gesture(WidgetTester tester, String method, [double? progress]) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.backGesture.name,
      SystemChannels.backGesture.codec.encodeMethodCall(
        MethodCall(
          method,
          progress == null
              ? null
              : {
                  'touchOffset': [progress * 400, 300.0],
                  'progress': progress,
                  'swipeEdge': 0,
                },
        ),
      ),
      (_) {},
    );

/// 開始離開結果頁的每一種方式，停在頁面還沒拆掉的時候。
final Map<String, Future<void> Function(WidgetTester tester)> _leaving = {
  'the header back button': (tester) async {
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
  },
  'the system back key': (tester) async {
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
  },
  'the back gesture': (tester) async {
    await _gesture(tester, 'startBackGesture', 0);
    await _gesture(tester, 'updateBackGestureProgress', 0.5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    await _gesture(tester, 'commitBackGesture');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
  },
};

/// 做完之後還在收尾（存標記、刪存檔）：收尾完才能按「完成」；頁面正在離開時
/// 才有的結果不算看過，再進來還在。
void main() {
  late RepairRuns runs;
  late BackgroundWork work;

  /// 收尾等著的那件事。在測試裡建：在外面建的不跟著測試的時間走。
  late Completer<void> wrapUp;

  setUp(() {
    runs = RepairRuns();
    work = BackgroundWork(platform: null);
  });

  /// AI 判定網站不穩定，標記等 [wrapUp] 才存完或存失敗。
  SingleRepairRun single() {
    wrapUp = Completer<void>();
    return SingleRepairRun(
      AiRepairSession(
        source: _source(),
        service: testAiService,
        check: (source, _) async => SourceCheckIsolateResult(
          stage: 'search',
          message: '搜尋失敗',
          isHealthy: false,
          updatedSourceJson: source.toJson(),
          logs: const [],
        ),
        probe: (_, _, {start}) async =>
            const SourceProbeReport(logs: [], requests: []),
        ask: (_, _) async => fakeAiReply(
          jsonEncode({
            'action': 'give_up',
            'why': 'site_unstable',
            'reason': '同一請求時好時壞',
          }),
        ),
        secrets: (_) async => <String>{},
      ),
      progress: _File(),
      work: work,
      navigator: () => null,
      markUnfixable: (_, _) => wrapUp.future,
    );
  }

  Future<void> open(WidgetTester tester, RepairRun run) async {
    tester.view
      ..physicalSize = const Size(1200, 2700)
      ..devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await pumpOpener(
      tester,
      (context) => Navigator.of(context).push(run.pageRoute()),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await _settle(tester);
  }

  void failMark() => wrapUp.completeError(StateError('資料庫寫不進去'));

  Finder done() => find.text('完成').hitTestable();
  final notSaved = find.textContaining('資料庫寫不進去');

  /// 收掉的方式：在結果頁按「完成」。
  Future<void> seeAndClose(WidgetTester tester) async {
    await tester.tap(done());
    await _settle(tester);
    expect(runs.current, isNull, reason: '看過、關掉了才收掉');
  }

  Future<void> expectKept(WidgetTester tester, RepairRun run) async {
    await _settle(tester);
    expect(find.text('open').hitTestable(), findsOneWidget);
    expect(run.isFinished, isTrue);
    expect(runs.current, same(run), reason: '結果還沒看過');
    expect(runs.canStartNew, isFalse);
  }

  testWidgets('nothing says done until the mark is saved or fails', (
    tester,
  ) async {
    final run = single();
    expect(runs.adopt(run), isTrue);
    await open(tester, run);
    expect(run.session.isFinished, isTrue, reason: '修復做完了，標記還在存');
    expect(find.text('完成'), findsNothing);
    expect(find.text('沒修好，書源沒有改'), findsNothing);
    expect(find.text('正在結束…'), findsOneWidget);

    failMark();
    await _settle(tester);
    expect(notSaved, findsOneWidget);
    expect(find.text('正在結束…'), findsNothing);
    await seeAndClose(tester);
  });

  for (final MapEntry(key: way, value: leave) in _leaving.entries) {
    testWidgets('a result that comes while $way closes the page is kept until '
        'it is seen', (tester) async {
      final run = single();
      expect(runs.adopt(run), isTrue);
      await open(tester, run);
      await leave(tester);
      expect(run.isFinished, isFalse);
      expect(find.text('AI 修改規則'), findsOneWidget, reason: '頁面還沒拆');

      failMark();
      await tester.pump();
      expect(run.isFinished, isTrue);
      await expectKept(tester, run);

      await tester.tap(find.text('open'));
      await _settle(tester);
      expect(notSaved, findsOneWidget);
      await seeAndClose(tester);
    });
  }

  testWidgets('a result that comes after the page is gone is kept until it is '
      'seen', (tester) async {
    final run = single();
    expect(runs.adopt(run), isTrue);
    await open(tester, run);
    await tester.binding.handlePopRoute();
    await _settle(tester);
    failMark();
    await expectKept(tester, run);

    await tester.tap(find.text('open'));
    await _settle(tester);
    expect(notSaved, findsOneWidget);
    await seeAndClose(tester);
  });

  testWidgets('a result that comes during a back gesture the reader gives up '
      'counts as seen', (tester) async {
    final run = single();
    expect(runs.adopt(run), isTrue);
    await open(tester, run);
    await _gesture(tester, 'startBackGesture', 0);
    await _gesture(tester, 'updateBackGestureProgress', 0.3);
    await tester.pump();
    failMark();
    await tester.pump();
    await _gesture(tester, 'cancelBackGesture');
    await _settle(tester);
    expect(notSaved, findsOneWidget);
    await seeAndClose(tester);
  });

  testWidgets('a batch says done only after it is wrapped up, and is kept '
      'when that happens while the page is closing', (tester) async {
    wrapUp = Completer<void>();
    final run = BatchRepairRun(
      SourceRepairBatch(
        sources: [_source()],
        service: testAiService,
        recheck: (_, _, _) async => const [],
      ),
      title: abnormalRepairTitle,
      progress: _File(wrapUp),
      work: work,
      navigator: () => null,
    );
    expect(runs.adopt(run), isTrue);
    await open(tester, run);
    expect(run.batch.isFinished, isTrue);
    expect(find.text('完成'), findsNothing);

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    wrapUp.complete();
    await tester.pump();
    await expectKept(tester, run);

    await tester.tap(find.text('open'));
    await _settle(tester);
    await seeAndClose(tester);
  });

  testWidgets('a paused batch that is ended says done only after its save is '
      'gone, and is let go once closed', (tester) async {
    wrapUp = Completer<void>();
    final checking = Completer<void>();
    final run = BatchRepairRun(
      SourceRepairBatch(
        sources: [_source()],
        service: testAiService,
        recheck: (_, _, _) async {
          await checking.future;
          return const [];
        },
      ),
      title: abnormalRepairTitle,
      progress: _File(wrapUp),
      work: work,
      navigator: () => null,
    );
    expect(runs.adopt(run), isTrue);
    await open(tester, run);
    // 停在重新校驗時按暫停：這個書源還沒有結果。
    await tester.tap(find.text('暫停'));
    checking.complete();
    await _settle(tester);
    expect(find.text('繼續'), findsOneWidget);

    await tester.tap(find.text('結束'));
    await _settle(tester);
    expect(run.batch.isFinished, isTrue);
    expect(run.isFinished, isFalse, reason: '存檔還沒刪完');
    expect(find.text('完成'), findsNothing);
    expect(find.text('正在結束…'), findsOneWidget);

    wrapUp.complete();
    await _settle(tester);
    await seeAndClose(tester);
    expect(runs.canStartNew, isTrue);
  });
}
