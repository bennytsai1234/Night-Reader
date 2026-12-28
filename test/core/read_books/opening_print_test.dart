import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/read_books/opening_print.dart';

import '../../support/chinese_dictionary.dart';
import '../../support/novel_text.dart';

/// 開頭指紋：同一本書在不同網站的錯字、廣告、簡繁與分章都認得出，不同的書
/// 認不成同一本（ADR 0103）。
void main() {
  setUpAll(loadChineseDictionary);

  List<String> book(int seed, {int chapters = 5}) => [
    for (var i = 0; i < chapters; i++) novelText(seed * 100 + i),
  ];

  /// 百分之二的字換成別的字。
  String withTypos(String text) {
    final random = Random(1);
    return String.fromCharCodes([
      for (final unit in text.codeUnits)
        random.nextInt(50) == 0 ? 0x4E00 + random.nextInt(5000) : unit,
    ]);
  }

  /// 每三段夾一句網站自己的話。
  String withAds(String text) => [
    for (final (i, line) in text.split('\n').indexed)
      i % 3 == 0 ? '$line\n請記住本站網址 example.com，第$i次更新最快' : line,
  ].join('\n');

  List<String> resplit(List<String> chapters, int size) {
    final all = chapters.join();
    return [
      for (var i = 0; i < all.length; i += size)
        all.substring(i, min(all.length, i + size)),
    ];
  }

  final original = book(1);
  final changes = <String, List<String> Function()>{
    '一模一樣': () => original,
    '簡體': () => original.map(ChineseUtils.t2s).toList(),
    '錯字': () => original.map(withTypos).toList(),
    '夾廣告': () => original.map(withAds).toList(),
    '一章拆成三章': () => resplit(original, 900),
    '全部併成一章': () => [original.join()],
    '前面多一章公告': () => [novelText(9999, length: 1500), ...original],
    '只看到前兩章': () => original.take(2).toList(),
    '夾了插圖': () => [
      for (final text in original)
        text.replaceAll('\n', '\n<img src="https://img.example.com/a.png">\n'),
    ],
    '簡體、錯字、廣告、分章全都不同': () => resplit(
      original.map((t) => withAds(withTypos(t))).toList(),
      1700,
    ).map(ChineseUtils.t2s).toList(),
  };
  for (final MapEntry(key: name, value: changed) in changes.entries) {
    test('認得出：$name', () {
      final print = OpeningPrint.of(original);
      final other = OpeningPrint.of(changed());
      expect(print.matches(other), isTrue, reason: '${print.compare(other)}');
      expect(other.matches(print), isTrue);
    });
  }

  test('不同的書兩兩都認不成同一本', () {
    final prints = [for (var i = 1; i <= 40; i++) OpeningPrint.of(book(i))];
    for (final (i, a) in prints.indexed) {
      for (final b in prints.skip(i + 1)) {
        expect(a.matches(b), isFalse, reason: '${a.compare(b)}');
      }
    }
  });

  test('同一個網站每本書都夾著同一段公告，不算同一本', () {
    final notice = novelText(777, length: 800);
    final a = OpeningPrint.of(['$notice${novelText(1)}', novelText(2)]);
    final b = OpeningPrint.of(['$notice${novelText(3)}', novelText(4)]);
    expect(a.matches(b), isFalse, reason: '${a.compare(b)}');
  });

  test('每一章都抓到同一頁時不拿來比', () {
    final page = novelText(5, length: 4000);
    expect(OpeningPrint.of([page, page, page]).isComparable, isFalse);
  });

  test('整本沒分章的大檔也不超過 2 KB，存起來再讀回一樣', () {
    final print = OpeningPrint.of([novelText(6, length: 200000)]);
    final bytes = print.toBytes();
    expect(bytes.length, inInclusiveRange(1000, 2048));
    expect(OpeningPrint.fromBytes(bytes).toBytes(), bytes);
    expect(OpeningPrint.fromBytes(bytes).matches(print), isTrue);
  });

  test('讀壞的指紋當成空的', () {
    expect(OpeningPrint.fromBytes(Uint8List(7)).isComparable, isFalse);
    expect(OpeningPrint.fromBytes(Uint8List(8000)).isComparable, isFalse);
  });

  test('兩本書只共用整章長序或廣告，接下來各寫各的，不算同一本', () {
    final notice = novelText(100, length: 3500);
    final a = OpeningPrint.of([notice, novelText(101)]);
    final b = OpeningPrint.of([notice, novelText(102)]);
    expect(b.matches(OpeningPrint.fromBytes(a.toBytes())), isFalse);
    expect(a.matches(b), isFalse);
  });

  test('極短章節拼起來仍要有足夠的重疊', () {
    final pieces = resplit(original, 90).take(20).toList();
    final print = OpeningPrint.of(pieces);
    expect(print.matches(OpeningPrint.of(original)), isTrue);
    expect(print.matches(OpeningPrint.of(book(2))), isFalse);
  });
}
