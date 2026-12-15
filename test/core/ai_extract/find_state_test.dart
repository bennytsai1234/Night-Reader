import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/models/search/search_book.dart';

void main() {
  group('FindState', () {
    ExtractedTitle title(String t, {String confidence = 'certain'}) =>
        (title: t, author: '', confidence: confidence);

    SearchBook book(
      String name, {
      String author = '作者',
      String origin = 's1',
      String? url,
    }) => SearchBook(
      bookUrl: url ?? 'https://$origin/$name',
      name: name,
      author: author,
      origin: origin,
      type: 0,
    );

    test('confirming titles enters searching with all selected ones', () {
      final state = FindState.confirming([
        title('诡秘之主'),
        title('宿命之环', confidence: 'likely'),
        title('三体'),
      ]);
      expect(state.phase, FindPhase.confirming);
      // likely 預設不勾選。
      expect(state.selected, ['诡秘之主', '三体']);
      final searching = state.start();
      expect(searching.total, 2);
    });

    test('selection can be toggled; likely titles can be opted in', () {
      var state = FindState.confirming([title('甲'), title('乙')]);
      state = state.toggle('甲');
      expect(state.selected, ['乙']);
      state = state.toggle('甲');
      expect(state.selected, ['乙', '甲']);
    });

    test('setAllSelected selects and clears every extracted title', () {
      var state = FindState.confirming([
        title('甲'),
        title('乙', confidence: 'likely'),
      ]);
      state = state.setAllSelected(true);
      expect(state.selected, ['甲', '乙']);
      state = state.setAllSelected(false);
      expect(state.selected, isEmpty);
    });

    test('start caps the batch at the search limit', () {
      final many = List.generate(40, (i) => title('书$i'));
      final state = FindState.confirming(many);
      final searching = state.start(limit: 30);
      expect(searching.phase, FindPhase.searching);
      expect(searching.queue.length, 30);
      expect(searching.total, 30);
    });

    test('progress advances and finishing reaches results', () {
      var state = FindState.confirming([title('甲'), title('乙')]).start();
      expect(state.done, 0);
      expect(state.total, 2);
      state = state.markDone('甲', added: true, book: book('甲'));
      expect(state.done, 1);
      expect(state.added, ['甲']);
      state = state.markDone('乙', added: false);
      expect(state.phase, FindPhase.results);
      expect(state.done, 2);
      expect(state.notFound, ['乙']);
    });

    test('keeps candidates for 需確認 and caps them at 20', () {
      var state = FindState.confirming([title('甲')]).start();
      final many = List.generate(25, (i) => book('甲$i', url: 'u$i'));
      state = state.markDone('甲', added: false, candidates: many);
      expect(state.entries.single.status, FindResultStatus.needsConfirm);
      expect(state.entries.single.candidates, hasLength(20));
      expect(state.needsConfirm, ['甲']);
      expect(state.notFound, isEmpty);
    });

    test('dedupes repeated candidates from the same source', () {
      var state = FindState.confirming([title('甲')]).start();
      state = state.markDone(
        '甲',
        added: false,
        candidates: [
          book('甲', url: 'u1'),
          book('甲', url: 'u1'),
        ],
      );
      expect(state.entries.single.candidates, hasLength(1));
    });

    test('manual add turns 需確認 into 已加入', () {
      final candidate = book('甲');
      var state = FindState.confirming([title('甲')]).start();
      state = state.markDone('甲', added: false, candidates: [candidate]);
      state = state.markManualAdded('甲', candidate);
      expect(state.entries.single.status, FindResultStatus.added);
      expect(state.entries.single.manual, isTrue);
      expect(state.entries.single.addedBook, same(candidate));
      expect(state.added, ['甲']);
      expect(state.needsConfirm, isEmpty);
    });

    test(
      'manual exhaustive search updates the entry and searched source count',
      () {
        var state = FindState.confirming([title('甲')]).start();
        state = state.markDone('甲', added: false, searchedSources: 2);
        expect(state.entries.single.status, FindResultStatus.notFound);
        expect(state.entries.single.searchedSources, 2);
        state = state.updateEntry(
          '甲',
          outcome: FindSearchOutcome(candidates: [book('甲')]),
          searchedSources: 5,
        );
        expect(state.entries.single.status, FindResultStatus.needsConfirm);
        expect(state.entries.single.searchedSources, 5);
        expect(state.entries.single.candidates, hasLength(1));
        expect(state.total, 1);
      },
    );

    test('改書名重搜 replaces the entry in place', () {
      var state = FindState.confirming([title('甲')]).start();
      state = state.markDone('甲', added: false);
      state = state.replaceForRetry(
        '甲',
        '甲2',
        outcome: FindSearchOutcome(candidates: [book('甲2')]),
      );
      expect(state.entries.single.title, '甲2');
      expect(state.entries.single.status, FindResultStatus.needsConfirm);
      expect(state.titles.single.title, '甲2');
      expect(state.total, 1);
      expect(state.done, 1);
    });

    test('stop keeps completed results and marks the rest 未搜尋', () {
      var state = FindState.confirming([title('甲'), title('乙')]).start();
      state = state.markDone('甲', added: true, book: book('甲'));
      state = state.stop();
      expect(state.phase, FindPhase.results);
      expect(state.added, ['甲']);
      expect(state.queue, isEmpty);
      expect(state.done, 1);
      expect(state.total, 2);
      expect(state.entries.map((entry) => entry.status), [
        FindResultStatus.added,
        FindResultStatus.notSearched,
      ]);
    });
  });
}
