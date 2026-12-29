import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';

import '../../support/heavy.dart';

class _UnusedDao extends Fake implements BookSourceDao {}

void main() {
  test('sources whose numbers are written as strings still import', () {
    // 書源分享站（demo-repo.test）給的書源把 lastUpdateTime 寫成字串；Legado 照收。
    const json = '''
[{
  "bookSourceName": "示范小说",
  "bookSourceUrl": "https://demo-novel.test",
  "bookSourceType": "0",
  "customOrder": "3",
  "enabled": "true",
  "enabledExplore": 0,
  "lastUpdateTime": "1792825494301",
  "respondTime": "180000",
  "weight": "0",
  "searchUrl": "/search?q={{key}}",
  "ruleSearch": {"bookList": "class.item", "name": "a@text"}
}]
''';

    final parsed = SourceImportService(dao: _UnusedDao())
        .parseSourcesDetailed(json);

    expect(parsed.importableSources, hasLength(1));
    final source = parsed.importableSources.single;
    expect(source.lastUpdateTime, 1792825494301);
    expect(source.customOrder, 3);
    expect(source.respondTime, 180000);
    expect(source.enabled, isTrue);
    expect(source.enabledExplore, isFalse);
  });

  test('text fields written as objects, arrays or numbers still import', () {
    // 范例牛小说网把 header 寫成物件；Legado 的 StringJsonDeserializer 把物件、
    // 陣列轉成 JSON 文字，數字、true/false 轉成原本的文字。
    const json = '''
[{
  "bookSourceName": "范例牛小说网",
  "bookSourceUrl": "https://www.novel-c-demo.test",
  "header": {"User-Agent": "Mozilla/5.0", "Referer": "https://a.test/"},
  "loginUi": [{"name": "帳號", "type": "text"}],
  "exploreUrl": [{"title": "玄幻", "url": "/x/1"}],
  "concurrentRate": 1000,
  "bookSourceGroup": 1,
  "ruleSearch": {"bookList": ".item", "checkKeyWord": 123, "name": true},
  "ruleToc": {"chapterList": "li", "isVolume": false, "nextPage": "a@href"}
}]
''';

    final source = SourceImportService(dao: _UnusedDao())
        .parseSourcesDetailed(json)
        .importableSources
        .single;

    expect(
      source.header,
      '{"User-Agent":"Mozilla/5.0","Referer":"https://a.test/"}',
    );
    expect(source.loginUi, '[{"name":"帳號","type":"text"}]');
    expect(source.exploreUrl, '[{"title":"玄幻","url":"/x/1"}]');
    expect(source.concurrentRate, '1000');
    expect(source.bookSourceGroup, '1');
    expect(source.ruleSearch?.checkKeyWord, '123');
    expect(source.ruleSearch?.name, 'true');
    expect(source.ruleToc?.isVolume, 'false');
    expect(source.ruleToc?.nextTocUrl, 'a@href');
  });

  test('source switches default on only when missing', () {
    const json = '''
[{"bookSourceName": "a", "bookSourceUrl": "https://a.test",
  "enabled": "disabled", "enabledExplore": "", "enabledCookieJar": "1"},
 {"bookSourceName": "b", "bookSourceUrl": "https://b.test"}]
''';

    final sources = SourceImportService(dao: _UnusedDao())
        .parseSourcesDetailed(json)
        .importableSources;

    expect(sources[0].enabled, isFalse);
    expect(sources[0].enabledExplore, isFalse);
    expect(sources[0].enabledCookieJar, isTrue);
    expect(sources[1].enabled, isTrue);
    expect(sources[1].enabledExplore, isTrue);
  });

  test('novel categories named after anime or films keep a novel site a '
      'novel', () {
    const json = '''
[{
  "bookSourceName": "示范小说",
  "bookSourceUrl": "https://demo-novel.test",
  "exploreUrl": "[{\\"title\\":\\"动漫衍生\\"},{\\"title\\":\\"影视剧本\\"}]"
}]
''';

    final source = SourceImportService(dao: _UnusedDao())
        .parseSourcesDetailed(json)
        .importableSources
        .single;

    expect(source.sourceKind, BookSourceKind.novel);
  });

  test('comic and audio sources are kept, typed and left enabled; film '
      'sources are disabled', () {
    const json = '''
[{"bookSourceName": "示范漫画", "bookSourceUrl": "https://cn.demo-manhua.test"},
 {"bookSourceName": "示范听书", "bookSourceUrl": "https://audio-demo.test"},
 {"bookSourceName": "图源", "bookSourceUrl": "https://img.test",
  "bookSourceType": 2},
 {"bookSourceName": "示范影视", "bookSourceUrl": "https://movie.test"},
 {"bookSourceName": "文件站", "bookSourceUrl": "https://file.test",
  "bookSourceType": 3}]
''';

    final parsed = SourceImportService(dao: _UnusedDao())
        .parseSourcesDetailed(json);

    expect(
      {
        for (final s in parsed.importableSources)
          s.bookSourceName: (s.bookSourceType, s.enabled),
      },
      {'示范漫画': (2, true), '示范听书': (1, true), '图源': (2, true)},
    );
    expect(parsed.unsupportedSources.map((s) => s.bookSourceName), [
      '示范影视',
      '文件站',
    ]);
    for (final source in parsed.unsupportedSources) {
      expect(source.enabled, isFalse);
      expect(source.groupTags, contains(nonNovelSourceGroupTag));
    }
  });

  test(
    'sources an older version disabled as non-novel come back as comics',
    () {
      const json = '''
[{"bookSourceName": "示范漫画", "bookSourceUrl": "https://cn.demo-manhua.test",
  "bookSourceGroup": "漫畫,非小說源,異常", "enabled": false,
  "enabledExplore": false}]
''';

      final source = SourceImportService(dao: _UnusedDao())
          .parseSourcesDetailed(json)
          .importableSources
          .single;

      expect(source.sourceKind, BookSourceKind.comic);
      expect(source.groupTags, {'漫畫'});
      expect(source.enabled, isTrue);
      expect(source.enabledExplore, isTrue);
    },
  );

  test('背景解析交回來的分類、先後與每一層欄位，照固定的預期值', () async {
    const json = '''
[null, "不是書源", {"bookSourceName": "沒有網址"},
 {"bookSourceUrl": "https://nameless.example"},
 {"bookSourceName": "丁", "bookSourceUrl": "https://d.example",
  "bookSourceType": 3, "bookSourceGroup": "工具"},
 {"bookSourceName": "乙", "bookSourceUrl": "https://b.example",
  "bookSourceType": 0, "bookSourceGroup": "精選,自用",
  "bookSourceComment": "說明", "loginUrl": "https://b.example/login",
  "loginUi": [{"name": "帳號", "type": "text"}], "loginCheckJs": "check()",
  "coverDecodeJs": "decode()", "bookUrlPattern": "https://b.example/book/.*",
  "header": {"Referer": "https://b.example/"}, "variableComment": "變數",
  "customOrder": 12, "weight": 7, "enabled": false, "enabledExplore": true,
  "enabledCookieJar": false, "lastUpdateTime": "1792825494301",
  "respondTime": 321, "jsLib": "lib()", "concurrentRate": 1000,
  "exploreUrl": "分類::/list", "exploreScreen": "篩選",
  "searchUrl": "/search?q={{key}}", "lastCheckTime": 99,
  "ruleSearch": {"bookList": ".item", "checkKeyWord": 123, "name": "a@text"},
  "ruleExplore": "{\\"bookList\\":\\".hot\\",\\"author\\":\\".by@text\\"}",
  "ruleBookInfo": {"intro": ".intro@html", "canReName": true},
  "ruleToc": {"chapterList": "li", "isVolume": false, "nextPage": "a@href"},
  "ruleContent": {"content": "#text@html", "replaceRegex": "##舊##新"},
  "ruleReview": "壞掉的規則{"},
 {"bookSourceName": "甲", "bookSourceUrl": "https://a.example",
  "bookSourceType": 2}]
''';
    final parsed = await SourceImportService(dao: _UnusedDao())
        .parseSourcesDetailedAsync(json);

    expect(
      [for (final s in parsed.importableSources) s.bookSourceName],
      ['乙', '甲'],
    );
    expect(
      [for (final s in parsed.unsupportedSources) s.bookSourceName],
      ['丁'],
    );
    final [full, comic] = parsed.importableSources;
    final fields = full.toJson();
    Map<String, Object?> rule(String name) => {
      for (final MapEntry(:key, :value)
          in (jsonDecode(fields.remove(name) as String) as Map).entries)
        key as String: ?value,
    };
    expect(rule('ruleSearch'), {
      'bookList': '.item',
      'checkKeyWord': '123',
      'name': 'a@text',
    });
    expect(rule('ruleExplore'), {'bookList': '.hot', 'author': '.by@text'});
    expect(rule('ruleBookInfo'), {'intro': '.intro@html', 'canReName': 'true'});
    expect(rule('ruleToc'), {
      'chapterList': 'li',
      'isVolume': 'false',
      'nextTocUrl': 'a@href',
    });
    expect(rule('ruleContent'), {
      'content': '#text@html',
      'replaceRegex': '##舊##新',
    });
    expect(rule('ruleReview'), isEmpty);
    expect(fields, {
      'bookSourceUrl': 'https://b.example',
      'bookSourceName': '乙',
      'bookSourceType': 0,
      'bookSourceGroup': '精選,自用',
      'bookSourceComment': '說明',
      'loginUrl': 'https://b.example/login',
      'loginUi': '[{"name":"帳號","type":"text"}]',
      'loginCheckJs': 'check()',
      'coverDecodeJs': 'decode()',
      'bookUrlPattern': 'https://b.example/book/.*',
      'header': '{"Referer":"https://b.example/"}',
      'variableComment': '變數',
      'customOrder': 12,
      'weight': 7,
      'enabled': 0,
      'enabledExplore': 1,
      'enabledCookieJar': 0,
      'lastUpdateTime': 1792825494301,
      'respondTime': 321,
      'jsLib': 'lib()',
      'concurrentRate': '1000',
      'exploreUrl': '分類::/list',
      'exploreScreen': '篩選',
      'searchUrl': '/search?q={{key}}',
    });
    expect(full.lastCheckTime, 0, reason: '校驗時間只存在這台');
    expect(comic.sourceKind, BookSourceKind.comic);
    expect(comic.enabled, isTrue);
    expect(parsed.unsupportedSources.single.enabled, isFalse);
  });

  test('背景解析交回來的書源，和存成檔案再讀回來的一樣', () async {
    final random = Random(testSeed);
    const values = <Object?>[
      null, true, false, -1, 0, 1, 2, 3, 2.5, '0', '1', '2', ' 0009 ', //
      'YES', 'off', 'TRUE', 'false', '', '  ', '@js:result;', '漫畫',
      '非小說源,異常', '無效', '##舊##新', '[{}]', '[0,"a",true]',
    ];
    Object? any() => switch (random.nextInt(12)) {
      0 => {
        'x': [
          1,
          '2',
          null,
          {'n': '深'},
        ],
      },
      1 => [0, 'a', true],
      _ => values[random.nextInt(values.length)],
    };
    final schema = BookSource(
      ruleExplore: ExploreRule(),
      ruleSearch: SearchRule(),
      ruleBookInfo: BookInfoRule(),
      ruleToc: TocRule(),
      ruleContent: ContentRule(),
      ruleReview: ReviewRule(),
    ).toJson();
    Map<String, Object?> randomSource(int i) => {
      '不認得的欄位': any(),
      for (final MapEntry(:key, :value) in schema.entries)
        if (random.nextInt(5) != 0)
          key: value is! Map
              ? any()
              : switch (random.nextInt(5)) {
                  0 => 'bad{',
                  1 => null,
                  2 => jsonEncode({
                    for (final field in value.keys) field: any(),
                  }),
                  _ => {
                    for (final field in value.keys)
                      if (random.nextBool()) field: any(),
                  },
                },
      if (i % 11 != 0) 'bookSourceUrl': 'https://s$i.example/',
      if (i % 7 != 0) 'bookSourceName': '書源 $i',
    };
    final service = SourceImportService(dao: _UnusedDao());
    var compared = 0;
    for (var batch = 0; batch < (heavyTests ? 20 : 2); batch++) {
      final parsed = await service.parseSourcesDetailedAsync(
        jsonEncode([null, 42, for (var i = 0; i < 250; i++) randomSource(i)]),
      );
      expect(parsed.unsupportedSources, isNotEmpty);
      for (final source in parsed.allSources) {
        final stored = jsonEncode(source.toJson());
        expect(
          jsonEncode(
            BookSource.fromJson(jsonDecode(stored) as Map<String, dynamic>)
                .toJson(),
          ),
          stored,
          reason: '種子 $testSeed',
        );
        compared++;
      }
    }
    expect(compared, greaterThan(200));
  });
}
