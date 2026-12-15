import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/reader/chinese_text_converter.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';
import 'package:night_reader/features/reader/features/replace_rule/selection_source_text.dart';
import 'package:night_reader/features/reader/text_view/overlay/selection_service.dart';

/// 選字「隱藏」的契約：用真的內容轉換流程排出畫面上的段落，選其中一段的
/// 字，找回原文建成規則接在既有規則之後，再排一次，那一段只少了選到的字，
/// 其他段落不受影響。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() {
    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
  });

  final book = Book(
    bookUrl: 'http://hide.test',
    name: '隱藏測試書',
    origin: 'http://source.test',
  )..readConfig = ReadConfig(useReplaceRule: true);

  Future<List<String>> shown(
    String raw, {
    required String title,
    List<ReplaceRule> rules = const <ReplaceRule>[],
    int convert = 0,
  }) async {
    final result = await ReaderContentTransformWorker.instance.process({
      'chapterIndex': 0,
      'bookName': book.name,
      'bookOrigin': book.origin,
      'chapterTitle': title,
      'rawContent': raw,
      'rulesJson': rules.map((rule) => rule.toJson()).toList(),
      'useReplaceRules': true,
      'reSegmentEnabled': false,
      'chineseConvertType': 0,
    });
    // worker 拿不到 rootBundle 的字典，轉換照它的做法在這裡做。
    final content = const ChineseTextConverter().convert(
      result['content']! as String,
      convertType: convert,
    );
    // worker 已修過段落，和它建 document 時一樣不再修一次。
    return ReaderContent.fromRaw(
      chapterIndex: 0,
      title: '',
      rawText: content,
      repairBrokenLines: false,
    ).paragraphs;
  }

  /// 選第 [paragraph] 段裡的 [text]（段內第 [occurrence] 個），隱藏後重排。
  Future<List<String>> hide(
    String raw, {
    required int paragraph,
    required String text,
    int occurrence = 0,
    String title = '第一章',
    List<ReplaceRule> rules = const <ReplaceRule>[],
    int convert = 0,
  }) async {
    final before = await shown(
      raw,
      title: title,
      rules: rules,
      convert: convert,
    );
    final line = before[paragraph];
    var start = -1;
    for (var i = 0; i <= occurrence; i += 1) {
      start = line.indexOf(text, start + 1);
    }
    expect(start, isNonNegative, reason: '第 $paragraph 段沒有「$text」');
    final sources = await ReaderContentTransformer.ruleStageParagraphs(
      book: book,
      chapter: BookChapter(url: 'c', title: title),
      rawContent: raw,
      enabledRules: rules,
      chineseConvertType: 0,
    );
    expect(sources.paragraphs, hasLength(before.length));
    final source = sources.paragraphs[paragraph];
    final range = sourceRangeOf(
      source: source,
      shown: line,
      start: start,
      end: start + text.length,
    );
    expect(range, isNotNull, reason: '「$text」對不回原文「$source」');
    final rule = ReplaceRule(
      pattern: source.substring(range!.start, range.end),
      replacement: '',
      isRegex: false,
      order: 99,
    );
    return shown(raw, title: title, rules: [...rules, rule], convert: convert);
  }

  /// 從第 [from] 段的 [fromText] 開頭選到第 [to] 段的 [toText] 結尾，隱藏後
  /// 重排（同 Legado，規則連段落之間的換行一起比對）。
  Future<List<String>> hideAcross(
    String raw, {
    required int from,
    required String fromText,
    required int to,
    required String toText,
    List<ReplaceRule> rules = const <ReplaceRule>[],
  }) async {
    const title = '第一章';
    final before = await shown(raw, title: title, rules: rules);
    final start = before[from].indexOf(fromText);
    final end = before[to].indexOf(toText) + toText.length;
    expect(start, isNonNegative);
    expect(end, greaterThanOrEqualTo(toText.length));
    final stage = await ReaderContentTransformer.ruleStageParagraphs(
      book: book,
      chapter: BookChapter(url: 'c', title: title),
      rawContent: raw,
      enabledRules: rules,
      chineseConvertType: 0,
    );
    final found = selectionSourceOf((
      chapterIndex: 0,
      contentHash: 'h',
      pieces: [
        for (var i = from; i <= to; i += 1)
          (
            paragraphIndex: i,
            paragraph: before[i],
            start: i == from ? start : 0,
            end: i == to ? end : before[i].length,
          ),
      ],
      crossesIllustration: false,
    ), stage);
    expect(found, isNotNull);
    expect(found!.crossesIllustration, isFalse);
    final rule = ReplaceRule(
      pattern: found.pattern,
      replacement: '',
      isRegex: false,
      order: 99,
    );
    return shown(raw, title: title, rules: [...rules, rule]);
  }

  group('重新分段後仍以規則真正看到的換行為準', () {
    Future<RuleStageText> stageOf(
      String raw, {
      int index = 0,
      List<ReplaceRule> rules = const [],
      bool enabled = true,
    }) => ReaderContentTransformer.ruleStageParagraphs(
      book: Book(bookUrl: 'b', name: '測試書', origin: 'local')
        ..readConfig = ReadConfig(useReplaceRule: enabled, reSegment: true),
      chapter: BookChapter(url: 'c', title: '第一章'),
      rawContent: raw,
      enabledRules: rules,
      chineseConvertType: 0,
      sampleParagraph: index,
    );
    ParagraphPiece piece(String line, int index, String word) => (
      paragraphIndex: index,
      paragraph: line,
      start: line.indexOf(word),
      end: line.indexOf(word) + word.length,
    );
    ParagraphSelection pick(List<ParagraphPiece> pieces) => (
      chapterIndex: 0,
      contentHash: 'h',
      pieces: pieces,
      crossesIllustration: false,
    );

    test('合段的接縫只在跨過它時才包含原換行，原文仍能用來隱藏', () async {
      const raw = '第一章\n  他走進\n\n房間。  \n他走進房間。';
      final stage = await stageOf(raw);
      expect(stage.text, '他走進\n\n房間。\n他走進房間。');
      expect(stage.sample, '他走進\n\n房間。');
      expect(stage.paragraphs, ['他走進房間。', '他走進房間。']);
      String selected(String word) => selectionSourceOf(
        pick([piece(stage.paragraphs.first, 0, word)]),
        stage,
      )!.pattern;
      expect(selected('走進'), '走進');
      expect(selected('房間'), '房間');
      expect(selected('走進房間'), '走進\n\n房間');
      final hidden = await stageOf(
        raw,
        rules: [ReplaceRule(pattern: selected('他走進房間。'), isRegex: false)],
      );
      expect(hidden.paragraphs, ['他走進房間。']);
    });

    test('拆段時不把新換行寫進選段，第二段也能試跑原行', () async {
      const raw = '他說道。她笑了。';
      final stage = await stageOf(raw, index: 1);
      expect(stage.paragraphs, ['他說道。', '她笑了。']);
      expect(stage.sample, raw);
      final selected = selectionSourceOf(
        pick([piece('他說道。', 0, '說道。'), piece('她笑了。', 1, '她笑')]),
        stage,
      )!;
      expect(selected.pattern, '說道。她笑');
    });

    test('隱藏插圖仍是邊界，修正引號不影響後面文字的位置', () async {
      final stage = await stageOf(
        '他說：&quot;晚安。&quot;\n<img src="a.png">\n第二\n段廣告。',
        index: 1,
      );
      expect(stage.paragraphs, hasLength(2));
      final first = stage.paragraphs.first;
      final second = stage.paragraphs.last;
      expect(
        selectionSourceOf(pick([piece(first, 0, first)]), stage)!.pattern,
        '他說：&quot;晚安。&quot;',
      );
      expect(
        selectionSourceOf(
          pick([piece(first, 0, '晚安'), piece(second, 1, '第二')]),
          stage,
        )!.crossesIllustration,
        isTrue,
      );
      expect(
        selectionSourceOf(pick([piece(second, 1, '段廣告')]), stage)!.pattern,
        '段廣告',
      );
      expect(stage.sample, '第二\n段廣告。');
    });

    test('多條規則改字、刪整行、合段後，試跑框仍用替換前的完整原行', () async {
      const raw = '第一章\n廣告\n甲\n乙。\n末段。';
      final rules = [
        ReplaceRule(pattern: r'(?m)^廣告\n', order: 1),
        ReplaceRule(pattern: '甲', replacement: '很長的開頭', order: 2),
        ReplaceRule(pattern: '開頭', replacement: '一段', order: 3),
      ];
      final stage = await stageOf(raw, rules: rules);
      expect(stage.sample, '甲\n乙。');
      expect(stage.paragraphs.first, '很長的一段乙。');
      expect((await stageOf(raw, rules: rules, index: 1)).sample, '末段。');
      expect(
        (await stageOf(raw, rules: rules, enabled: false)).sample,
        '廣告\n甲\n乙。',
      );
    });
  });

  test('跨段選取連段落之間的換行一起比對，選到的幾段整個不見', () async {
    expect(
      await hideAcross(
        '前文。\n廣告一。\n廣告二。\n後文。',
        from: 1,
        fromText: '廣告一。',
        to: 2,
        toText: '廣告二。',
      ),
      ['前文。', '後文。'],
    );
  });

  test('原文段落之間有空行時，連空行一起比對', () async {
    expect(
      await hideAcross(
        '前文。\n\n廣告一。\n\n\n廣告二。\n後文。',
        from: 1,
        fromText: '廣告一。',
        to: 2,
        toText: '廣告二。',
      ),
      ['前文。', '後文。'],
    );
  });

  test('只選到前一段的後半和後一段的前半時，剩下的兩半接成一段', () async {
    expect(
      await hideAcross(
        '甲說了一句。\n乙回了一句。\n丙走了。',
        from: 0,
        fromText: '一句。',
        to: 1,
        toText: '乙回',
      ),
      ['甲說了了一句。', '丙走了。'],
    );
  });

  test('跨三段時中間那段整段比對', () async {
    expect(
      await hideAcross(
        '甲乙。\n丙丁。\n\n戊己。\n庚。',
        from: 0,
        fromText: '乙。',
        to: 2,
        toText: '戊',
      ),
      ['甲己。', '庚。'],
    );
  });

  test('既有規則換出 \\r\\n 時，跨段的規則照規則看到的換行比對', () async {
    expect(
      await hideAcross(
        '前文。分隔後文。\n再一段。',
        rules: [
          ReplaceRule(
            pattern: '分隔',
            replacement: '\r\n',
            isRegex: false,
            order: 1,
          ),
        ],
        from: 0,
        fromText: '文。',
        to: 1,
        toText: '後文',
      ),
      ['前。', '再一段。'],
    );
  });

  test('插圖沒顯示時，選到的字中間夾著插圖也認得出來', () async {
    const raw = '前文。\n<img src="a.png">\n後文。';
    final stage = await ReaderContentTransformer.ruleStageParagraphs(
      book: book,
      chapter: BookChapter(url: 'c', title: '第一章'),
      rawContent: raw,
      enabledRules: const [],
      chineseConvertType: 0,
    );
    expect(stage.paragraphs, ['前文。', '後文。']);
    ParagraphPiece piece(int index, String text, int start, int end) =>
        (paragraphIndex: index, paragraph: text, start: start, end: end);
    final across = selectionSourceOf((
      chapterIndex: 0,
      contentHash: 'h',
      pieces: [piece(0, '前文。', 1, 3), piece(1, '後文。', 0, 1)],
      crossesIllustration: false,
    ), stage);
    expect(across?.crossesIllustration, isTrue);
    expect(across?.paragraphs, '前文。\n\n後文。', reason: '即時測試不放插圖記號');
    final inside = selectionSourceOf((
      chapterIndex: 0,
      contentHash: 'h',
      pieces: [piece(1, '後文。', 0, 2)],
      crossesIllustration: false,
    ), stage);
    expect(inside?.crossesIllustration, isFalse);
    expect(inside?.pattern, '後文');
  });

  test('半形標點與中文之間的空白排版後不同，仍刪得掉', () async {
    expect(
      await hide(
        '他走了。請記住本站網址: www.Example.com ,最快更新!下一句',
        paragraph: 0,
        text: '請記住本站網址：www.Example.com，最快更新！',
      ),
      ['他走了。下一句'],
    );
  });

  test('收引號被折到下一行、接回同一段後，後面的段落仍對得上', () async {
    expect(await hide('「請進。\n」她說。\n下一段。本站廣告', paragraph: 1, text: '本站廣告'), [
      '「請進。」她說。',
      '下一段。',
    ]);
  });

  test('選到被接起來的接縫，刪的是那一處，不是同章另一處同樣的字', () async {
    expect(await hide('「請進。\n」她說。\n旁白重複「請進。」', paragraph: 0, text: '「請進。」'), [
      '她說。',
      '旁白重複「請進。」',
    ]);
  });

  test('刪節號與破折號排版後長度不同，仍刪得掉', () async {
    expect(await hide('她說...請收藏本站--謝謝。', paragraph: 0, text: '……請收藏本站——謝謝。'), [
      '她說',
    ]);
  });

  test('開了簡轉繁，詞組轉換過的字也對得回簡體原文', () async {
    expect(await hide('一目了然。广告词。', paragraph: 0, text: '一目瞭然。', convert: 1), [
      '廣告詞。',
    ]);
  });

  test('只刪選到的那一段，大小寫不同的字不受影響', () async {
    expect(await hide('正文ad仍有用。\n正文AD應隱藏。', paragraph: 1, text: 'AD'), [
      '正文ad仍有用。',
      '正文應隱藏。',
    ]);
  });

  test('不同的符號不會被當成同一個', () async {
    expect(await hide('正文😀仍有用。\n正文🚫應隱藏。', paragraph: 1, text: '🚫'), [
      '正文😀仍有用。',
      '正文應隱藏。',
    ]);
  });

  test('排版成一樣的括號，刪的是選到那段的原文', () async {
    expect(await hide('正文「廣告」仍有用。\n正文【廣告】應隱藏。', paragraph: 1, text: '「廣告」'), [
      '正文「廣告」仍有用。',
      '正文應隱藏。',
    ]);
  });

  test('只選連續標點的一部分，不多刪沒選到的', () async {
    expect(await hide('甲——乙', paragraph: 0, text: '—乙'), ['甲—']);
    // 刪完剩下的「甲…」排版時又補成「……」，所以直接看規則取到的範圍。
    expect(sourceRangeOf(source: '甲……乙', shown: '甲……乙', start: 2, end: 4), (
      start: 2,
      end: 4,
    ));
  });

  test('排版刪掉標點之間的空白，仍刪得掉', () async {
    expect(await hide('甲。 。乙丙', paragraph: 0, text: '。。乙'), ['甲丙']);
  });

  test('既有規則改過的字，用改過之後的樣子建規則', () async {
    final colon = ReplaceRule(
      pattern: ':',
      replacement: '：',
      isRegex: false,
      order: 1,
    );
    expect(
      await hide('正文。廣告:內容。正文', paragraph: 0, text: '廣告：內容。', rules: [colon]),
      ['正文。正文'],
    );
  });

  test('開頭重複的章名不算，選到正文裡同樣的字照樣刪', () async {
    expect(
      await hide(
        '第一章  廣告\n正文\n第一章廣告',
        paragraph: 1,
        text: '第一章廣告',
        title: '第一章 廣告',
      ),
      ['正文'],
    );
  });

  test('原文行首的空白不影響對到哪一段', () async {
    expect(await hide('正文廣\n  告。\n正文廣告。', paragraph: 2, text: '廣告'), [
      '正文廣',
      '告。',
      '正文。',
    ]);
  });

  test('只選到空白，或排版改了字數對不齊時回傳 null', () {
    expect(
      sourceRangeOf(source: '甲 乙', shown: '甲　乙', start: 1, end: 2),
      isNull,
    );
    expect(sourceRangeOf(source: '甲乙', shown: '甲乙丙', start: 0, end: 1), isNull);
  });

  group('替換規則的測試原文對到畫面上的那一段', () {
    const raw = '本站網址：example.test\n城門即將關閉。\n天色漸暗。\n城外起了風。';

    Future<String> sampleAt(int index, List<ReplaceRule> rules) async {
      final stage = await ReaderContentTransformer.ruleStageParagraphs(
        book: book,
        chapter: BookChapter(url: 'c', title: '第一章'),
        rawContent: raw,
        enabledRules: rules,
        chineseConvertType: 0,
        sampleParagraph: index,
      );
      return stage.sample!;
    }

    test('隱藏整段之後，畫面頂端那一段對到它自己的原文', () async {
      final hidden = [
        ReplaceRule(
          id: 1,
          pattern: '本站網址：example.test',
          replacement: '',
          isRegex: false,
        ),
      ];
      expect(await sampleAt(0, hidden), '城門即將關閉。');
      expect(await sampleAt(2, hidden), '城外起了風。');
    });

    test('規則改過的段對到同一個位置的原文；沒有規則時照第幾段', () async {
      final changed = [
        ReplaceRule(id: 1, pattern: '天色', replacement: '夜色', isRegex: false),
      ];
      expect(await sampleAt(2, changed), '天色漸暗。');
      expect(await sampleAt(3, changed), '城外起了風。');
      expect(await sampleAt(1, const []), '城門即將關閉。');
    });
  });
}
