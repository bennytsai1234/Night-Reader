import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/agent_loop.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/source_site.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_apply.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';

import '../../support/fake_ai.dart';

BookSource _source(String url, {String content = 'id.old@text'}) => BookSource(
  bookSourceUrl: url,
  bookSourceName: url.split('//').last,
  searchUrl: '${url.split('#').first}/s?q={{key}}',
  ruleContent: ContentRule(content: content),
);

const _broken = SourceRuntimeHealth(
  category: SourceHealthCategory.contentBroken,
  label: '正文失效',
  description: '',
  allowsSearch: false,
  allowsReading: false,
  cleanupCandidate: false,
  quarantined: true,
);

const _login = SourceRuntimeHealth(
  category: SourceHealthCategory.loginRequired,
  label: '需要登入',
  description: '',
  allowsSearch: true,
  allowsReading: true,
  cleanupCandidate: false,
  quarantined: false,
);

SourceCheckEntry _entry(String url, SourceRuntimeHealth health) =>
    SourceCheckEntry(
      sourceUrl: url,
      sourceName: url,
      stage: 'content',
      message: '正文為空',
      health: health,
    );

/// 正文規則是 class.txt@text、或網址換到 new.example 的才算修好。
bool _good(BookSource source) =>
    source.ruleContent?.content == 'class.txt@text' ||
    source.bookSourceUrl.contains('new.example');

/// [type] 給了時校驗照正文改寫書源類型（ADR 0051）。
SourceCheckIsolateResult _checked(BookSource source, {int? type}) {
  final healthy = _good(source);
  final copy = BookSource.fromJson(source.toJson())
    ..addHealthGroups(healthy ? SourceRuntimeHealth.healthy : _broken);
  if (type != null) copy.bookSourceType = type;
  return SourceCheckIsolateResult(
    stage: healthy ? 'done' : 'content',
    message: healthy ? '校驗成功' : '正文為空',
    isHealthy: healthy,
    updatedSourceJson: copy.toJson(),
    logs: const [],
    diagnostics: const [],
  );
}

SourceProbeReport _probe(BookSource source) => _good(source)
    ? const SourceProbeReport(
        logs: [(40, '︽正文頁解析完成 (內容長度: 3214)'), (1000, '︽解析完成')],
        contentUsable: true,
        requests: [],
      )
    : const SourceProbeReport(logs: [(-1, '❌ 正文為空')], requests: []);

final _fix = jsonEncode({
  'action': 'submit',
  'patch': {
    'ruleContent': {'content': 'class.txt@text'},
  },
});
final _giveUp = jsonEncode({
  'action': 'give_up',
  'why': 'site_gone',
  'reason': '網站關了',
});

AiRepairSession _session(
  BookSource source,
  AiRepairBackups backups,
  AgentAsk ask,
) => AiRepairSession(
  source: source,
  service: testAiService,
  check: (source, _) async => _checked(source),
  probe: (source, _, {start}) async => _probe(source),
  ask: ask,
  secrets: (_) async => const {},
  backups: backups,
);

void main() {
  late List<BookSource> saved;
  late List<String> gone;
  late List<String> unfixable;
  late List<String> asked;
  late List<String> rechecked;
  late List<String> checkedOriginals;
  late List<List<String>> deleted;
  late List<BookSource> originals;
  late AiRepairBackups backups;

  setUp(() async {
    final file = await AiRepairBackups.file();
    if (file.existsSync()) file.deleteSync();
    backups = AiRepairBackups();
    saved = [];
    gone = [];
    unfixable = [];
    asked = [];
    rechecked = [];
    checkedOriginals = [];
    deleted = [];
    originals = [];
  });

  test('整批每個網站各有一件修復，都沿用開始時的偏好', () async {
    SharedPreferences.setMockInitialValues({});
    await NetworkService().init(ephemeral: true);
    final b = SourceRepairBatch(
      sources: [
        _source('https://first.example'),
        _source('https://first.example#2'),
        _source('https://second.example'),
      ],
      service: testAiService,
      preference: '規則盡量簡短',
      aiConcurrency: 1,
      recheck: (urls, _, _) async => [
        for (final url in urls) _entry(url, _broken),
      ],
      checkSite: (_) async => const SiteCheck(SiteVerdict.alive, '網站正常回應'),
    );
    addTearDown(b.dispose);
    // 保留正式的建工作流程。每站建立後立即結束，不啟動實際校驗和網路請求。
    final started = <AiRepairSession>{};
    b.addListener(() {
      for (final item in b.items) {
        final session = item.session;
        if (session != null && started.add(session)) session.stop();
      }
    });
    await b.start();
    expect(
      started.map((s) => Uri.parse(s.job.original.bookSourceUrl).host),
      unorderedEquals(['first.example', 'second.example']),
    );
    for (final session in started) {
      expect(session.preference, '規則盡量簡短');
      await session.log.file();
    }
  });

  SourceRepairBatch batch(
    List<BookSource> sources, {
    Map<String, SourceRuntimeHealth> recheck = const {},
    Map<String, int> retype = const {},
    Map<String, SiteCheck> sites = const {},
    List<String> Function(String url)? replies,
    DateTime Function()? now,
    int aiConcurrency = SourceRepairBatch.defaultAiConcurrency,
    Future<void> Function()? beforeAsk,
    void Function()? onSaved,
    Object? shareConflict,
    Map<String, RepairDone> done = const {},
    Set<String> reusedAlready = const {},
  }) {
    return SourceRepairBatch(
      sources: sources,
      service: testAiService,
      now: now,
      aiConcurrency: aiConcurrency,
      done: done,
      reused: reusedAlready,
      recheck: (urls, _, onResult) async {
        rechecked.addAll(urls);
        for (final url in urls) {
          final source = sources.firstWhere((s) => s.bookSourceUrl == url);
          if ((recheck[url] ?? _broken) != SourceRuntimeHealth.healthy) {
            onResult(url, _checked(source, type: retype[url]));
          }
        }
        return [for (final url in urls) _entry(url, recheck[url] ?? _broken)];
      },
      checkSite: (source) async =>
          sites[siteKey(source)] ??
          const SiteCheck(SiteVerdict.alive, '網站正常回應'),
      check: (source, _) async => _checked(source),
      save: (repaired, original) async {
        if (shareConflict != null) throw shareConflict;
        saved.add(repaired);
      },
      markGone: (source, site) async => gone.add(source.bookSourceUrl),
      markUnfixable: (source, _) async => unfixable.add(source.bookSourceUrl),
      delete: (urls, _) async {
        deleted.add(urls.toList());
        return urls;
      },
      session: (source, item) {
        final answers = replies?.call(source.bookSourceUrl) ?? [_fix];
        var next = 0;
        return AiRepairSession(
          source: source,
          service: testAiService,
          priorCheck: item.priorCheck,
          check: (s, _) async {
            if (identical(s, source)) checkedOriginals.add(s.bookSourceUrl);
            return _checked(s);
          },
          probe: (s, _, {start}) async => _probe(s),
          ask: (_, _) async {
            await beforeAsk?.call();
            asked.add(source.bookSourceUrl);
            return fakeAiReply(answers[next++ % answers.length]);
          },
          apply: (repaired, original) async {
            originals.add(original);
            saved.add(repaired);
            onSaved?.call();
          },
          secrets: (_) async => const {},
          backups: backups,
          recheckDelay: Duration.zero,
        );
      },
    );
  }

  test(
    'sources that pass the recheck, or need login, are not repaired',
    () async {
      final b = batch(
        [_source('https://ok.example'), _source('https://login.example')],
        recheck: {
          'https://ok.example': SourceRuntimeHealth.healthy,
          'https://login.example': _login,
        },
      );

      await b.start();

      expect(
        [for (final item in b.items) item.outcome],
        [RepairOutcome.healthy, RepairOutcome.skipped],
      );
      expect(asked, isEmpty);
      expect(b.isFinished, isTrue);
    },
  );

  test('the AI repairs as many sites at once as the batch is given', () async {
    // 實跑測試照服務調同時修幾個網站（NR_AI_CONCURRENCY），App 用預設值。
    Future<int> mostAtOnce(int? concurrency) async {
      var running = 0;
      var most = 0;
      final b = batch(
        [for (var i = 0; i < 6; i++) _source('https://s$i.example')],
        aiConcurrency: concurrency ?? SourceRepairBatch.defaultAiConcurrency,
        beforeAsk: () async {
          most = ++running > most ? running : most;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          running--;
        },
      );
      await b.start();
      return most;
    }

    expect(await mostAtOnce(null), SourceRepairBatch.defaultAiConcurrency);
    expect(await mostAtOnce(5), 5);
  });

  test('a site that is gone is marked, without asking the AI', () async {
    final b = batch(
      [_source('https://gone.example#a'), _source('https://gone.example#b')],
      sites: {'gone.example': const SiteCheck(SiteVerdict.gone, '網域查不到')},
    );

    await b.start();

    expect(b.count(RepairOutcome.siteGone), 2);
    expect(gone, ['https://gone.example#a', 'https://gone.example#b']);
    expect(asked, isEmpty);
  });

  test('a site that moved is tried at its new address first', () async {
    final b = batch(
      [_source('https://www.old.example#mark')],
      sites: {
        'www.old.example': const SiteCheck(
          SiteVerdict.moved,
          '首頁轉到 www.new.example',
          movedTo: 'https://www.new.example',
        ),
      },
    );

    await b.start();

    final item = b.items.single;
    expect(item.outcome, RepairOutcome.moved);
    expect(item.source.bookSourceUrl, 'https://www.new.example#mark');
    expect(item.source.searchUrl, 'https://www.new.example/s?q={{key}}');
    expect(asked, isEmpty);
  });

  test('the AI fixes one source per site and the rest of the site borrows '
      'the fix', () async {
    final b = batch([
      _source('https://www.site.example#a'),
      _source('https://www.site.example#b'),
      _source('https://other.example'),
    ]);

    await b.start();

    expect(
      [for (final item in b.items) item.outcome],
      [RepairOutcome.aiFixed, RepairOutcome.shared, RepairOutcome.aiFixed],
    );
    expect(asked.toSet(), {
      'https://www.site.example#a',
      'https://other.example',
    });
    final borrowed = b.items[1].source;
    expect(borrowed.bookSourceName, 'www.site.example#b');
    expect(borrowed.ruleContent?.content, 'class.txt@text');
  });

  test('when the AI cannot fix a site, the rest of the site says so', () async {
    final b = batch([
      _source('https://site.example#a'),
      _source('https://site.example#b'),
    ], replies: (_) => [_giveUp]);

    await b.start();

    expect(b.items.first.outcome, RepairOutcome.notFixed);
    expect(b.items.last.outcome, RepairOutcome.notFixed);
    expect(b.items.last.detail, contains('沒修好'));
    expect(unfixable, ['https://site.example#a', 'https://site.example#b']);
  });

  test(
    'unstable websites are unfixable, and their sources are removable',
    () async {
      final b = batch(
        [
          _source('https://site.example#a'),
          _source('https://site.example#b'),
          _source('https://other.example'),
        ],
        replies: (url) => [
          if (url.contains('site.example'))
            jsonEncode({
              'action': 'give_up',
              'why': 'site_unstable',
              'reason': '相同搜尋有時 200，有時 502',
            })
          else
            _fix,
        ],
      );

      await b.start();

      expect(b.count(RepairOutcome.notFixed), 2);
      expect(b.count(RepairOutcome.aiFixed), 1);
      expect(unfixable, ['https://site.example#a', 'https://site.example#b']);
      expect(b.unstableLeft.map((item) => item.source.bookSourceUrl), [
        'https://site.example#a',
        'https://site.example#b',
      ]);
      final confirmed = {'https://site.example#a', 'https://site.example#b'};
      expect(await b.deleteUnstable({'https://other.example'}), 0);
      expect(await b.deleteUnstable(confirmed), 2);
      expect(await b.deleteUnstable(confirmed), 0);
      expect(deleted, [
        ['https://site.example#a', 'https://site.example#b'],
      ]);
      expect(b.unstableLeft, isEmpty);
      expect(b.sourceEdits, 1);
    },
  );

  test('a source the AI already could not fix, and one that never had a '
      'search, are skipped without asking the AI', () async {
    final tried = _source('https://tried.example')
      ..addGroup(aiUnfixableSourceGroupTag);
    final exploreOnly = BookSource(
      bookSourceUrl: 'https://explore.example',
      bookSourceName: '只有發現',
      exploreUrl: '分類::/list/1',
    );
    const searchBroken = SourceRuntimeHealth(
      category: SourceHealthCategory.searchBroken,
      label: '搜尋失效',
      description: '',
      allowsSearch: false,
      allowsReading: true,
      cleanupCandidate: false,
      quarantined: false,
    );
    final b = batch(
      [tried, exploreOnly],
      recheck: {'https://explore.example': searchBroken},
    );

    await b.start();

    expect(b.count(RepairOutcome.aiUnfixable), 1);
    expect(b.count(RepairOutcome.skipped), 1);
    expect(b.items.first.detail, contains('AI 之前試過說修不好'));
    expect(b.items.last.detail, contains('沒有搜尋規則'));
    expect(asked, isEmpty);
  });

  test('sources already marked as not worth repairing are not checked '
      'again', () async {
    final tried = _source('https://tried.example')
      ..addHealthGroups(_broken)
      ..addGroup(aiUnfixableSourceGroupTag);
    final siteGone = _source('https://gone.example')
      ..addHealthGroups(upstreamHealth(siteBrokenSourceGroupTag))
      ..addErrorComment('網站: 網域查不到');
    final login = _source('https://login.example')..addHealthGroups(_login);
    final b = batch([tried, siteGone, login, _source('https://stale.example')]);

    await b.start();

    expect(rechecked, ['https://stale.example']);
    expect(
      [for (final item in b.items) item.outcome],
      [
        RepairOutcome.aiUnfixable,
        RepairOutcome.siteGone,
        RepairOutcome.skipped,
        RepairOutcome.aiFixed,
      ],
    );
    expect(b.items[1].detail, '網站: 網域查不到');
    expect(gone, isEmpty, reason: '已經標過了，不再標一次');
  });

  test('a source checked within a day goes on with that result; an older '
      'one is checked again', () async {
    final now = DateTime(2026, 11, 11, 12);
    BookSource checkedAgo(String url, Duration ago) => _source(url)
      ..addHealthGroups(_broken)
      ..addErrorComment('正文為空')
      ..lastCheckTime = now.subtract(ago).millisecondsSinceEpoch;
    final b = batch([
      checkedAgo('https://fresh.example', const Duration(hours: 1)),
      checkedAgo('https://old.example', const Duration(hours: 25)),
    ], now: () => now);

    await b.start();

    expect(rechecked, ['https://old.example']);
    expect(b.reusedChecks, 1);
    expect(
      asked,
      containsAll(['https://fresh.example', 'https://old.example']),
    );
    expect(b.count(RepairOutcome.aiFixed), 2);
  });

  test('sites that answer normally go to the AI before unreachable ones, and '
      'every site gets its turn', () async {
    final b = batch(
      [
        _source('https://down.example'),
        _source('https://a.example'),
        _source('https://b.example'),
        _source('https://c.example'),
      ],
      sites: {'down.example': const SiteCheck(SiteVerdict.unreachable, '連不上')},
      replies: (_) => [_giveUp],
    );

    await b.start();

    expect(asked.first, isNot('https://down.example'));
    expect(asked, contains('https://down.example'));
    expect(b.count(RepairOutcome.notTried), 0);
  });

  test('the mobile and desktop sites are repaired separately', () async {
    final b = batch([
      _source('https://www.two.example'),
      _source('https://m.two.example'),
    ]);

    await b.start();

    expect(b.count(RepairOutcome.aiFixed), 2);
    expect(asked.toSet(), {'https://www.two.example', 'https://m.two.example'});
  });

  test('one site going wrong does not end the batch early', () async {
    final b = SourceRepairBatch(
      sources: [
        _source('https://bad.example'),
        _source('https://gone.example'),
      ],
      service: testAiService,
      recheck: (urls, _, _) async => [
        for (final url in urls) _entry(url, _broken),
      ],
      checkSite: (source) async => source.bookSourceUrl.contains('bad')
          ? throw StateError('壞掉')
          : const SiteCheck(SiteVerdict.gone, '網域查不到'),
      check: (source, _) async => _checked(source),
      save: (_, _) async {},
      markGone: (source, _) async => gone.add(source.bookSourceUrl),
      markUnfixable: (_, _) async {},
      session: (source, _) =>
          _session(source, backups, (_, _) async => fakeAiReply(_giveUp)),
    );

    await b.start();

    expect(gone, ['https://gone.example']);
    expect(b.isFinished, isTrue);
  });

  test('a moved site whose check broke down in the app still goes to '
      'AI', () async {
    var asked = 0;
    final b = SourceRepairBatch(
      sources: [_source('https://old.example')],
      service: testAiService,
      recheck: (urls, _, _) async => [
        for (final url in urls) _entry(url, _broken),
      ],
      checkSite: (_) async => const SiteCheck(
        SiteVerdict.moved,
        '搬家了',
        movedTo: 'https://new.example',
      ),
      check: (_, _) async => throw SourceCheckBroken(StateError('開不起來')),
      save: (_, _) async {},
      markGone: (_, _) async {},
      markUnfixable: (_, _) async {},
      session: (source, _) => _session(source, backups, (_, _) async {
        asked++;
        return fakeAiReply(_giveUp);
      }),
    );

    await b.start();

    expect(asked, greaterThan(0));
    expect(b.items.single.outcome, RepairOutcome.notFixed);
  });

  test('recheck updates progress before all sources finish', () async {
    final source1 = _source('https://first.example');
    final source2 = _source('https://second.example');
    final gate = Completer<List<SourceCheckEntry>>();
    late void Function(int) onProgress;
    final b = SourceRepairBatch(
      sources: [source1, source2],
      service: testAiService,
      recheck: (urls, progress, _) {
        expect(urls, [source1.bookSourceUrl, source2.bookSourceUrl]);
        onProgress = progress;
        return gate.future;
      },
      checkSite: (_) async => const SiteCheck(SiteVerdict.alive, '網站正常'),
      markGone: (_, _) async => fail('stopped batch must not mark sources'),
      markUnfixable: (_, _) async => fail('stopped batch must not write'),
    );

    final running = b.start();
    expect(b.stage, RepairStage.checking);
    expect(b.stageDone, 0);
    expect(b.stageTotal, 2);
    onProgress(1);
    expect(b.stageDone, 1);
    b.stop();
    gate.complete([
      _entry(source1.bookSourceUrl, _broken),
      _entry(source2.bookSourceUrl, _broken),
    ]);
    await running;

    expect(b.isFinished, isTrue);
    expect(b.count(RepairOutcome.notTried), 2);
    expect(b.stageDone, 1);
    expect(asked, isEmpty);
  });

  test('stop during site check never marks the site gone', () async {
    final source = _source('https://stopping.example');
    final gate = Completer<SiteCheck>();
    final b = SourceRepairBatch(
      sources: [source],
      service: testAiService,
      recheck: (urls, progress, _) async {
        progress(urls.length);
        return [_entry(source.bookSourceUrl, _broken)];
      },
      checkSite: (_) => gate.future,
      markGone: (source, site) async => gone.add(source.bookSourceUrl),
      markUnfixable: (_, _) async {},
    );

    final running = b.start();
    await Future<void>.delayed(Duration.zero);
    expect(b.stage, RepairStage.checkingSites);
    b.stop();
    gate.complete(const SiteCheck(SiteVerdict.gone, '網域查不到'));
    await running;
    expect(gone, isEmpty);
    expect(b.count(RepairOutcome.notTried), 1);
    // 畫面照這個把被打斷的那一步畫成停下，不是綠勾。
    expect(b.stoppedStage, RepairStage.checkingSites);
  });

  test('failed recheck is shown and does not continue to the AI', () async {
    final b = SourceRepairBatch(
      sources: [_source('https://broken-check.example')],
      service: testAiService,
      recheck: (_, _, _) async => throw StateError('校驗服務無法啟動'),
      checkSite: (_) async => fail('must not proceed after recheck failure'),
      markUnfixable: (_, _) async => fail('must not change sources'),
    );
    await b.start();

    expect(b.errorMessage, contains('校驗服務無法啟動'));
    expect(b.failedStage, RepairStage.checking);
    expect(b.count(RepairOutcome.notTried), 1);
    expect(b.isFinished, isTrue);
  });

  test('start after stop does not restart a cancelled batch', () async {
    final b = batch([_source('https://not-started.example')]);
    b.stop();
    await b.start();
    expect(asked, isEmpty);
    expect(b.isRunning, isFalse);
    expect(b.isFinished, isTrue);
    expect(b.count(RepairOutcome.notTried), 1);
  });

  test('missing recheck results are not passed to AI', () async {
    final b = SourceRepairBatch(
      sources: [_source('https://missing.example')],
      service: testAiService,
      recheck: (urls, progress, _) async {
        progress(urls.length);
        return [];
      },
      checkSite: (_) async => fail('must not inspect an unverified source'),
      markUnfixable: (_, _) async =>
          fail('must not persist an unverified source'),
    );

    await b.start();
    expect(b.count(RepairOutcome.notTried), 1);
    expect(b.items.single.detail, contains('校驗沒有取得結果'));
    expect(asked, isEmpty);
  });

  test('transient AI errors do not quarantine the site', () async {
    final b = SourceRepairBatch(
      sources: [
        _source('https://unstable.example#a'),
        _source('https://unstable.example#b'),
      ],
      service: testAiService,
      recheck: (urls, progress, _) async {
        progress(urls.length);
        return [for (final url in urls) _entry(url, _broken)];
      },
      checkSite: (_) async => const SiteCheck(SiteVerdict.alive, '網站正常'),
      markUnfixable: (source, _) async => unfixable.add(source.bookSourceUrl),
      session: (source, item) => _session(
        source,
        backups,
        (_, _) async => throw StateError('AI 服務無法回應'),
      ),
    );

    await b.start();
    expect(unfixable, isEmpty);
    expect(b.items.first.outcome, RepairOutcome.notFixed);
    expect(b.items.first.detail, contains('AI 服務無法回應'));
    expect(b.items.last.outcome, RepairOutcome.notTried);
    expect(b.items.last.detail, contains('同網站的 AI 修復中斷'));
  });

  test('服務要求等很久時，還沒問過 AI 的網站標成未嘗試，不再送出', () async {
    var sent = 0;
    late final SourceRepairBatch b;
    b = SourceRepairBatch(
      sources: [
        _source('https://busy.example'),
        _source('https://next.example#a'),
        _source('https://next.example#b'),
      ],
      service: testAiService,
      aiConcurrency: 1,
      recheck: (urls, _, _) async => [
        for (final url in urls) _entry(url, _broken),
      ],
      checkSite: (_) async => const SiteCheck(SiteVerdict.alive, '網站正常'),
      markUnfixable: (source, _) async => unfixable.add(source.bookSourceUrl),
      session: (source, item) => AiRepairSession(
        source: source,
        service: testAiService,
        check: (source, _) async => _checked(source),
        probe: (source, _, {start}) async => _probe(source),
        ask: (_, _) async {
          sent++;
          throw const AiServiceException(
            '忙',
            retryable: true,
            retryAfter: Duration(seconds: 61),
          );
        },
        secrets: (_) async => const {},
        backups: backups,
        gate: b.gate,
      ),
    );
    addTearDown(b.dispose);
    await b.start();
    expect(sent, 1);
    expect(b.items.first.outcome, RepairOutcome.notFixed);
    for (final item in b.items.skip(1)) {
      expect(item.outcome, RepairOutcome.notTried);
      expect(item.detail, contains('分鐘後再試'));
      expect(item.session, isNull);
    }
    expect(unfixable, isEmpty);
  });

  test('同時開始的兩個網站，一個收到要等很久，另一個還沒問就停也算未嘗試', () async {
    final told = Completer<void>();
    late final SourceRepairBatch b;
    var sent = 0;
    b = SourceRepairBatch(
      sources: [_source('https://a.example'), _source('https://b.example')],
      service: testAiService,
      aiConcurrency: 2,
      recheck: (urls, _, _) async => [
        for (final url in urls) _entry(url, _broken),
      ],
      checkSite: (_) async => const SiteCheck(SiteVerdict.alive, '網站正常'),
      session: (source, item) => AiRepairSession(
        source: source,
        service: testAiService,
        check: (source, _) async => _checked(source),
        probe: (source, _, {start}) async {
          if (source.bookSourceUrl.contains('b.example')) await told.future;
          return _probe(source);
        },
        ask: (_, _) async {
          sent++;
          Timer.run(told.complete);
          throw const AiServiceException(
            '忙',
            retryable: true,
            retryAfter: Duration(seconds: 61),
          );
        },
        secrets: (_) async => const {},
        backups: backups,
        gate: b.gate,
      ),
    );
    addTearDown(b.dispose);
    await b.start();
    expect(sent, 1);
    expect(b.items.first.outcome, RepairOutcome.notFixed);
    expect(b.items.last.session, isNotNull);
    expect(b.items.last.outcome, RepairOutcome.notTried);
  });

  test('a moved source has the old domain replaced inside its rules too', () {
    final moved = movedSource(
      BookSource(
        bookSourceUrl: 'http://www.legacy-demo.test/#x',
        bookSourceName: '舊站 legacy-demo.test',
        searchUrl: 'https://m.legacy-demo.test/s?q={{key}}',
      ),
      'https://www.fresh-demo.test',
    );

    expect(moved.bookSourceUrl, 'https://www.fresh-demo.test/#x');
    expect(moved.searchUrl, 'https://m.fresh-demo.test/s?q={{key}}');
    expect(moved.bookSourceName, '舊站 legacy-demo.test', reason: '名稱照舊');

    final careful = movedSource(
      BookSource(
        bookSourceUrl: 'https://legacy-demo.test',
        bookSourceName: 'x',
        searchUrl:
            'https://cdn.bold-demo.test/s?from=legacy-demo.test.cn&q={{key}}',
      ),
      'https://fresh-demo.test',
    );
    expect(
      careful.searchUrl,
      'https://cdn.bold-demo.test/s?from=legacy-demo.test.cn&q={{key}}',
      reason: '只換完整的網域',
    );
  });

  test('the AI repair goes on with the check this batch just made; a result '
      'reused from an earlier check is checked again', () async {
    final now = DateTime(2026, 11, 13, 12);
    final fresh = _source('https://fresh.example')
      ..addHealthGroups(_broken)
      ..addErrorComment('正文為空')
      ..lastCheckTime = now
          .subtract(const Duration(hours: 1))
          .millisecondsSinceEpoch;
    final b = batch([_source('https://stale.example'), fresh], now: () => now);

    await b.start();

    expect(b.count(RepairOutcome.aiFixed), 2);
    expect(checkedOriginals, ['https://fresh.example']);
    expect([for (final item in b.items) item.priorCheck], [null, null]);
  });

  // 重新校驗照正文把書源類型改了、寫回去（ADR 0051）：交給 AI 與存檔前
  // 比對都照寫回後的那一份，不然自己改的類型會被當成修的期間別處改過，
  // 修好的規則存不進去。
  test('a type the recheck corrected is what the AI repairs and what the '
      'save compares with', () async {
    final b = batch(
      [_source('https://comic.example')],
      retype: {'https://comic.example': 2},
    );

    await b.start();

    expect(b.count(RepairOutcome.aiFixed), 1);
    expect([for (final o in originals) o.bookSourceType], [2]);
  });

  for (final unstable in [false, true]) {
    test('只刪除仍標為${unstable ? '網站不穩定' : '網站失效'}的書源，保留同網址已修好者', () async {
      SharedPreferences.setMockInitialValues({});
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      final dao = BookSourceDao(db);
      final di = GetIt.instance..pushNewScope();
      addTearDown(() async {
        await di.popScope();
        await db.close();
      });
      di.registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      );
      di.registerSingleton<BookSourceDao>(dao);
      final sources = [
        for (final name in ['broken', 'fixed', 'absent'])
          _source('https://$name.example')..addGroup(
            unstable ? unstableSourceGroupTag : siteBrokenSourceGroupTag,
          ),
      ];
      await dao.upsertAll(sources);
      final b = SourceRepairBatch(sources: sources, service: testAiService);
      for (final item in b.items) {
        item.outcome = unstable
            ? RepairOutcome.notFixed
            : RepairOutcome.siteGone;
      }
      final confirmed = {for (final source in sources) source.bookSourceUrl};
      await dao.upsert(_source(sources[1].bookSourceUrl));
      await dao.deleteByUrl(sources[2].bookSourceUrl);
      expect(
        await (unstable
            ? b.deleteUnstable(confirmed)
            : b.deleteGone(confirmed)),
        1,
      );
      expect(
        (await dao.getAll()).single.bookSourceUrl,
        sources[1].bookSourceUrl,
      );
      expect(b.items.map((item) => item.deleted), [true, false, false]);
    });
  }

  test('the sources whose site is gone are deleted in one go', () async {
    final b = batch(
      [_source('https://gone.example#a'), _source('https://gone.example#b')],
      sites: {'gone.example': const SiteCheck(SiteVerdict.gone, '網域查不到')},
    );
    await b.start();

    final confirmed = {'https://gone.example#a', 'https://gone.example#b'};
    expect(await b.deleteGone(confirmed), 2);
    expect(await b.deleteGone(confirmed), 0);

    expect(deleted, [
      ['https://gone.example#a', 'https://gone.example#b'],
    ]);
    expect(b.goneLeft, isEmpty);
    expect(b.sourceEdits, 1);
  });

  test('a site found gone after an earlier delete can still be deleted, '
      'and only it is', () async {
    final b = batch(
      [_source('https://gone.example'), _source('https://later.example')],
      sites: {'gone.example': const SiteCheck(SiteVerdict.gone, '網域查不到')},
    );
    await b.start();
    await b.deleteGone({'https://gone.example'});
    // 修到一半就刪了；之後才判定網站不在了的那一個。
    b.items[1].outcome = RepairOutcome.siteGone;

    expect(b.goneLeft, [b.items[1]]);
    expect(await b.deleteGone({'https://gone.example'}), 0);
    await b.deleteGone({'https://later.example'});

    expect(deleted, [
      ['https://gone.example'],
      ['https://later.example'],
    ]);
  });

  test('sources that took the rules fixed for another source of the same site '
      'remember which one they took them from', () async {
    final b = batch([
      _source('https://site.example#a'),
      _source('https://site.example#b'),
      _source('https://other.example'),
    ]);
    await b.start();

    expect(b.count(RepairOutcome.shared), 1);
    expect(b.items[1].sharedFrom, same(b.items[0]));
    expect(b.items[2].sharedFrom, isNull);
  });

  group('pause and continue', () {
    final sources = [
      _source('https://ok.example'),
      _source('https://bad1.example'),
      _source('https://bad2.example'),
    ];
    const recheck = {'https://ok.example': SourceRuntimeHealth.healthy};

    test('pause while the AI repairs keeps the sources that have a result '
        'and leaves the rest without one', () async {
      late SourceRepairBatch b;
      b = batch(
        sources,
        recheck: recheck,
        aiConcurrency: 1,
        beforeAsk: () async => b.pause(),
      );
      await b.start();

      expect(b.isPaused, isTrue);
      expect(b.isFinished, isFalse, reason: '暫停不是結束');
      expect(b.isStopped, isFalse);
      expect(b.done.keys, ['https://ok.example']);
      expect(b.done.values.single.outcome, RepairOutcome.healthy);
      expect(
        [for (final item in b.items.skip(1)) item.outcome],
        [null, null],
        reason: '正在修與還沒輪到的不定案，繼續時重修',
      );
      expect(saved, isEmpty, reason: '暫停時書源不改');
    });

    test('pausing while the last source is finishing leaves nothing to '
        'continue, so the batch is done', () async {
      late SourceRepairBatch b;
      b = batch([_source('https://bad1.example')], onSaved: () => b.pause());
      await b.start();

      expect(b.items.single.outcome, RepairOutcome.aiFixed);
      expect(b.isPaused, isFalse);
      expect(b.isFinished, isTrue);
    });

    test('continuing with those results repairs only the rest', () async {
      final again = batch(
        sources,
        recheck: recheck,
        aiConcurrency: 1,
        done: {
          'https://ok.example': (
            outcome: RepairOutcome.healthy,
            detail: '重新校驗就沒問題了',
            tokens: 0,
          ),
        },
      );
      await again.start();

      expect(rechecked, ['https://bad1.example', 'https://bad2.example']);
      expect(asked.toSet(), {'https://bad1.example', 'https://bad2.example'});
      expect(
        [for (final item in again.items) item.outcome],
        [RepairOutcome.healthy, RepairOutcome.aiFixed, RepairOutcome.aiFixed],
      );
      expect(again.items.first.detail, '重新校驗就沒問題了');
    });

    test('ending a paused batch closes what had no result', () async {
      late SourceRepairBatch b;
      b = batch(
        sources,
        recheck: recheck,
        aiConcurrency: 1,
        beforeAsk: () async => b.pause(),
      );
      await b.start();
      b.stop();
      expect(b.isFinished, isTrue);
      expect(
        [for (final item in b.items) item.outcome],
        [RepairOutcome.healthy, RepairOutcome.notTried, RepairOutcome.notTried],
      );
      expect(b.items.last.detail, '已結束');
    });

    test('ending a batch that paused while the AI repaired ends that repair '
        'too, so its page shows it ended', () async {
      late SourceRepairBatch b;
      b = batch(
        sources,
        recheck: recheck,
        aiConcurrency: 1,
        beforeAsk: () async => b.pause(),
      );
      await b.start();
      final repair = b.items[1].session!;
      expect(repair.isPaused, isTrue);

      b.stop();

      expect(repair.isPaused, isFalse);
      expect(repair.isFinished, isTrue);
      expect(repair.job.explanation, '已結束，書源沒有改。');
    });

    test('ending while the pause is still settling ends the batch and the '
        'repair it was running', () async {
      late SourceRepairBatch b;
      b = batch(
        sources,
        recheck: recheck,
        aiConcurrency: 1,
        beforeAsk: () async => b
          ..pause()
          ..stop(),
      );
      await b.start();

      expect(b.isFinished, isTrue);
      expect(b.isPaused, isFalse);
      final repair = b.items[1].session!;
      expect(repair.isPaused, isFalse);
      expect(repair.isFinished, isTrue);
      expect(
        [for (final item in b.items) item.outcome],
        [RepairOutcome.healthy, RepairOutcome.notTried, RepairOutcome.notTried],
      );
    });
  });

  test('a source the AI fixes under a new address is saved with that address '
      'the moment it gets its result', () async {
    final seen = <List<String>>[];
    final b = batch(
      [_source('https://bad.example')],
      replies: (_) => [
        jsonEncode({
          'action': 'submit',
          'patch': {'bookSourceUrl': 'https://new.example'},
        }),
      ],
    );
    b.addListener(() {
      final keys = b.done.keys.toList();
      if (keys.isNotEmpty &&
          (seen.isEmpty || seen.last.length != keys.length)) {
        seen.add(keys);
      }
    });
    await b.start();
    expect(b.items.single.outcome, RepairOutcome.aiFixed);
    expect(seen.first, ['https://new.example'], reason: '定案那一刻存的進度');
  });

  test('a borrowed fix that passed but could not be saved says why, not that '
      'it failed the check', () async {
    final b = batch([
      _source('https://site.example#a'),
      _source('https://site.example#b'),
    ], shareConflict: const AiRepairConflict('修的這段時間書源被改過了（例如同步），沒有存。'));
    await b.start();

    expect(b.items.first.outcome, RepairOutcome.aiFixed);
    expect(b.items.last.outcome, RepairOutcome.notFixed);
    expect(b.items.last.detail, '修的這段時間書源被改過了（例如同步），沒有存。');
  });

  test('a finished repair is handed to the next batch, and a source reused '
      'from a fresh check is counted once', () async {
    late SourceRepairBatch b;
    b = batch(
      [_source('https://bad1.example'), _source('https://bad2.example')],
      aiConcurrency: 1,
      beforeAsk: () async {
        if (b.items.first.isFinished) b.pause();
      },
    );
    await b.start();
    expect(b.isPaused, isTrue);
    expect(b.items.first.outcome, RepairOutcome.aiFixed);
    final taken = b.takeFinishedSessions();
    expect(taken.keys, ['https://bad1.example']);

    final next = batch([
      _source('https://bad1.example'),
      _source('https://bad2.example'),
    ], done: b.done);
    expect(next.adoptSessions(taken), isEmpty);
    expect(next.items.first.session, same(taken.values.single));
    b.dispose();
    expect(
      next.items.first.session!.job.outcome,
      AiRepairOutcome.repaired,
      reason: '上一批放掉時不跟著放掉',
    );

    final fresh = DateTime.now().millisecondsSinceEpoch;
    final reused = batch(
      [_source('https://bad1.example')..lastCheckTime = fresh],
      done: const {},
      reusedAlready: {'https://bad1.example'},
    );
    await reused.start();
    expect(reused.reusedChecks, 1, reason: '暫停前已經算過的不再加');
  });
}
