import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/auto_match.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/search/search_book.dart';

void main() {
  setUpAll(() {
    ChineseUtils.initializeFromDictionaryData([
      '',
      '',
      '',
      '後\t后\n詭\t诡\n祕\t秘\n烏\t乌\n賊\t贼\n',
    ]);
  });

  SearchBook book(
    String name,
    String author, {
    String origin = 's1',
    int type = 0,
    String url = 'u1',
  }) => SearchBook(
    bookUrl: url,
    name: name,
    author: author,
    origin: origin,
    type: type,
  );

  ExtractedTitle wanted(String title, {String author = ''}) =>
      (title: title, author: author, confidence: 'certain');

  group('pickBestAutoMatch', () {
    test('exact title + matching author is added', () {
      final result = pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [
        book('诡秘之主', '乌贼'),
      ], const {});
      expect(result, isNotNull);
      expect(result!.name, '诡秘之主');
    });

    test('matching title but different author is NOT auto-added', () {
      expect(
        pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [
          book('诡秘之主', '别人'),
        ], const {}),
        isNull,
      );
    });

    test('exact normalization (brackets, traditional, volume label) still auto-adds', () {
      final result = pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [
        book('《詭祕之主》第一卷', '烏賊'),
      ], const {});
      expect(result, isNotNull);
      expect(result!.name, '《詭祕之主》第一卷');
    });

    test('approximate title is never auto-added', () {
      expect(
        pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [
          book('诡秘之主同人', '乌贼'),
        ], const {}),
        isNull,
      );
    });

    test(
      'no author identified: only a unique same-title same-kind candidate',
      () {
        expect(
          pickBestAutoMatch(wanted('诡秘之主'), [book('诡秘之主', '某作者')], const {}),
          isNotNull,
        );
        // 兩個不同作者 → 不自動加。
        expect(
          pickBestAutoMatch(wanted('诡秘之主'), [
            book('诡秘之主', '甲', url: 'u1'),
            book('诡秘之主', '乙', url: 'u2'),
          ], const {}),
          isNull,
        );
      },
    );

    test('different kind is not the same book', () {
      // type 1 = 有聲書（BookSourceKind.ofBookType(1)）；與小說 type 0 不同。
      expect(
        pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [
          book('诡秘之主', '乌贼', type: 1),
        ], const {}),
        isNull,
      );
    });

    test('already on shelf is skipped', () {
      final candidate = book('诡秘之主', '乌贼');
      final key = autoShelfKey(candidate);
      expect(
        pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [candidate], {key}),
        isNull,
      );
    });

    test('picks a single representative among several sources', () {
      final result = pickBestAutoMatch(wanted('诡秘之主', author: '乌贼'), [
        book('诡秘之主', '乌贼', origin: 's1', url: 'u1'),
        book('诡秘之主', '乌贼', origin: 's2', url: 'u2'),
      ], const {});
      expect(result, isNotNull);
      expect(result!.origin, anyOf(equals('s1'), equals('s2')));
    });
  });
}
