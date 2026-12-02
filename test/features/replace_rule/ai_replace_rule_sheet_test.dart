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

const _ad = '【閒話區】今天有雙倍積分，留言即可領取';

AiReplaceRuleRequest _requestFor(String chapter) => (
  chapter: chapter,
  selection: (start: 0, end: chapter.length),
  bookName: '夜雨聽書',
  sourceName: '小說站',
  scope: kOrigin,
  isLocal: false,
  chineseConvertType: 0,
);

class _DemoClient extends AiChatClient {
  _DemoClient(super.service);

  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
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
                'pattern': r'(?m)^【閒話區】[^\r\n]*(?:\r?\n|$)',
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
    await seedLibrary();
    await AiRepairSettings().save((
      baseUrl: 'https://ai.example',
      apiKey: '',
      model: 'fake',
      effort: '',
    ));
    getIt.registerFactoryParam<AiReplaceRuleGenerator, AiService, void>(
      (service, _) => AiReplaceRuleGenerator(_DemoClient(service)),
    );
    final books = getIt<BookDao>();
    final book = (await books.getByUrl(kBookUrl))!
      ..readConfig = ReadConfig(useReplaceRule: true);
    await books.upsertAll([book]);
    final chapters = getIt<ChapterDao>();
    await ReaderChapterContentStore(
      chapterDao: chapters,
      contentDao: getIt<ReaderChapterContentDao>(),
    ).saveRawContent(
      book: book,
      chapter: (await chapters.getChapter(kBookUrl, 2))!,
      content: [_ad, ...kParagraphs].join('\n'),
      saveChapterMetadata: false,
      replaceStored: true,
    );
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
  for (var i = 0; i < 30 && firstRule.evaluate().isEmpty; i++) {
    await settle(tester, const Duration(milliseconds: 100));
  }
  expect(firstRule, findsOneWidget);
  await settle(tester, const Duration(milliseconds: 400));
}

void main() {
  testWidgets('選字後看本章差異，只有儲存勾選的規則才重排本章', (tester) async {
    await openAiRuleFixture(tester);
    final runtime = tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime;
    final before = runtime.repository.cachedContent(2)!.displayText;
    expect(before, contains('閒話區'));
    final gesture = await openAiRuleMenu(tester);
    await openAiRuleSuggestions(tester, gesture);

    expect(find.text('本章會改到 1 處'), findsOneWidget);
    expect(find.textContaining('會清空本章'), findsOneWidget);
    final boxes = tester.widgetList<Checkbox>(find.byType(Checkbox)).toList();
    expect(boxes.map((box) => box.value), [true, false]);
    expect(boxes.last.onChanged, isNull);
    expect(await tester.runAsync(getIt<ReplaceRuleDao>().getAll), isEmpty);

    await tester.tap(find.text('移除閒話區'));
    await settle(tester, const Duration(milliseconds: 300));
    expect(find.text('替換前'), findsOneWidget);
    final marked = tester.widget<Text>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text &&
            widget.textSpan is TextSpan &&
            (widget.textSpan! as TextSpan).children?.whereType<TextSpan>().any(
                  (span) =>
                      span.text?.contains(_ad) == true &&
                      span.style?.decoration == TextDecoration.lineThrough,
                ) ==
                true,
      ),
    );
    expect(marked.textSpan!.toPlainText(), contains(_ad));
    await tester.ensureVisible(find.text('替換後'));

    await tester.tap(find.text('儲存'));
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
                generate: (_) async => (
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
    await tester.tap(find.text('儲存'));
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

  testWidgets('分析中關閉面板會取消，沒有儲存規則', (tester) async {
    final started = Completer<CancelToken>();
    var saves = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => AiReplaceRuleSheet.show(
                context,
                request: _requestFor(_ad),
                generate: (cancelToken) async {
                  started.complete(cancelToken);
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
    expect(find.text('正在分析本章…'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(token.isCancelled, isTrue);
    expect(find.byType(AiReplaceRuleSheet), findsNothing);
    expect(saves, 0);
  });
}
