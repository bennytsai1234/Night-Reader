import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_page.dart';
import 'package:night_reader/features/replace_rule/ai_replace_rule_sheet.dart';
import 'package:night_reader/features/replace_rule/replace_rule_exchange.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_rule_import_sheet.dart';

import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';

const _notice = '【閒話區】今天有雙倍積分，留言即可領取';

final _rules = [
  ReplaceRule(
    id: 1,
    name: '移除每一章結尾的作者閒話與活動公告',
    group: '廣告',
    pattern: r'(?m)^【(?:閒話區|作者閒話區)】[^\r\n]*$',
    scope: '夜雨聽書',
    order: 1,
  ),
  ReplaceRule(
    id: 2,
    name: '錯字',
    pattern: '夜語',
    replacement: '夜雨',
    isRegex: false,
    isEnabled: false,
    order: 2,
  ),
];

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
          for (final rule in _rules)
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

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('替換規則的頁面與面板在最大字級下看得完、按得到', (tester) async {
    await checkLargeText(
      tester,
      reopen: const {'rules_menu'},
      seed: () => getIt<ReplaceRuleDao>().upsertAll(_rules),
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
          await tapOn(tester, '匯出');
        },
        'rules_edit': _rulePage(['錯字']),
        'rules_import': popup(
          (context) => showReplaceRuleImportSheet(
            context,
            ReplaceRuleImportPreview(
              items: [
                for (final (i, rule) in _rules.indexed)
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
