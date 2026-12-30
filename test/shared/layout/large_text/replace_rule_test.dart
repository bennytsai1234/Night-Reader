import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_page.dart';
import 'package:night_reader/features/replace_rule/ai_replace_rule_sheet.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_page.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/app_ai_shelf_ads_library.dart';
import 'package:night_reader/features/replace_rule/replace_rule_exchange.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_rule_import_sheet.dart';

import '../../../support/ai_shelf_ads_fakes.dart';
import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';

const _notice = '【閒話區】今天有雙倍積分，留言即可領取';

OpenScreen _rulePage([List<String> then = const []]) =>
    page(() => const ReaderReplaceRulePage(), then: then);

OpenScreen _aiRules({List<String> then = const []}) => (tester) async {
  const chapter = '$_notice\n天還亮著，村口的人一盞盞點起燈來。';
  await popup(
    (context) => AiReplaceRuleSheet.show(
      context,
      request: (
        chapter: chapter,
        selection: (start: 0, end: chapter.length),
        bookName: '夜雨聽書',
        sourceName: '範例書閣',
        scope: kOrigin,
        isLocal: false,
        chineseConvertType: 0,
      ),
      generate: (_, _) async => (
        suggestions: [
          for (final rule in sampleReplaceRules)
            AiReplaceRuleSuggestion(
              rule: rule,
              changedCount: 12,
              before: _notice,
              after: '',
            ),
        ],
        failures: <String>[],
      ),
      onSave: (_) async {},
    ),
  )(tester);
  for (final label in then) {
    await tapOn(tester, label);
  }
};

final _books = [
  for (final book in sampleAdsBooks)
    Book(
      bookUrl: book.bookUrl,
      origin: book.origin,
      originName: book.sourceName,
      name: book.name,
    ),
];

OpenScreen _adsDraft({AiShelfAdsEmpty? empty, List<String> then = const []}) =>
    page(
      () => AiShelfAdsPage(
        loadShelf: () async =>
            (books: empty == null ? _books : const <Book>[], empty: empty),
      ),
      then: then,
    );

OpenScreen _adsRun(
  Future<AiReply> Function(CancelToken token) ask, {
  bool finished = true,
  List<String> then = const [],
}) => (tester) async {
  final logs = Directory.systemTemp.createTempSync('large-text-ads');
  final run = (await tester.runAsync(
    () => startAdsRun(
      (_, token) => ask(token),
      logs: logs,
      until: finished ? null : (run) => run.session.asking.detail != null,
    ),
  ))!;
  addTearDown(() async {
    run.stop();
    await run.session.log.file();
    logs.deleteSync(recursive: true);
  });
  await page(() => AiShelfAdsPage(run: run), then: then)(tester);
};

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('AI 找廣告的頁面在最大字級下看得完、按得到', (tester) async {
    Future<AiReply> found(CancelToken _) async =>
        adsReply([adsNoticeRule, adsPromoRule, adsWideRule, adsWipeRule]);
    await checkLargeText(
      tester,
      prefs: {
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://api.ai.example/v1","apiKey":"k","model":"m"}',
      },
      {
        'ads_draft': _adsDraft(),
        'ads_books': _adsDraft(then: ['抽查的書']),
        'ads_empty': _adsDraft(empty: AiShelfAdsEmpty.rulesOff),
        'ads_running': _adsRun(adsUntilCancelled, finished: false),
        'ads_result': _adsRun(found),
        'ads_scope': _adsRun(found, then: ['套用範圍']),
        'ads_preview': _adsRun(found, then: ['移除閒話區']),
        'ads_nothing': _adsRun((_) async => adsReply([])),
      },
    );
  });

  testWidgets('替換規則的頁面與面板在最大字級下看得完、按得到', (tester) async {
    await checkLargeText(
      tester,
      reopen: const {'rules_menu'},
      seed: () => getIt<ReplaceRuleDao>().upsertAll(sampleReplaceRules),
      prefs: {
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://api.ai.example/v1","apiKey":"k","model":"m"}',
      },
      {
        'rules': _rulePage(),
        'rules_menu': (tester) async {
          await _rulePage()(tester);
          await tapOn(tester, '錯字', hold: true);
        },
        'rules_select': (tester) async {
          await _rulePage()(tester);
          await tapOn(tester, '錯字', hold: true);
          await tapOn(tester, '選取');
        },
        'rules_select_export': (tester) async {
          await _rulePage()(tester);
          await tapOn(tester, '錯字', hold: true);
          await tapOn(tester, '選取');
          await tapOn(tester, '更多批次操作');
        },
        'rules_edit': _rulePage(['錯字']),
        'rules_import': popup(
          (context) => showReplaceRuleImportSheet(
            context,
            ReplaceRuleImportPreview(
              items: [
                for (final (i, rule) in sampleReplaceRules.indexed)
                  ReplaceRuleImportItem(rule, ReplaceRuleImportState.values[i]),
              ],
              invalidCount: 3,
            ),
          ),
        ),
        'ai_rules': _aiRules(),
        'ai_rules_scope': _aiRules(then: ['套用範圍']),
        'rules_empty': (tester) async {
          await tester.runAsync(
            () => getIt<ReplaceRuleDao>().deleteByIds([1, 2]),
          );
          await _rulePage()(tester);
        },
      },
    );
  });
}
