import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/models/replace_rule.dart';

class _FakeClient extends AiChatClient {
  _FakeClient(this.replies)
    : super((
        baseUrl: 'https://ai.example',
        apiKey: '',
        model: 'fake',
        effort: '',
      ));

  final List<AiReply> replies;
  final requests = <List<AiMessage>>[];
  final toolsSeen = <List<AiTool>>[];
  final limitsSeen = <AiCallLimits?>[];

  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    requests.add(List.of(messages));
    toolsSeen.add(tools);
    limitsSeen.add(limits);
    return replies[requests.length - 1];
  }
}

AiReply _reply(List<Map<String, Object>> rules) => AiReply(
  content: '',
  reasoning: '先檢查選到的位置。',
  toolCalls: [
    AiToolCall(
      id: 'call_1',
      name: 'submit_replace_rules',
      arguments: jsonEncode({'rules': rules}),
    ),
  ],
);

Map<String, Object> _rule(
  String pattern, {
  bool regex = false,
  String replacement = '',
  String scope = 'source',
}) => {
  'name': '移除廣告',
  'pattern': pattern,
  'isRegex': regex,
  'replacement': replacement,
  'scope': scope,
};

AiReplaceRuleRequest _request(
  String chapter,
  String selection, {
  bool isLocal = false,
  int? start,
}) {
  final offset = start ?? chapter.indexOf(selection);
  return (
    chapter: chapter,
    selection: (start: offset, end: offset + selection.length),
    bookName: '雨天',
    sourceName: isLocal ? '本地書' : '小說站',
    scope: isLocal ? '雨天' : 'https://source.example',
    isLocal: isLocal,
    chineseConvertType: 0,
  );
}

void main() {
  test('一輪交回有效規則，回傳本章改動處數，送出遮蔽且截短的正文', () async {
    final chapter =
        '${'前' * 4000}\uE000secret-cookie廣告'
        '${'中' * 80}廣告${'後' * 4000}';
    const selection = '廣告';
    final request = _request(chapter, selection);
    final client = _FakeClient([
      _reply([_rule(selection)]),
    ]);
    final result = await AiReplaceRuleGenerator(
      client,
    ).generate(request, cancelToken: CancelToken(), secrets: {'secret-cookie'});

    expect(client.requests, hasLength(1));
    expect(client.toolsSeen.single.single.name, 'submit_replace_rules');
    expect(client.limitsSeen.single, AiAgentKnobs.call);
    final rawInput = client.requests.single.last.content;
    final input = jsonDecode(rawInput) as Map;
    expect(input['書名'], '雨天');
    expect(input['本機章節'], '只有本章');
    expect(result.suggestions.single.bookReview?.available, 1);
    expect(input['書源名稱'], '小說站');
    expect(input['選到的字'], selection);
    expect((input['選段前'] as String).length, lessThanOrEqualTo(3000));
    expect((input['選段後'] as String).length, 3000);
    expect(input['已截去章首'], isTrue);
    expect(input['已截去章尾'], isTrue);
    expect(rawInput, isNot(contains('secret-cookie')));
    expect(rawInput, isNot(contains('\uE000')));
    expect(rawInput, isNot(contains(request.scope)));

    expect(result.failures, isEmpty);
    final suggestion = result.suggestions.single;
    expect(suggestion.rule.scope, request.scope);
    expect(suggestion.rule.scopeTitle, isFalse);
    expect(suggestion.rule.scopeContent, isTrue);
    expect(suggestion.changedCount, 2);
    expect(suggestion.after, isNot(contains(selection)));
    expect(suggestion.warning, isNull);
  });

  test('正規表示式無效時帶回原因修一次，使用本地書名作為範圍', () async {
    final client = _FakeClient([
      _reply([_rule('(', regex: true, scope: 'book')]),
      _reply([_rule(r'廣告\d+', regex: true, scope: 'book')]),
    ]);
    final result = await AiReplaceRuleGenerator(client).generate(
      _request('雨聲落在巷口。門外亮起了燈。\n廣告123', '廣告123', isLocal: true),
      cancelToken: CancelToken(),
    );

    expect(client.requests, hasLength(2));
    expect(client.requests.last[2].reasoning, '先檢查選到的位置。');
    expect(client.requests.last[3].toolCallId, 'call_1');
    expect(client.requests.last[3].content, contains('正規表示式無效'));
    expect(result.failures, isEmpty);
    expect(result.suggestions.single.rule.scope, '雨天');
    expect(result.suggestions.single.after, '雨聲落在巷口。門外亮起了燈。\n');
  });

  test('只刪三個字要修正，整行連換行刪除後兩段正文相接', () async {
    const ad = '【閒話區】今天有雙倍積分，留言即可領取';
    const chapter = '雨聲落在巷口。\r\n  $ad\r\n門外亮起了燈。';
    final client = _FakeClient([
      _reply([_rule('閒話區')]),
      _reply([_rule(r'(?m)^ *【閒話區】[^\r\n]*(?:\r?\n|$)', regex: true)]),
    ]);
    final result = await AiReplaceRuleGenerator(client)
        .generate(_request(chapter, '  $ad\r\n'), cancelToken: CancelToken());

    expect(client.requests, hasLength(2));
    expect(client.requests.last.last.content, contains('選到的字還有留下：『【】今天有雙倍積分'));
    expect(result.failures, isEmpty);
    final suggestion = result.suggestions.single;
    expect(suggestion.after, '雨聲落在巷口。\r\n門外亮起了燈。');
    final range = suggestion.beforeRemoved.single;
    expect(suggestion.before.substring(range.start, range.end), '  $ad\r\n');
  });

  test('選段以外只剩括號標點，或刪了整段卻留下換行，都要求修正', () async {
    for (final line in ['【廣告】！？', '廣告']) {
      final client = _FakeClient([
        _reply([_rule('廣告')]),
        _reply([_rule('$line\n')]),
      ]);
      final result = await AiReplaceRuleGenerator(client).generate(
        _request('雨聲落在巷口。\n$line\n門外亮起了燈。', '廣告'),
        cancelToken: CancelToken(),
      );

      expect(client.requests, hasLength(2));
      expect(
        client.requests.last.last.content,
        contains('留下了空行或殘字，請連同整行與換行一起刪'),
      );
      expect(result.failures, isEmpty);
      expect(result.suggestions.single.after, '雨聲落在巷口。\n門外亮起了燈。');
    }
  });

  test('選段夾在正文句中時，刪除選段並保留該行的正文與換行', () async {
    const chapter = '雨聲【廣告】落在巷口。\n【廣告】旁有一棵樹。門外亮起了燈。';
    final client = _FakeClient([
      _reply([_rule('【廣告】')]),
    ]);
    final result = await AiReplaceRuleGenerator(client)
        .generate(_request(chapter, '【廣告】'), cancelToken: CancelToken());

    expect(client.requests, hasLength(1));
    expect(result.failures, isEmpty);
    expect(result.suggestions.single.after, '雨聲落在巷口。\n旁有一棵樹。門外亮起了燈。');
  });

  test('句中選段連周圍正文一起被刪，只剩標點時要求修正', () async {
    const chapter = '開始下雨。\n前文【廣告】後文。\n門外亮起了燈。';
    final client = _FakeClient([
      _reply([_rule('前文【廣告】後文')]),
      _reply([_rule('【廣告】')]),
    ]);
    final result = await AiReplaceRuleGenerator(client)
        .generate(_request(chapter, '【廣告】'), cancelToken: CancelToken());

    expect(client.requests.last.last.content, contains('保留周圍正文'));
    expect(result.failures, isEmpty);
    expect(result.suggestions.single.after, '開始下雨。\n前文後文。\n門外亮起了燈。');
  });

  test('多行選段全數刪除，修正訊息遮住被部分刪除的秘密', () async {
    const selected = '廣告一 fake-credential\n廣告二';
    const chapter = '雨聲落在巷口。\n$selected\n門外亮起了燈。';
    final client = _FakeClient([
      _reply([_rule('fake-')]),
      _reply([_rule(r'(?m)^廣告[^\r\n]*(?:\r?\n|$)', regex: true)]),
    ]);
    final result = await AiReplaceRuleGenerator(client).generate(
      _request(chapter, selected),
      cancelToken: CancelToken(),
      secrets: {'fake-credential'},
    );
    final correction = client.requests.last.last.content;
    expect(correction, contains('選到的字還有留下'));
    expect(correction, isNot(contains('credential')));
    expect(result.failures, isEmpty);
    expect(result.suggestions.single.changedCount, 2);
    expect(result.suggestions.single.after, '雨聲落在巷口。\n門外亮起了燈。');
  });

  test('只改到相同文字的另一處時，第二輪之後顯示失敗原因', () async {
    final reply = _reply([_rule(r'^廣告', regex: true)]);
    final client = _FakeClient([reply, reply]);
    const text = '廣告\n雨聲落在巷口。\n廣告';
    final result = await AiReplaceRuleGenerator(client).generate(
      _request(text, '廣告', start: text.lastIndexOf('廣告')),
      cancelToken: CancelToken(),
    );

    expect(client.requests, hasLength(2));
    expect(result.suggestions, isEmpty);
    expect(result.failures.single, contains('沒有改到選取的文字'));
  });

  test('清空本章的規則無法儲存，刪除超過三成的規則留下警告', () async {
    final reply = _reply([_rule(r'(?s)^.+$', regex: true), _rule('長段廣告')]);
    final client = _FakeClient([reply, reply]);
    final result = await AiReplaceRuleGenerator(client)
        .generate(_request('日落。長段廣告。', '長段廣告'), cancelToken: CancelToken());

    expect(client.requests, hasLength(2));
    expect(result.suggestions.first.warning, '會清空本章');
    expect(result.suggestions.first.canSave, isFalse);
    expect(result.suggestions.last.warning, contains('30%'));
    expect(result.suggestions.last.canSave, isTrue);
  });

  test('短行去掉數字後相同也算相似，重複出現只送一個例子', () async {
    final job = await AiReplaceRuleBookJob.open((
      number: 1,
      text: '廣告123',
    ), CancelToken());
    addTearDown(job.close);
    job.addChapter((number: 2, text: '廣告456\n正文開始。\n廣告456'));
    job.addChapter((number: 3, text: '廣告789'));
    final examples = await job.examples('廣告123', const {});
    expect(examples.chapterCount, 2);
    expect(examples.hitCount, 3);
    expect(examples.examples, [
      (number: 2, text: '廣告456'),
      (number: 3, text: '廣告789'),
    ]);
  });

  test('找例子與誤刪判斷都認得短選段的連續字，排除只有共同起筆的正文', () async {
    const selected = '求月票';
    const variant = '求月票，求推薦票，也祝每位讀者今天開開心心';
    final job = await AiReplaceRuleBookJob.open((
      number: 1,
      text: selected,
    ), CancelToken());
    addTearDown(job.close);
    job.addChapter((number: 2, text: '$variant\n春風吹過，山坡上的人把船慢慢拉回岸邊。'));
    expect((await job.examples(selected, const {})).examples, [
      (number: 2, text: variant),
    ]);
    expect((await job.examples('春風吹過，請留言收藏與分享', const {})).hitCount, 0);
    final review = await job.review(
      rule: ReplaceRule(pattern: r'(?m)^求月票[^\n]*(?:\n|$)'),
      chineseConvertType: 0,
      selection: selected,
      secrets: const {},
      current: (count: 1, removed: 3, length: 3),
      timeLimit: const Duration(seconds: 10),
    );
    expect(review.changedCount, 2);
    expect(review.possibleProse, isEmpty);
  });

  test('整行的固定字樣可用數字或符號，括號加萬用字元仍無錨點', () {
    for (final pattern in ['123', '＊＊＊＊＊', '-----', r'^\*\*\*$']) {
      expect(hasAiReplaceRuleLineAnchor(ReplaceRule(pattern: pattern)), isTrue);
    }
    for (final pattern in [r'^【.*】.*$', r'^\d{3}$', r'^(?:廣告詞)?【.*】.*$']) {
      expect(
        hasAiReplaceRuleLineAnchor(ReplaceRule(pattern: pattern)),
        isFalse,
      );
    }
  });

  test('停止一條規則後，同一作業仍可試套下一條並留住原章節', () async {
    const chapter = '雨聲廣告落在巷口。';
    final job = await AiReplaceRuleBookJob.open((
      number: 3,
      text: chapter,
    ), CancelToken());
    addTearDown(job.close);
    job.addChapter((number: 2, text: chapter));
    job.addChapter((number: 4, text: '夜裡有人把門關起來。'));
    Future<AiReplaceRuleBookReview> review(Duration timeLimit) => job.review(
      rule: ReplaceRule(pattern: '廣告', isRegex: false),
      chineseConvertType: 0,
      selection: '廣告',
      secrets: const {},
      current: (count: 1, removed: 2, length: chapter.length),
      timeLimit: timeLimit,
    );
    final timed = await review(Duration.zero);
    expect(
      (timed.checked, timed.changedCount, timed.changedChapters),
      (1, 1, 1),
    );
    final second = await review(const Duration(seconds: 10));
    expect(
      (second.checked, second.changedCount, second.changedChapters),
      (3, 2, 2),
    );
    expect(second.removedText.single.firstChapter, 2);
    final third = await review(const Duration(seconds: 10));
    expect(third.removedText, second.removedText);
  });

  test('範圍與 JavaScript 說明與防誤刪警告分開', () async {
    const chapter = '雨聲廣告落在巷口。';
    final client = _FakeClient([
      _reply([_rule('廣告')]),
    ]);
    final result = await AiReplaceRuleGenerator(client).generate(
      _request(chapter, '廣告'),
      cancelToken: CancelToken(),
      skippedJsRules: true,
      loadChapters: (job) async {
        job.addChapter((number: 2, text: '夜裡有人把門關起來。'));
        return true;
      },
    );
    final suggestion = result.suggestions.single;
    expect(suggestion.notes, ['檢查了這一章前後的 1 章', '其他章未計入既有的 JavaScript 規則']);
    expect(suggestion.warning, isNull);
    expect(suggestion.bookReview?.checked, 2);
    expect(client.requests, hasLength(1));
  });

  test('送出的其他章相似例子與跨在匹配邊界的疑似正文會先遮蔽', () async {
    const selected = '【閒話區】求月票';
    const chapter = '$selected\n雨聲落在巷口。門外亮起了燈。長廊盡頭響了幾聲鐘。';
    const secret = 'fake-cookie-secret-do-not-send';
    final reply = _reply([
      _rule(
        r'(?m)^(?:【閒話區】[^\n]*(?:\n|$)|正文[^\n]*?fake-cookie-secret)',
        regex: true,
      ),
    ]);
    final client = _FakeClient([reply, reply]);
    final result = await AiReplaceRuleGenerator(client).generate(
      _request(chapter, selected),
      cancelToken: CancelToken(),
      secrets: const {secret},
      chapters: [
        (number: 1, text: chapter),
        (number: 2, text: '【閒話區】求月票，${'長' * 174}$secret\n正開始下雨。'),
        (number: 3, text: '正文裡的人回頭看著遠處照出一片橘紅的山徑$secret\n門沒有關上。'),
      ],
    );

    final input = jsonDecode(client.requests.first[1].content) as Map;
    final excerpt = ((input['其他章的相似例子'] as List).single as Map)['文字'] as String;
    expect(excerpt, contains('已遮蔽'));
    expect(excerpt, isNot(contains('fake-cookie-secret')));
    final feedback = client.requests.last.last.content;
    expect(feedback, contains('這幾處看起來是正文'));
    expect(feedback, contains('已遮蔽'));
    expect(feedback, isNot(contains('fake-cookie-secret')));
    expect(
      result.suggestions.single.bookReview!.possibleProse.single.firstChapter,
      3,
    );
  });

  test('比對過寬的規則誤刪其他章正文，重試後仍列警告與刪除內容', () async {
    const ad = '【閒話區】這是廣告文字';
    const prose = '正文裡唱船的人把最後一盞燈留給走在山路上的客人。';
    const chapter = '$ad\n雨聲落在巷口。門外亮起了燈。窗內的人翻了一頁書。';
    final reply = _reply([
      _rule(r'(?m)^(?:【閒話區】|正文)[^\r\n]*(?:\r?\n|$)', regex: true),
    ]);
    final client = _FakeClient([reply, reply]);
    final result = await AiReplaceRuleGenerator(client).generate(
      _request(chapter, ad),
      cancelToken: CancelToken(),
      chapters: const [
        (number: 1, text: chapter),
        (number: 2, text: '$prose\n燈亮了。'),
      ],
    );

    expect(client.requests, hasLength(2));
    final feedback = client.requests.last.last.content;
    expect(feedback, contains('在第 2 章會刪掉'));
    expect(feedback, contains('這幾處看起來是正文，請收窄'));
    expect(feedback, contains(prose));
    final suggestion = result.suggestions.single;
    expect(suggestion.warning, contains('可能誤刪正文'));
    expect(suggestion.canSave, isTrue);
    final review = suggestion.bookReview!;
    expect(review.changedChapters, 2);
    expect(review.changedCount, 2);
    final item = review.removedText.last;
    expect((item.text, item.count, item.firstChapter), (prose, 1, 2));
    expect(item.after, '\n燈亮了。');
    expect(review.possibleProse.single, item);
  });

  test('整行比對只有括號與字元集合時，要求 AI 補固定字樣', () async {
    const ad = '【閒話區】這是廣告文字';
    const chapter = '$ad\n雨聲落在巷口。門外亮起了燈。窗內的人翻了一頁書，才抬頭看向遠處。';
    final client = _FakeClient([
      _reply([_rule(r'(?m)^【[^】]+】[^\r\n]*(?:\r?\n|$)', regex: true)]),
      _reply([_rule(r'(?m)^【閒話區】[^\r\n]*(?:\r?\n|$)', regex: true)]),
    ]);
    final result = await AiReplaceRuleGenerator(client)
        .generate(_request(chapter, ad), cancelToken: CancelToken());

    expect(client.requests.last.last.content, contains('整行刪除需加上固定字樣'));
    expect(result.suggestions.single.warning, isNull);
    expect(
      hasAiReplaceRuleLineAnchor(
        ReplaceRule(pattern: r'(?m)^(?!正文)【[作者閒話]+】[^\r\n]*$'),
      ),
      isFalse,
    );
  });

  test('全書時限到時保留本章預覽，警告只完成時限內的章節', () async {
    const chapter = '雨聲廣告落在巷口。';
    final client = _FakeClient([
      _reply([_rule('廣告')]),
    ]);
    final result =
        await AiReplaceRuleGenerator(
          client,
          bookTimeLimit: Duration.zero,
        ).generate(
          _request(chapter, '廣告'),
          cancelToken: CancelToken(),
          chapters: const [
            (number: 1, text: chapter),
            (number: 2, text: '窗外廣告亮起了燈。'),
          ],
        );

    expect(client.requests, hasLength(1));
    final suggestion = result.suggestions.single;
    expect(suggestion.notes, contains('試套已停止，完成 1 章'));
    expect(suggestion.warning, isNull);
    expect(suggestion.bookReview?.checked, 1);
    expect(suggestion.bookReview?.changedCount, 1);
    expect(suggestion.bookReview?.changedChapters, 1);
    expect(suggestion.after, '雨聲落在巷口。');
  });

  test('前後文取目錄最早那一章第一處，不跟著試套順序或重複文字跑', () async {
    const ad = '【閒話區】留言領取積分';
    final job = await AiReplaceRuleBookJob.open((
      number: 9,
      text: '本章。\n$ad\n本章後文。',
    ), CancelToken());
    addTearDown(job.close);
    job.addChapter((number: 10, text: '下一章。\n$ad'));
    job.addChapter((
      number: 2,
      text: '更早。\r\n甲。\r\n乙。\r\n$ad\r\n丙。\r\n丁。\r\n$ad\r\n不該看到的。',
    ));
    final review = await job.review(
      rule: ReplaceRule(pattern: r'(?m)^【閒話區】[^\r\n]*(?:\r?\n|$)'),
      chineseConvertType: 0,
      selection: ad,
      secrets: const {},
      current: (count: 1, removed: ad.length, length: 24),
      timeLimit: const Duration(seconds: 10),
    );
    final row = review.removedText.single;
    expect((row.firstChapter, row.count, row.text), (2, 4, ad));
    expect(row.before, '…甲。\r\n乙。\r\n');
    expect(row.after, '\r\n丙。\r\n丁。…');
  });

  test('句內只刪掉的字會被標出，前後文保留群組文字，略過插圖', () async {
    final job = await AiReplaceRuleBookJob.open((
      number: 1,
      text: '雨聲\uE000落在廣告巷口。',
    ), CancelToken());
    addTearDown(job.close);
    final review = await job.review(
      rule: ReplaceRule(pattern: '(落在)廣告(巷口)', replacement: r'$1$2'),
      chineseConvertType: 0,
      selection: '廣告',
      secrets: const {},
      current: (count: 1, removed: 2, length: 9),
      timeLimit: const Duration(seconds: 10),
    );
    final row = review.removedText.single;
    expect((row.before, row.text, row.after), ('雨聲落在', '廣告', '巷口。'));
  });

  test('保留最多二十種刪除文字，按次數、首次章節排序', () async {
    final first = List.generate(22, (i) => '【閒話區】第 $i 則').join('\n');
    final job = await AiReplaceRuleBookJob.open((
      number: 1,
      text: first,
    ), CancelToken());
    addTearDown(job.close);
    job.addChapter((number: 2, text: '【閒話區】第 0 則\n【閒話區】第 21 則'));
    final review = await job.review(
      rule: ReplaceRule(pattern: r'(?m)^【閒話區】[^\n]*(?:\n|$)'),
      chineseConvertType: 0,
      selection: '【閒話區】第 0 則',
      secrets: const {},
      current: (count: 22, removed: first.length, length: first.length),
      timeLimit: const Duration(seconds: 10),
    );
    expect(review.changedCount, 24);
    expect(review.distinctCount, 22);
    expect(review.removedText, hasLength(20));
    expect(review.removedText.take(2).map((row) => row.count), [2, 2]);
    expect(review.removedText.first.firstChapter, 1);
  });

  test('疑似正文即使落在高頻二十種之外也有獨立清單，最多五則', () async {
    final ads = List.generate(22, (i) => '【閒話區】第 $i 則');
    final prose = List.generate(6, (i) => '正文段落第 $i 段，樹上的積雪被風吹落在石板上。');
    final current = [...ads, ...ads].join('\n');
    final job = await AiReplaceRuleBookJob.open((
      number: 1,
      text: current,
    ), CancelToken());
    addTearDown(job.close);
    job.addChapter((number: 2, text: prose.join('\n')));
    final review = await job.review(
      rule: ReplaceRule(pattern: r'(?m)^(?:【閒話區】|正文段落)[^\n]*(?:\n|$)'),
      chineseConvertType: 0,
      selection: ads.first,
      secrets: const {},
      current: (count: 44, removed: current.length, length: current.length),
      timeLimit: const Duration(seconds: 10),
    );
    expect(review.distinctCount, 28);
    expect(review.removedText, hasLength(20));
    expect(review.removedText.every((row) => row.count == 2), isTrue);
    expect(review.possibleProse, hasLength(5));
    expect(
      review.possibleProse.every(
        (row) => row.firstChapter == 2 && prose.contains(row.text),
      ),
      isTrue,
    );
  });

  test('無效群組引用的解析器原文只在給 AI 修正的訊息裡', () async {
    const chapter = '雨聲廣告落在巷口。';
    for (final (replacement, detail) in const [
      (r'$1', 'No group 1'),
      (r'$x', 'Illegal group reference'),
    ]) {
      final reply = _reply([
        _rule('廣告', regex: true, replacement: replacement),
      ]);
      final client = _FakeClient([reply, reply]);
      final result = await AiReplaceRuleGenerator(client)
          .generate(_request(chapter, '廣告'), cancelToken: CancelToken());
      expect(client.requests, hasLength(2));
      expect(client.requests.last.last.content, contains(detail));
      expect(result.suggestions, isEmpty);
      expect(result.failures, ['第 1 條：替換文字的正則群組引用無效']);
    }
  });

  test('替換程式碼不能交給試跑，取消時不會呼叫服務', () async {
    final reply = _reply([_rule('廣告', regex: true, replacement: '@js:result')]);
    final client = _FakeClient([reply, reply]);
    final generator = AiReplaceRuleGenerator(client);
    final request = _request('雨聲落在巷口。廣告', '廣告');
    final result = await generator.generate(
      request,
      cancelToken: CancelToken(),
    );
    expect(result.suggestions, isEmpty);
    expect(result.failures.single, contains('一般文字或正則的群組引用'));

    final token = CancelToken()..cancel();
    await expectLater(
      generator.generate(request, cancelToken: token),
      throwsA(isA<DioException>()),
    );
    expect(client.requests, hasLength(2));
  });
}
