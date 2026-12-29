import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_prompt.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/chapter_content_kind.dart';

BookSource _source() => BookSource(
  bookSourceUrl: 'https://site.example',
  bookSourceName: '範例書閣',
  bookSourceGroup: '常用',
  customOrder: 7,
  enabled: false,
  searchUrl: '/search?q={{key}}',
  ruleContent: ContentRule(content: 'id.content@text'),
);

void main() {
  test('every object in every tool schema lists its fields, and a tool '
      'without parameters sends none (Gemini rejects empty objects)', () {
    void check(Object? schema, String path) {
      if (schema is! Map) return;
      if (schema['type'] == 'object') {
        expect(schema['properties'], isA<Map>(), reason: path);
        expect((schema['properties'] as Map), isNotEmpty, reason: path);
      }
      for (final MapEntry(:key, :value) in schema.entries) {
        if (value is Map) {
          for (final MapEntry(key: name, value: inner) in value.entries) {
            check(inner, '$path.$key.$name');
          }
        }
        check(schema['items'], '$path.items');
      }
    }

    for (final tool in [...aiRepairTools, ...aiFindTools]) {
      if (tool.parameters.isEmpty) continue;
      check(tool.parameters, tool.name);
    }
    final shelf = aiFindTools.firstWhere((tool) => tool.name == 'shelf');
    expect(shelf.parameters, isEmpty);
    final submit = aiRepairTools.firstWhere((tool) => tool.name == 'submit');
    final patch =
        (submit.parameters['properties'] as Map)['patch']
            as Map<String, Object?>;
    expect(
      (patch['properties'] as Map)['ruleSearch'],
      containsPair('type', 'object'),
    );
    expect((patch['properties'] as Map)['bookSourceType'], {'type': 'integer'});
  });

  test(
    'the opening says why the source was sent: what the last check found',
    () {
      // 2026-11-13 品墨楼：開場重新校驗沒問題，AI 不知道為什麼送來，每段都查。
      const probe = SourceProbeReport(logs: [], requests: []);
      String opening(BookSource source) => aiRepairOpening(
        source: source,
        checkResult: '沒有問題',
        probe: probe,
      ).last.content;

      final sent = _source()
        ..bookSourceGroup = '異常,搜尋失效'
        ..bookSourceComment = '// Error: 搜尋: 搜尋結果為空 (我的)';
      expect(
        opening(sent),
        contains('# 送來修的原因\n上一次校驗的結論：搜尋失效：搜尋: 搜尋結果為空 (我的)。'),
      );
      expect(opening(_source()), isNot(contains('送來修的原因')));
    },
  );

  test('the opening lists the fetched pages without their text; the '
      'clipboard prompt keeps the text', () {
    const probe = SourceProbeReport(
      logs: [(10, '︾開始解析搜尋頁')],
      requests: [
        'https://site.example/s?q=1',
        '  ← 頁 1｜https://site.example/s?q=1 200 text/html，900 位元組，精簡後 '
            '300 字：<div class="list">第一本書</div>',
      ],
    );
    final opening = aiRepairOpening(
      source: _source(),
      checkResult: '搜尋失效',
      probe: probe,
    ).last.content;
    expect(opening, contains('頁 1｜https://site.example/s?q=1 200 text/html'));
    expect(opening, contains('（內容沒放進開場）'));
    expect(opening, isNot(contains('第一本書')));
    expect(
      aiRepairClipboardPrompt(
        source: _source(),
        checkResult: '搜尋失效',
        probe: probe,
      ),
      contains('第一本書'),
      reason: '網頁版 AI 沒有讀頁的工具',
    );
  });

  group('reading the AI reply', () {
    AiToolCall call(String name, String arguments) =>
        AiToolCall(id: 'call_1', name: name, arguments: arguments);

    test(
      'a tool call is read into a command, with a key for its arguments',
      () {
        final test = readAiRepairCall(
          call(
            'test',
            '{"patch":{"ruleSearch":{"bookList":".item"}},"note":"列表換了"}',
          ),
        );
        final command = test.command! as AiTest;
        expect(command.note, '列表換了');
        expect(command.change.patch, {
          'ruleSearch': {'bookList': '.item'},
        });
        expect(
          test.key,
          readAiRepairCall(
            call(
              'test',
              '{"note":"說明不同","patch":{"ruleSearch":{"bookList":".item"}}}',
            ),
          ).key,
          reason: '同樣的參數、說明不同，key 一樣',
        );

        final read = readAiRepairCall(call('read', '{"page":"3"}'));
        expect((read.command! as AiRead).page, 3, reason: '頁碼寫成字串也認');
        final fetch = readAiRepairCall(call('fetch', '{"url":"/"}'));
        expect((fetch.command! as AiFetch).url, '/');
      },
    );

    test('an unreadable call is told what was wrong', () {
      expect(
        readAiRepairCall(call('dance', '{}')).fact,
        allOf(startsWith(aiRepairBadCall), contains('沒有叫 dance 的工具')),
      );
      expect(
        readAiRepairCall(call('fetch', '{"url":')).fact,
        contains('參數不是合法的 JSON'),
      );
      // 2026-11-14 阅客书库：模型把內建的工具標記寫進參數，只回「Unexpected
      // character」時它看不出壞在哪，照樣再送兩次，三次讀不懂就停下。
      final broken = readAiRepairCall(
        call('test', '{"note">試抓</parameter>, "patch": {}}'),
      ).fact;
      expect(broken, contains('第 8 個字'));
      expect(broken, contains('{"note">試抓</parameter>'));
      expect(
        readAiRepairCall(call('fetch', '["/"]')).fact,
        contains('參數要是一個 JSON 物件'),
      );
      // 審查：選填參數的型別不對時是讀不懂，不是丟出例外中止整件。
      final wrongType = readAiRepairCall(call('test', '{"patch":{},"from":7}'));
      expect(wrongType.command, isNull);
      expect(wrongType.fact, contains('值不對'));
      expect(
        readAiRepairCall(call('submit', '{}')).fact,
        allOf(contains('少了必要的參數'), contains('patch')),
      );
      expect(readAiRepairCall(call('submit', '{}')).command, isNull);
    });

    test('every tool says which arguments it needs', () {
      for (final tool in aiRepairTools) {
        final properties = tool.parameters['properties']! as Map;
        for (final name in tool.parameters['required']! as List) {
          expect(properties, contains(name), reason: tool.name);
        }
      }
    });

    test('every give-up reason is explained where the AI picks it', () {
      final giveUp = aiRepairTools.singleWhere((t) => t.name == 'give_up');
      final why = (giveUp.parameters['properties']! as Map)['why'] as Map;
      expect(why['enum'], aiGiveUpLabels.keys.toList());
      for (final key in aiGiveUpLabels.keys) {
        expect(why['description'], contains('$key：'), reason: key);
      }
    });

    test(
      'the AI is told how fetched content counts, with the check numbers',
      () {
        // 2026-11-13 示范站：AI 不知道正文怎樣算抓到，花四輪猜門檻。
        expect(
          aiRepairSystemPrompt,
          allOf(
            contains('小說去掉圖片後至少 $chapterTextMinRunes 字'),
            contains('至少 ${ChapterContentKind.novelMinRunes} 字是小說'),
            contains('至少 ${ChapterContentKind.comicMinImages} 張圖'),
            contains('give_up 的 not_a_book'),
          ),
        );
      },
    );

    test('the AI is told only the check, not test, tries a second book', () {
      // 試抓是書源除錯，同 Legado 只走搜尋結果第一本；改試第二本的只有校驗。
      // 原本寫「試抓與校驗都會改試第二本」，第一本下架時 AI 會以為兩本都打不開。
      expect(
        aiRepairSystemPrompt,
        allOf(
          contains('從搜尋 test 時只走搜尋結果的第一本'),
          contains('校驗從第一本往下走'),
          isNot(contains('試抓與校驗都從搜尋結果的第一本')),
        ),
      );
    });

    test('the AI is told a failed connect is not the site answering 500', () {
      // 2026-11-14 實跑：望山阁、大青、示范成人小说、示范书网、示范狼小说兩件，AI 把
      // java.connect 連不上時夜讀填的 500 當成網站回的，多花一兩輪。
      expect(
        aiRepairSystemPrompt,
        allOf(contains('夜讀填的 500'), contains('這段程式送出的請求')),
      );
    });

    test(
      'before saying a site is gone, the AI tries each opening of it once',
      () {
        // 2026-11-14 實跑：躺着看只看裸網域就判網站不在了（www 還是小說站）；
        // 示范成人小说、示范书网同樣的逾時試了 9、7 輪。
        expect(
          aiRepairSystemPrompt,
          allOf(
            contains('https、http、有沒有 www、m. 的首頁各看一次'),
            contains('同樣的失敗不再換路徑重試'),
          ),
        );
      },
    );

    test('unstable websites are explicitly unfixable and removable', () {
      // 2026-11-14 白河、阅客书库、思悦小说的網站一下 200、一下 429 或 502，
      // 86阅书時快時慢，AI 一直重試、換主機、先修別段，各花二三十輪。還原
      // 阅客书库的對話問 AI：「再送一次」沒寫上限、跟「不再等第二次」打架，
      // 換網域與查其他段它當成診斷。開場或工具結果後面列出「同一個請求這次
      // 回過不同的結果」、或網站要隔一段時間再來時，只看一輪別的網域與版本
      // 就放棄，蓋過其他每一條；不等間隔重送（使用者 2026-11-16：網站不穩定
      // ＝修不好，但鏡像、手機版可能是另一台主機）。
      expect(
        aiRepairSystemPrompt,
        allOf([
          contains('網站不穩定＝無法修復'),
          contains('偶爾抓得到不算能用'),
          contains('開場或工具結果後面列出「同一個請求這次回過不同的結果」'),
          contains('同一次回覆一起看一輪那一段'),
          contains('都一樣就用 give_up 的 site_unstable 放棄'),
          contains('這條蓋過其他每一條'),
          contains('不查其他段'),
          contains('不等過那段時間再送同一個請求'),
          contains('只送這一次'),
        ]),
      );
      final giveUp = aiRepairTools.firstWhere((t) => t.name == 'give_up');
      final why = (giveUp.parameters['properties'] as Map)['why'] as Map;
      expect(why['description'], contains('時好時壞'));
      expect(why['description'], contains('限制請求的頻率'));
      expect(why['description'], contains('慢到超過校驗的時限'));
    });

    test('only an unstable discovery page is not an unstable website', () {
      // 發現頁一次 15 秒沒回應、再送就成功，搜尋到正文都正常，AI 照「書源
      // 要用的一段不穩定」放棄，整個書源被排出搜尋與閱讀。
      expect(
        aiRepairSystemPrompt,
        allOf([
          contains('搜尋、詳情、目錄、正文有一段不穩定'),
          contains('只有發現頁這樣（時好時壞、被限流或太慢）'),
          contains('不算網站不穩定，不用 site_unstable'),
          contains('give_up 的 discovery_unstable'),
          isNot(contains('書源要用的一段不穩定')),
          isNot(contains('書源要用的一段時好時壞')),
        ]),
      );
    });

    test('the AI sends every variant of one question at once, stops trying '
        'one site after a database error, and may use domains from the '
        'source comment', () {
      // 2026-11-14 新范例书屋 18 輪：還原對話問 AI，它說「互不相依的一起送」
      // 沒說同一個問題的各種寫法要一次送完、36 輪讓它覺得輪數很寬裕；SQL
      // 逾時還換關鍵字與搜尋類型再試；三九書屋只寫在書源註解裡，不確定能不能
      // 用，先把主站試到無話可說；拿另一本書把已確認的失敗再驗一次。
      expect(
        aiRepairSystemPrompt,
        allOf(
          contains('同一個問題的各種寫法'),
          contains('輪數越少越好'),
          contains('資料庫錯誤'),
          contains('書源註解（bookSourceComment）'),
          contains('不算新的證據'),
        ),
      );
    });

    test('the AI is told how ## and @css: split a rule, as Legado does', () {
      // 2026-11-14 示范虫书屋接了兩組 ##、示范版主在 || 後面又寫 @css:，各繞
      // 好幾輪（Legado AnalyzeRule.splitRegex、AnalyzeByJSoup.SourceRule）。
      expect(
        aiRepairSystemPrompt,
        allOf(contains('一條規則只取一組 ##正則##替換'), contains('@css: 只看整條規則最前面')),
      );
    });

    test('a page that asks a person to answer is given up, even when its '
        'pass cookie would let the source through', () {
      // 2026-11-14 秋野书屋「6 + 6 = ?」、南瓜书屋「安全人机验证」：答案在網頁
      // 上檢查，伺服器只認答對後寫的 Cookie，AI 直接寫入那個 Cookie 就過。
      // 使用者定 B：那是替讀者偽造已經回答，跟 ADR 0033 不替使用者勾真人
      // 勾選框同一類，判要真人驗證放棄；網頁程式自己跑完的檢查照常通過。
      expect(
        aiRepairSystemPrompt,
        allOf(contains('要人回答或操作才放行的'), contains('偽造已經回答')),
      );
      final giveUp = aiRepairTools.singleWhere((t) => t.name == 'give_up');
      final why = (giveUp.parameters['properties']! as Map)['why'] as Map;
      expect(why['description'], contains('算術題'));
    });

    test('the AI is told how to find text a page fills in with a script, and '
        'that full addresses in rules move with the site', () {
      // 2026-11-14 躺着看 25 輪：第 4 輪只改書源網址開頭，搜尋網址寫死裸網域，
      // 試抓 403；第 6～17 輪摸索正文藏在頁面程式的 base64 裡該從哪下手。
      expect(
        aiRepairSystemPrompt,
        allOf(
          contains('規則裡寫死完整網址的'),
          contains('誰把內容填進'),
          contains('照抄成規則的 JS'),
        ),
      );
    });

    test('the AI can look at a page after its script has run, and writes '
        'that into the source only as a last resort', () {
      // 2026-11-23：空殼網站 AI 只看得到第一次回來的空殼；開網頁抓讀者每章
      // 都要等，使用者嫌太慢。
      expect(
        aiRepairSystemPrompt,
        allOf(
          contains('"webView":true'),
          contains('"webViewDelayTime"'),
          contains('找不到資料從哪來時，才把 "webView":true 寫進'),
        ),
      );
      final fetch = aiRepairTools.firstWhere((tool) => tool.name == 'fetch');
      expect(jsonEncode(fetch.parameters), contains('webView'));
    });

    test('a whole site turned into another one is its own case, with why to '
        'look at www. and m.', () {
      // 2026-11-14 躺着看第 13 次：裸網域換成影片站，AI 讀到「各開頭看一次」
      // 卻判斷那是講連不上的（那句放在「連不上」底下），網站回 200 就跳過；
      // 其實 www. 還是原本的小說站。
      expect(
        aiRepairSystemPrompt,
        allOf(
          contains('4. 網站回了內容，但每一頁都不是這個書源的內容'),
          contains('裸網域被別人接走時，www. 可能還是原本的網站'),
        ),
      );
    });

    test('a pasted source may be bare, a command, or a Legado array', () {
      expect(pastedSourceJson('```\n{"bookSourceUrl":"a"}\n```'), {
        'bookSourceUrl': 'a',
      });
      expect(
        pastedSourceJson('{"action":"submit","source":{"bookSourceUrl":"b"}}'),
        {'bookSourceUrl': 'b'},
      );
      expect(pastedSourceJson('[{"bookSourceUrl":"c"}]'), {
        'bookSourceUrl': 'c',
      });
      expect(pastedSourceJson('{"name":"不是書源"}'), isNull);
    });

    test('a pasted source missing its last braces, or with braces inside '
        'strings, is still read', () {
      expect(
        pastedSourceJson(
          '好的：\n{"bookSourceUrl":"a","ruleContent":{"content":"a{b}c"}',
        ),
        {
          'bookSourceUrl': 'a',
          'ruleContent': {'content': 'a{b}c'},
        },
      );
      expect(
        pastedSourceJson(r'{"bookSourceUrl":"b","searchUrl":"{{key}} \"}\""}'),
        {'bookSourceUrl': 'b', 'searchUrl': r'{{key}} "}"'},
      );
    });
  });

  test('what goes to the AI leaves out check marks and empty fields', () {
    final source = _source()
      ..addHealthGroups(
        const SourceRuntimeHealth(
          category: SourceHealthCategory.searchBroken,
          label: searchBrokenSourceGroupTag,
          description: '',
          allowsSearch: false,
          allowsReading: true,
          cleanupCandidate: false,
          quarantined: false,
        ),
      )
      ..addErrorComment('搜尋結果為空');

    final json = sourceForAi(source);

    expect(json['bookSourceGroup'], '常用');
    expect(json.containsKey('bookSourceComment'), isFalse);
    expect(json.containsKey('loginUrl'), isFalse);
    expect(json['ruleContent'], {'content': 'id.content@text'});
  });

  test('a patch replaces fields and single rules, and empty values remove '
      'them', () {
    final current = sourceForAi(_source());
    final next = applyAiChange(current, (
      source: null,
      patch: {
        'searchUrl': '',
        'ruleContent': {'content': 'class.txt@text', 'replaceRegex': '##廣告'},
        'header': '{"Referer":"x"}',
      },
    ));

    expect(next.containsKey('searchUrl'), isFalse);
    expect(next['ruleContent'], {
      'content': 'class.txt@text',
      'replaceRegex': '##廣告',
    });
    expect(next['header'], '{"Referer":"x"}');
    expect(current['searchUrl'], '/search?q={{key}}', reason: '原本的不動');
  });

  test('a header that is not a JSON object is turned back', () {
    // 2026-11-14 雅书网：AI 把 header 寫成「User-Agent: …」，夜讀與 Legado 都
    // 只認 JSON 物件（BaseSource.getHeaderMap），讀不出來就整個不送；它看不出
    // 為什麼，第 5～16 輪都在試 header 有沒有生效。
    String? problem(String header) =>
        aiChangeProblem((source: null, patch: {'header': header}));
    expect(
      problem('User-Agent: Mozilla/5.0 (Linux; Android 10)'),
      contains('JSON 物件'),
    );
    expect(problem('{"User-Agent":"Mozilla/5.0"}'), isNull);
    expect(problem('@js:JSON.stringify({a:1})'), isNull);
    expect(problem('<js>({a:1})</js>'), isNull);
    expect(problem(''), isNull);
  });

  test('a change naming a field the source does not have is turned back, '
      'with the fields it can use', () {
    // 2026-11-12 示范站：AI 把詳情規則寫成 ruleInfo，照收的話什麼都沒改。
    final wrongRule = aiChangeProblem((
      source: null,
      patch: {
        'ruleInfo': {'name': 'h1@text'},
      },
    ));
    expect(wrongRule, contains('ruleInfo'));
    expect(wrongRule, contains('ruleBookInfo'));
    expect(
      aiChangeProblem((
        source: null,
        patch: {
          'ruleToc': {'chapterTitle': 'text'},
        },
      )),
      allOf(contains('chapterTitle'), contains('chapterName')),
    );
    expect(
      aiChangeProblem((
        source: null,
        patch: {
          'ruleBookInfo': {'tocUrl': ''},
          'searchUrl': '/s?q={{key}}',
          'ruleSearch': '',
        },
      )),
      isNull,
    );
  });

  test('the site address may only change at its start', () {
    expect(
      siteMovedUrl(
        'http://www.alpha-site.test/#🎃',
        'https://alpha-site.test/whatever',
      ),
      'https://alpha-site.test/#🎃',
    );
    expect(
      siteMovedUrl('https://alpha-site.test#x', 'https://Alpha-Site.test'),
      'https://alpha-site.test#x',
    );
    expect(
      siteMovedUrl('https://alpha-site.test', '不是網址'),
      'https://alpha-site.test',
    );
    expect(
      siteMovedUrl('https://alpha-site.test', null),
      'https://alpha-site.test',
    );
  });

  test('the AI fixes rules; identity and the user settings stay', () {
    final original = _source();
    final candidate = candidateFrom(original, {
      'bookSourceUrl': 'https://site.example/other',
      'bookSourceName': 'AI 改的名字',
      'bookSourceGroup': '',
      'bookSourceType': 2,
      'enabled': true,
      'searchUrl': '/s?q={{key}}',
      'ruleContent': {'content': 'class.txt@text'},
    });

    expect(candidate.bookSourceUrl, original.bookSourceUrl);
    expect(candidate.bookSourceName, '範例書閣');
    expect(candidate.bookSourceGroup, '常用');
    expect(candidate.customOrder, 7);
    expect(candidate.enabled, isFalse);
    expect(candidate.bookSourceType, 2);
    expect(candidate.ruleContent?.content, 'class.txt@text');
    expect(changedParts(original, candidate), '類型、搜尋、正文');
  });

  test('later rounds show the probe summary', () {
    const probe = SourceProbeReport(
      logs: [(10, '︾開始解析搜尋頁'), (40, '︽正文頁解析完成 (內容長度: 3214)'), (1000, '︽解析完成')],
      requests: ['https://site.example/s', '  ← https://site.example/s 200'],
      contentUsable: true,
    );

    expect(probe.succeeded, isTrue);
    expect(probe.summary, '正文 3214 字');
    expect(probe.stagesReached, '搜尋、正文');
    expect(probe.pageCount, 1);
    expect(aiRepairProbeReply(probe), startsWith('# 試抓結果：正文 3214 字'));
  });

  test('a probe that reaches only a line of text has not succeeded', () {
    const probe = SourceProbeReport(
      logs: [(40, '︽正文頁解析完成 (內容長度: 11)'), (1000, '︽解析完成')],
      requests: [],
      contentUsable: false,
    );

    expect(probe.succeeded, isFalse);
    expect(probe.summary, startsWith('正文 11 字，書源校驗不算抓到'));
  });

  test('a failed probe says where it stopped', () {
    const probe = SourceProbeReport(
      logs: [(10, '︾開始解析搜尋頁'), (-1, '︽未獲取到書籍')],
      requests: [],
    );

    expect(probe.succeeded, isFalse);
    expect(probe.summary, '未獲取到書籍');
  });
}
