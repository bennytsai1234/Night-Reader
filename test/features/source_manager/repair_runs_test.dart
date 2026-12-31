import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:get_it/get_it.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/ai_repair/ai_repair_apply.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_create_prompt.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart';
import 'package:night_reader/features/source_manager/source_check_job.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/fake_ai.dart';
import '../../support/background_jobs.dart';

/// 存在記憶體裡的暫停存檔。
class _MemoryFile extends PausedWorkFile {
  _MemoryFile([this.text]) : super('check_sources');
  String? text;
  bool closed = false;

  @override
  bool get isClosed => closed;

  @override
  Future<String?> read() async => text;

  @override
  void saveLater(String Function() encode) {
    if (!closed) text = encode();
  }

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    closed = true;
    text = null;
  }
}

/// 刪存檔要等 [gate]：工作本身做完、頁面那層還在收尾的那一段看得到。
class _SlowToCloseFile extends _MemoryFile {
  _SlowToCloseFile(this.gate);
  final Completer<void> gate;

  @override
  Future<void> close() async {
    await gate.future;
    await super.close();
  }
}

/// 換掉 Android 那一半，看通知實際收到什麼（只驗 Dart 這邊的協定）。
class _FakePlatform implements BackgroundWorkPlatform {
  final List<String> calls = [];

  /// 每次送出的通知放了哪些按鈕。
  final List<List<String>> actions = [];

  @override
  Future<bool> show(BackgroundWorkStatus status) async {
    calls.add('${status.text}｜${status.permille}');
    actions.add(status.actions);
    return true;
  }

  @override
  Future<void> hide() async => calls.add('hide');

  @override
  set onAction(void Function(String action)? handler) {}
}

BookSource _s(String name) =>
    BookSource(bookSourceUrl: 'https://$name.example', bookSourceName: name);

/// 重新校驗等 [gate]：給了就停在第一段，沒給就馬上全部沒問題、整批做完。
SourceRepairBatch _batch({Completer<void>? gate, int count = 2}) =>
    SourceRepairBatch(
      sources: [for (var i = 0; i < count; i++) _s('s$i')],
      service: testAiService,
      recheck: (urls, progress, _) async {
        if (gate != null) {
          progress(1);
          await gate.future;
        }
        return [
          for (final url in urls)
            SourceCheckEntry(
              sourceUrl: url,
              sourceName: url,
              stage: 'done',
              message: '校驗成功',
              health: SourceRuntimeHealth.healthy,
            ),
        ];
      },
    );

Future<void> _flush() => Future<void>.delayed(Duration.zero);

/// 頁上有轉圈時 pumpAndSettle 等不完，改成推進一段時間。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  late _FakePlatform platform;
  late BackgroundWork work;
  late RepairRuns runs;

  setUp(() {
    platform = _FakePlatform();
    work = BackgroundWork(platform: platform);
    runs = RepairRuns();
  });

  test('單一修復、整批修復和建立書源暫停後繼續，各自重讀最新偏好', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await AiRepairSettings(prefs).save(testAiService);
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final dao = BookSourceDao(db);
    final di = GetIt.instance..pushNewScope();
    addTearDown(() async {
      await di.popScope();
      await db.close();
    });
    di.registerSingleton<SharedPreferences>(prefs);
    di.registerSingleton<BookSourceDao>(dao);
    final source = _s('site');
    await dao.upsertAll([source]);
    final paused = <RepairRun>[
      for (final create in [false, true])
        SingleRepairRun.paused(
          AiRepairSession(
            source: source,
            service: testAiService,
            preference: '暫停前',
            create: create
                ? (url: source.bookSourceUrl, sampleTitle: '')
                : null,
          ),
          file: _MemoryFile(),
          work: work,
        ),
      BatchRepairRun.paused(
        SourceRepairBatch(
          sources: [source],
          service: testAiService,
          preference: '暫停前',
        ),
        title: '修復異常書源',
        file: _MemoryFile(),
        work: work,
      ),
    ];
    await AiTaskPreference.repair.write(prefs, '繼續修');
    await AiTaskPreference.create.write(prefs, '繼續建');
    for (final run in paused) {
      addTearDown(
        () => run
          ..disposeWork()
          ..dispose(),
      );
      // 「繼續」讀回書源並換上新工作，到真正啟動網路前為止。
      expect(await run.prepareResume(), isTrue);
      run.commitResume();
      if (run is SingleRepairRun) {
        expect(run.session.preference, run.creating ? '繼續建' : '繼續修');
      } else {
        expect((run as BatchRepairRun).batch.preference, '繼續修');
        expect(
          run.batch.items.single.source.bookSourceUrl,
          source.bookSourceUrl,
        );
      }
    }
    await _flush();
  });

  BatchRepairRun runOf(SourceRepairBatch batch) => BatchRepairRun(
    batch,
    title: '修復異常書源',
    progress: _MemoryFile(),
    work: work,
    navigator: () => null,
  );

  test('each of the four stages is a quarter of the progress bar', () {
    final batch = _batch()
      ..stage = RepairStage.checking
      ..stageDone = 5
      ..stageTotal = 10;
    expect(repairBatchProgress(batch), 0.125);

    batch
      ..stage = RepairStage.repairing
      ..stageDone = 3
      ..stageTotal = 4;
    expect(repairBatchProgress(batch), 0.9375);

    // 沒有搬家的網站：這一段一開始就沒有東西要做，不除以零。
    batch
      ..stage = RepairStage.moving
      ..stageDone = 0
      ..stageTotal = 0;
    expect(repairBatchProgress(batch), 0.5);

    batch.stage = RepairStage.done;
    expect(repairBatchProgress(batch), 1);
  });

  test('the notification says which stage and how far, in the same words '
      'as the page', () {
    final batch = _batch()
      ..stage = RepairStage.checking
      ..stageDone = 12
      ..stageTotal = 199;
    final run = runOf(batch);
    expect(run.status.title, '修復異常書源');
    expect(run.status.text, '重新校驗，第 12／199 個');
    expect(repairStageProgress(batch), '第 12／199 個');

    batch
      ..stage = RepairStage.repairing
      ..stageDone = 7
      ..stageTotal = 24;
    expect(run.status.text, 'AI 修，7／24 個網站');
  });

  test('a single repair notification says what is being done, not which '
      'round', () async {
    final checking = Completer<void>();
    final answering = Completer<void>();
    final session = AiRepairSession(
      source: _s('one'),
      service: testAiService,
      check: (source, _) async {
        await checking.future;
        return SourceCheckIsolateResult(
          stage: 'content',
          message: '正文為空',
          isHealthy: false,
          updatedSourceJson: source.toJson(),
          logs: const [],
        );
      },
      probe: (_, _, {start}) async =>
          const SourceProbeReport(logs: [], requests: []),
      ask: (_, _) async {
        await answering.future;
        return fakeAiReply(
          jsonEncode({
            'action': 'give_up',
            'why': 'site_gone',
            'reason': '網站關了',
          }),
        );
      },
      secrets: (_) async => const {},
    );
    final run = SingleRepairRun(
      session,
      progress: _MemoryFile(),
      work: work,
      navigator: () => null,
    );
    expect(run.status.title, 'AI 修復 · one');
    expect(run.status.text, '準備中…');

    final done = run.run();
    for (var i = 0; i < 20 && session.job.steps.isEmpty; i++) {
      await _flush();
    }
    expect(run.status.text, '校驗原本的書源');

    checking.complete();
    for (var i = 0; i < 20 && session.job.steps.length < 3; i++) {
      await _flush();
    }
    expect(session.job.steps.last.title, '第 1 輪', reason: '紀錄照寫輪次');
    expect(run.status.text, 'AI 回覆中…');

    answering.complete();
    await done;
    run.disposeWork();
    run.dispose();
  });

  for (final why in ['site_unstable', 'discovery_unstable']) {
    test('a single repair records what the AI confirmed: $why', () async {
      final marked = <String>[];
      final session = AiRepairSession(
        source: _s('unstable'),
        service: testAiService,
        check: (source, _) async => SourceCheckIsolateResult(
          stage: 'done',
          message: '校驗成功',
          isHealthy: true,
          updatedSourceJson: source.toJson(),
          logs: const [],
        ),
        probe: (_, _, {start}) async =>
            const SourceProbeReport(logs: [], requests: []),
        ask: (_, _) async => fakeAiReply(
          jsonEncode({'action': 'give_up', 'why': why, 'reason': '同一請求時好時壞'}),
        ),
        secrets: (_) async => <String>{},
      );
      final run = SingleRepairRun(
        session,
        progress: _MemoryFile(),
        work: work,
        navigator: () => null,
        markUnfixable: (source, reason) async =>
            marked.add('${source.bookSourceUrl}:$reason'),
      );
      await run.run();

      expect(marked, ['https://unstable.example:$why']);
      expect(run.sourceEdits, 1);
      run.disposeWork();
      run.dispose();
    });
  }

  test('a single repair of a source whose rules were replaced meanwhile says '
      'its conclusion no longer counts', () async {
    final session = AiRepairSession(
      source: _s('unstable'),
      service: testAiService,
      check: (source, _) async => SourceCheckIsolateResult(
        stage: 'done',
        message: '校驗成功',
        isHealthy: true,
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
    );
    final run = SingleRepairRun(
      session,
      progress: _MemoryFile(),
      work: work,
      navigator: () => null,
      markUnfixable: (_, _) async => throw const AiRepairConflict('換過規則'),
    );

    expect(await run.run(), WorkPhase.finished);
    expect(session.job.explanation, '換過規則');
    expect(run.sourceEdits, 0);
    run.disposeWork();
    run.dispose();
  });

  test('a single repair whose mark could not be saved says so and still '
      'finishes', () async {
    final session = AiRepairSession(
      source: _s('unstable'),
      service: testAiService,
      check: (source, _) async => SourceCheckIsolateResult(
        stage: 'done',
        message: '校驗成功',
        isHealthy: true,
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
    );
    final run = SingleRepairRun(
      session,
      progress: _MemoryFile(),
      work: work,
      navigator: () => null,
      markUnfixable: (_, _) async => throw StateError('資料庫寫不進去'),
    );

    expect(await run.run(), WorkPhase.finished);
    expect(session.job.explanation, contains('儲存標記失敗：資料庫寫不進去'));
    expect(run.sourceEdits, 0);
    run.disposeWork();
    run.dispose();
  });

  test('a batch that finishes with no page open stays until its results '
      'are seen, then is let go', () async {
    final batch = _batch();
    final run = runOf(batch);
    runs.adopt(run);
    run.start();
    await batch.completion;
    await _flush();

    expect(work.isBusy, isFalse);
    expect(platform.calls.last, 'hide');
    expect(runs.current, same(run), reason: '還沒看過結果');

    run
      ..attach('頁面')
      ..detach('頁面');
    await _flush();
    expect(runs.current, isNull);
  });

  test(
    'an unread batch result cannot be replaced by a single repair',
    () async {
      final first = runOf(_batch());
      expect(runs.adopt(first), isTrue);
      first.start();
      await first.batch.completion;
      await _flush();
      expect(first.isFinished, isTrue);
      expect(first.isDone, isFalse);

      final attempted = SingleRepairRun(
        AiRepairSession(source: _s('different'), service: null),
        work: work,
        navigator: () => null,
      );
      expect(runs.adopt(attempted), isFalse);
      expect(runs.current, same(first), reason: '還沒看過的結果不能被取代');
      attempted.disposeWork();
      attempted.dispose();

      // 回到結果頁再關掉，下一件工作才可以開始。
      first
        ..attach('頁面')
        ..detach('頁面');
      await _flush();
      expect(runs.current, isNull);

      final next = runOf(_batch());
      expect(runs.adopt(next), isTrue);
      expect(runs.current, same(next));
      next.disposeWork();
      next.dispose();
      runs.dispose();
    },
  );

  test('an in-progress result also cannot be replaced directly', () async {
    final gate = Completer<void>();
    final first = runOf(_batch(gate: gate));
    expect(runs.adopt(first), isTrue);
    first.start();
    await _flush();

    final attempted = runOf(_batch());
    expect(runs.adopt(attempted), isFalse);
    expect(runs.current, same(first));
    attempted.disposeWork();
    attempted.dispose();

    gate.complete();
    await first.batch.completion;
    await _flush();
    first
      ..attach('頁面')
      ..detach('頁面');
    await _flush();
    expect(runs.current, isNull);
    runs.dispose();
  });

  test('end on the notification ends the batch and says so', () async {
    final gate = Completer<void>();
    final batch = _batch(gate: gate);
    final run = runOf(batch);
    run.start();
    await _flush();

    run.endFromSystem();
    await _flush();
    expect(batch.isStopped, isTrue);
    expect(platform.calls.last, startsWith('正在結束…'));

    gate.complete();
    await batch.completion;
    await _flush();
    expect(platform.calls.last, 'hide');
    expect(work.isBusy, isFalse);
  });

  group('a source check', () {
    SourceCheckEntry entry(String url) => SourceCheckEntry(
      sourceUrl: url,
      sourceName: url,
      stage: '搜尋',
      message: 'ok',
      health: SourceRuntimeHealth.healthy,
    );

    /// 假的校驗：照順序校驗 [urls]，每做完一個回報；校驗完 [stopAfter] 個之後
    /// 等到被取消才回來（取消時正在校驗的那個不算做完）。
    ({SourceCheckJob job, ValueNotifier<int> changes}) jobOf(
      SourceCheckPlan plan,
      _MemoryFile file,
      PausedSourceCheck paused, {
      int stopAfter = 1,
      List<int>? doneBeforeSeen,
    }) {
      final changes = ValueNotifier<int>(plan.finished.length);
      final cancel = Completer<void>();
      final job = SourceCheckJob(
        plan: plan,
        changes: changes,
        done: () => changes.value,
        total: () => plan.urls.length,
        cancel: () {
          if (!cancel.isCompleted) cancel.complete();
        },
        check:
            (
              urls, {
              required doneBefore,
              required earlier,
              required onFinished,
              required awaitingRecheck,
              required onAwaitingRecheck,
              required unsaved,
              required onUnsaved,
            }) async {
              doneBeforeSeen?.add(doneBefore);
              for (final (i, url) in urls.indexed) {
                if (i >= stopAfter) {
                  await cancel.future;
                  return null;
                }
                await Future<void>.delayed(Duration.zero);
                onFinished(url, entry(url));
                changes.value++;
              }
              return null;
            },
        file: file,
        paused: paused,
        work: work,
      );
      return (job: job, changes: changes);
    }

    test('holds the slot and reports how far it got; end keeps what was '
        'checked and drops the save', () async {
      final file = _MemoryFile();
      final paused = PausedSourceCheck(file: _MemoryFile.new);
      final plan = SourceCheckPlan(['a', 'b', 'c', 'd']);
      final (:job, changes: _) = jobOf(plan, file, paused);

      final running = job.run();
      expect(work.isBusy, isTrue);
      await _flush();
      await _flush();
      job.endFromSystem();
      await running;
      await _flush();

      // 同一秒做完的第 1 個不另外送，做到哪併在按下去的那一則。
      expect(platform.calls, ['第 0／4 個｜0', '正在結束…｜250', 'hide']);
      expect(work.isBusy, isFalse);
      expect(file.closed, isTrue);
      expect(paused.isPaused, isFalse);
      expect(plan.finished, {'a'});
    });

    test('the first notification counts this check, not the one before it, '
        'whose numbers the check service still holds', () async {
      final job = SourceCheckJob(
        plan: SourceCheckPlan(['a', 'b', 'c', 'd'], finished: {'a'}),
        changes: ValueNotifier<int>(0),
        // 上一次校驗做完的數字：開始校驗才換成這一次的。
        done: () => 9,
        total: () => 9,
        cancel: () {},
        check: (
          urls, {
          required doneBefore,
          required earlier,
          required onFinished,
          required awaitingRecheck,
          required onAwaitingRecheck,
          required unsaved,
          required onUnsaved,
        }) async => null,
        file: _MemoryFile(),
        paused: PausedSourceCheck(file: _MemoryFile.new),
        work: work,
      );
      await job.run();
      expect(platform.calls.first, '第 1／4 個｜250');
    });

    test('pause keeps what is left; continue checks only that, counting on '
        'from what was done', () async {
      final file = _MemoryFile();
      final paused = PausedSourceCheck(file: _MemoryFile.new);
      final (:job, changes: _) = jobOf(
        SourceCheckPlan(['a', 'b', 'c', 'd']),
        file,
        paused,
      );
      final running = job.run();
      await _flush();
      await _flush();
      job.pauseFromSystem();
      await running;
      await _flush();

      expect(work.isBusy, isFalse, reason: '暫停空出位置、收掉通知');
      // 同一秒做完的第 1 個不另外送，做到哪併在按下去的那一則。
      expect(platform.calls, ['第 0／4 個｜0', '正在暫停…｜250', 'hide']);
      expect(paused.plan!.remaining, ['b', 'c', 'd']);
      expect(file.closed, isFalse);
      final saved = SourceCheckPlan.decode(file.text!)!;
      expect(saved.finished, {'a'}, reason: '下次開 App 讀得回來');
      expect(saved.entries.single.sourceUrl, 'a');

      final (plan, kept) = paused.take()!;
      final seen = <int>[];
      final (job: resumed, changes: _) = jobOf(
        plan,
        kept as _MemoryFile,
        paused,
        stopAfter: 99,
        doneBeforeSeen: seen,
      );
      await resumed.run();
      expect(seen, [1]);
      expect(plan.finished, {'a', 'b', 'c', 'd'});
      expect(plan.entries.map((e) => e.sourceUrl), ['a', 'b', 'c', 'd']);
      expect(kept.closed, isTrue, reason: '做完了，存檔刪掉');
      expect(paused.isPaused, isFalse);
    });

    test('a check left when the app was closed comes back paused; ending it '
        'drops the save', () async {
      final left = SourceCheckPlan(
        ['a', 'b'],
        finished: {'a'},
        entries: [entry('a')],
      );
      final file = _MemoryFile(left.encode());
      final paused = PausedSourceCheck(file: () => file);
      await paused.restore();
      expect(paused.plan!.remaining, ['b']);
      expect(paused.plan!.entries.single.sourceUrl, 'a');

      await paused.end();
      expect(paused.isPaused, isFalse);
      expect(file.closed, isTrue);
    });

    test('a save that cannot be read is dropped', () async {
      final file = _MemoryFile('{"version": 0}');
      final paused = PausedSourceCheck(file: () => file);
      await paused.restore();
      expect(paused.isPaused, isFalse);
      expect(file.closed, isTrue);
    });
  });

  testWidgets('going back from the page leaves the batch running', (
    tester,
  ) async {
    final gate = Completer<void>();
    final batch = _batch(gate: gate);
    final run = runOf(batch);
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SizedBox(),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => SourceRepairPage(run: run)),
      ),
    );
    await _settle(tester);
    expect(batch.isRunning, isTrue);
    expect(work.isBusy, isTrue);

    navigator.currentState!.pop();
    await _settle(tester);
    expect(find.byType(SourceRepairPage), findsNothing);
    expect(batch.isRunning, isTrue);
    expect(batch.isStopped, isFalse);

    gate.complete();
    await tester.runAsync(() => batch.completion);
    await tester.pump();
    expect(work.isBusy, isFalse);
  });

  testWidgets('a paused single repair brought back after the app was closed '
      'shows the four stages, not the clipboard steps', (tester) async {
    // 還原時只知道書源網址，工作沒有 AI 服務（按繼續時才照設定重開）。
    final run = SingleRepairRun.paused(
      AiRepairSession(source: _s('one'), service: null),
      file: _MemoryFile(),
      work: work,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: run.page(),
      ),
    );
    await _settle(tester);

    expect(find.text('校驗原本的書源'), findsOneWidget);
    expect(find.text('AI 修改規則'), findsOneWidget);
    expect(find.text('校驗修好的書源'), findsOneWidget);
    expect(find.text('已暫停'), findsOneWidget);
    expect(find.text('繼續'), findsOneWidget);
    run.disposeWork();
    run.dispose();
  });

  group('ending while the pause is still settling', () {
    /// AI 回覆要等 [gate] 才停得下來：按了暫停、還沒停好的那一段看得到。
    /// 沒給 [gate] 時等到取消就停。
    AiRepairSession slowToStop(Completer<void>? gate) => AiRepairSession(
      source: _s('one'),
      service: testAiService,
      check: (source, _) async => SourceCheckIsolateResult(
        stage: 'content',
        message: '正文為空',
        isHealthy: false,
        updatedSourceJson: source.toJson(),
        logs: const [],
      ),
      probe: (_, _, {start}) async =>
          const SourceProbeReport(logs: [], requests: []),
      ask: (_, token) async {
        await (gate?.future ?? token.whenCancel);
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(),
          reason: token.cancelError?.message ?? '',
        );
      },
      apply: (_, _) async {},
      secrets: (_) async => const {},
      backups: AiRepairBackups(),
    );

    testWidgets('a single repair page shows pausing, then ending, then done; '
        'the notification says the same', (tester) async {
      final gate = Completer<void>();
      final file = _MemoryFile();
      final run = SingleRepairRun(
        slowToStop(gate),
        progress: file,
        work: work,
        navigator: () => null,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: run.page(),
        ),
      );
      run.start();
      for (var i = 0; i < 20 && run.session.job.steps.length < 3; i++) {
        await tester.runAsync(_flush);
      }
      await tester.pump();
      expect(find.text('暫停'), findsOneWidget);
      expect(find.text('結束'), findsOneWidget);

      run.pauseNow();
      await tester.pump();
      expect(run.status.text, '正在暫停…');
      expect(run.status.actions, isEmpty);
      expect(find.text('正在暫停…'), findsOneWidget);
      expect(find.text('結束'), findsOneWidget, reason: '正在暫停時還能按結束');

      await run.end();
      await tester.pump();
      expect(run.status.text, '正在結束…');
      expect(find.text('正在結束…'), findsOneWidget);

      gate.complete();
      for (var i = 0; i < 40 && !run.isFinished; i++) {
        await tester.runAsync(_flush);
      }
      await _settle(tester);
      expect(run.isFinished, isTrue, reason: '結束蓋過暫停');
      expect(run.isPaused, isFalse);
      expect(run.session.job.explanation, '已結束，書源沒有改。');
      expect(file.closed, isTrue);
      expect(work.isBusy, isFalse);
      expect(find.text('完成'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(_flush);
      run
        ..disposeWork()
        ..dispose();
    });

    test('after end, the notification keeps no buttons while the save is '
        'still being deleted', () async {
      final gate = Completer<void>();
      final run = SingleRepairRun(
        slowToStop(null),
        progress: _SlowToCloseFile(gate),
        work: work,
        navigator: () => null,
      );
      run.start();
      for (var i = 0; i < 20 && run.session.job.steps.length < 3; i++) {
        await _flush();
      }
      await run.end();
      for (var i = 0; i < 20 && !run.session.isFinished; i++) {
        await _flush();
      }
      await _flush();
      expect(run.session.isFinished, isTrue);
      expect(run.isFinished, isFalse, reason: '還在刪存檔');

      final ending = platform.calls.indexWhere((c) => c.startsWith('正在結束…'));
      expect(ending, isNot(-1));
      expect(
        platform.actions.skip(ending),
        everyElement(isEmpty),
        reason: '按了結束之後不再放回「暫停」「結束」',
      );
      expect(run.phase, WorkPhase.ending);

      gate.complete();
      for (var i = 0; i < 20 && !run.isFinished; i++) {
        await _flush();
      }
      expect(platform.calls.last, 'hide');
    });

    test('a batch ends rather than pauses, and the notification says '
        'ending', () async {
      final gate = Completer<void>();
      final file = _MemoryFile();
      final run = BatchRepairRun(
        _batch(gate: gate),
        title: '修復異常書源',
        progress: file,
        work: work,
        navigator: () => null,
      );
      run.start();
      await _flush();
      run.pauseNow();
      expect(run.status.text, '正在暫停…');

      await run.end();
      expect(run.status.text, '正在結束…');
      gate.complete();
      await run.batch.completion;
      await _flush();
      await _flush();

      expect(run.isFinished, isTrue);
      expect(run.isPaused, isFalse);
      expect(file.closed, isTrue);
      expect(work.isBusy, isFalse);
      expect(platform.calls.last, 'hide');
    });
  });

  group('pausing a repair', () {
    test('a batch paused during the recheck frees the slot, keeps its save '
        'and continues as a new batch', () async {
      final gate = Completer<void>();
      final file = _MemoryFile();
      final reopened = <List<String>>[];
      final run = BatchRepairRun(
        _batch(gate: gate),
        title: '修復異常書源',
        progress: file,
        work: work,
        navigator: () => null,
        reopen: (progress) async {
          reopened.add(progress.urls);
          return _batch();
        },
      );
      runs.adopt(run);
      run.start();
      await _flush();
      run.pauseNow();
      expect(run.status.text, '正在暫停…');
      run.batch.tokensUsed = 72; // 停下來的那一句花掉的，沒有新做完的書源。
      gate.complete();
      await run.batch.completion;
      await _flush();
      await _flush();

      expect(run.isPaused, isTrue);
      expect(run.isFinished, isFalse);
      expect(work.isBusy, isFalse, reason: '暫停空出位置、收掉通知');
      expect(platform.calls.last, 'hide');
      final saved = jsonDecode(file.text!) as Map<String, Object?>;
      expect(saved['kind'], 'batch');
      expect(saved['tokensUsed'], 72);
      expect(saved['urls'], ['https://s0.example', 'https://s1.example']);
      expect(runs.current, same(run), reason: '入口推回暫停的這一批');

      await run.resume();
      await run.batch.completion;
      await _flush();
      await _flush();
      expect(reopened, [
        ['https://s0.example', 'https://s1.example'],
      ]);
      expect(run.isFinished, isTrue);
      expect(file.closed, isTrue, reason: '做完了，存檔刪掉');
    });

    test('continuing keeps the results of sources deleted meanwhile', () async {
      const doneGone = {
        'https://s0.example': (
          outcome: RepairOutcome.siteGone,
          detail: '網域查不到',
          tokens: 0,
        ),
      };
      final gate = Completer<void>();
      SourceRepairBatch batchOf(List<BookSource> sources) => SourceRepairBatch(
        sources: sources,
        service: testAiService,
        done: doneGone,
        delete: (urls, _) async => urls,
        recheck: (urls, _, _) async {
          await gate.future;
          return [
            for (final url in urls)
              SourceCheckEntry(
                sourceUrl: url,
                sourceName: url,
                stage: 'done',
                message: '校驗成功',
                health: SourceRuntimeHealth.healthy,
              ),
          ];
        },
      );
      final run = BatchRepairRun(
        batchOf([_s('s0'), _s('s1')]),
        title: '修復異常書源',
        progress: _MemoryFile(),
        work: work,
        navigator: () => null,
        // 重開時照網址讀回書源，刪掉的讀不到。
        reopen: (_) async => batchOf([_s('s1')]),
      );
      runs.adopt(run);
      run.start();
      await _flush();
      expect(await run.batch.deleteGone({'https://s0.example'}), 1);
      run.pauseNow();
      gate.complete();
      await run.batch.completion;
      await _flush();
      await _flush();
      expect(run.isPaused, isTrue);

      await run.resume();
      await run.batch.completion;
      await _flush();
      await _flush();
      expect(run.isFinished, isTrue);
      expect(
        [for (final item in run.batch.items) item.outcome],
        [RepairOutcome.siteGone, RepairOutcome.healthy],
      );
      expect(run.batch.items.first.deleted, isTrue, reason: '刪掉了，不能再刪一次');
      expect(run.batch.goneLeft, isEmpty);
    });

    test('a single repair paused while the AI answers continues as a fresh '
        'repair of the same source', () async {
      final file = _MemoryFile();
      AiRepairSession session({required bool blocks}) => AiRepairSession(
        source: _s('one'),
        service: testAiService,
        check: (source, _) async => SourceCheckIsolateResult(
          stage: 'content',
          message: '正文為空',
          isHealthy: false,
          updatedSourceJson: source.toJson(),
          logs: const [],
        ),
        probe: (_, _, {start}) async =>
            const SourceProbeReport(logs: [], requests: []),
        ask: (_, token) async {
          if (!blocks) {
            return fakeAiReply(
              jsonEncode({
                'action': 'give_up',
                'why': 'site_gone',
                'reason': '網站關了',
              }),
            );
          }
          await token.whenCancel;
          throw DioException.requestCancelled(
            requestOptions: RequestOptions(),
            reason: '已暫停',
          );
        },
        apply: (_, _) async {},
        secrets: (_) async => const {},
        backups: AiRepairBackups(),
      );
      final reopened = <String>[];
      final run = SingleRepairRun(
        session(blocks: true),
        progress: file,
        work: work,
        navigator: () => null,
        reopen: (url) async {
          reopened.add(url);
          return session(blocks: false);
        },
      );
      run.start();
      for (var i = 0; i < 20 && run.session.job.steps.length < 3; i++) {
        await _flush();
      }
      run.pauseNow();
      for (var i = 0; i < 20 && !run.isPaused; i++) {
        await _flush();
      }
      expect(run.isPaused, isTrue);
      expect(run.session.job.outcome, isNull, reason: '暫停不定案、書源不改');
      expect(jsonDecode(file.text!), {
        'version': 1,
        'kind': 'single',
        'url': 'https://one.example',
      });
      expect(work.isBusy, isFalse);

      await run.resume();
      for (var i = 0; i < 40 && !run.isFinished; i++) {
        await _flush();
      }
      expect(reopened, ['https://one.example']);
      expect(run.isFinished, isTrue);
      expect(file.closed, isTrue);
    });

    test('a batch left paused when the app was closed comes back with its '
        'results; ending it drops the save', () async {
      final file = _MemoryFile(
        jsonEncode({
          'version': 1,
          'kind': 'batch',
          'title': '修復異常書源',
          'baseUrl': 'https://ai.example/v1',
          'model': 'm',
          'urls': ['https://s0.example', 'https://s1.example'],
          'done': {
            'https://s0.example': ['healthy', '重新校驗就沒問題了', 0],
          },
          'reused': [
            'https://s0.example',
            'https://s9.example',
            'https://s8.example',
          ],
          'tokensUsed': 5000,
        }),
      );
      await restorePausedRepair(
        file: file,
        runs: runs,
        load: (urls) async => [
          for (final url in urls) _s(Uri.parse(url).host.split('.').first),
        ],
        work: work,
      );
      final run = runs.current! as BatchRepairRun;
      expect(run.isPaused, isTrue);
      expect(run.batch.items.first.outcome, RepairOutcome.healthy);
      expect(run.batch.items.last.outcome, isNull);
      expect(run.batch.reusedChecks, 3);
      expect(run.batch.tokensUsed, 5000, reason: '沒定案的書源花掉的也算');
      expect(run.batch.service.model, 'm');

      await run.end();
      expect(run.isFinished, isTrue);
      expect(run.batch.items.last.outcome, RepairOutcome.notTried);
      expect(file.closed, isTrue);
    });

    test('a single repair whose source is gone is not brought back', () async {
      final file = _MemoryFile(
        jsonEncode({
          'version': 1,
          'kind': 'single',
          'url': 'https://x.example',
        }),
      );
      await restorePausedRepair(
        file: file,
        runs: runs,
        load: (_) async => const [],
        work: work,
      );
      expect(runs.current, isNull);
      expect(file.closed, isTrue);
    });

    test('a paused source creation comes back with its address; going on '
        'starts it over from the pasted page', () async {
      final file = _MemoryFile(
        jsonEncode({
          'version': 1,
          'kind': 'create',
          'url': 'https://site.example/category.html',
          'sampleTitle': '夜行',
        }),
      );
      final reopened = <AiCreateRequest>[];
      await restorePausedRepair(
        file: file,
        runs: runs,
        load: (_) async => const [],
        reopenCreate: (request) async {
          reopened.add(request);
          return null;
        },
        work: work,
      );
      final run = runs.current! as SingleRepairRun;
      expect(run.isPaused, isTrue);
      expect(run.creating, isTrue);
      expect(run.status.title, 'AI 建立書源 · site.example');

      await run.resume();
      expect(reopened.single, (
        url: 'https://site.example/category.html',
        sampleTitle: '夜行',
      ));
    });
  });

  test('a new repair ends the paused one in the source manager; a paused AI '
      'find keeps its place', () async {
    final repairs = RepairRuns(newEndsPaused: true);
    final file = _MemoryFile(
      jsonEncode({'version': 1, 'kind': 'single', 'url': 'https://a.example'}),
    );
    await restorePausedRepair(
      file: file,
      runs: repairs,
      load: (_) async => [_s('a')],
      work: work,
    );
    final paused = repairs.current!;
    expect(paused.isPaused, isTrue);
    expect(repairs.canStartNew, isTrue, reason: '別的書源的 AI 修復不再灰著');

    final next = SingleRepairRun(
      AiRepairSession(source: _s('b'), service: null),
      progress: _MemoryFile(),
      work: work,
      navigator: () => null,
    );
    expect(repairs.adopt(next), isTrue);
    expect(repairs.current, same(next));
    await _flush();
    await _flush();
    expect(paused.isFinished, isTrue, reason: '暫停的那件結束了');
    expect(file.closed, isTrue);

    final finds = RepairRuns();
    final pausedFind = SingleRepairRun.paused(
      AiRepairSession(source: _s('c'), service: null),
      file: _MemoryFile('{}'),
      work: work,
    );
    expect(finds.adopt(pausedFind), isTrue);
    expect(finds.canStartNew, isFalse, reason: 'AI 找書的 ✦ 推回暫停的那次');
    repairs.dispose();
    finds.dispose();
  });

  test('ending while continue is still reading back keeps the ended repair '
      'and lets go of the late one', () async {
    final reopening = Completer<AiRepairSession?>();
    final run = SingleRepairRun.paused(
      AiRepairSession(source: _s('a'), service: null),
      file: _MemoryFile('{}'),
      reopen: (_) => reopening.future,
      work: work,
    );
    final original = run.session;
    final resuming = run.resume();
    await _flush();
    await run.end();
    expect(run.isFinished, isTrue);
    reopening.complete(
      AiRepairSession(source: _s('a'), service: testAiService),
    );
    await resuming;
    expect(run.session, same(original), reason: '晚到的新修復不換上去');
    expect(run.isFinished, isTrue);
    expect(work.isBusy, isFalse);
  });

  group('the slot is taken when the repair is pressed', () {
    const switching = BackgroundWorkStatus(title: '自動換源', text: '找書源');

    test('a job that comes while the page is still sliding in waits behind '
        'the repair, and the notification is the repair\'s', () async {
      final gate = Completer<void>();
      final batch = _batch(gate: gate);
      final run = runOf(batch);
      expect(runs.adopt(run), isTrue);
      expect(work.isBusy, isTrue, reason: '按下去就佔住，別件開不了');

      // 推入動畫還在播：刪書源的自動換源排在後面（ADR 0069）。
      final other = IdleBackgroundJob();
      var otherStarted = false;
      unawaited(
        work.beginAfterCurrent(other, switching).then((_) {
          otherStarted = true;
        }),
      );
      await _flush();
      expect(platform.calls, isEmpty, reason: '還沒開始，不送通知');
      expect(otherStarted, isFalse);

      run.start();
      await _flush();
      expect(work.current, same(run));
      expect(platform.calls, isNotEmpty);
      expect(
        platform.calls.where((call) => call.startsWith('找書源')),
        isEmpty,
        reason: '通知是修書源的',
      );
      expect(otherStarted, isFalse, reason: '一次只有一件在跑');

      gate.complete();
      await batch.completion;
      await _flush();
      expect(otherStarted, isTrue, reason: '修完接著換源');
      expect(work.current, same(other));
    });

    test('a repair pressed after another job took the slot is not adopted, '
        'and a paused one stays paused', () async {
      final repairs = RepairRuns(newEndsPaused: true);
      await restorePausedRepair(
        file: _MemoryFile(
          jsonEncode({
            'version': 1,
            'kind': 'single',
            'url': 'https://a.example',
          }),
        ),
        runs: repairs,
        load: (_) async => [_s('a')],
        work: work,
      );
      final paused = repairs.current!;
      expect(work.isBusy, isFalse, reason: '暫停中的不佔位置');

      final other = IdleBackgroundJob();
      work.begin(other, switching);
      final next = runOf(_batch());
      expect(repairs.adopt(next), isFalse);
      expect(repairs.current, same(paused));
      expect(paused.isPaused, isTrue, reason: '新的沒開始，暫停的不結束');
      expect(work.current, same(other));
      next
        ..disposeWork()
        ..dispose();
      work.end(other);
      repairs.dispose();
    });

    test('a repair let go before it started gives the slot back', () {
      final run = runOf(_batch());
      expect(runs.adopt(run), isTrue);
      expect(work.isBusy, isTrue);
      run
        ..disposeWork()
        ..dispose();
      expect(work.isBusy, isFalse);
    });

    testWidgets('going back before the page was even built still starts the '
        'repair, once the page has slid out', (tester) async {
      final gate = Completer<void>();
      final batch = _batch(gate: gate);
      final run = runOf(batch);
      runs.adopt(run);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SizedBox(),
        ),
      );
      unawaited(navigator.currentState!.push(run.pageRoute()));
      navigator.currentState!.pop();
      await _settle(tester);
      expect(find.byType(SourceRepairPage), findsNothing);
      expect(batch.isRunning, isTrue, reason: '按了開始，返回照樣在背景跑');
      expect(work.current, same(run));

      gate.complete();
      await tester.runAsync(() => batch.completion);
      await tester.pump();
      expect(work.isBusy, isFalse);
    });

    testWidgets('going back before the page finished sliding in still starts '
        'the repair, once the page is gone', (tester) async {
      final gate = Completer<void>();
      final batch = _batch(gate: gate);
      final run = runOf(batch);
      runs.adopt(run);
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SizedBox(),
        ),
      );
      unawaited(navigator.currentState!.push(run.pageRoute()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(batch.isRunning, isFalse, reason: '推入動畫還沒播完');

      navigator.currentState!.pop();
      await _settle(tester);
      expect(find.byType(SourceRepairPage), findsNothing);
      expect(batch.isRunning, isTrue, reason: '按了開始，返回照樣在背景跑');
      expect(work.current, same(run));

      gate.complete();
      await tester.runAsync(() => batch.completion);
      await tester.pump();
      expect(work.isBusy, isFalse);
    });
  });

  test('a paused page hears when the slot frees up, so continue turns on', () {
    final run = SingleRepairRun.paused(
      AiRepairSession(source: _s('a'), service: null),
      file: _MemoryFile('{}'),
      work: work,
    );
    var heard = 0;
    run.addListener(() => heard++);
    final other = IdleBackgroundJob();
    work.begin(other, const BackgroundWorkStatus(title: '校驗書源', text: ''));
    expect(run.canResume, isFalse);
    work.end(other);
    expect(run.canResume, isTrue);
    expect(heard, 2, reason: '佔住、空出各通知一次');
    run.dispose();
  });
}
