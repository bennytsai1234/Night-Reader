import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_search.dart';

/// 對照用的逐章比法：原文與畫面上轉過繁簡的章名，任一個含搜尋字就算。
bool _matches(String title, String query) {
  final wanted = query.toLowerCase();
  if (wanted.isEmpty) return true;
  return title.toLowerCase().contains(wanted) ||
      ChineseDisplay.convert(title).toLowerCase().contains(wanted);
}

List<BookChapter> _toc(Iterable<String> titles) => [
  for (final (i, title) in titles.indexed)
    BookChapter(url: '/c$i', title: title, index: i),
];

void main() {
  tearDown(() => ChineseDisplay.mode.value = 0);

  final dictionary = [
    for (final path in ChineseUtils.dictionaryAssetPaths)
      File(path).readAsStringSync(),
  ];

  // 字典載入後收不回來，還沒載入的情況在載入之前比完。
  test('找到的章和逐章比原文與轉過的章名一樣：三種模式、字典載入前後、'
      '就地改章名、增減與倒序', () {
    final random = Random(7);
    const pieces = [
      '第', '章', '卷', '1', '23', ' ', 'A', 'b', 'Kira', 'İ', '\u212A', '𠮶', //
      '头发', '頭髮', '发', '發', '髮', '后', '後', '皇后', '干', '乾', '幹', '干扰',
      '干擾', '面条', '麵條', '里', '裏', '裡', '台', '臺', '万里', '（上）', 'ＡＢ', '…',
    ];
    String title() => [
      for (var i = random.nextInt(7); i > 0; i--)
        pieces[random.nextInt(pieces.length)],
    ].join();

    void compare() {
      final search = TocSearch();
      var chapters = _toc([for (var i = 0; i < 60; i++) title()]);
      for (var step = 0; step < 400; step++) {
        switch (random.nextInt(8)) {
          case 0:
            chapters[random.nextInt(chapters.length)].title = title();
          case 1:
            chapters = [...chapters];
          case 2:
            chapters = chapters.reversed.toList();
          case 3:
            chapters = [
              ..._toc([title()]),
              ...chapters,
            ];
          case 4 when chapters.length > 5:
            chapters = chapters.sublist(0, chapters.length - 3);
          case 5:
            ChineseDisplay.mode.value = random.nextInt(3);
        }
        final query = random.nextBool()
            ? pieces[random.nextInt(pieces.length)]
            : title();
        expect(search.matches(chapters, query), [
          for (final (i, chapter) in chapters.indexed)
            if (_matches(chapter.title, query)) i,
        ], reason: '第 $step 步，模式 ${ChineseDisplay.mode.value}，找「$query」');
      }
    }

    expect(ChineseUtils.isInitialized, isFalse);
    compare();

    // 同一份搜尋：載入前找過，載入後照轉過的字也找得到。
    ChineseDisplay.mode.value = 1;
    final search = TocSearch();
    final chapters = _toc(['头发', '皇后']);
    expect(search.matches(chapters, '頭髮'), isEmpty);
    ChineseUtils.initializeFromDictionaryData(dictionary);
    expect(search.matches(chapters, '頭髮'), [0]);

    compare();
  });

  test('再找一次只轉改過的章；清掉後重新轉', () {
    ChineseUtils.initializeFromDictionaryData(dictionary);
    ChineseDisplay.mode.value = 1;
    final converted = <String>[];
    final search = TocSearch(
      convert: (title, type) {
        converted.add(title);
        return type == 1 ? ChineseUtils.s2t(title) : ChineseUtils.t2s(title);
      },
    );
    // 比共用快取的上限多。
    var chapters = _toc([for (var i = 0; i < 2500; i++) '第$i章 头发']);

    expect(search.matches(chapters, '頭'), hasLength(2500));
    expect(converted, hasLength(2500));
    converted.clear();

    expect(search.matches(chapters, '頭髮'), hasLength(2500));
    chapters = [...chapters];
    expect(search.matches(chapters, '頭'), hasLength(2500));
    expect(converted, isEmpty);

    chapters[7].title = '第7章 皇后头发';
    expect(search.matches(chapters, '后頭'), [7]);
    expect(converted, ['第7章 皇后头发']);
    converted.clear();

    search.clear();
    search.matches(chapters, '頭');
    expect(converted, hasLength(2500));
  });

  test('只有 ASCII 的搜尋字與不轉換時不轉章名', () {
    ChineseUtils.initializeFromDictionaryData(dictionary);
    final search = TocSearch(convert: (_, _) => fail('不必轉'));
    final chapters = _toc(['第12章 头发', '第2章 Abc']);
    ChineseDisplay.mode.value = 1;
    expect(search.matches(chapters, '12'), [0]);
    expect(search.matches(chapters, 'ABC'), [1]);
    expect(search.matches(chapters, ''), [0, 1]);
    ChineseDisplay.mode.value = 0;
    expect(search.matches(chapters, '頭髮'), isEmpty);
  });

  // 上面那個捷徑靠這一點：轉換只把沒有 ASCII 的詞換成沒有 ASCII、也不是空的
  // 詞（轉成小寫之後也是），原文裡沒有的 ASCII 字串轉完也不會冒出來。
  test('繁簡字典的每個詞與換成的詞都沒有 ASCII，也不是空的', () {
    var entries = 0;
    for (final line in dictionary.expand((data) => data.split('\n'))) {
      final tab = line.indexOf('\t');
      if (tab < 0) continue;
      entries++;
      for (final word in [
        line.substring(0, tab),
        ...line.substring(tab + 1).trimRight().split(' '),
      ]) {
        final units = [...word.codeUnits, ...word.toLowerCase().codeUnits];
        if (units.isEmpty || units.any((unit) => unit < 0x80)) fail(line);
      }
    }
    expect(entries, greaterThan(50000));
  });
}
