import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_finder.dart';

void main() {
  setUpAll(
    () => ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]),
  );

  List<BookChapter> toc(List<(String, String)> rows) => [
    for (final (i, (url, title)) in rows.indexed)
      BookChapter(url: url, title: title, bookUrl: 'b', index: i),
  ];

  test('網址相同就是同一章，章名改了也算', () {
    final finder = TocFinder(
      toc([('https://a.test/1', '第一章'), ('https://a.test/2', '第二章 改名')]),
      byPosition: false,
    );
    expect(finder.find(url: 'https://a.test/2', title: '第二章'), 1);
  });

  test('換了來源照章名找，繁簡不同也算；同名的有兩章就不猜', () {
    final finder = TocFinder(
      toc([
        ('https://b.test/1', '第一章 风起'),
        ('https://b.test/2', '請假'),
        ('https://b.test/3', '請假'),
      ]),
      byPosition: false,
    );
    expect(finder.find(url: 'https://a.test/1', title: '第一章 風起'), 0);
    expect(finder.find(url: 'https://a.test/9', title: '請假'), isNull);
    expect(finder.find(url: 'https://a.test/9', title: ''), isNull);
  });

  test('本地書的網址是照第幾章編的，章名也要相同才算', () {
    final finder = TocFinder(
      toc([('book#0', '楔子'), ('book#1', '第一章')]),
      byPosition: true,
    );
    expect(finder.find(url: 'book#0', title: '第一章'), 1);
    expect(finder.find(url: 'book#0', title: '楔子'), 0);
    expect(finder.find(url: 'book#0', title: '尾聲'), isNull);
  });
}
