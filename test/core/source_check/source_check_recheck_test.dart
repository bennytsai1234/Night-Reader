import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/cloudflare.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_diagnostics.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/source_check/source_check_verdict.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_ai.dart';
import '../../support/settle_io.dart';

/// 一個書源這一次校驗的下場：[healthy] 通過、[timedOut] 整個書源逾時，其他
/// 照 [CheckIssue] 的結論。
sealed class _Outcome {
  const _Outcome();
}

class _Healthy extends _Outcome {
  const _Healthy();
}

class _TimedOut extends _Outcome {
  const _TimedOut();
}

class _Failed extends _Outcome {
  const _Failed(this.issue);
  final CheckIssue issue;
}

/// 等到被停下才回來。
class _Stuck extends _Outcome {
  const _Stuck();
}

CheckIssue _caught(Object error, {CheckMode mode = CheckMode.search}) =>
    issueFromException(
      stage: mode == CheckMode.search ? 'content' : 'discovery',
      error: error,
      mode: mode,
      networkDown: false,
      searchChecked: true,
    );

/// 整批校驗第一輪裡逾時、斷線的書源，其他都校驗完後再校驗一次，照第二次的
/// 結果（手機同時跑八個時自己就會忙不過來）。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;
  late Directory dir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    dir = Directory.systemTemp.createTempSync('source-recheck-');
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
    dir.deleteSync(recursive: true);
  });

  String urlOf(int i) => 'https://s$i.example';

  Future<List<String>> store(int count) async {
    await dao.upsertAll([
      for (var i = 0; i < count; i++)
        BookSource(bookSourceUrl: urlOf(i), bookSourceName: '源$i'),
    ]);
    return [for (var i = 0; i < count; i++) urlOf(i)];
  }

  /// [outcomes] 是每個書源依次校驗的下場，沒寫的都通過。
  ({
    CheckSourceService service,
    List<String> started,
    int Function() mostAtOnceAgain,
  })
  serviceWith(Map<String, List<_Outcome>> outcomes) {
    final started = <String>[];
    var running = 0;
    var mostAgain = 0;
    final service = CheckSourceService(
      sourceDao: dao,
      diagnostics: SourceCheckDiagnostics(directory: () async => dir),
      spawn: (source, config, timeout) async {
        final url = source.bookSourceUrl;
        final round = started.where((other) => other == url).length;
        started.add(url);
        running++;
        if (round > 0) mostAgain = math.max(mostAgain, running);
        final outcome = outcomes[url]?.elementAtOrNull(round);
        final result = Completer<SourceCheckIsolateResult?>();
        final checked = BookSource.fromJson(source.toJson())
          ..removeInvalidGroups()
          ..removeErrorComment();
        SourceCheckIsolateResult answer(CheckIssue? issue) {
          final message = issue == null ? '校驗成功' : composeIssueMessage([issue]);
          if (issue != null) {
            checked
              ..addHealthGroups(issue.health)
              ..addErrorComment(message);
          }
          return SourceCheckIsolateResult(
            stage: issue?.stage ?? 'done',
            message: message,
            isHealthy: issue == null,
            updatedSourceJson: checked.toJson(),
            logs: const [],
            discoveryOutage: issue?.discoveryOutage,
            readingOutage: issue?.readingOutage,
          );
        }

        void finish(SourceCheckIsolateResult? value) {
          if (result.isCompleted) return;
          running--;
          result.complete(value);
        }

        if (outcome is! _Stuck) {
          Timer(
            const Duration(milliseconds: 2),
            () => finish(switch (outcome) {
              _TimedOut() => null,
              _Failed(:final issue) => answer(issue),
              _ => answer(null),
            }),
          );
        }
        return SourceCheckIsolateHandle(
          result: result.future,
          abort: () => finish(null),
        );
      },
    );
    addTearDown(service.dispose);
    return (
      service: service,
      started: started,
      mostAtOnceAgain: () => mostAgain,
    );
  }

  final stageTimeout = _Failed(
    _caught(TimeoutException('搜尋正文檢查超時：超過 20 秒（校驗設定的時限）')),
  );

  test('sources that timed out in the first round are checked once more after '
      'the rest, two at a time, and count by the second result', () async {
    final urls = await store(20);
    final slow = urls.take(6).toList();
    final (:service, :started, :mostAtOnceAgain) = serviceWith({
      for (final (i, url) in slow.indexed)
        url: [i.isEven ? const _TimedOut() : stageTimeout, const _Healthy()],
    });
    final finished = <String>[];
    final results = <String>[];

    final report = await service.check(
      urls,
      onFinished: (url, _) => finished.add(url),
      onResult: (url, _) => results.add(url),
    );

    expect(report.healthyCount, 20);
    expect(report.entries.map((entry) => entry.sourceUrl), urls);
    expect(started.take(20).toSet(), urls.toSet(), reason: '其他的先跑完');
    expect(started.skip(20).toSet(), slow.toSet());
    expect(started, hasLength(26));
    expect(mostAtOnceAgain(), 2);
    expect(service.currentCount, 20);
    expect(finished, hasLength(20));
    expect(finished.toSet(), urls.toSet());
    expect(results, hasLength(20), reason: '整批修復只收定案的那一次');
    for (final url in slow) {
      expect((await dao.getByUrl(url))!.groupTags, isEmpty);
    }
  });

  test('a source that times out twice is marked once and not tried a third '
      'time, even when every source times out', () async {
    final urls = await store(3);
    final (:service, :started, mostAtOnceAgain: _) = serviceWith({
      for (final url in urls) url: const [_TimedOut(), _TimedOut(), _Healthy()],
    });
    var most = 0;
    service.addListener(() => most = math.max(most, service.currentCount));

    final report = await service.check(urls);

    expect(started, hasLength(6));
    expect(report.total, 3);
    expect(report.affectedCount, 3);
    expect(service.currentCount, 3);
    expect(most, 3);
    for (final url in urls) {
      expect(
        (await dao.getByUrl(url))!.hasGroupTag(timeoutSourceGroupTag),
        isTrue,
      );
    }
  });

  group('checked again after the first round:', () {
    for (final (name, error, again) in <(String, Object, bool)>[
      ('timed out', TimeoutException('搜尋檢查超時'), true),
      (
        'connection closed halfway',
        const HttpException(
          'Connection closed before full header was received',
        ),
        true,
      ),
      (
        'connection reset',
        const SocketException(
          'Read failed',
          osError: OSError('Connection reset by peer', 104),
        ),
        true,
      ),
      (
        'connection refused',
        const SocketException(
          'Connection refused',
          osError: OSError('Connection refused', 111),
        ),
        false,
      ),
      (
        'host not found',
        const SocketException("Failed host lookup: 's0.example'"),
        false,
      ),
      ('blocked by the site', SiteBlockedException(), false),
      ('rule broken', const FormatException('解析字串失敗'), false),
    ]) {
      for (final mode in CheckMode.values) {
        test('$name in ${mode.name}: ${again ? 'yes' : 'no'}', () async {
          final urls = await store(2);
          final (:service, :started, mostAtOnceAgain: _) = serviceWith({
            urls.first: [_Failed(_caught(error, mode: mode)), const _Healthy()],
          });
          final report = await service.check(urls);
          expect(started, hasLength(again ? 3 : 2));
          expect(report.affectedCount, again ? 0 : 1);
        });
      }
    }

    test('login required: no', () async {
      final urls = await store(2);
      final (:service, :started, mostAtOnceAgain: _) = serviceWith({
        urls.first: const [
          _Failed(
            CheckIssue(
              stage: 'content',
              message: '正文需要登入後閱讀',
              health: loginRequiredSourceHealth,
            ),
          ),
          _Healthy(),
        ],
      });
      await service.check(urls);
      expect(started, hasLength(2));
    });
  });

  test('a single source is not checked again', () async {
    final urls = await store(1);
    final (:service, :started, mostAtOnceAgain: _) = serviceWith({
      urls.single: const [_TimedOut(), _Healthy()],
    });
    final report = await service.check(urls);
    expect(started, hasLength(1));
    expect(report.affectedCount, 1);
  });

  test(
    'stopped while checking again, it ends at once: the ones waiting never '
    'start, only settled sources count, the others keep their marks',
    () async {
      final urls = await store(6);
      final (:service, :started, mostAtOnceAgain: _) = serviceWith({
        urls[0]: const [_TimedOut(), _TimedOut()],
        urls[1]: const [_TimedOut(), _Stuck()],
        urls[2]: const [_TimedOut(), _Stuck()],
        urls[3]: const [_TimedOut(), _Healthy()],
      });
      final finished = <String>[];
      final run = service.check(
        urls,
        onFinished: (url, _) => finished.add(url),
      );
      // 第二輪：0 定案，1、2 佔著兩個位置，3 還在排。
      await waitUntil(() => started.length == 9 && service.currentCount == 3);
      service.cancel();
      final report = await run.timeout(const Duration(seconds: 2));

      expect(started, hasLength(9), reason: '排著的不再開始');
      expect(report.plannedCount, 6);
      expect(report.total, 3);
      expect(service.currentCount, 3);
      expect(finished.toSet(), {urls[0], urls[4], urls[5]});
      expect(finished, hasLength(3));
      for (final url in [urls[1], urls[2], urls[3]]) {
        expect((await dao.getByUrl(url))!.groupTags, isEmpty);
      }
      expect(
        (await dao.getByUrl(urls[0]))!.hasGroupTag(timeoutSourceGroupTag),
        isTrue,
      );
    },
  );

  test('while checking again, everything settled so far is already stored, so '
      'a check the system kills there does not redo it', () async {
    final urls = await store(5);
    final (:service, :started, mostAtOnceAgain: _) = serviceWith({
      urls[0]: const [_TimedOut(), _TimedOut()],
      urls[1]: const [_TimedOut(), _Stuck()],
    });
    final finished = <String>[];
    final run = service.check(urls, onFinished: (url, _) => finished.add(url));
    await waitUntil(() => started.length == 7 && service.currentCount == 4);
    await waitUntil(() => finished.length == 4);
    expect(finished.toSet(), {urls[0], urls[2], urls[3], urls[4]});
    expect(
      (await dao.getByUrl(urls[0]))!.hasGroupTag(timeoutSourceGroupTag),
      isTrue,
    );
    service.cancel();
    await run;
    expect(finished, hasLength(4));
  });

  test('a repair batch takes the second result: passed then is healthy, '
      'timed out again goes on to the site check', () async {
    final urls = await store(3);
    final (:service, :started, mostAtOnceAgain: _) = serviceWith({
      urls[0]: const [_TimedOut(), _Healthy()],
      urls[1]: const [_TimedOut(), _TimedOut()],
    });
    GetIt.instance.registerSingleton<CheckSourceService>(service);
    final sites = <String>[];
    final batch = SourceRepairBatch(
      sources: await dao.getAll(),
      service: testAiService,
      checkSite: (source) async {
        sites.add(source.bookSourceUrl);
        return const SiteCheck(SiteVerdict.gone, '網域查不到');
      },
      markGone: (_, _) async {},
    );
    final done = <int>[];
    batch.addListener(() {
      if (batch.stage == RepairStage.checking) done.add(batch.stageDone);
    });
    await batch.start();

    expect(started, hasLength(5));
    expect(done, orderedEquals([...done]..sort()));
    expect(done.last, 3);
    expect(sites, [urls[1]]);
    final outcomes = {
      for (final item in batch.items) item.source.bookSourceUrl: item.outcome,
    };
    expect(outcomes, {
      urls[0]: RepairOutcome.healthy,
      urls[1]: RepairOutcome.siteGone,
      urls[2]: RepairOutcome.healthy,
    });
  });

  test('a source deleted or edited before its second check is dropped or '
      'checked as it is now', () async {
    final urls = await store(3);
    final gate = Completer<void>();
    final seen = <String>[];
    final service = CheckSourceService(
      sourceDao: dao,
      diagnostics: SourceCheckDiagnostics(directory: () async => dir),
      spawn: (source, config, timeout) async {
        seen.add(source.bookSourceName);
        final url = source.bookSourceUrl;
        final first = seen.length <= 3;
        return SourceCheckIsolateHandle(
          result: url == urls[2]
              ? gate.future.then((_) => _ok(source))
              : Future.value(first ? null : _ok(source)),
          abort: () {},
        );
      },
    );
    addTearDown(service.dispose);
    final run = service.check(urls);
    await waitUntil(() => seen.length == 3);
    await dao.deleteByUrls([urls[0]]);
    await dao.upsert((await dao.getByUrl(urls[1]))!..bookSourceName = '改過');
    gate.complete();
    final report = await run;

    expect(seen.skip(3), ['改過']);
    expect(service.currentCount, 3);
    expect(report.entries.map((entry) => entry.sourceName), ['改過', '源2']);
    expect(await dao.getByUrl(urls[0]), isNull);
  });

  test('with 600 sources, the result of every one of them can still be '
      'found, while the steps do not pile up', () async {
    final urls = await store(600);
    final service = CheckSourceService(
      sourceDao: dao,
      diagnostics: SourceCheckDiagnostics(directory: () async => dir),
      spawn: (source, config, timeout) async => SourceCheckIsolateHandle(
        result: Future.value(
          _ok(
            source,
            logs: [
              '⇒ 正在校驗 [${source.bookSourceName}] ...',
              for (var i = 0; i < 10; i++) '  ◇ 步驟 $i',
              '  ✓ [${source.bookSourceName}] 校驗成功',
            ],
          ),
        ),
        abort: () {},
      ),
    );
    addTearDown(service.dispose);
    await service.check(urls);

    final lines = [for (final log in service.logs) log.message];
    for (var i = 0; i < 600; i++) {
      expect(lines.where((line) => line.contains('✓ [源$i]')), hasLength(1));
    }
    expect(lines.length, lessThan(600 + 450));
    expect(lines, contains('  ◇ 步驟 0'), reason: '最近的步驟照留');
  });
}

SourceCheckIsolateResult _ok(
  BookSource source, {
  List<String> logs = const [],
}) => SourceCheckIsolateResult(
  stage: 'done',
  message: '校驗成功',
  isHealthy: true,
  updatedSourceJson: source.toJson(),
  logs: logs,
);
