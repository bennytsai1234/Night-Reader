import 'package:drift/native.dart';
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
import 'package:night_reader/features/source_manager/widgets/source_check_status_bar.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingDao extends BookSourceDao {
  _FailingDao(super.db);
  Set<String> failing = {};
  Set<String> unreadable = {};

  @override
  Future<void> upsertAll(List<BookSource> sources) async {
    if (sources.any((source) => failing.contains(source.bookSourceUrl))) {
      throw StateError('資料庫寫不進去');
    }
    return super.upsertAll(sources);
  }

  @override
  Future<BookSource?> getByUrl(String url) {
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
    service = CheckSourceService(
      sourceDao: dao,
      spawn: (source, config, timeout) async {
        checked.add(source.bookSourceUrl);
        return SourceCheckIsolateHandle(
          result: Future.value(
            SourceCheckIsolateResult(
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
    expect(SourceCheckPlan.decode(file.text!)!.remaining, [urls[1], urls[2]]);
    final plan = PausedSourceCheck.instance.plan!;
    expect(sourceCheckPausedText(plan), '2 個沒存成功，校驗了 2／4 個');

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

  test('ended while paused, the summary counts the skipped ones too', () async {
    final plan = SourceCheckPlan(urls, finished: {urls[0]});
    PausedSourceCheck.instance.hold(plan, _MemoryFile());
    expect(sourceCheckPausedText(plan), '已暫停，校驗了 1／4 個');
    await PausedSourceCheck.instance.end(service: service);
    expect(service.lastReport.summary, startsWith('已結束，校驗了 1/4 個'));
    expect(service.lastReport.summary, endsWith('略過 1'));
  });
}
