import 'package:flutter/foundation.dart';
import 'package:night_reader/core/assistant/assistant_action.dart';
import 'package:night_reader/core/assistant/assistant_preference.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'assistant_lists.dart';
import 'assistant_preferences.dart';
import 'assistant_shelf.dart';

List<AssistantAction> assistantCatalog({
  required SettingsProvider app,
  required ThemeSettingsProvider theme,
  required BookshelfProvider shelf,
  required Set<AssistantTask> handoffs,
}) => [
  ...preferenceActions(
    assistantPreferences(getIt<SharedPreferences>(), app, theme, shelf),
  ),
  ...AssistantShelf(shelf, settings: app).actions,
  ...assistantLists(getIt<SharedPreferences>(), app),
  ...assistantRules(getIt<ReplaceRuleDao>()),
  ...assistantHandoffs(handoffs),
  AssistantAction(
    'reply',
    '回答問題或請讀者補充，沒有執行操作',
    {'message': '繁體中文簡短回覆'},
    (args) => AssistantPlan.answer(
      AssistantResult(args['message']!, receipt: args['message']!),
    ),
  ),
];

List<AssistantAction> assistantRules(ReplaceRuleDao dao) {
  Future<ReplaceRule?> find(String name) async {
    final matches = (await dao.getAll()).where((r) => r.name == name);
    if (matches.length > 1) throw const FormatException('有同名的替換規則，請先在閱讀器改名');
    return matches.firstOrNull;
  }

  Future<void> verify(ReplaceRule rule) async {
    final current = await find(rule.name);
    if (current == null || !mapEquals(current.toJson(), rule.toJson())) {
      throw const FormatException('替換規則已變動，沒有執行');
    }
  }

  return [
    AssistantAction(
      'add_rule',
      '新增正文的純文字替換規則',
      {
        'name': '新規則名稱',
        'pattern': '要替換的原文',
        'replacement': '替換後的文字，省略表示移除原文',
        'scope': '所有書或一本書的完整書名',
      },
      (args) async {
        final scope = args['scope']!;
        final rule = ReplaceRule(
          name: args['name']!,
          pattern: args['pattern']!,
          replacement: args['replacement'] ?? '',
          scope: scope == '所有書' ? null : scope,
          isRegex: false,
        );
        if (!rule.isValid()) throw const FormatException('替換規則不完整');
        return AssistantPlan(
          () => dao.transaction(() async {
            if (await find(rule.name) != null) {
              return const AssistantResult.stopped('已有同名的替換規則');
            }
            await dao.append(rule);
            return AssistantResult(
              '已新增替換規則「${rule.name}」',
              undo: () => dao.transaction(() async {
                await verify(rule);
                await dao.deleteById(rule.id);
              }),
            );
          }),
          impact: (
            action: '新增規則',
            message: '$scope 的正文\n「${rule.pattern}」→「${rule.replacement}」',
            irreversible: false,
          ),
        );
      },
      optional: const {'replacement'},
    ),
    AssistantAction(
      'rule',
      '啟用、停用或刪除替換規則',
      {'name': '規則全名', 'action': '啟用、停用或刪除'},
      (args) async {
        final action = args['action']!;
        if (!['啟用', '停用', '刪除'].contains(action)) {
          throw const FormatException('請選擇啟用、停用或刪除');
        }
        final rule = await find(args['name']!);
        if (rule == null) {
          return AssistantPlan.answer(
            const AssistantResult.stopped('找不到這條替換規則'),
          );
        }
        final delete = action == '刪除';
        final enabled = action == '啟用';
        final old = rule.isEnabled;
        if (!delete && old == enabled) {
          return AssistantPlan.answer(AssistantResult('規則已$action'));
        }
        final scope = rule.scope?.isNotEmpty == true ? '指定範圍' : '所有書';
        return AssistantPlan(
          () => dao.transaction(() async {
            await verify(rule);
            if (delete) {
              await dao.deleteById(rule.id);
            } else {
              await dao.updateEnabled(rule.id, enabled);
              rule.isEnabled = enabled;
            }
            return AssistantResult(
              '已$action「${rule.name}」',
              undo: () => dao.transaction(() async {
                if (delete) {
                  if (await find(rule.name) != null ||
                      (await dao.getAll()).any((r) => r.id == rule.id)) {
                    throw StateError('替換規則已變動');
                  }
                  await dao.insert(rule);
                } else {
                  await verify(rule);
                  await dao.updateEnabled(rule.id, old);
                }
              }),
            );
          }),
          impact: (
            action: action,
            message: '替換規則「${rule.name}」\n套用到$scope',
            irreversible: false,
          ),
        );
      },
    ),
  ];
}
