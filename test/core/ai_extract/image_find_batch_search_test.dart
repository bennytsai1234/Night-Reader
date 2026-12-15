import 'dart:async';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/image_find_batch_search.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

void main() {
  DateTime start = DateTime(2026, 12, 15, 12);
  DateTime now(FakeAsync async) => start.add(async.elapsed);

  ExtractedTitle title(String text, {String author = ''}) =>
      (title: text, author: author, confidence: 'certain');

  BookSource source(String name, {int respondTime = 180000, int order = 0}) =>
      BookSource(
        bookSourceUrl: 'https://$name.test',
        bookSourceName: name,
        customOrder: order,
        respondTime: respondTime,
      );

  SearchBook book(String name, {String author = '作者', String? origin}) =>
      SearchBook(
        bookUrl: 'https://${origin ?? 'site'}.test/$name',
        name: name,
        author: author,
        origin: origin ?? 'https://site.test',
        type: 0,
      );

  ImageFindSourceSearch emptySearch() =>
      (source, key, {cancelToken}) async => const [];

  test(
    'global pool never exceeds 24 and a source runs one request at a time',
    () {
      fakeAsync((async) {
        final sources = [for (var i = 0; i < 100; i++) source('s$i', order: i)];
        final books = [for (var i = 0; i < 4; i++) title('书$i')];
        var active = 0;
        var maxActive = 0;
        final activePerSource = <String, int>{};
        var maxPerSource = 0;
        final engine = ImageFindBatchSearch(
          sources: sources,
          now: () => now(async),
          sourceSearch: (source, key, {cancelToken}) async {
            active++;
            if (active > maxActive) maxActive = active;
            final url = source.bookSourceUrl;
            final count = (activePerSource[url] ?? 0) + 1;
            activePerSource[url] = count;
            if (count > maxPerSource) maxPerSource = count;
            await Future<void>.delayed(const Duration(milliseconds: 10));
            active--;
            activePerSource[url] = activePerSource[url]! - 1;
            return const [];
          },
        );
        final results = <ImageFindBookResult>[];
        final session = engine.startRun(books, onBookDone: results.add);
        async.elapse(const Duration(seconds: 2));
        expect(session.isFinished, isTrue);
        expect(results, hasLength(4));
        expect(maxActive, lessThanOrEqualTo(24));
        expect(maxActive, 24);
        expect(maxPerSource, 1);
        expect(results.every((r) => r.searchedSources == 100), isTrue);
      });
    },
  );

  test('source timeout cancels the token, frees the slot and discards late results', () {
    fakeAsync((async) {
      final slow = source('slow', respondTime: 100);
      final fast = source('fast', respondTime: 5000);
      final slowCompleter = Completer<List<SearchBook>>();
      CancelToken? slowToken;
      var usedSources = <String>[];
      final engine = ImageFindBatchSearch(
        sources: [slow, fast],
        now: () => now(async),
        config: const ImageFindBatchConfig(
          maxConcurrentSources: 1,
          wave1SourceTimeout: Duration(seconds: 1),
          wave1Budget: Duration(seconds: 5),
          perBookBudget: Duration(seconds: 5),
          stageLimit: Duration(seconds: 4),
        ),
        sourceSearch: (source, key, {cancelToken}) {
          usedSources.add(source.bookSourceName);
          if (source.bookSourceName == 'slow') {
            slowToken = cancelToken;
            return slowCompleter.future;
          }
          return Future.value([book('诡秘之主', author: '乌贼')]);
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('诡秘之主', author: '乌贼'),
      ], onBookDone: results.add);
      async.flushMicrotasks();
      expect(usedSources, ['slow']);
      async.elapse(const Duration(milliseconds: 999));
      expect(results, isEmpty);
      expect(slowToken!.isCancelled, isFalse);
      async.elapse(const Duration(milliseconds: 2));
      expect(slowToken!.isCancelled, isTrue);
      expect(results, hasLength(1));
      expect(usedSources, ['slow', 'fast']);
      expect(results.single.searchedSources, 2);
      expect(results.single.outcome.match?.name, '诡秘之主');
      // 晚到的結果丟棄，不再改動結果。
      slowCompleter.complete([book('迟到的书')]);
      async.flushMicrotasks();
      expect(session.isFinished, isTrue);
      expect(
        results.single.outcome.candidates.map((item) => item.name),
        isNot(contains('迟到的书')),
      );
    });
  });

  test('batch path caps RuleJsBudget stage at 4 seconds', () {
    fakeAsync((async) {
      Duration? stage;
      final engine = ImageFindBatchSearch(
        sources: [source('s1')],
        now: () => now(async),
        sourceSearch: (source, key, {cancelToken}) async {
          final window = RuleJsBudget.stageWindow;
          stage = window!.deadline.difference(window.start);
          return const [];
        },
      );
      final session = engine.startRun([title('书')], onBookDone: (_) {});
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(stage, isNotNull);
      expect(stage!, lessThanOrEqualTo(const Duration(seconds: 4)));
    });
  });

  test('per-book 8 second budget returns partial results and cancels in-flight work', () {
    fakeAsync((async) {
      final first = source('first', respondTime: 100);
      final hung = source('hung');
      CancelToken? hungToken;
      var sent = <String>[];
      final engine = ImageFindBatchSearch(
        sources: [first, hung],
        now: () => now(async),
        config: const ImageFindBatchConfig(
          wave1Budget: Duration(seconds: 20),
          wave1SourceTimeout: Duration(seconds: 20),
          unmeasuredSourceTimeout: Duration(seconds: 20),
        ),
        sourceSearch: (source, key, {cancelToken}) {
          sent.add(source.bookSourceName);
          if (source.bookSourceName == 'first') {
            return Future.value([book('诡秘之主 同人')]);
          }
          hungToken = cancelToken;
          return Completer<List<SearchBook>>().future;
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([title('诡秘之主')], onBookDone: results.add);
      async.elapse(const Duration(seconds: 7, milliseconds: 999));
      expect(results, isEmpty);
      expect(hungToken!.isCancelled, isFalse);
      async.elapse(const Duration(milliseconds: 2));
      expect(session.isFinished, isTrue);
      expect(sent, ['first', 'hung']);
      expect(hungToken!.isCancelled, isTrue);
      expect(results.single.timedOut, isTrue);
      expect(results.single.searchedSources, 2);
      expect(results.single.outcome.candidates.map((b) => b.name), ['诡秘之主 同人']);
    });
  });

  test(
    'hit stop sends no remaining source tasks and cancels in-flight ones',
    () {
      fakeAsync((async) {
        final sources = [for (var i = 0; i < 5; i++) source('s$i', order: i)];
        final sent = <String>[];
        final tokens = <String, CancelToken?>{};
        final engine = ImageFindBatchSearch(
          sources: sources,
          now: () => now(async),
          config: const ImageFindBatchConfig(
            maxConcurrentSources: 3,
            wave1SourceCount: 5,
            wave1Budget: Duration(seconds: 20),
            perBookBudget: Duration(seconds: 20),
          ),
          sourceSearch: (source, key, {cancelToken}) {
            sent.add(source.bookSourceName);
            tokens[source.bookSourceName] = cancelToken;
            if (source.bookSourceName == 's0') {
              return Future.value([book('诡秘之主', author: '乌贼')]);
            }
            return Completer<List<SearchBook>>().future;
          },
        );
        final results = <ImageFindBookResult>[];
        final session = engine.startRun([
          title('诡秘之主', author: '乌贼'),
        ], onBookDone: results.add);
        async.elapse(const Duration(milliseconds: 1));
        expect(session.isFinished, isTrue);
        expect(sent.toSet(), {'s0', 's1', 's2'});
        expect(sent, isNot(contains('s3')));
        expect(sent, isNot(contains('s4')));
        expect(tokens['s1']!.isCancelled, isTrue);
        expect(tokens['s2']!.isCancelled, isTrue);
        expect(results.single.outcome.match?.name, '诡秘之主');
        expect(results.single.duplicateTitles, isEmpty);
      });
    },
  );

  test('auto search uses wave1 40 and wave2 160 fastest sources', () {
    fakeAsync((async) {
      final sources = [for (var i = 0; i < 300; i++) source('s$i', order: i)];
      final sent = <String>[];
      final engine = ImageFindBatchSearch(
        sources: sources,
        now: () => now(async),
        sourceSearch: (source, key, {cancelToken}) async {
          sent.add(source.bookSourceName);
          return const [];
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([title('书')], onBookDone: results.add);
      async.elapse(const Duration(seconds: 2));
      expect(session.isFinished, isTrue);
      expect(sent, hasLength(200));
      expect(sent.toSet(), {for (var i = 0; i < 200; i++) 's$i'});
      expect(results.single.searchedSources, 200);
      expect(results.single.remainingSources, 100);
    });
  });

  test(
    'wave1 budget ends wave1 and switches to wave2 within per-book budget',
    () {
      fakeAsync((async) {
        final sources = [for (var i = 0; i < 4; i++) source('s$i', order: i)];
        final sent = <String>[];
        final tokens = <String, CancelToken?>{};
        final engine = ImageFindBatchSearch(
          sources: sources,
          now: () => now(async),
          config: const ImageFindBatchConfig(
            maxConcurrentSources: 2,
            wave1SourceCount: 2,
            wave2SourceCount: 2,
            wave1Budget: Duration(seconds: 4),
            wave1SourceTimeout: Duration(seconds: 10),
            perBookBudget: Duration(seconds: 8),
          ),
          sourceSearch: (source, key, {cancelToken}) {
            sent.add(source.bookSourceName);
            tokens[source.bookSourceName] = cancelToken;
            if (source.bookSourceName == 's2') {
              return Future.value([book('诡秘之主 同人')]);
            }
            if (source.bookSourceName == 's3') {
              return Future.value(const []);
            }
            return Completer<List<SearchBook>>().future;
          },
        );
        final results = <ImageFindBookResult>[];
        final session = engine.startRun([
          title('诡秘之主'),
        ], onBookDone: results.add);
        async.elapse(const Duration(seconds: 3, milliseconds: 999));
        expect(sent.toSet(), {'s0', 's1'});
        expect(results, isEmpty);
        async.elapse(const Duration(milliseconds: 2));
        expect(tokens['s0']!.isCancelled, isTrue);
        expect(tokens['s1']!.isCancelled, isTrue);
        expect(sent.toSet(), {'s0', 's1', 's2', 's3'});
        expect(session.isFinished, isTrue);
        expect(results.single.searchedSources, 4);
        expect(results.single.outcome.candidates.map((b) => b.name), [
          '诡秘之主 同人',
        ]);
        expect(results.single.timedOut, isFalse);
      });
    },
  );

  test('two consecutive failures break a source for the rest of the batch', () {
    fakeAsync((async) {
      var calls = 0;
      final engine = ImageFindBatchSearch(
        sources: [source('bad')],
        now: () => now(async),
        config: const ImageFindBatchConfig(
          maxConcurrentSources: 1,
          wave1SourceCount: 1,
          wave2SourceCount: 0,
          wave1Budget: Duration(seconds: 20),
          perBookBudget: Duration(seconds: 20),
        ),
        sourceSearch: (source, key, {cancelToken}) async {
          calls++;
          throw StateError('boom');
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('甲'),
        title('乙'),
        title('丙'),
      ], onBookDone: results.add);
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(calls, 2);
      expect(results.map((r) => r.searchedSources).toList(), [1, 1, 0]);
    });
  });

  test('a failing source does not stop other sources', () {
    fakeAsync((async) {
      final engine = ImageFindBatchSearch(
        sources: [source('bad', order: 0), source('good', order: 1)],
        now: () => now(async),
        sourceSearch: (source, key, {cancelToken}) async {
          if (source.bookSourceName == 'bad') throw StateError('boom');
          return [book('诡秘之主', author: '乌贼')];
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('诡秘之主', author: '乌贼'),
      ], onBookDone: results.add);
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(results.single.outcome.match?.name, '诡秘之主');
      expect(results.single.searchedSources, 2);
    });
  });

  test('books with the same normalized title share one search', () {
    fakeAsync((async) {
      var calls = 0;
      final engine = ImageFindBatchSearch(
        sources: [source('s1')],
        now: () => now(async),
        sourceSearch: (source, key, {cancelToken}) async {
          calls++;
          expect(key, '诡秘之主');
          return [book('诡秘之主', author: '乌贼')];
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('诡秘之主', author: '乌贼'),
        title(' 诡秘之主 ', author: '乌贼'),
      ], onBookDone: results.add);
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(calls, 1);
      expect(results, hasLength(1));
      expect(results.single.titles, hasLength(2));
      expect(results.single.searchedSources, 1);
      expect(results.single.outcome.match?.name, '诡秘之主');
    });
  });

  test('source ordering uses measured response times and writes back smoothed times', () {
    fakeAsync((async) {
      final fastFirst = source('A', respondTime: 100, order: 0);
      final slowFirst = source('B', respondTime: 200, order: 1);
      final orders = <List<String>>[];
      final responseTimes = <String, int>{};
      var run = 0;
      final engine = ImageFindBatchSearch(
        sources: [fastFirst, slowFirst],
        now: () => now(async),
        config: const ImageFindBatchConfig(
          maxConcurrentSources: 1,
          wave1SourceCount: 2,
          wave1Budget: Duration(seconds: 5),
          perBookBudget: Duration(seconds: 5),
        ),
        onRespondTimes: (times) => responseTimes.addAll(times),
        sourceSearch: (source, key, {cancelToken}) async {
          final current = run;
          orders.last.add(source.bookSourceName);
          await Future<void>.delayed(
            current == 0
                ? (source.bookSourceName == 'A'
                      ? const Duration(milliseconds: 500)
                      : const Duration(milliseconds: 50))
                : const Duration(milliseconds: 10),
          );
          return const [];
        },
      );
      orders.add([]);
      final first = engine.startRun([title('书1')], onBookDone: (_) {});
      async.elapse(const Duration(seconds: 2));
      expect(first.isFinished, isTrue);
      expect(orders.single, ['A', 'B']);
      // A: (100 + 500) / 2 = 300；B: (200 + 50) / 2 = 125 -> 下次 B 先。
      expect(engine.respondTimes['https://A.test'], 300);
      expect(engine.respondTimes['https://B.test'], 125);
      expect(responseTimes['https://A.test'], 300);
      run = 1;
      orders.add([]);
      final second = engine.startRun([title('书2')], onBookDone: (_) {});
      async.elapse(const Duration(seconds: 2));
      expect(second.isFinished, isTrue);
      expect(orders.last, ['B', 'A']);
    });
  });

  test(
    'adaptive source timeouts use respondTime x2 clamped to 1.5–4 seconds',
    () {
      final engine = ImageFindBatchSearch(
        sources: const [],
        sourceSearch: emptySearch(),
      );
      expect(
        engine.sourceTimeoutFor(source('measured100', respondTime: 100)),
        const Duration(milliseconds: 1500),
      );
      expect(
        engine.sourceTimeoutFor(source('measured1000', respondTime: 1000)),
        const Duration(seconds: 2),
      );
      expect(
        engine.sourceTimeoutFor(source('measured5000', respondTime: 5000)),
        const Duration(seconds: 4),
      );
      expect(
        engine.sourceTimeoutFor(source('unmeasured', respondTime: 180000)),
        const Duration(seconds: 4),
      );
      expect(
        engine.sourceTimeoutFor(
          source('wave1', respondTime: 5000),
          cap: const Duration(seconds: 3),
        ),
        const Duration(seconds: 3),
      );
      expect(
        engine.sourceTimeoutFor(
          source('exhaustive', respondTime: 100),
          adaptive: false,
        ),
        const Duration(seconds: 4),
      );
    },
  );

  test('cancel stops scheduling and cancels in-flight tokens', () {
    fakeAsync((async) {
      final sources = [for (var i = 0; i < 10; i++) source('s$i', order: i)];
      final sent = <String>[];
      final tokens = <CancelToken?>[];
      final engine = ImageFindBatchSearch(
        sources: sources,
        now: () => now(async),
        config: const ImageFindBatchConfig(
          maxConcurrentSources: 2,
          wave1SourceCount: 10,
          wave1Budget: Duration(seconds: 20),
          perBookBudget: Duration(seconds: 20),
        ),
        sourceSearch: (source, key, {cancelToken}) {
          sent.add(source.bookSourceName);
          tokens.add(cancelToken);
          return Completer<List<SearchBook>>().future;
        },
      );
      final results = <ImageFindBookResult>[];
      var done = false;
      final session = engine.startRun([
        title('甲'),
        title('乙'),
      ], onBookDone: results.add)..done.then((_) => done = true);
      async.flushMicrotasks();
      expect(sent, hasLength(2));
      session.cancel();
      async.flushMicrotasks();
      expect(session.isCancelled, isTrue);
      expect(done, isTrue);
      expect(tokens.every((token) => token!.isCancelled), isTrue);
      expect(results, isEmpty);
      expect(sent, hasLength(2));
      async.elapse(const Duration(seconds: 10));
      expect(sent, hasLength(2));
    });
  });

  test(
    'manual exhaustive search only asks sources not tried before and can stop',
    () {
      fakeAsync((async) {
        final sources = [
          source('s0', order: 0),
          source('s1', order: 1),
          source('s2', order: 2),
        ];
        final sent = <BookSource>[];
        final exhaustiveCompleter = Completer<List<SearchBook>>();
        CancelToken? lastExhaustiveToken;
        var exhaustive = false;
        final engine = ImageFindBatchSearch(
          sources: sources,
          now: () => now(async),
          config: const ImageFindBatchConfig(
            wave1SourceCount: 1,
            wave2SourceCount: 1,
            wave1Budget: Duration(seconds: 20),
            perBookBudget: Duration(seconds: 20),
            exhaustiveBudget: Duration(seconds: 40),
          ),
          sourceSearch: (source, key, {cancelToken}) {
            sent.add(source);
            if (!exhaustive) return Future.value(const []);
            lastExhaustiveToken = cancelToken;
            return exhaustiveCompleter.future;
          },
        );
        final results = <ImageFindBookResult>[];
        final session = engine.startRun([
          title('诡秘之主'),
        ], onBookDone: results.add);
        async.elapse(const Duration(seconds: 1));
        expect(session.isFinished, isTrue);
        expect(sent.map((s) => s.bookSourceName).toList(), ['s0', 's1']);
        expect(results.single.remainingSources, 1);
        expect(results.single.searchedSources, 2);

        sent.clear();
        exhaustive = true;
        final exhaustiveResults = <ImageFindBookResult>[];
        final exhaustiveSession = engine.startExhaustive(
          title('诡秘之主'),
          onBookDone: exhaustiveResults.add,
        );
        async.flushMicrotasks();
        expect(sent.map((s) => s.bookSourceName).toList(), ['s2']);
        expect(sent.first.bookSourceUrl, sources[2].bookSourceUrl);
        async.elapse(const Duration(milliseconds: 100));
        expect(exhaustiveResults, isEmpty);
        exhaustiveSession.cancel();
        async.flushMicrotasks();
        expect(lastExhaustiveToken!.isCancelled, isTrue);
        expect(exhaustiveSession.isFinished, isTrue);
        expect(exhaustiveResults, hasLength(1));
        expect(exhaustiveResults.single.cancelled, isTrue);
        expect(exhaustiveResults.single.searchedSources, 3);
        // 停止後晚到的結果丟棄，也不再發出新請求。
        exhaustiveCompleter.complete([book('晚到')]);
        async.elapse(const Duration(seconds: 1));
        expect(exhaustiveResults.single.outcome.candidates, isEmpty);
        expect(sent, hasLength(1));
      });
    },
  );

  test('unrelated site results are dropped from match and candidates', () {
    fakeAsync((async) {
      final engine = ImageFindBatchSearch(
        sources: [source('site', order: 0)],
        now: () => now(async),
        sourceSearch: (source, key, {cancelToken}) async => [
          book('战神殿', author: '甲'),
          book('前妻当婚', author: '乙'),
          book('圣皇传', author: '丙'),
        ],
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('我不是戏神'),
      ], onBookDone: results.add);
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(results.single.searchedSources, 1);
      expect(results.single.outcome.match, isNull);
      expect(results.single.outcome.candidates, isEmpty);
    });
  });

  test('only relevant results remain candidates; exact still auto-adds', () {
    fakeAsync((async) {
      final engine = ImageFindBatchSearch(
        sources: [source('site', order: 0)],
        now: () => now(async),
        config: const ImageFindBatchConfig(wave1SourceCount: 1),
        sourceSearch: (source, key, {cancelToken}) async => [
          book('斗破苍穹', author: '别人'),
          book('诡秘之主 同人', author: '乌贼'),
        ],
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('诡秘之主', author: '乌贼'),
      ], onBookDone: results.add);
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(results.single.outcome.match, isNull);
      expect(results.single.outcome.candidates.map((b) => b.name), ['诡秘之主 同人']);

      final exactEngine = ImageFindBatchSearch(
        sources: [source('site', order: 0)],
        now: () => now(async),
        config: const ImageFindBatchConfig(wave1SourceCount: 1),
        sourceSearch: (source, key, {cancelToken}) async => [
          book('战神殿', author: '甲'),
          book('《诡秘之主》第一卷', author: '乌贼'),
        ],
      );
      final exactResults = <ImageFindBookResult>[];
      final exactSession = exactEngine.startRun([
        title('诡秘之主', author: '乌贼'),
      ], onBookDone: exactResults.add);
      async.elapse(const Duration(seconds: 1));
      expect(exactSession.isFinished, isTrue);
      expect(exactResults.single.outcome.match?.name, '《诡秘之主》第一卷');
      expect(exactResults.single.outcome.candidates.map((b) => b.name), [
        '《诡秘之主》第一卷',
      ]);
    });
  });

  test('a book with only unrelated results has no candidates and exhaustive can find relevant', () {
    fakeAsync((async) {
      final sources = [
        source('s0', order: 0),
        source('s1', order: 1),
        source('s2', order: 2),
      ];
      var exhaustive = false;
      final engine = ImageFindBatchSearch(
        sources: sources,
        now: () => now(async),
        config: const ImageFindBatchConfig(
          wave1SourceCount: 1,
          wave2SourceCount: 1,
          wave1Budget: Duration(seconds: 20),
          perBookBudget: Duration(seconds: 20),
        ),
        sourceSearch: (source, key, {cancelToken}) async {
          if (!exhaustive) {
            return [book('战神殿', author: '甲')];
          }
          return [book('《我不是戏神》', author: '三九音域')];
        },
      );
      final results = <ImageFindBookResult>[];
      final session = engine.startRun([
        title('我不是戏神', author: '三九音域'),
      ], onBookDone: results.add);
      async.elapse(const Duration(seconds: 1));
      expect(session.isFinished, isTrue);
      expect(results.single.searchedSources, 2);
      expect(results.single.remainingSources, 1);
      expect(results.single.outcome.match, isNull);
      expect(results.single.outcome.candidates, isEmpty);

      exhaustive = true;
      final exhaustiveResults = <ImageFindBookResult>[];
      final exhaustiveSession = engine.startExhaustive(
        title('我不是戏神', author: '三九音域'),
        onBookDone: exhaustiveResults.add,
      );
      async.elapse(const Duration(seconds: 1));
      expect(exhaustiveSession.isFinished, isTrue);
      expect(exhaustiveResults.single.searchedSources, 3);
      expect(exhaustiveResults.single.outcome.match?.name, '《我不是戏神》');
    });
  });
}
