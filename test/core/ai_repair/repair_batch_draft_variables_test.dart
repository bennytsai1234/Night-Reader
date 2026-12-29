import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/cookie_store.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/utils/cache_manager.dart';

import '../../support/fake_ai.dart';

/// 修復異常書源換網址、套用同網站修好的規則時，校驗候選書源時規則存的
/// 變數寫在候選自己那一份；候選通過、存好了才寫回，沒採用就丟掉。和 AI
/// 修書源的草稿同一套（#557）。
void main() {
  const broken = SourceRuntimeHealth(
    category: SourceHealthCategory.contentBroken,
    label: '正文失效',
    description: '',
    allowsSearch: false,
    allowsReading: false,
    cleanupCandidate: false,
    quarantined: true,
  );
  const fixed = 'class.txt@text';

  BookSource sourceAt(String url) => BookSource(
    bookSourceUrl: url,
    bookSourceName: url,
    searchUrl: '/s?q={{key}}',
    ruleContent: ContentRule(content: 'id.old@text'),
  );

  /// 測試用到的每個鍵，結束時清掉。
  final touched = <String>[];
  final cookieUrls = <String>[];
  final checkTrials = <SourceTrial?>[];
  String tokenOf(String url) {
    final key = sourceAt(url).ruleVariableCacheKey('token');
    touched.add(key);
    return key;
  }

  String loginInfoOf(String url) {
    final key = sourceAt(url).loginInfoCacheKey;
    touched.add(key);
    return key;
  }

  String loginHeaderOf(String url) {
    final key = sourceAt(url).loginHeaderCacheKey;
    touched.add(key);
    return key;
  }

  late List<BookSource> saved;

  setUp(() async {
    await NetworkService().init(ephemeral: true);
    final file = await AiRepairBackups.file();
    if (file.existsSync()) file.deleteSync();
    saved = [];
  });

  tearDown(() async {
    for (final key in touched) {
      await CacheManager().delete(key);
    }
    touched.clear();
    for (final url in cookieUrls) {
      await CookieStore().removeCookie(url);
    }
    cookieUrls.clear();
    checkTrials.clear();
  });

  /// 校驗：網址換到 new.example 或 m.old.example、或正文規則是 [fixed] 而且
  /// 網址不是 `#bad` 結尾的才算修好。每次都照規則的方式存一個變數（候選
  /// 書源的鍵）；[draft] 是書源程式在校驗時寫登入資料。
  Future<SourceCheckIsolateResult> check(
    BookSource candidate, {
    Future<void> Function(BookSource candidate)? draft,
  }) async {
    checkTrials.add(SourceNetPolicy.current?.trial);
    await CacheManager().put(candidate.ruleVariableCacheKey('token'), 'draft');
    await draft?.call(candidate);
    final url = candidate.bookSourceUrl;
    final healthy =
        url.contains('new.example') ||
        url.contains('m.old.example') ||
        (candidate.ruleContent?.content == fixed && !url.endsWith('#bad'));
    return SourceCheckIsolateResult(
      stage: healthy ? 'done' : 'content',
      message: healthy ? '校驗成功' : '正文為空',
      isHealthy: healthy,
      updatedSourceJson: candidate.toJson(),
      logs: const [],
    );
  }

  /// [movedTo] 給了是網站搬家；AI 照 [fix] 交出改好的正文規則，否則放棄。
  SourceRepairBatch batch(
    List<String> urls, {
    String? movedTo,
    bool fix = false,
    Future<void> Function(BookSource candidate)? draft,
  }) => SourceRepairBatch(
    sources: [for (final url in urls) sourceAt(url)],
    service: testAiService,
    recheck: (urls, _, _) async => [
      for (final url in urls)
        SourceCheckEntry(
          sourceUrl: url,
          sourceName: url,
          stage: 'content',
          message: '正文為空',
          health: broken,
        ),
    ],
    checkSite: (_) async => movedTo == null
        ? const SiteCheck(SiteVerdict.alive, '網站正常回應')
        : SiteCheck(SiteVerdict.moved, '首頁轉到別的網域', movedTo: movedTo),
    check: (candidate, _) => check(candidate, draft: draft),
    save: (repaired, _) async => saved.add(repaired),
    markGone: (_, _) async {},
    markUnfixable: (_, _) async {},
    session: (s, item) => AiRepairSession(
      source: s,
      service: testAiService,
      priorCheck: item.priorCheck,
      check: (candidate, _) async => SourceCheckIsolateResult(
        stage: 'done',
        message: '校驗成功',
        isHealthy: candidate.ruleContent?.content == fixed,
        updatedSourceJson: candidate.toJson(),
        logs: const [],
      ),
      probe: (_, _, {start}) async =>
          const SourceProbeReport(logs: [(-1, '❌ 正文為空')], requests: []),
      ask: (_, _) async => fakeAiReply(
        fix
            ? jsonEncode({
                'action': 'submit',
                'patch': {
                  'ruleContent': {'content': fixed},
                },
              })
            : jsonEncode({
                'action': 'give_up',
                'why': 'site_gone',
                'reason': '關了',
              }),
      ),
      apply: (repaired, _) async => saved.add(repaired),
      secrets: (_) async => const {},
      copy: (_) async {},
      backups: AiRepairBackups(),
    ),
  );

  test('搬家試校驗先備妥原站的個別 Cookie，下一個書源不沿用', () async {
    const old = 'https://www.old.example';
    const value = 'fake-saved-session';
    await CacheManager().put(
      loginHeaderOf(old),
      '{"Cookie":"a=fake-other; sid=$value"}',
    );
    final seen = <bool>[];
    for (final url in [old, 'https://other.example']) {
      final run = batch(
        [url],
        movedTo: 'https://www.bad.example',
        draft: (_) async => seen.add(currentAiRepairSecrets.contains(value)),
      );
      addTearDown(run.dispose);
      await run.start();
    }
    expect(seen, [true, false]);
    expect(currentAiRepairSecrets, isEmpty);
  });

  test('a move that fails the check leaves nothing behind', () async {
    const old = 'https://www.old.example';
    await CacheManager().put(tokenOf(old), 'real');

    await batch([old], movedTo: 'https://www.bad.example').start();

    expect(saved, isEmpty);
    expect(await CacheManager().get(tokenOf(old)), 'real');
    expect(
      await CacheManager().get(tokenOf('https://www.bad.example')),
      isNull,
    );
  });

  test('a move within the site that passes writes what its check stored to '
      'the new address', () async {
    const old = 'https://www.old.example';
    await CacheManager().put(tokenOf(old), 'real');

    await batch([old], movedTo: 'https://m.old.example').start();

    expect(saved.single.bookSourceUrl, 'https://m.old.example');
    expect(await CacheManager().get(tokenOf('https://m.old.example')), 'draft');
  });

  // 換到原本沒用到的網站（ADR 0054）：登入資料與變數不跟過去，舊網址的
  // 留著。
  test('a move to another site leaves the variables and login data '
      'behind', () async {
    const old = 'https://www.old.example';
    const next = 'https://www.new.example';
    final nextSource = sourceAt(next);
    await CacheManager().put(tokenOf(old), 'real');
    await CacheManager().put(loginHeaderOf(old), '{"X-Token":"old"}');
    loginHeaderOf(next);
    tokenOf(next);

    await batch(
      [old],
      movedTo: next,
      draft: (candidate) async {
        await candidate.putLoginHeader('{"X-Token":"draft"}');
      },
    ).start();

    expect(saved.single.bookSourceUrl, next);
    // 搬到新網址的校驗照舊網址的書源試跑：登入資料只送舊網站。
    expect(checkTrials, isNotEmpty);
    for (final trial in checkTrials) {
      expect(trial!.sites.allowsUrl(old), isTrue);
      expect(trial.sites.allowsUrl(next), isFalse);
    }
    expect(await CacheManager().get(tokenOf(next)), isNull);
    expect(await nextSource.getLoginHeader(), isNull);
    expect(await CacheManager().get(tokenOf(old)), 'real');
    expect(await sourceAt(old).getLoginHeader(), '{"X-Token":"old"}');
  });

  test('borrowing the fixed rules that fail the check leaves the sibling '
      'variables alone', () async {
    const lead = 'https://www.s.example#a';
    const sibling = 'https://www.s.example#bad';
    await CacheManager().put(tokenOf(sibling), 'real');

    await batch([lead, sibling], fix: true).start();

    expect([for (final s in saved) s.bookSourceUrl], [lead]);
    expect(await CacheManager().get(tokenOf(sibling)), 'real');
  });

  // 校驗候選時的登入資料（規則 JS 的 putLoginInfo／putLoginHeader，含 Cookie）
  // 也寫在草稿：沒採用時原書源的值留著、新網址沒有東西、網站的 Cookie 沒被清。
  test('a move that fails leaves the original login data and writes nothing '
      'to the new address', () async {
    const old = 'https://www.old.example';
    const next = 'https://www.bad.example';
    final oldSource = sourceAt(old);
    await CacheManager().put(loginInfoOf(old), '{"user":"old"}');
    await CacheManager().put(loginHeaderOf(old), '{"X-Token":"old"}');
    loginInfoOf(next);
    loginHeaderOf(next);
    await CookieStore().setCookie(old, 'sid=old');
    cookieUrls.add(old);
    cookieUrls.add(next);

    await batch(
      [old],
      movedTo: next,
      draft: (candidate) async {
        await candidate.putLoginInfo('{"user":"draft"}');
        await candidate.putLoginHeader(
          '{"Cookie":"sid=draft","X-Token":"draft"}',
        );
      },
    ).start();

    expect(saved, isEmpty);
    expect(await oldSource.getLoginInfo(), '{"user":"old"}');
    expect(await oldSource.getLoginHeader(), '{"X-Token":"old"}');
    expect(await sourceAt(next).getLoginInfo(), isNull);
    expect(await sourceAt(next).getLoginHeader(), isNull);
    expect(
      await CookieStore().getCookie(next),
      isEmpty,
      reason: '草稿的登入標頭帶的 Cookie 不寫進真的 CookieStore',
    );
    expect(await CookieStore().getCookie(old), 'sid=old');
  });

  test('a move within the site that passes takes the login data its check '
      'wrote', () async {
    const old = 'https://www.old.example';
    const next = 'https://m.old.example';
    final nextSource = sourceAt(next);
    loginInfoOf(next);
    loginHeaderOf(next);

    await batch(
      [old],
      movedTo: next,
      draft: (candidate) async {
        await candidate.putLoginInfo('{"user":"draft"}');
        await candidate.putLoginHeader(
          '{"Cookie":"sid=draft","X-Token":"draft"}',
        );
      },
    ).start();

    expect(saved.single.bookSourceUrl, next);
    expect(await nextSource.getLoginInfo(), '{"user":"draft"}');
    expect(
      await nextSource.getLoginHeader(),
      '{"Cookie":"sid=draft","X-Token":"draft"}',
    );
    expect(await CookieStore().getCookie(next), contains('sid=draft'));
    cookieUrls.add(next);
  });

  test('borrowing the fixed rules that fail the check leaves the sibling '
      'login data alone', () async {
    const lead = 'https://www.s.example#a';
    const sibling = 'https://www.s.example#bad';
    final siblingSource = sourceAt(sibling);
    loginInfoOf(lead);
    loginHeaderOf(lead);
    await CacheManager().put(loginInfoOf(sibling), '{"user":"real"}');
    await CacheManager().put(loginHeaderOf(sibling), '{"X-Token":"real"}');
    await CookieStore().setCookie(sibling, 'sid=real');
    cookieUrls.add(sibling);

    await batch(
      [lead, sibling],
      fix: true,
      draft: (candidate) async {
        await candidate.putLoginInfo('{"user":"draft"}');
        await candidate.putLoginHeader('{"Cookie":"sid=draft"}');
      },
    ).start();

    expect([for (final s in saved) s.bookSourceUrl], [lead]);
    expect(await siblingSource.getLoginInfo(), '{"user":"real"}');
    expect(await siblingSource.getLoginHeader(), '{"X-Token":"real"}');
    expect(await CookieStore().getCookie(sibling), 'sid=real');
  });
}
