import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/features/source_manager/source_check_job.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/source_check_status_bar.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';

class _FailingDao extends BookSourceDao {
  _FailingDao(super.db);
  Set<String> failing = {};
  Set<String> unreadable = {};
  Future<void> Function(String url)? onRead;
  bool listUnreadable = false;

  @override
  Future<List<BookSource>> getAllPart() async {
    if (listUnreadable) throw StateError('清單讀不到');
    return super.getAllPart();
  }

  @override
  Future<void> upsertAll(List<BookSource> sources) async {
    if (sources.any((source) => failing.contains(source.bookSourceUrl))) {
      throw StateError('資料庫寫不進去');
    }
    return super.upsertAll(sources);
  }

  @override
  Future<BookSource?> getByUrl(String url) async {
    await onRead?.call(url);
    if (unreadable.contains(url)) throw StateError('資料庫讀不到');
    return super.getByUrl(url);
  }
}

class _MemoryFile extends PausedWorkFile {
  _MemoryFile() : super('check_sources');
  String? text;
  bool closed = false;

  @override
  bool get isClosed => closed;
  @override
  void saveLater(String Function() encode) => text = encode();
  @override
  Future<void> close() async => closed = true;
}

/// 校驗結果沒存成功：進度留著，書源管理的膠囊說幾個沒存成功，按繼續只校驗那
/// 幾個。
void main() {
  late AppDatabase db;
  late _FailingDao dao;
  late CheckSourceService service;
  late List<String> checked;

  /// 第一次校驗逾時、要再校驗一次的書源。
  late Set<String> timeouts;
  Future<void> Function(String url)? onCheck;
  final urls = [for (var i = 0; i < 4; i++) 'https://s$i.example'];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = _FailingDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    await dao.upsertAll([
      for (final url in urls)
        BookSource(bookSourceUrl: url, bookSourceName: url),
    ]);
    checked = [];
    timeouts = {};
    onCheck = null;
    service = CheckSourceService(
      sourceDao: dao,
      spawn: (source, config, timeout) async {
        checked.add(source.bookSourceUrl);
        await onCheck?.call(source.bookSourceUrl);
        return SourceCheckIsolateHandle(
          result: Future.value(
            timeouts.remove(source.bookSourceUrl)
                ? null
                : SourceCheckIsolateResult(
                    stage: 'done',
                    message: '校驗成功',
                    isHealthy: true,
                    updatedSourceJson: source.toJson(),
                    logs: const [],
                  ),
          ),
          abort: () {},
        );
      },
    );
  });

  tearDown(() async {
    await PausedSourceCheck.instance.end();
    service.dispose();
    await db.close();
    await GetIt.instance.reset();
  });

  test('keeps the progress, says how many were not saved, and continue '
      'checks only those', () async {
    dao.failing = {urls[1], urls[2]};
    final file = _MemoryFile();
    final job = SourceCheckJob.of(service, SourceCheckPlan(urls), file: file);
    await job.run();

    expect(job.phase, WorkPhase.paused);
    expect(BackgroundWork.instance.isBusy, isFalse);
    expect(file.closed, isFalse);
    // App 重開後從存檔讀回來，說的一樣。
    final restored = SourceCheckPlan.decode(file.text!)!;
    expect(restored.remaining, [urls[1], urls[2]]);
    final plan = PausedSourceCheck.instance.plan!;
    for (final kept in [plan, restored]) {
      expect(sourceCheckPausedText(kept), '2 個沒存成功，校驗了 2／4 個');
    }

    checked.clear();
    dao.failing = {};
    final (kept, sameFile) = PausedSourceCheck.instance.take()!;
    await SourceCheckJob.of(service, kept, file: sameFile).run();
    expect(checked, [urls[1], urls[2]]);
    expect(PausedSourceCheck.instance.isPaused, isFalse);
    expect(file.closed, isTrue);
    expect(service.lastReport.healthyCount, 4);
    expect(service.lastReport.stopped, isFalse);
  });

  test('sources that cannot be read are left to do, the others are kept '
      'and nothing is marked as broken', () async {
    dao.unreadable = {urls[1]};
    final file = _MemoryFile();
    final job = SourceCheckJob.of(service, SourceCheckPlan(urls), file: file);
    await expectLater(job.run(), throwsA(isA<StateError>()));
    dao.unreadable = {};

    final plan = PausedSourceCheck.instance.plan!;
    expect(plan.remaining, [urls[1]]);
    expect(sourceCheckPausedText(plan), '已暫停，校驗了 3／4 個');
    for (final url in urls) {
      final saved = (await dao.getByUrl(url))!;
      expect(saved.groupTags, isEmpty);
      expect(saved.lastCheckTime, url == urls[1] ? 0 : greaterThan(0));
    }
  });

  group('the database fails halfway:', () {
    // 同時校驗八個：第九個以後的書源，讀的時候前面的已經有結果了。
    final many = [for (var i = 0; i < 10; i++) 'https://m$i.example'];

    setUp(
      () => dao.upsertAll([
        for (final url in many)
          BookSource(bookSourceUrl: url, bookSourceName: url),
      ]),
    );

    /// 校驗 [many]，存好的只有 [saved]、有結果卻沒存成功的是 [unsaved]：清單、
    /// 摘要、報告、膠囊與存檔說的都一樣，按繼續只補沒做完的。
    Future<void> expectTold(
      SourceCheckJob job,
      _MemoryFile file, {
      Set<String> saved = const {},
      required Set<String> unsaved,
      required bool throws,
      bool ended = false,
    }) async {
      if (throws) {
        await expectLater(job.run(), throwsA(isA<StateError>()));
      } else {
        await job.run();
      }
      dao
        ..failing = {}
        ..unreadable = {}
        ..onRead = null;
      onCheck = null;

      for (final url in many) {
        final progress = service.progressOf(url);
        expect(progress?.isFinal ?? false, saved.contains(url), reason: url);
        final source = (await dao.getByUrl(url))!;
        expect(source.lastCheckTime > 0, saved.contains(url), reason: url);
        expect(source.groupTags, isEmpty);
      }
      final report = service.lastReport;
      expect(report.unsaved, unsaved);
      expect({for (final entry in report.entries) entry.sourceUrl}, saved);
      final told = unsaved.isEmpty ? null : '${unsaved.length} 個沒存成功';
      expect(
        report.summary,
        startsWith('${told ?? '已結束'}，校驗了 ${saved.length}/10 個'),
      );
      expect(service.statusMsg, report.summary);
      expect(service.workPhase, isNull);
      expect(service.finishedRunCount, 1, reason: '清單照它重讀');

      expect(PausedSourceCheck.instance.isPaused, !ended);
      expect(file.closed, ended);
      if (ended) return;
      for (final plan in [
        PausedSourceCheck.instance.plan!,
        SourceCheckPlan.decode(file.text!)!,
      ]) {
        expect(plan.unsaved, unsaved);
        expect(plan.finished, saved);
        expect(
          sourceCheckPausedText(plan),
          '${told ?? '已暫停'}，校驗了 ${saved.length}／10 個',
        );
      }

      checked.clear();
      final (kept, sameFile) = PausedSourceCheck.instance.take()!;
      await SourceCheckJob.of(service, kept, file: sameFile).run();
      expect(checked.toSet(), many.toSet().difference(saved));
      expect(PausedSourceCheck.instance.isPaused, isFalse);
      expect(service.lastReport.healthyCount, 10);
      expect(service.lastReport.stopped, isFalse);
    }

    (SourceCheckJob, _MemoryFile) start() {
      final file = _MemoryFile();
      return (
        SourceCheckJob.of(service, SourceCheckPlan(many), file: file),
        file,
      );
    }

    void failFrom(String url, {required bool read, required bool write}) {
      onCheck = (checking) async {
        if (checking != url) return;
        if (read) dao.unreadable = many.toSet();
        if (write) dao.failing = many.toSet();
      };
    }

    test('neither reads nor writes', () async {
      final (job, file) = start();
      failFrom(many[0], read: true, write: true);
      await expectTold(job, file, unsaved: many.take(8).toSet(), throws: true);
    });

    test('no reads, so the results cannot be stored either', () async {
      final (job, file) = start();
      failFrom(many[0], read: true, write: false);
      await expectTold(job, file, unsaved: many.take(8).toSet(), throws: true);
    });

    test('one source cannot be read, the others are stored', () async {
      final (job, file) = start();
      dao.unreadable = {many[9]};
      await expectTold(
        job,
        file,
        saved: many.take(9).toSet(),
        unsaved: {},
        throws: true,
      );
    });

    test('no writes', () async {
      final (job, file) = start();
      failFrom(many[0], read: false, write: true);
      await expectTold(job, file, unsaved: many.toSet(), throws: false);
    });

    test('only once the timed out ones are checked again', () async {
      final (job, file) = start();
      timeouts = many.skip(6).toSet();
      onCheck = (url) async {
        // 第二次同時校驗兩個：再往後的讀不到。
        if (url != many[6] || timeouts.contains(url)) return;
        dao
          ..unreadable = many.toSet()
          ..failing = many.toSet();
      };
      await expectTold(
        job,
        file,
        saved: many.take(6).toSet(),
        unsaved: {many[6], many[7]},
        throws: true,
      );
    });

    for (final ended in [false, true]) {
      test('right when ${ended ? 'end' : 'pause'} is pressed', () async {
        final (job, file) = start();
        dao.onRead = (url) async {
          if (url != many[9] || dao.failing.isNotEmpty) return;
          await waitUntil(() => service.currentCount == 9);
          dao
            ..unreadable = many.toSet()
            ..failing = many.toSet();
          ended ? job.endFromSystem() : job.pauseFromSystem();
        };
        await expectTold(
          job,
          file,
          unsaved: many.take(9).toSet(),
          throws: true,
          ended: ended,
        );
      });
    }
  });

  group('continued after a failed save,', () {
    /// 第一次校驗：[urls] 的第二、三個沒存成功，回傳按了繼續的那一次。
    Future<(SourceCheckJob, _MemoryFile)> continued({
      Set<String> unreadable = const {},
    }) async {
      dao
        ..failing = {urls[1], urls[2]}
        ..unreadable = unreadable;
      final first = _MemoryFile();
      final run = SourceCheckJob.of(
        service,
        SourceCheckPlan(urls),
        file: first,
      ).run();
      unreadable.isEmpty
          ? await run
          : await expectLater(run, throwsA(isA<StateError>()));
      expect(PausedSourceCheck.instance.plan!.unsaved, {urls[1], urls[2]});
      dao
        ..failing = {}
        ..unreadable = {};
      final (plan, _) = PausedSourceCheck.instance.take()!;
      final file = _MemoryFile();
      return (SourceCheckJob.of(service, plan, file: file), file);
    }

    /// 報告、摘要、暫停中的膠囊與存檔說的是同一份。
    void expectSame(
      SourceCheckJob job,
      _MemoryFile file, {
      required Set<String> unsaved,
      required int checked,
      bool ended = false,
    }) {
      expect(service.lastReport.unsaved, unsaved);
      expect(job.plan.unsaved, unsaved);
      expect(
        service.statusMsg,
        startsWith('${unsaved.length} 個沒存成功，校驗了 $checked/4 個'),
      );
      expect(PausedSourceCheck.instance.isPaused, !ended);
      if (ended) return;
      expect(SourceCheckPlan.decode(file.text!)!.unsaved, unsaved);
      expect(
        sourceCheckPausedText(PausedSourceCheck.instance.plan!),
        startsWith('${unsaved.length} 個沒存成功，校驗了 $checked／4 個'),
      );
    }

    for (final ended in [false, true]) {
      test('still unreadable when ${ended ? 'end' : 'pause'} is pressed, the '
          'ones from before are told again', () async {
        final (job, file) = await continued();
        String? written;
        dao
          ..unreadable = urls.toSet()
          ..onRead = (_) async {
            if (job.phase.settling) return;
            ended ? job.endFromSystem() : job.pauseFromSystem();
            written = file.text;
          };
        await expectLater(job.run(), throwsA(isA<StateError>()));
        expectSame(
          job,
          file,
          unsaved: {urls[1], urls[2]},
          checked: 2,
          ended: ended,
        );
        expect(file.closed, ended);
        if (ended) expect(file.text, written, reason: '結束後不寫續跑檔');
      });
    }

    test('one saved, one unreadable and a new one not saved', () async {
      final (job, file) = await continued(unreadable: {urls[3]});
      dao
        ..unreadable = {urls[2]}
        ..failing = {urls[3]};
      await expectLater(job.run(), throwsA(isA<StateError>()));
      expectSame(job, file, unsaved: {urls[2], urls[3]}, checked: 2);
      expect(
        {for (final entry in service.lastReport.entries) entry.sourceUrl},
        {urls[0], urls[1]},
      );
    });

    test(
      'deleted or replaced ones are no longer waiting to be saved',
      () async {
        final (job, file) = await continued(unreadable: {urls[3]});
        await dao.deleteByUrl(urls[1]);
        dao.failing = {urls[3]};
        onCheck = (url) async {
          if (url != urls[2]) return;
          await dao.upsert(
            BookSource(
              bookSourceUrl: url,
              bookSourceName: url,
              searchUrl: '/new?q={{key}}',
            ),
          );
        };
        await job.run();
        expectSame(job, file, unsaved: {urls[3]}, checked: 3);
        expect(service.lastReport.skipped, 2);
      },
    );

    test(
      'one found deleted while pausing is no longer waiting either',
      () async {
        final (job, _) = await continued();
        await dao.deleteByUrl(urls[1]);
        dao.onRead = (_) async => job.pauseFromSystem();
        await job.run();
        expect(service.lastReport.unsaved, {urls[2]});
        expect(PausedSourceCheck.instance.plan!.unsaved, {urls[2]});
      },
    );
  });

  test('an error while handing over the unsaved ones does not hide the '
      'read error or the report', () async {
    dao
      ..failing = urls.toSet()
      ..unreadable = {urls[3]};
    (WorkPhase?, String)? told;
    Object? error;
    StackTrace? stack;
    try {
      await service.check(
        urls,
        onUnsaved: (_) {
          told = (service.workPhase, service.statusMsg);
          throw ArgumentError('交出名單出錯');
        },
      );
    } catch (caught, trace) {
      (error, stack) = (caught, trace);
    }
    expect(error, isA<StateError>());
    expect('$stack', contains('getByUrl'));
    expect(told!.$1, isNull);
    expect(told!.$2, startsWith('3 個沒存成功，校驗了 0/4 個'));
    expect(service.lastReport.unsaved, urls.take(3).toSet());

    dao
      ..failing = {}
      ..unreadable = {};
    expect((await service.check(urls)).healthyCount, 4);
  });

  testWidgets('the list cannot be read again either: no row keeps spinning, '
      'and what to check again is kept', (tester) async {
    GetIt.instance.registerSingleton<CheckSourceService>(service);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SourceManagerPage(),
      ),
    );
    const frame = Duration(milliseconds: 100);
    await pumpUntil(
      tester,
      () => find.text(urls[0]).evaluate().isNotEmpty,
      what: '書源清單',
      frame: frame,
    );
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text(urls[0]).first),
      listen: false,
    );
    timeouts = {urls[0]};
    dao.unreadable = {urls[3]};
    onCheck = (_) async => dao
      ..listUnreadable = true
      ..unreadable = urls.toSet()
      ..failing = urls.toSet();
    Object? error;
    var done = false;
    final run = SourceCheckJob.of(
      service,
      SourceCheckPlan(urls),
      file: _MemoryFile(),
    ).run().catchError((Object e) => error = e).whenComplete(() => done = true);
    await pumpUntil(
      tester,
      () => done && provider.loadErrorMessage != null,
      what: '清單重讀失敗',
      frame: frame,
    );
    await run;
    await tester.pump(const Duration(seconds: 1));

    expect(error, isA<StateError>());
    expect(provider.pausedCheck.plan!.awaitingRecheck, {urls[0]});
    expect(find.text(urls[0]), findsWidgets);
    expect(find.textContaining('2 個沒存成功'), findsOneWidget);
    expect(find.text('等待重新校驗'), findsNothing);
    expect(find.text('校驗成功'), findsNothing);

    await tester.tap(
      find.descendant(
        of: find.byType(SourceCheckStatusBar),
        matching: find.text('結束'),
      ),
    );
    await settleIo(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('等待重新校驗'), findsNothing);
    expect(find.textContaining('2 個沒存成功'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('ended while paused, the summary counts the skipped ones too', () async {
    final plan = SourceCheckPlan(urls, finished: {urls[0]});
    PausedSourceCheck.instance.hold(plan, _MemoryFile());
    expect(sourceCheckPausedText(plan), '已暫停，校驗了 1／4 個，略過 1 個');
    await PausedSourceCheck.instance.end(service: service);
    expect(service.lastReport.summary, startsWith('已結束，校驗了 1/4 個'));
    expect(service.lastReport.summary, endsWith('略過 1'));
  });

  test('paused while results cannot be saved, it says so until they are, and '
      'ending says it too', () async {
    dao.failing = {urls[1]};
    final job = SourceCheckJob.of(
      service,
      SourceCheckPlan(urls),
      file: _MemoryFile(),
    );
    onCheck = (url) async {
      if (url == urls[3]) job.pauseFromSystem();
    };
    await job.run();
    final plan = PausedSourceCheck.instance.plan!;
    expect(plan.unsaved, {urls[1]});
    expect(sourceCheckPausedText(plan), startsWith('1 個沒存成功，校驗了 '));

    await PausedSourceCheck.instance.end(service: service);
    expect(service.lastReport.summary, startsWith('1 個沒存成功，校驗了 '));
  });

  test('a source replaced during the check is counted as skipped while '
      'paused', () async {
    final job = SourceCheckJob.of(
      service,
      SourceCheckPlan(urls),
      file: _MemoryFile(),
    );
    onCheck = (url) async {
      if (url == urls[0]) {
        await dao.upsert(
          BookSource(
            bookSourceUrl: url,
            bookSourceName: url,
            searchUrl: '/new?q={{key}}',
          ),
        );
      }
    };
    dao.failing = {urls[1]};
    await job.run();
    final plan = PausedSourceCheck.instance.plan!;
    expect(sourceCheckPausedText(plan), '1 個沒存成功，校驗了 3／4 個，略過 1 個');
    expect(service.lastReport.summary, startsWith('1 個沒存成功，校驗了 3/4 個'));
    expect(service.lastReport.summary, endsWith('略過 1'));
  });

  test('a source whose address ends with a space is the one that is checked, '
      'not the other one on the same site', () async {
    final spaced = '${urls[0]} ';
    await dao.upsert(BookSource(bookSourceUrl: spaced, bookSourceName: '漫畫'));
    final file = _MemoryFile();
    await SourceCheckJob.of(
      service,
      SourceCheckPlan([spaced, ' ']),
      file: file,
    ).run();

    expect(checked, [spaced]);
    expect(PausedSourceCheck.instance.isPaused, isFalse);
    expect(file.closed, isTrue);
    expect(service.lastReport.healthyCount, 1);
    expect(service.lastReport.stopped, isFalse);
    expect((await dao.getByUrl(spaced))!.lastCheckTime, greaterThan(0));
    expect((await dao.getByUrl(urls[0]))!.lastCheckTime, 0);
  });

  test('a spaced address that could not be saved is checked again on '
      'continue', () async {
    final spaced = '${urls[0]} ';
    await dao.upsert(BookSource(bookSourceUrl: spaced, bookSourceName: '漫畫'));
    dao.failing = {spaced};
    await SourceCheckJob.of(
      service,
      SourceCheckPlan([spaced, urls[1]]),
      file: _MemoryFile(),
    ).run();
    expect(PausedSourceCheck.instance.plan!.unsaved, {spaced});

    dao.failing = {};
    checked.clear();
    final (kept, file) = PausedSourceCheck.instance.take()!;
    await SourceCheckJob.of(service, kept, file: file).run();
    expect(checked, [spaced]);
    expect(PausedSourceCheck.instance.isPaused, isFalse);
    expect((await dao.getByUrl(spaced))!.lastCheckTime, greaterThan(0));
  });

  test('progress saved by an older version, with the space cut off, checks '
      'that source again', () {
    final spaced = '${urls[0]} ';
    final saved = SourceCheckPlan(
      [spaced, urls[1]],
      finished: {urls[0], urls[1]},
    );
    final restored = SourceCheckPlan.decode(saved.encode())!;
    expect(restored.finished, {urls[1]});
    expect(restored.remaining, [spaced]);
  });
}
