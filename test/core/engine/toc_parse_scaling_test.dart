import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:night_reader/core/engine/parsers/analyze_by_css.dart';
import 'package:night_reader/core/engine/web_book/chapter_list_parser.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../test_helper.dart';

/// 章名與網址只需比對連結本身。逐章回到父節點搜尋會反覆掃過整份目錄。
class _ChapterList extends dom.Element {
  _ChapterList() : super.tag('div');

  int queries = 0;

  @override
  List<dom.Element> querySelectorAll(String selector) {
    queries++;
    return super.querySelectorAll(selector);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();

  final source = BookSource.fromJson({
    'bookSourceName': '目錄效能',
    'bookSourceUrl': 'https://toc.test',
    'ruleToc': {
      'chapterList': 'class.list@a',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
  });
  final book = Book(
    bookUrl: 'https://toc.test/book/',
    origin: 'https://toc.test',
    name: '目錄效能',
    tocUrl: 'https://toc.test/book/',
  );

  String tocHtml(int chapters) =>
      '<html><body><div class="list">'
      '${List.generate(chapters, (i) => '<a href="/book/$i.html">第${i + 1}章</a>').join()}'
      '</div></body></html>';

  test('reading chapter links never searches the parent list again', () {
    final list = _ChapterList();
    for (var i = 0; i < 64; i++) {
      list.append(
        dom.Element.tag('a')
          ..text = '第${i + 1}章'
          ..attributes['href'] = '/book/$i.html',
      );
    }
    final links = list.querySelectorAll('a');
    expect(links, hasLength(64));
    expect(list.queries, 1);
    for (final (i, link) in links.indexed) {
      final css = AnalyzeByCss(link);
      expect(css.getString('a@text'), '第${i + 1}章');
      expect(css.getString('a@href'), '/book/$i.html');
    }
    expect(list.queries, 1);
  });

  test('各種只看連結自己的寫法，逐章取值都不回頭查整份目錄', () {
    final list = _ChapterList();
    for (var i = 0; i < 64; i++) {
      list.append(
        dom.Element.tag('a')
          ..text = '第${i + 1}章'
          ..className = 't 連結'
          ..attributes['href'] = '/book/$i.html',
      );
    }
    final links = list.children.toList();
    for (final selector in const [
      'a[href]',
      'a[href^="/book/"]',
      'a.連結',
      'a[class="t 連結"]',
      'div > p a',
      'a, h3 a',
    ]) {
      final matches = selector == 'div > p a' ? 0 : 1;
      for (final link in links) {
        for (final rule in [selector, '@css:$selector']) {
          expect(
            AnalyzeByCss(link).getElements(rule),
            hasLength(matches),
            reason: rule,
          );
        }
      }
    }
    expect(list.queries, 0);
  });

  test('目錄中途增減後，照新的位置選章節', () {
    final list = dom.Element.tag('dl');
    void add(String tag, String id) =>
        list.append(dom.Element.tag(tag)..id = id);
    add('dt', 't');
    for (final id in ['a', 'b', 'c', 'd']) {
      add('dd', id);
    }
    List<String> pick(String rule) =>
        AnalyzeByCss(list).getElements(rule).map((e) => e.id).toList();

    expect(pick('dd:nth-of-type(2)'), ['b']);
    expect(pick('dt ~ dd:gt(2)'), ['c', 'd']);
    expect(pick('children[0:-2]'), ['t', 'a', 'b', 'c']);
    list.children.first.remove();
    list.nodes.add(list.children.first..remove());
    expect(pick('dd:nth-of-type(2)'), ['c']);
    expect(pick('dt ~ dd:gt(2)'), <String>[]);
    expect(pick('dd:last-child'), ['a']);
    expect(pick('children[0:-2]'), ['b', 'c', 'd']);
  });

  test('規則把每一章的編號寫進選擇器時，每章都選到自己', () {
    final link = dom.Element.tag('a');
    dom.Element.tag('div').append(link);
    for (final round in [0, 1]) {
      for (var i = 0; i < 1500; i++) {
        link.attributes['data-id'] = '$i';
        expect(AnalyzeByCss(link).getElements('a[data-id="$i"]:first-child'), [
          same(link),
        ], reason: '第 $round 輪第 $i 章');
      }
    }
  });

  Future<ChapterListResult> parse(String html) => ChapterListParser.parse(
    source: source,
    book: book,
    body: html,
    baseUrl: book.tocUrl,
  );

  test('a long TOC keeps every chapter in order', () async {
    final result = await parse(tocHtml(4000));
    expect(result.chapters, hasLength(4000));
    for (final (i, chapter) in result.chapters.indexed) {
      expect(chapter.title, '第${i + 1}章');
      expect(chapter.url, 'https://toc.test/book/$i.html');
    }
  });

  // 另量整條解析流程，涵蓋選取連結以外的成本。執行前設定 TOC_TIMING=1。
  if (Platform.environment['TOC_TIMING'] != '1') return;

  /// 取三次中最快的一次，減少機器忙碌造成的雜訊。
  Future<int> fastestMicros(int chapters) async {
    final html = tocHtml(chapters);
    var best = 1 << 62;
    for (var run = 0; run < 3; run++) {
      final watch = Stopwatch()..start();
      final result = await parse(html);
      watch.stop();
      expect(result.chapters, hasLength(chapters));
      if (watch.elapsedMicroseconds < best) best = watch.elapsedMicroseconds;
    }
    return best;
  }

  test('a TOC four times longer takes far less than sixteen times as '
      'long', () async {
    await fastestMicros(500);
    final small = await fastestMicros(1000);
    final large = await fastestMicros(4000);

    debugPrint('1000 章 $small µs，4000 章 $large µs');
    // 線性約 4 倍，平方級約 16 倍；留足雜訊空間，只擋平方級。
    expect(
      large / small,
      lessThan(9),
      reason: '1000 章 $small µs，4000 章 $large µs',
    );
  });
}
