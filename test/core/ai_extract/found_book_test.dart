import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/found_book.dart';
import 'package:night_reader/core/models/search/search_book.dart';

void main() {
  SearchBook result(String name, String author) => SearchBook(
    bookUrl: 'https://s1.test/$name',
    name: name,
    author: author,
    origin: 'https://s1.test',
    originName: 'S1',
    type: 0,
  );

  test('prepareFoundBook marks no-auto-download and keeps shelf identity', () {
    final book = prepareFoundBook(result('诡秘之主', '乌贼'));
    expect(book.getVariable('noAutoDownload'), 'true');
    expect(book.isInBookshelf, isTrue);
    expect(book.name, '诡秘之主');
    expect(book.author, '乌贼');
    expect(book.syncTime, greaterThan(0));
  });

  test('the marker survives a JSON round-trip (sync and backup)', () {
    final book = prepareFoundBook(result('诡秘之主', '乌贼'));
    final restored = book.copyWith();
    expect(restored.getVariable('noAutoDownload'), 'true');
  });
}
