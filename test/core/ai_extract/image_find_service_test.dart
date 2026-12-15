import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/auto_match.dart';
import 'package:night_reader/core/ai_extract/image_find_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

void main() {
  SearchBook book(String name, String author, {String url = 'u1'}) =>
      SearchBook(
        bookUrl: url,
        name: name,
        author: author,
        origin: 'https://s1.test',
        type: 0,
      );

  group('ImageFindService.searchOne', () {
    test('returns a match only for an exact title+author result', () async {
      final service = ImageFindService(
        sourceSearch: (source, key) async => [
          book('诡秘之主', '乌贼'),
          book('诡秘之主同人', '别人', url: 'u2'),
        ],
      );
      final result = await service.searchOne(
        (title: '诡秘之主', author: '乌贼', confidence: 'certain'),
        sources: [
          BookSource(bookSourceUrl: 'https://s1.test', bookSourceName: 'S1'),
        ],
      );
      expect(result.match, isNotNull);
      expect(result.match!.name, '诡秘之主');
    });

    test(
      'returns null when nothing matches exactly, keeping approximate',
      () async {
        final service = ImageFindService(
          sourceSearch: (source, key) async => [book('诡秘之主同人', '别人')],
        );
        final result = await service.searchOne(
          (title: '诡秘之主', author: '乌贼', confidence: 'certain'),
          sources: [
            BookSource(bookSourceUrl: 'https://s1.test', bookSourceName: 'S1'),
          ],
        );
        expect(result.match, isNull);
        expect(result.all.map((item) => item.name), ['诡秘之主同人']);
      },
    );

    test('drops completely unrelated site results', () async {
      final service = ImageFindService(
        sourceSearch: (source, key) async => [
          book('战神殿', '甲'),
          book('前妻当婚', '乙'),
          book('圣皇传', '丙'),
        ],
      );
      final result = await service.searchOne(
        (title: '我不是戏神', author: '', confidence: 'certain'),
        sources: [
          BookSource(bookSourceUrl: 'https://s1.test', bookSourceName: 'S1'),
        ],
      );
      expect(result.match, isNull);
      expect(result.all, isEmpty);
    });
  });

  group('autoShelfKey', () {
    test('normalizes title and author for shelf dedupe', () {
      expect(
        autoShelfKey(book('诡秘之主', '乌贼')),
        autoShelfKey(book('  诡秘之主  ', '乌贼')),
      );
      expect(
        autoShelfKey(book('《诡秘之主》', '乌贼')),
        autoShelfKey(book('诡秘之主', '乌贼')),
      );
    });
  });
}
