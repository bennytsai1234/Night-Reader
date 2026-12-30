import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/core/source_check/source_check_verdict.dart';

import '../../support/fake_ai.dart';

/// 整批修復的標記沒存成功：只影響那一個書源，說清楚沒存成功，不算「沒輪到」，
/// 也不進可移除的清單，接著做或再修一次時重做。
void main() {
  /// 同一個網站的第 [i] 個書源。
  BookSource same(int i) => BookSource(
    bookSourceUrl: 'https://a.example#$i',
    bookSourceName: '源$i',
    searchUrl: '/s?q={{key}}',
  );

  /// 送進 AI 的書源。
  late List<String> asked;

  /// 標記存好的書源。
  late List<String> marked;

  /// 正在存標記時要做的事。
  void Function()? onMark;
  setUp(() {
    onMark = null;
    asked = [];
    marked = [];
  });

  /// [gone] 時網站檢查判定網站不在了，不然交給 AI，AI 說網站不穩定、修不好。
  /// [failing] 的標記存不進去。
  SourceRepairBatch batchOf(
    List<BookSource> sources, {
    required bool gone,
    Set<String> failing = const {},
    Map<String, RepairDone> done = const {},
  }) {
    Future<void> mark(BookSource source) async {
      onMark?.call();
      if (failing.contains(source.bookSourceName)) {
        throw StateError('資料庫寫不進去');
      }
      marked.add(source.bookSourceName);
    }

    final batch = SourceRepairBatch(
      sources: sources,
      service: testAiService,
      done: done,
      recheck: (urls, _, _) async => [
        for (final url in urls)
          SourceCheckEntry(
            sourceUrl: url,
            sourceName: url,
            stage: 'search',
            message: '搜尋失敗',
            health: searchRuleBrokenHealth,
          ),
      ],
      checkSite: (_) async => gone
          ? const SiteCheck(SiteVerdict.gone, '網域查不到')
          : const SiteCheck(SiteVerdict.alive, '網站正常回應'),
      markGone: (source, _) => mark(source),
      markUnfixable: (source, _) => mark(source),
      session: (source, _) {
        asked.add(source.bookSourceName);
        return AiRepairSession(
          source: source,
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
      },
    );
    addTearDown(batch.dispose);
    return batch;
  }

  test('a dead site never reaches the AI when its first mark fails, and the '
      'others on it are still marked', () async {
    final sources = [for (var i = 0; i < 4; i++) same(i)];
    final batch = batchOf(sources, gone: true, failing: {'源0'});
    await batch.start();

    expect(asked, isEmpty, reason: '判定不在了的網站不送 AI');
    expect(marked, ['源1', '源2', '源3']);
    expect(batch.items.first.outcome, RepairOutcome.notSaved);
    expect(batch.items.first.detail, contains('資料庫寫不進去'));
    expect(batch.goneLeft, batch.items.skip(1));
    expect(batch.unstableItems, isEmpty);
    expect(batch.done, hasLength(3));

    // 接著做：照存的進度重開，只重做沒存成功的。
    marked.clear();
    final next = batchOf(sources, gone: true, done: batch.done);
    await next.start();
    expect(marked, ['源0']);
    expect(next.count(RepairOutcome.siteGone), 4);
  });

  test('when the first unfixable mark fails, the others on the site are '
      'still marked and only that one can be done again', () async {
    final batch = batchOf(
      [for (var i = 0; i < 3; i++) same(i)],
      gone: false,
      failing: {'源0'},
    );
    await batch.start();

    expect(asked, ['源0']);
    expect(marked, ['源1', '源2']);
    expect(
      [for (final item in batch.items) item.outcome],
      [RepairOutcome.notSaved, RepairOutcome.notFixed, RepairOutcome.notFixed],
    );
    expect(batch.unstableItems, batch.items.skip(1), reason: '沒標到的不列可移除');
    expect(batch.done, hasLength(2));
  });

  for (final ended in [false, true]) {
    test('${ended ? 'ended' : 'paused'} while the last mark is being saved '
        'and it fails, it ${ended ? 'is over' : 'can still go on'}', () async {
      final batch = batchOf([same(0)], gone: true, failing: {'源0'});
      onMark = ended ? batch.stop : batch.pause;
      await batch.start();
      expect(batch.items.single.outcome, RepairOutcome.notSaved);
      expect(batch.isPaused, !ended);
      expect(batch.isFinished, ended);
      expect(batch.done, isEmpty);
    });
  }
}
