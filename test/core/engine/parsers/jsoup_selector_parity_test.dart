import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/engine/parsers/analyze_by_css.dart';
import 'package:night_reader/core/engine/parsers/css/analyze_by_css_support.dart';
import 'package:night_reader/core/engine/web_book/chapter_list_parser.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../../test_helper.dart';

const _links =
    '<div><p>'
    '<a href="/Book/1" class="連結" target="_BLANK" data-x="x:first-child">甲</a>'
    '<a href="/2" target="_blank">乙</a>'
    '<a href="/3" class="連結">丙</a>'
    '</p></div>';

void _selectLinks((SendPort, List<String>) args) {
  final (port, selectors) = args;
  final root = html.parse(_links).querySelector('div')!;
  port.send({
    for (final selector in selectors)
      selector: selectWithSelfCompat(
        root,
        selector,
      ).map((e) => e.text).toList(),
  });
}

/// 預設規則與 CSS 選擇器照 Legado（`AnalyzeByJSoup`）與它用的 Jsoup 1.16.2。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();

  AnalyzeRule rule(String html) =>
      AnalyzeRule(source: BookSource(bookSourceUrl: 'https://site.test'))
          .setContent(html, baseUrl: 'https://site.test/toc');

  Future<List<String>> toc(String html, Map<String, String> ruleToc) async {
    final chapters = (await ChapterListParser.parse(
      source: BookSource.fromJson({
        'bookSourceName': '選擇器',
        'bookSourceUrl': 'https://site.test',
        'ruleToc': ruleToc,
      }),
      book: Book(
        bookUrl: 'https://site.test/toc',
        tocUrl: 'https://site.test/toc',
        origin: 'https://site.test',
      ),
      body: html,
      baseUrl: 'https://site.test/toc',
    )).chapters;
    return [for (final c in chapters) '${c.title}|${c.url}'];
  }

  const three =
      '<div><a href="/1">第一章</a><a href="/2">第二章</a><a href="/3">第三章</a></div>';

  test('方括號裡的幾個索引照寫的順序取', () {
    expect(rule(three).getStringList('tag.a[0,1]@text'), ['第一章', '第二章']);
    expect(rule(three).getStringList('tag.a[-1,0]@text'), ['第三章', '第一章']);
    expect(rule(three).getStringList('tag.a[0:1,2]@text'), [
      '第一章',
      '第二章',
      '第三章',
    ]);
    expect(rule(three).getStringList('tag.a[!0]@text'), ['第二章', '第三章']);
    expect(rule(three).getStringList('tag.a.1@text'), ['第二章']);
  });

  test(':has 只看底下的元素，不算自己', () {
    const html =
        '<section><div class="chapter"><div>正文</div></div><div class="chapter">廣告</div></section>';
    expect(rule(html).getStringList('@css:.chapter:has(div)@text'), ['正文']);
    expect(
      rule('<p><a href="/1">一</a></p>').getElements('@css:a:has(a)'),
      isEmpty,
    );
  });

  test('[屬性~=正則] 一律是正則，正則裡的方括號不算結尾', () async {
    const html = '<a href="/chapter/1">第一章</a><a href="/about">關於</a>';
    expect(
      await toc(html, {
        'chapterList': '@css:a[href~=chapter]',
        'chapterName': 'text',
        'chapterUrl': 'href',
      }),
      ['第一章|https://site.test/chapter/1'],
    );
    expect(
      await toc(html, {
        'chapterList': '@css:a[href~=/chapter/[0-9]+]',
        'chapterName': 'text',
        'chapterUrl': 'href',
      }),
      ['第一章|https://site.test/chapter/1'],
    );
  });

  test('[屬性~=正則] 沒有這個屬性就不算，有但是空的算', () {
    const html =
        '<a data-url="/1">第一章</a><a href="/home">首頁</a><a data-url="">空</a>';
    expect(rule(html).getStringList('@css:a[data-url~=.*]@text'), ['第一章', '空']);
    expect(rule(html).getStringList(r'@css:a[data-url~=^$]@text'), ['空']);
  });

  test('[屬性=值] 不分大小寫、不看頭尾空白', () {
    const html =
        '<a data-kind="CHAPTER" href="/1">一</a><a data-kind=" chapter " href="/2">二</a>'
        '<a data-kind="chapter-preview" href="/3">三</a>';
    expect(rule(html).getStringList('@css:a[data-kind=chapter]@text'), [
      '一',
      '二',
    ]);
    expect(
      rule('<a data-kind="CHAPTER">一</a>')
          .getStringList('@css:a[data-kind=chapter]@text'),
      ['一'],
    );
  });

  test('text. 在自己的文字裡找：跨文字節點、不分大小寫', () {
    expect(
      rule('<div><a href="/1">第一<i></i>章</a></div>')
          .getStringList('text.第一章@text'),
      ['第一章'],
    );
    expect(
      rule('<div><a href="/1">Chapter 1</a></div>')
          .getStringList('text.chapter@text'),
      ['Chapter 1'],
    );
    // 字只在子元素裡：只選到 <b>，父元素自己的文字沒有。
    expect(
      rule('<div><p class="p"><b class="b">第一章</b></p></div>')
          .getStringList('text.第一章@class'),
      ['b'],
    );
  });

  test('id. 收齊每個同 ID 的元素', () {
    const html =
        '<div><a id="chapter" href="/1">第一章</a><a id="chapter" href="/2">第二章</a></div>';
    expect(rule(html).getStringList('id.chapter@text'), ['第一章', '第二章']);
  });

  test('@abs:屬性 照 Jsoup：完整網址照原樣，相對的照 <base>，沒有基準是空的', () {
    expect(
      rule('<a href="https://site.test/chapter/1">一</a>')
          .getString('a@abs:href'),
      'https://site.test/chapter/1',
    );
    expect(
      rule(
        '<html><head><base href="https://cdn.test/b/"></head><body><img src="x.png"></body></html>',
      ).getString('img@abs:src'),
      'https://cdn.test/b/x.png',
    );
    expect(rule('<a href="/chapter/1">一</a>').getString('a@abs:href'), '');
    expect(
      rule('<div><base href="https://x.test/"><a href="b">b</a></div>')
          .getString('a@abs:href'),
      'https://x.test/b',
    );
  });

  // 預期值都用 Jsoup 1.16.2 的 select、is 跑過。
  test('從一個章節往下選時，章節外面的祖先與兄弟不算', () {
    final page = html.parse(
      '<div id="w"><ul id="u"><li id="l1"><h3 id="h1"><a id="a1">一</a></h3></li>'
      '<li id="l2"><h3 id="h2"><a id="a2">二</a><b id="b2">乙</b></h3>'
      '<a id="a3">三</a></li></ul></div>',
    );
    final item = page.querySelector('#l2')!;
    for (final (selector, expected) in const [
      ('div a', <String>[]),
      ('div li', <String>[]),
      // Jsoup 的 `>` 只看父元素，不管父元素在不在範圍裡。
      ('ul > li', ['l2']),
      ('ul > li a', ['a2', 'a3']),
      ('div > ul > li > a', ['a3']),
      ('li + li', <String>[]),
      ('li + li a', <String>[]),
      ('ul li:not(.x) h3 a', <String>[]),
      ('a:not(div a)', ['a2', 'a3']),
      ('li a', ['a2', 'a3']),
      ('li > h3 > a, li > a', ['a2', 'a3']),
      ('h3 + a', ['a3']),
      ('a + b', ['b2']),
      ('> a', ['a3']),
      ('> h3 > a', ['a2']),
      ('+ a', <String>[]),
      ('li', ['l2']),
    ]) {
      for (final rule in ['@css:$selector', selector]) {
        expect(
          AnalyzeByCss(item).getElements(rule).map((e) => e.id),
          expected,
          reason: rule,
        );
      }
    }
    // 問元素本身符不符合時仍看整棵樹。
    expect(elementMatchesSelectorCompat(item, 'ul > li + li'), isTrue);
    expect(
      elementMatchesSelectorCompat(page.querySelector('#a2')!, 'div a'),
      isTrue,
    );
  });

  test('逗號後面那幾組開頭的 > 不算，同 Jsoup', () {
    const html = '<div id="w"><p><a>一</a></p><ul><li><a>二</a></li></ul></div>';
    for (final (selector, expected) in const [
      ('p:contains(一) a, > li a', ['一', '二']),
      ('p:contains(一) a, + li a', ['一', '二']),
      ('div:has(zzz, > li a) a', ['一', '二']),
      ('p:contains(一), > li > a', ['一', '二']),
      // 整條開頭的照樣相對於起點。
      ('> li a, p:contains(一) a', ['一']),
    ]) {
      expect(
        rule(html).getStringList('@css:$selector@text'),
        expected,
        reason: selector,
      );
    }
  });

  test('詳情初始化只找到一個元素時，之後的規則仍可以從 body 寫起', () {
    const html =
        '<html><body><div class="page"><div class="info"><h1>書</h1>'
        '<p>作者</p></div></div></body></html>';
    final info = rule(html).getElement('class.info');
    final item = AnalyzeRule().setContent(info, baseUrl: 'https://site.test/');
    for (final selector in const [
      'body .info h1',
      'html body h1',
      'html > body .info > h1',
      'body h1:contains(書)',
    ]) {
      for (final rule in ['@css:$selector@text', '$selector@text']) {
        expect(item.getStringList(rule), ['書'], reason: rule);
      }
    }
    // 其餘外層照舊不算。
    expect(item.getStringList('@css:.page h1@text'), isEmpty);
    expect(item.getStringList('@css:body .page h1@text'), isEmpty);
  });

  test('章名先找外層的寫法落空時，接著用後備的寫法', () async {
    expect(
      await toc(
        '<div class="box"><ul>'
        '<li><a class="tag">最新</a><a class="name" href="/1">第一章</a></li>'
        '<li><a class="tag">免費</a><a class="name" href="/2">第二章</a></li>'
        '</ul></div>',
        {
          'chapterList': 'tag.li',
          'chapterName': '.box a@text||.name@text',
          'chapterUrl': '.name@href',
        },
      ),
      ['第一章|https://site.test/1', '第二章|https://site.test/2'],
    );
  });

  test('一次排除好幾種章節、數字開頭的類別都選得到', () async {
    const body =
        '<ul>'
        '<li class="vip x"><a href="/1">一</a></li>'
        '<li class="ad"><a href="/ad">廣告</a></li>'
        '<li class="vip"><a href="/2">二</a></li>'
        '<li class="1卷"><a href="/3">三</a></li>'
        '</ul>';
    for (final (list, expected) in const [
      ('li:not(.ad, .x) a', ['二', '三']),
      ('li:not(.vip.x) a', ['廣告', '二', '三']),
      ('li a:not(.ad > a)', ['一', '二', '三']),
      ('li.1卷 a', ['三']),
      // 其中一組寫壞，整條都不取。
      ('li a, li:first a', <String>[]),
      ('li a:not()', <String>[]),
      ('li:not(.ad, ) a', <String>[]),
      ('li >', <String>[]),
      ('li > + a', <String>[]),
    ]) {
      for (final rule in ['@css:$list', list]) {
        expect(
          (await toc(body, {
            'chapterList': rule,
            'chapterName': 'text',
            'chapterUrl': 'href',
          })).map((chapter) => chapter.split('|').first),
          expected,
          reason: rule,
        );
      }
    }
  });

  test('內容就是一段標籤時，條件也看最外層那個標籤', () {
    const link = '<a class="t 連結" href="/book/1.html"><b>第一章</b></a>';
    for (final (selector, expected) in const [
      ('a[href]', '第一章'),
      ('a[href^="/book"]', '第一章'),
      ('a.連結[href*=book]', '第一章'),
      ('*.t b', '第一章'),
      ('.連結 > b', '第一章'),
      ('a[title]', null),
      ('a[href^="/x"]', null),
      ('*.x b', null),
    ]) {
      for (final rule in [selector, '@css:$selector']) {
        expect(
          AnalyzeByCss(link).getString('$rule@text'),
          expected,
          reason: rule,
        );
      }
    }
  });

  test('網址值裡的冒號、空白和逗號不影響同一個條件裡的大小寫與下一頁', () async {
    const body =
        '<div>'
        '<a class="連結" target=" _BLANK " href="https://site.test/book/1">甲</a>'
        '<a class="連結" target="_blank" href="https://site.test/book/2">乙</a>'
        '<a class="連結" target="_blank" href="https://site.test/other/3">丙</a>'
        '<a rel="NEXT" href="https://site.test/list/2">下一頁</a>'
        '</div>';
    final result = await ChapterListParser.parse(
      source: BookSource.fromJson({
        'bookSourceName': '目錄',
        'bookSourceUrl': 'https://site.test',
        'ruleToc': {
          'chapterList':
              '@css:a.連結[target=_blank][href^="https://site.test/book/"]',
          'chapterName': 'text',
          'chapterUrl': 'href',
          'nextTocUrl':
              '@css:a[rel=next][href^="https://site.test/list/"]@href',
        },
      }),
      book: Book(bookUrl: 'https://site.test/toc', origin: 'https://site.test'),
      body: body,
      baseUrl: 'https://site.test/toc',
    );
    expect(result.chapters.map((c) => (c.title, c.url)), [
      ('甲', 'https://site.test/book/1'),
      ('乙', 'https://site.test/book/2'),
    ]);
    expect(result.nextUrls, ['https://site.test/list/2']);
    final node = html
        .parse('<a target="_BLANK" title="x: + a,b]c  d">甲</a>')
        .querySelector('a')!;
    expect(
      elementMatchesSelectorCompat(
        node,
        'a[target=_blank][title="x: + a,b]c  d"]',
      ),
      isTrue,
    );
  });

  test('章名裡的右括號不會提早結束條件，其他分組也照取', () async {
    const main =
        '<a target="_BLANK" href="/1">甲</a><a target="_blank" href="/2">乙</a>';
    const appendix = '<a href="/3">3) 附錄</a>';
    for (final filter in [
      r'a:contains(3\) 附錄)',
      r'a:containsWholeText(3\) 附錄)',
      r'a:matchesWholeText(^\d+\)\s+)',
    ]) {
      for (final extra in [appendix, '']) {
        expect(
          await toc('<div>$main$extra</div>', {
            'chapterList': '@css:a[target=_blank], $filter',
            'chapterName': 'text',
            'chapterUrl': 'href',
          }),
          [
            '甲|https://site.test/1',
            '乙|https://site.test/2',
            if (extra.isNotEmpty) '3) 附錄|https://site.test/3',
          ],
          reason: filter,
        );
      }
    }
    expect(rule(three).getStringList('@css:a@text'), ['第一章', '第二章', '第三章']);
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('原文條件可用在排除與分組，大小寫、連續空格和換行都算', () async {
    const body =
        '<div>'
        '<a target="_BLANK" href="/1">甲</a><a target="_blank" href="/2">乙</a>'
        '<a target="_blank" href="/ad">廣告</a><a href="/3">附錄</a>'
        '</div>';
    expect(
      await toc(body, {
        'chapterList': '@css:a[target=_blank]:not(:containsWholeText(廣告)), a:containsWholeText(附錄)',
        'chapterName': 'text',
        'chapterUrl': 'href',
      }),
      [
        '甲|https://site.test/1',
        '乙|https://site.test/2',
        '附錄|https://site.test/3',
      ],
    );
    final root = html
        .parse('<div><a>X  <b>Y</b><br>Z</a><a>x Y<br>Z</a></div>')
        .querySelector('div')!;
    final first = root.children.first;
    for (final query in [
      'a:containsWholeText(X  Y\nZ)',
      'a:containsWholeOwnText(X  \nZ)',
      r'a:matchesWholeText(^X  Y\nZ$)',
      r'a:matchesWholeOwnText(^X  \nZ$)',
    ]) {
      expect(selectWithSelfCompat(root, query), [first], reason: query);
    }
    expect(selectWithSelfCompat(root, 'a:containsWholeOwnText(Y)'), [
      root.children.last,
    ]);
    expect(selectWithSelfCompat(root, 'a:containsWholeText(x  Y)'), isEmpty);
    expect(selectWithSelfCompat(root, 'a:not(:containsWholeText())'), isEmpty);
  });

  test('屬性相等搭配中文類別、萬用符號與無效條件都能結束，接著仍能取目錄', () async {
    const expected = {
      'a.連結[target=_blank]': ['甲'],
      '*[target=_blank]': ['甲', '乙'],
      'p:has(a.連結[target=_blank])': ['甲乙丙'],
      'a:not(.連結[target=_blank])': ['乙', '丙'],
      'a[target=_blank]:first-child': ['甲'],
      'a[data-x="x:first-child"]': ['甲'],
      'a[target=_blank]:first': <String>[],
      'a[target=_blank]:link': <String>[],
      'a[target=_blank]:visited': <String>[],
      'a[target=_blank]:hover': <String>[],
      'a[target=_blank]:unknown': <String>[],
      'a + a, a[target=_blank]:first': <String>[],
      'a:not([target=_blank]:link)': <String>[],
      'a[target=_blank][href]': ['甲', '乙'],
      'a[href]': ['甲', '乙', '丙'],
    };
    // 同步查詢一旦又繞回原條件，同一條執行緒的計時器也不會響。
    final port = ReceivePort();
    final worker = await Isolate.spawn(_selectLinks, (
      port.sendPort,
      expected.keys.toList(),
    ), onError: port.sendPort);
    try {
      expect(await port.first.timeout(const Duration(seconds: 5)), expected);
    } finally {
      worker.kill(priority: Isolate.immediate);
      port.close();
    }
    expect(
      await toc(_links, {
        'chapterList': '@css:a.連結[target=_blank]',
        'chapterName': 'text',
        'chapterUrl': 'href',
      }),
      ['甲|https://site.test/Book/1'],
    );
  });

  test('屬性相等配上別的屬性條件照常選得到，不會卡住', () {
    const html =
        '<a data-type="chapter" href="/chapter/1">一</a><a data-type="CHAPTER " href="/2">二</a>'
        '<a data-type="chapter">沒有網址</a><a href="/x">x</a>';
    expect(rule(html).getStringList('@css:a[data-type=chapter][href]@text'), [
      '一',
      '二',
    ]);
    expect(
      rule(html).getStringList('@css:a[href=/chapter/1][data-type]@text'),
      ['一'],
    );
  });

  test(':has 以正在檢查的元素為界，逗號分開的幾組有一組成立就算', () {
    const html =
        '<section><div class="d1"><a href="/1">一</a></div></section>'
        '<div class="d2"><section><a href="/2">二</a></section></div>'
        '<div class="d3"><a href="/3">三</a></div>';
    expect(rule(html).getStringList('@css:div:has(section a)@class'), ['d2']);
    expect(rule(html).getStringList('@css:div:has(> p, a)@class'), [
      'd1',
      'd2',
      'd3',
    ]);
  });

  test('[屬性~="…"] 的引號也是正則的一部分（同 Jsoup）', () {
    const html = '<a class="chapter listed">一</a>';
    expect(rule(html).getStringList('@css:a[class~="chapter"]@text'), isEmpty);
    expect(rule(html).getStringList('@css:a[class~=chapter]@text'), ['一']);
  });

  test('@abs: 的空網址照 <base> 是基準本身', () {
    expect(
      rule(
        '<html><head><base href="https://cdn.test/b/"></head><body><a href="">a</a></body></html>',
      ).getString('a@abs:href'),
      'https://cdn.test/b/',
    );
  });
}
