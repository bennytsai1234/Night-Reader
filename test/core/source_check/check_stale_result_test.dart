import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/ai_repair_apply.dart';
import 'package:night_reader/core/ai_repair/ai_repair_prompt.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/source_check/source_check_verdict.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_ai.dart';

const _url = 'https://a.example';

BookSource _source({String url = _url, String search = '/old?q={{key}}'}) =>
    BookSource(
      bookSourceUrl: url,
      bookSourceName: '甲',
      searchUrl: search,
      ruleSearch: SearchRule(bookList: 'class.book', name: 'a@text'),
      lastUpdateTime: 1000,
    );

/// 匯入進來的新版：同網址、規則不同、更新時間較晚。
BookSource _newer({String url = _url}) =>
    _source(url: url, search: '/new?q={{key}}')..lastUpdateTime = 2000;

/// 數一輪校驗讀了幾次書源、寫了幾次。
class _CountingDao extends BookSourceDao {
  _CountingDao(super.db);
  int reads = 0;
  int writes = 0;

  @override
  Future<BookSource?> getByUrl(String url) {
    reads++;
    return super.getByUrl(url);
  }

  @override
  Future<void> upsertAll(List<BookSource> sources) {
    writes++;
    return super.upsertAll(sources);
  }
}

/// 校驗或 AI 修復途中，書源被匯入、同步或編輯換成新的規則：舊規則的結果不能
/// 寫進新版的書源與書架。只改名稱、分組、開關的不是換版，結果照寫。
void main() {
  late AppDatabase db;
  late _CountingDao dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await GetIt.instance.unregister<BookSourceDao>();
    dao = _CountingDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    await dao.upsert(_source());
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<BookSource> stored() async => (await dao.getByUrl(_url))!;

  /// 校驗出搜尋失效；[type] 是照正文改寫的類型。
  SourceCheckIsolateResult broken(BookSource source, {int? type}) {
    final checked = BookSource.fromJson(source.toJson())
      ..removeInvalidGroups()
      ..removeErrorComment()
      ..addHealthGroups(searchRuleBrokenHealth)
      ..addErrorComment('搜尋連結規則為空');
    if (type != null) {
      checked
        ..bookSourceType = type
        ..lastUpdateTime = 1900;
    }
    return SourceCheckIsolateResult(
      stage: 'search',
      message: '搜尋連結規則為空',
      isHealthy: false,
      updatedSourceJson: checked.toJson(),
      logs: const [],
    );
  }

  /// 校驗 [urls]，[_url] 第 [round] 次校驗途中做 [meanwhile]；之前幾次逾時。
  Future<
    ({
      SourceCheckReport report,
      CheckSourceService service,
      Map<String, SourceCheckEntry?> finished,
    })
  >
  checkWhile(
    Future<void> Function() meanwhile, {
    List<String> urls = const [_url],
    int round = 1,
    SourceCheckIsolateResult? Function(BookSource source)? result,
    Object? error,
    Future<void> Function()? beforeWrite,
  }) async {
    var checks = 0;
    final service = CheckSourceService(
      sourceDao: dao,
      spawn: (source, config, timeout) async {
        final asked = source.bookSourceUrl == _url;
        if (asked) checks++;
        return SourceCheckIsolateHandle(
          result: () async {
            if (!asked) return broken(source);
            if (checks < round) return null;
            await meanwhile();
            if (error != null) throw error;
            return result == null ? broken(source) : result(source);
          }(),
          abort: () {},
        );
      },
    );
    addTearDown(service.dispose);
    final finished = <String, SourceCheckEntry?>{};
    final report = await service.check(
      urls,
      onFinished: (url, entry) => finished[url] = entry,
    );
    return (report: report, service: service, finished: finished);
  }

  void expectUntouched(BookSource saved) {
    expect(saved.searchUrl, '/new?q={{key}}');
    expect(saved.bookSourceGroup, isNull);
    expect(saved.bookSourceComment, isNull);
    expect(saved.bookSourceType, 0);
    expect(saved.lastUpdateTime, 2000);
    expect(saved.lastCheckTime, 0, reason: '新版還沒校驗過');
  }

  group('replaced by newer rules while being checked', () {
    test('a failed search does not mark the new version, and the report, the '
        'progress and a later resume do not count it as broken', () async {
      final run = await checkWhile(() => dao.upsert(_newer()));

      expectUntouched(await stored());
      expect(run.report.entries, isEmpty);
      expect(run.service.progressOf(_url), isNull);
      expect(run.finished, {_url: null}, reason: '算校驗完，接著做時不重校');
      expect(
        run.service.logs.map((log) => log.message),
        contains(contains('結果不算')),
      );
    });

    test(
      'a result still waiting to be written does not mark it either',
      () async {
        const slow = 'https://b.example';
        await dao.upsert(_source(url: slow));
        final aDone = Completer<void>();
        final release = Completer<void>();
        final service = CheckSourceService(
          sourceDao: dao,
          spawn: (source, config, timeout) async => SourceCheckIsolateHandle(
            result: source.bookSourceUrl == _url
                ? Future.value(broken(source)).whenComplete(aDone.complete)
                : release.future.then((_) => broken(source)),
            abort: () {},
          ),
        );
        addTearDown(service.dispose);
        final run = service.check([_url, slow]);
        await aDone.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await dao.upsert(_newer());
        release.complete();
        final report = await run;

        expectUntouched(await stored());
        expect(report.entries.map((entry) => entry.sourceUrl), [slow]);
        expect(
          (await dao.getByUrl(slow))!.hasGroupTag(searchBrokenSourceGroupTag),
          isTrue,
          reason: '同一批的其他書源照寫',
        );
      },
    );

    test('a second timeout does not disable the new version', () async {
      const other = 'https://b.example';
      await dao.upsert(_source(url: other));
      final run = await checkWhile(
        () => dao.upsert(_newer()),
        urls: [_url, other],
        round: 2,
        result: (_) => null,
      );

      final saved = await stored();
      expectUntouched(saved);
      expect(saved.runtimeHealth.allowsSearch, isTrue);
      expect(saved.runtimeHealth.allowsReading, isTrue);
      expect(run.service.progressOf(_url), isNull);
      expect(
        run.service.logs.map((log) => log.message),
        isNot(contains(contains('✕ [甲] 校驗超時'))),
      );
      expect(run.report.entries.map((entry) => entry.sourceUrl), [other]);
    });

    test('a check that broke does not quarantine the new version', () async {
      final run = await checkWhile(
        () => dao.upsert(_newer()),
        error: SourceCheckBroken(StateError('worker')),
      );

      expectUntouched(await stored());
      expect(run.report.entries, isEmpty);
    });

    test('a changed kind does not turn the new version and its books into '
        'comics', () async {
      final books = BookDao(db);
      await books.upsert(
        Book(bookUrl: '$_url/1', name: '書', origin: _url, isInBookshelf: true),
      );
      await checkWhile(
        () => dao.upsert(_newer()),
        result: (source) => broken(source, type: 2),
      );

      expectUntouched(await stored());
      final book = (await books.getByUrl('$_url/1'))!;
      expect(BookSourceKind.ofBookType(book.type), BookSourceKind.novel);
    });

    test('stopping while the result is on its way does not mark the new '
        'version', () async {
      const slow = 'https://b.example';
      await dao.upsert(_source(url: slow));
      final aDone = Completer<void>();
      final stopped = Completer<SourceCheckIsolateResult?>();
      final service = CheckSourceService(
        sourceDao: dao,
        spawn: (source, config, timeout) async => SourceCheckIsolateHandle(
          result: source.bookSourceUrl == _url
              ? Future.value(broken(source)).whenComplete(aDone.complete)
              : stopped.future,
          abort: () => stopped.complete(null),
        ),
      );
      addTearDown(service.dispose);
      final run = service.check([_url, slow]);
      await aDone.future;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await dao.upsert(_newer());
      service.cancel();
      final report = await run;

      expectUntouched(await stored());
      expect(report.entries, isEmpty);
      expect(report.stopped, isTrue);
    });
  });

  group('still the same rules', () {
    Future<void> expectMarked(Future<void> Function() meanwhile) async {
      final run = await checkWhile(
        meanwhile,
        result: (source) => broken(source, type: 2),
      );
      final saved = await stored();
      expect(saved.hasGroupTag(searchBrokenSourceGroupTag), isTrue);
      expect(saved.errorComment, '搜尋連結規則為空');
      expect(saved.bookSourceType, 2);
      expect(saved.lastCheckTime, greaterThan(0));
      expect(run.report.affectedCount, 1);
      expect(run.finished[_url], isNotNull);
    }

    test('renamed, regrouped, switched and sorted by the user, the result is '
        'written next to those changes', () async {
      await expectMarked(
        () async => dao.upsert(
          (await stored())
            ..bookSourceName = '改過的名稱'
            ..bookSourceGroup = '精選'
            ..bookSourceComment = '自己寫的'
            ..variableComment = '說明'
            ..enabled = false
            ..enabledExplore = false
            ..customOrder = 7
            ..weight = 3
            ..respondTime = 5,
        ),
      );
      final saved = await stored();
      expect(saved.bookSourceName, '改過的名稱');
      expect(saved.hasGroupTag('精選'), isTrue);
      expect(saved.bookSourceComment, contains('自己寫的'));
      expect(saved.enabled, isFalse);
      expect(saved.customOrder, 7);
    });

    test('imported again with the same rules, the result is written', () async {
      await expectMarked(() => dao.upsert(_source()..lastUpdateTime = 2000));
    });

    test('login data saved by the check itself is not a new version', () async {
      await expectMarked(() async {
        final checked = await stored();
        await checked.putLoginInfo('{"user":"u"}');
        await checked.setVariable('v');
      });
    });
  });

  test('a source deleted meanwhile is not written back', () async {
    final run = await checkWhile(() => dao.deleteByUrl(_url));
    expect(await dao.getByUrl(_url), isNull);
    expect(run.report.entries, isEmpty);
  });

  test('a whole batch still reads each source twice and writes in one go per '
      '16', () async {
    final urls = [for (var i = 0; i < 32; i++) 'https://s$i.example'];
    await dao.upsertAll([for (final url in urls) _source(url: url)]);
    dao
      ..reads = 0
      ..writes = 0;
    await checkWhile(() async {}, urls: urls);
    expect(dao.reads, 64, reason: '開始讀一次、寫回前核對一次');
    expect(dao.writes, 2);
  });

  group('AI marks that arrive late', () {
    final marks = <String, Future<void> Function()>{
      '「發現失效」': () => markAiUnfixable(_source(), aiDiscoveryUnstable),
      '「AI 修不好」': () => markAiUnfixable(_source(), 'site_unstable'),
      '「網站失效」': () => markSiteGone(_source(), '網域查不到'),
    };
    for (final MapEntry(key: name, value: mark) in marks.entries) {
      test('$name does not change the new version', () async {
        await dao.upsert(
          _newer()
            ..addHealthGroups(searchRuleBrokenHealth)
            ..addErrorComment('新版搜尋失敗'),
        );
        await expectLater(mark(), throwsA(isA<AiRepairConflict>()));
        final saved = await stored();
        expect(saved.hasGroupTag(searchBrokenSourceGroupTag), isTrue);
        expect(saved.errorComment, '新版搜尋失敗');
        expect(saved.runtimeHealth.allowsSearch, isFalse);
        expect(saved.hasGroupTag(aiUnfixableSourceGroupTag), isFalse);
      });

      test('$name is written when only the name and group changed', () async {
        await dao.upsert(
          _source()
            ..bookSourceName = '改過的名稱'
            ..bookSourceGroup = '精選',
        );
        await mark();
        final saved = await stored();
        expect(saved.hasGroupTag(abnormalSourceGroupTag), isTrue);
        expect(saved.hasGroupTag('精選'), isTrue);
        expect(saved.bookSourceName, '改過的名稱');
      });
    }

    test(
      'a batch does not report the replaced source as a dead site',
      () async {
        final batch = SourceRepairBatch(
          sources: [_source()],
          service: testAiService,
          recheck: (urls, _, _) async => [
            for (final url in urls)
              SourceCheckEntry(
                sourceUrl: url,
                sourceName: '甲',
                stage: 'search',
                message: '搜尋失敗',
                health: searchRuleBrokenHealth,
              ),
          ],
          checkSite: (_) async {
            await dao.upsert(_newer());
            return const SiteCheck(SiteVerdict.gone, '網域查不到');
          },
        );
        addTearDown(batch.dispose);
        await batch.start();

        expectUntouched(await stored());
        expect(batch.items.single.outcome, RepairOutcome.notTried);
        expect(batch.items.single.detail, contains('換過規則'));
        expect(batch.goneLeft, isEmpty);
      },
    );

    test(
      'a dead site whose mark could not be saved is not reported as done',
      () async {
        final batch = SourceRepairBatch(
          sources: [_source()..lastCheckTime = 0],
          service: testAiService,
          recheck: (urls, _, _) async => [
            for (final url in urls)
              SourceCheckEntry(
                sourceUrl: url,
                sourceName: '甲',
                stage: 'search',
                message: '搜尋失敗',
                health: searchRuleBrokenHealth,
              ),
          ],
          checkSite: (_) async => const SiteCheck(SiteVerdict.gone, '網域查不到'),
          markGone: (_, _) async => throw StateError('資料庫寫不進去'),
          session: (_, _) => throw StateError('這裡不送 AI'),
        );
        addTearDown(batch.dispose);
        await batch.start();

        expect(batch.items.single.outcome, RepairOutcome.notTried);
        expect(batch.goneLeft, isEmpty);
      },
    );
  });
}
