import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/replace_rule/ai_replace_rule_sheet.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import '../../support/haptics.dart';

const _ad = '【閒話區】今天有雙倍積分，留言即可領取';
const _bonus = '【閒話區·加更】留言滿 500 則，加更一章';
const _author = '【作者閒話區】明天晚上八點公布活動名單';
const _prose = '天還亮著，村口的人一盞盞點起燈來，照著遠道而來的客人踏過泥地。';

AiReplaceRuleRequest _requestFor(String chapter, {bool isLocal = false}) => (
  chapter: chapter,
  selection: (start: 0, end: chapter.length),
  bookName: '夜雨聽書',
  sourceName: isLocal ? '本地書' : '小說站',
  scope: isLocal ? '夜雨聽書' : kOrigin,
  isLocal: isLocal,
  chineseConvertType: 0,
);

class _DemoClient extends AiChatClient {
  _DemoClient(super.service, this.inputs, {required this.includeUnsafe});

  final List<Map<String, dynamic>>? inputs;
  final bool includeUnsafe;

  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    inputs?.add(jsonDecode(messages[1].content) as Map<String, dynamic>);
    return AiReply(
      content: '',
      toolCalls: [
        AiToolCall(
          id: 'suggest',
          name: 'submit_replace_rules',
          arguments: jsonEncode({
            'rules': [
              {
                'name': '移除閒話區',
                'pattern': r'(?m)^【(?:閒話區(?:·加更)?|作者閒話區)】[^\r\n]*(?:\r?\n|$)',
                'isRegex': true,
                'replacement': '',
                'scope': 'source',
              },
              {
                'name': '清空本章',
                'pattern': r'(?s)^.+$',
                'isRegex': true,
                'replacement': '',
                'scope': 'source',
              },
              if (includeUnsafe)
                {
                  'name': '較寬的清理範圍',
                  'pattern': r'(?m)^(?:【閒話區】|天還亮著)[^\r\n]*(?:\r?\n|$)',
                  'isRegex': true,
                  'replacement': '',
                  'scope': 'source',
                },
            ],
          }),
        ),
      ],
    );
  }
}

Future<void> openAiRuleFixture(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  List<Map<String, dynamic>>? inputs,
  bool includeUnsafe = false,
}) async {
  setUpPhone(tester);
  await tester.runAsync(() async {
    await setUpApp(
      prefs: {
        PreferKey.themeMode: brightness.name,
        PreferKey.pureBlack: false,
        PreferKey.readerChineseConvert: 0,
      },
    );
    await seedLibrary(withContent: false);
    await AiRepairSettings().save((
      baseUrl: 'https://ai.example',
      apiKey: '',
      model: 'fake',
      effort: '',
    ));
    getIt.registerFactoryParam<AiReplaceRuleGenerator, AiService, void>(
      (service, _) => AiReplaceRuleGenerator(
        _DemoClient(service, inputs, includeUnsafe: includeUnsafe),
      ),
    );
    final books = getIt<BookDao>();
    final book = (await books.getByUrl(kBookUrl))!
      ..readConfig = ReadConfig(useReplaceRule: true);
    await books.upsertAll([book]);
    final chapters = getIt<ChapterDao>();
    final store = ReaderChapterContentStore(
      chapterDao: chapters,
      contentDao: getIt<ReaderChapterContentDao>(),
    );
    for (final (index, ad) in const [
      _ad,
      _bonus,
      _ad,
      _author,
      _prose,
    ].indexed) {
      await store.saveRawContent(
        book: book,
        chapter: (await chapters.getChapter(kBookUrl, index))!,
        content: [
          if (index == 1) ...['窗外的雨聲漸漸小了。', '書鋪的燈剛熄。'],
          ad,
          ...kParagraphs,
        ].join('\n'),
        saveChapterMetadata: false,
      );
    }
  });

  const channel = MethodChannel('com.inkpage.reader/word_segmenter');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final args = call.arguments as Map;
    final text = args['text'] as String;
    if (text.contains('閒話區')) return [0, text.length];
    final int offset = args['offset'] as int;
    return [offset, offset + 1];
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  await pumpApp(tester);
  await openReader(tester);
}

Future<TestGesture> openAiRuleMenu(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(100, 203));
  await settle(tester, const Duration(milliseconds: 1400));
  expect(find.text('隱藏'), findsOneWidget);
  expect(find.text(aiReplaceRuleTitle), findsNothing);
  await tester.tap(find.byIcon(Icons.more_vert));
  await settle(tester, const Duration(milliseconds: 300));
  expect(find.text(aiReplaceRuleTitle), findsOneWidget);
  return gesture;
}

Future<void> openAiRuleSuggestions(
  WidgetTester tester,
  TestGesture gesture,
) async {
  await tester.tap(find.text(aiReplaceRuleTitle));
  await gesture.cancel();
  final firstRule = find.text('移除閒話區');
  // 分析其他章在另一個 isolate（[AiReplaceRuleBookJob.open]），要等真實時間：
  // 只推假時間時，檔案裡第一個測試在忙的機器上等不到 isolate 起來。
  for (var i = 0; i < 300 && firstRule.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(firstRule, findsOneWidget);
  await settle(tester, const Duration(milliseconds: 400));
}

void main() {
  testWidgets('單獨看一筆刪除內容，只有儲存勾選的規則才重排本章', (tester) async {
    final inputs = <Map<String, dynamic>>[];
    await openAiRuleFixture(tester, inputs: inputs, includeUnsafe: true);
    final runtime = tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime;
    final before = runtime.repository.cachedContent(2)!.displayText;
    expect(before, contains('閒話區'));
    final gesture = await openAiRuleMenu(tester);
    await openAiRuleSuggestions(tester, gesture);

    for (final label in ['4 章 · 4 處', '無法儲存', '可能誤刪正文']) {
      expect(tester.widget<Text>(find.text(label)).maxLines, 1);
    }
    expect(find.text('儲存 1 條'), findsOneWidget);
    expect(inputs.first['已檢查的其他本機章節數'], 4);
    expect(inputs.first['其他章的相似處數'], 3);
    expect(inputs.first['其他章的相似例子'], [
      {'第幾章': 2, '文字': _bonus},
      {'第幾章': 4, '文字': _author},
    ]);
    final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
    expect(boxes.map((box) => box.value), [true, false, false]);
    expect(boxes[1].onChanged, isNull);
    expect(boxes[2].onChanged, isNotNull);
    final vibrations = recordHaptics(tester);
    final option = find.byType(Checkbox).first;
    await tester.ensureVisible(option);
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(option).value, isFalse);
    await tester.tap(option);
    await tester.pumpAndSettle();
    expect(vibrations, List.filled(2, 'HapticFeedbackType.selectionClick'));
    expect(find.textContaining('可能誤刪正文'), findsOneWidget);
    expect(await tester.runAsync(getIt<ReplaceRuleDao>().getAll), isEmpty);

    final calls = inputs.length;
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await settle(tester, const Duration(milliseconds: 300));
    }

    // 每次只畫一段，刪除線只落在要移除的文字上。
    String preview(String removed) {
      final marked = find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.textSpan is TextSpan &&
            (widget.textSpan! as TextSpan).children?.whereType<TextSpan>().any(
                  (span) =>
                      span.style?.decoration == TextDecoration.lineThrough,
                ) ==
                true,
      );
      expect(marked, findsOneWidget);
      final span = tester.widget<Text>(marked).textSpan! as TextSpan;
      expect(
        span.children!
            .whereType<TextSpan>()
            .where((s) => s.style?.decoration == TextDecoration.lineThrough)
            .map((s) => s.text),
        [removed],
      );
      return span.toPlainText();
    }

    await tap(find.text('較寬的清理範圍'));
    // 即使另有可能誤刪的正文，第一筆仍是出現兩次的廣告。
    expect(find.text('首見第 1 章 · 2 次'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text(aiReplaceRuleTitle), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.textContaining('儲存'), findsNothing);
    expect(preview(_ad), isNot(contains(_prose)));
    await tap(find.byTooltip('下一筆'));
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('可能是正文 · 第 5 章'), findsOneWidget);
    expect(preview(_prose), contains('$_prose\n${kParagraphs.first}'));
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text(aiReplaceRuleTitle), findsOneWidget);
    await tap(find.text('清空本章'));
    expect(find.text('會清空本章'), findsOneWidget);
    expect(find.byTooltip('下一筆'), findsNothing);
    expect(find.textContaining(_ad, findRichText: true), findsOneWidget);
    await tap(find.text('返回'));
    await tap(find.text('移除閒話區'));
    expect(find.text('已試套 5 章'), findsOneWidget);
    expect(find.text('影響 4 章 · 4 處'), findsOneWidget);
    expect(find.text('首見第 1 章 · 2 次'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('替換前'), findsNothing);
    expect(find.text('替換後'), findsNothing);
    expect(preview(_ad), isNot(contains(_bonus)));
    expect(
      tester.widget<IconButton>(find.byType(IconButton).first).onPressed,
      isNull,
    );
    await tap(find.byTooltip('下一筆'));
    expect(find.text('第 2 章'), findsOneWidget);
    expect(preview(_bonus), contains('書鋪的燈剛熄。\n$_bonus\n${kParagraphs.first}'));
    await tap(find.byTooltip('下一筆'));
    expect(find.text('第 4 章'), findsOneWidget);
    expect(preview(_author), isNot(contains(_bonus)));
    expect(
      tester.widget<IconButton>(find.byType(IconButton).last).onPressed,
      isNull,
    );
    await tap(find.byTooltip('上一筆'));
    expect(preview(_bonus), isNot(contains(_author)));
    await tap(find.text('返回'));
    expect(inputs, hasLength(calls));
    expect(await tester.runAsync(getIt<ReplaceRuleDao>().getAll), isEmpty);

    await tester.tap(find.text('儲存 1 條'));
    final repo = runtime.repository;
    for (
      var i = 0;
      i < 30 &&
          (repo.cachedContent(2)?.displayText == before ||
              repo.cachedContent(2) == null);
      i++
    ) {
      await settle(tester, const Duration(milliseconds: 100));
    }
    final saved = (await tester.runAsync(getIt<ReplaceRuleDao>().getAll))!
        .single;
    expect(saved.name, '移除閒話區');
    expect(saved.scope, kOrigin);
    expect(repo.cachedContent(2)!.displayText, isNot(contains('閒話區')));
    expect(repo.cachedContent(2)!.paragraphs.first, kParagraphs.first);
    expect(repo.cachedContent(2)!.displayText, isNot(contains('今天有雙倍積分')));
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  for (final local in [false, true]) {
    testWidgets('${local ? '本地書' : '網路書'}選擇套用範圍只影響本次勾選的規則', (tester) async {
      final request = _requestFor(_ad, isLocal: local);
      final rules = [
        for (final word in ['閒話區', '留言'])
          ReplaceRule(name: word, pattern: word, scope: request.scope),
      ];
      final saved = <ReplaceRule>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => AiReplaceRuleSheet.show(
                  context,
                  request: request,
                  generate: (_, _) async => (
                    suggestions: [
                      for (final rule in rules)
                        AiReplaceRuleSuggestion(
                          rule: rule,
                          changedCount: 1,
                          before: _ad,
                          after: rule.apply(_ad),
                        ),
                    ],
                    failures: <String>[],
                  ),
                  onSave: (checked) async => saved.addAll(checked),
                ),
                child: const Text('開始'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      const book = '同名書「夜雨聽書」';
      final initial = local ? book : '書源「小說站」';
      await tap('開始');
      await tap(initial);
      expect(find.text('同一書源'), local ? findsNothing : findsOneWidget);
      await tester.tap(find.text('取消').last);
      await tester.pumpAndSettle();
      await tap(initial);
      await tap('所有書');
      expect(find.text('只在這本書試套'), findsOneWidget);
      expect(saved, isEmpty);
      await tester.tap(find.byType(Checkbox).last);
      await tester.pumpAndSettle();
      expect(find.text('儲存 1 條'), findsOneWidget);
      await tap('閒話區');
      expect(saved, isEmpty);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('所有書'), findsOneWidget);
      expect(
        tester.widgetList<Checkbox>(find.byType(Checkbox)).map((b) => b.value),
        [true, false],
      );
      await tap('儲存 1 條');
      expect(saved.single.name, rules.first.name);
      expect(saved.single.scope, isNull);
      expect(
        saved.single.appliesToContent(bookName: '春日', bookOrigin: '另一書源'),
        isTrue,
      );
      expect(rules.map((r) => r.scope), everyElement(request.scope));

      await tap('開始');
      await tap(initial);
      await tap('所有書');
      await tap('閒話區');
      await tester.fling(find.text('返回'), const Offset(0, 450), 1200);
      await tester.pumpAndSettle();
      expect(find.text('所有書'), findsOneWidget);
      expect(find.text('儲存 2 條'), findsOneWidget);
      await tap('取消');
      expect(find.text('放棄這次的修改？'), findsOneWidget);
      await tap('放棄');
      expect(find.byType(AiReplaceRuleSheet), findsNothing);
      expect(saved, hasLength(1));

      await tap('開始');
      expect(find.text(initial), findsOneWidget);
      if (!local) {
        await tap(initial);
        await tap('同名書');
        expect(find.text(book), findsOneWidget);
      }
      await tester.tap(find.byType(Checkbox).first);
      await tester.pumpAndSettle();
      await tap('儲存 1 條');
      expect(saved, hasLength(2));
      expect(saved.last.name, rules.last.name);
      expect(saved.last.scope, request.bookName);
      expect(
        saved.last.appliesToContent(bookName: '春日', bookOrigin: kOrigin),
        isFalse,
      );
      expect(rules.map((r) => r.scope), everyElement(request.scope));
    });
  }

  testWidgets('多條勾選規則合起來會清空整章時不儲存', (tester) async {
    const text = '甲乙丙丁戊己庚辛';
    var saves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AiReplaceRuleSheet.show(
                context,
                request: _requestFor(text),
                generate: (_, _) async => (
                  suggestions: [
                    for (final part in ['甲乙', '丙丁', '戊己', '庚辛'])
                      AiReplaceRuleSuggestion(
                        rule: ReplaceRule(
                          name: part,
                          pattern: part,
                          isRegex: false,
                        ),
                        changedCount: 1,
                        before: text,
                        after: text.replaceAll(part, ''),
                      ),
                  ],
                  failures: <String>[],
                ),
                onSave: (_) async => saves++,
              ),
              child: const Text('開始'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開始'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('儲存 4 條'));
    final warning = find.text('勾選的規則一起套用會清空本章');
    for (var i = 0; i < 30 && warning.evaluate().isEmpty; i++) {
      await settle(tester, const Duration(milliseconds: 100));
    }
    expect(warning, findsOneWidget);
    expect(saves, 0);
  });

  testWidgets('沒有 AI 服務時帶到現有設定頁', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => aiReplaceRuleService(context),
              child: const Text('開始'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開始'));
    await tester.pumpAndSettle();
    expect(find.text('還沒設定 AI 服務。'), findsOneWidget);
    await tester.tap(find.text('設定 AI 服務'));
    await tester.pumpAndSettle();
    expect(find.byType(AiRepairSettingsPage), findsOneWidget);
  });

  testWidgets('掃描範圍與略過 JavaScript 的說明不關掉預勾', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AiReplaceRuleSheet.show(
                context,
                request: _requestFor(_ad),
                generate: (_, _) async => (
                  suggestions: [
                    AiReplaceRuleSuggestion(
                      rule: ReplaceRule(name: '去廣告'),
                      changedCount: 1,
                      before: _ad,
                      after: '',
                      notes: const ['檢查了這一章前後的 1 章', '其他章未計入既有的 JavaScript 規則'],
                    ),
                  ],
                  failures: <String>[],
                ),
                onSave: (_) async {},
              ),
              child: const Text('開始'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開始'));
    await tester.pumpAndSettle();
    expect(find.text('1 章 · 1 處'), findsOneWidget);
    expect(find.textContaining('JavaScript'), findsNothing);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    await tester.tap(find.text('去廣告'));
    await tester.pumpAndSettle();
    expect(find.text('檢查了這一章前後的 1 章'), findsOneWidget);
    expect(find.text('其他章未計入既有的 JavaScript 規則'), findsOneWidget);
    expect(find.byTooltip('下一筆'), findsNothing);
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('分析中關閉面板會取消，沒有儲存規則', (tester) async {
    final started = Completer<CancelToken>();
    final beginReading = Completer<void>();
    var saves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AiReplaceRuleSheet.show(
                context,
                request: _requestFor(_ad),
                generate: (cancelToken, showLoadProgress) async {
                  started.complete(cancelToken);
                  await beginReading.future;
                  showLoadProgress((checked: 120, available: 1203));
                  throw await cancelToken.whenCancel;
                },
                onSave: (_) async => saves++,
              ),
              child: const Text('開始'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開始'));
    await tester.pumpAndSettle();
    final token = await started.future;
    expect(token.isCancelled, isFalse);
    expect(find.text('正在分析替換規則…'), findsOneWidget);
    beginReading.complete();
    await tester.pumpAndSettle();
    expect(find.text('正在讀已下載的章節 120／1,203'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(token.isCancelled, isTrue);
    expect(find.byType(AiReplaceRuleSheet), findsNothing);
    expect(saves, 0);
  });
}
