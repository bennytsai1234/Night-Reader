import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/features/source_manager/source_check_job.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';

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
  void save(String text) => this.text = text;
  @override
  void saveLater(String Function() encode) => text = encode();
  @override
  Future<void> flush() async {}
  @override
  Future<void> close() async {
    closed = true;
    text = null;
  }
}

/// 暫停、結束在「逾時的書源再校驗一次」途中按下去（ADR 0058）：做完的不重
/// 做，等著第二次的接著做時直接從第二次開始。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    await dao.upsertAll([
      for (var i = 0; i < 4; i++)
        BookSource(
          bookSourceUrl: 'https://s$i.example',
          bookSourceName: '源$i',
          bookSourceType: i == 3 ? 2 : 0,
        ),
    ]);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  final urls = [for (var i = 0; i < 4; i++) 'https://s$i.example'];

  /// 每次校驗照 [answers] 依序回：true 通過、false 逾時、null 等到被停下。
  /// 沒寫的都通過。
  (CheckSourceService, List<String>) serviceWith(
    Map<String, List<bool?>> answers,
  ) {
    final started = <String>[];
    final service = CheckSourceService(
      sourceDao: dao,
      spawn: (source, config, timeout) async {
        final url = source.bookSourceUrl;
        final round = started.where((other) => other == url).length;
        started.add(url);
        final list = answers[url];
        final answer = list == null ? true : list[round];
        final result = Completer<SourceCheckIsolateResult?>();
        if (answer != null) {
          result.complete(
            answer
                ? SourceCheckIsolateResult(
                    stage: 'done',
                    message: '校驗成功',
                    isHealthy: true,
                    updatedSourceJson: source.toJson(),
                    logs: const [],
                  )
                : null,
          );
        }
        return SourceCheckIsolateHandle(
          result: result.future,
          abort: () {
            if (!result.isCompleted) result.complete(null);
          },
        );
      },
    );
    addTearDown(service.dispose);
    return (service, started);
  }

  /// 0 通過、1 兩次都逾時、2 第二次還沒校驗完、3 通過（漫畫源）。
  Future<(SourceCheckJob, CheckSourceService, _MemoryFile, Future<void>)>
  stuckInRecheck() async {
    final (service, started) = serviceWith({
      urls[1]: [false, false],
      urls[2]: [false, null],
    });
    final file = _MemoryFile();
    final job = SourceCheckJob.of(service, SourceCheckPlan(urls), file: file);
    final running = job.run();
    await waitUntil(() => started.length == 6 && service.currentCount == 3);
    return (job, service, file, running);
  }

  test('paused while checking again and reopened, continue goes straight to '
      'the second check and counts on', () async {
    final (job, service, file, running) = await stuckInRecheck();
    expect(job.status.text, '第 3／4 個');
    job.pauseFromSystem();
    await running;
    addTearDown(PausedSourceCheck.instance.end);

    expect(PausedSourceCheck.instance.plan!.remaining, [urls[2]]);
    final saved = _MemoryFile(file.text);
    expect(service.lastReport.total, 3);

    // App 重開：從存檔讀回來，還是查得到暫停前的結果。
    await PausedSourceCheck.instance.end();
    final paused = PausedSourceCheck(file: () => saved);
    await paused.restore();
    final (plan, kept) = paused.take()!;
    expect(plan.awaitingRecheck, {urls[2]});
    expect(plan.finished, {urls[0], urls[1], urls[3]});
    final (reopened, startedAgain) = serviceWith({
      urls[2]: [false],
    });
    expect(
      reopened
          .stoppedLogs(plan.entries, plan.urls.length)
          .map((log) => log.line),
      contains('  ✓ [源3] 校驗成功'),
    );
    await SourceCheckJob.of(reopened, plan, file: kept).run();

    expect(startedAgain, [urls[2]], reason: '這是它的第二次，不再有第三次');
    expect(reopened.currentCount, 4);
    final report = reopened.lastReport;
    expect(report.stopped, isFalse);
    expect(report.entries.map((e) => e.sourceUrl).toSet(), urls.toSet());
    expect(report.total, 4);
    expect(report.affectedCount, 2);
    expect(
      [
        for (final (:kind, :total, :healthy) in report.byKind)
          (kind, total, healthy),
      ],
      [(BookSourceKind.novel, 3, 1), (BookSourceKind.comic, 1, 1)],
    );
    expect(plan.awaitingRecheck, isEmpty);
    expect(saved.closed, isTrue);
    for (var i = 0; i < 4; i++) {
      expect(
        reopened.logs.where(
          (log) => log.message.contains(RegExp('[✓✕] \\[源$i\\]')),
        ),
        hasLength(1),
        reason: '暫停前的也各一行',
      );
    }
  });

  test(
    'ended while checking again, the unsettled one is not counted',
    () async {
      final (job, service, file, running) = await stuckInRecheck();
      job.endFromSystem();
      await running;
      expect(file.closed, isTrue);
      expect(PausedSourceCheck.instance.isPaused, isFalse);
      expect(
        service.lastReport.summary,
        startsWith('已結束，校驗了 3/4 個：可用 2 / 異常 1'),
      );
    },
  );

  test('a check paused by an older version still comes back', () {
    final plan = SourceCheckPlan(
      ['a', 'b'],
      finished: {'a'},
      entries: [
        const SourceCheckEntry(
          sourceUrl: 'a',
          sourceName: '甲',
          stage: 'done',
          message: '校驗成功',
          health: SourceRuntimeHealth.healthy,
          kind: BookSourceKind.comic,
        ),
      ],
      awaitingRecheck: {'b'},
    );
    final json = jsonDecode(plan.encode()) as Map<String, dynamic>;
    expect(SourceCheckPlan.decode(jsonEncode(json))!.awaitingRecheck, {'b'});
    json.remove('awaitingRecheck');
    ((json['entries'] as List).single as Map).remove('kind');

    final old = SourceCheckPlan.decode(jsonEncode(json))!;
    expect(old.remaining, ['b']);
    expect(old.awaitingRecheck, isEmpty);
    expect(old.entries.single.sourceName, '甲');
    expect(old.entries.single.kind, isNull);
  });
}
