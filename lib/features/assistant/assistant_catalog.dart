import 'package:flutter/foundation.dart';
import 'package:night_reader/core/assistant/assistant_action.dart';
import 'package:night_reader/core/assistant/assistant_preference.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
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
  assistantSourceSwitch(getIt<BookSourceDao>()),
  ...assistantHandoffs(handoffs),
  AssistantAction('reply', '回答問題或請讀者補充，沒有執行操作', {'message': '繁體中文簡短回覆'}, (
    args,
  ) {
    final message = args['message']!;
    if (_claimsDone.hasMatch(message) && !_recalls.hasMatch(message)) {
      throw const FormatException('這次沒有執行操作，請換個說法');
    }
    return AssistantPlan.answer(AssistantResult(message, receipt: message));
  }),
];

/// 回話沒有執行任何操作，說「已經幫你調大了」就是沒做卻說做了。提到先前
/// 做過的事可以。
final _claimsDone = RegExp(
  r'已(?:經|经)?(?:幫你|帮你|為你|为你|替你|將|将|把|改|調|调|設|设|換|换|移|刪|删|加入|清|新增|建立|停用|啟用|启用|隱藏|隐藏|完成|處理|处理|下載|下载|排入)',
);
final _recalls = RegExp(r'剛|刚|上次|上一|先前|之前|前面|沒有|没有|尚未|還沒|还没|如果|若');

/// 開關一個書源，和書源管理那一列的開關相同。
AssistantAction assistantSourceSwitch(BookSourceDao dao) => AssistantAction(
  'source',
  '啟用或停用一個書源',
  {'name': '書源全名', 'action': '啟用或停用'},
  (args) async {
    final action = args['action']!;
    if (action != '啟用' && action != '停用') {
      throw const FormatException('請選擇啟用或停用');
    }
    final enable = action == '啟用';
    final name = args['name']!;
    final matches = (await dao.getAllPart()).where(
      (s) => s.bookSourceName == name,
    );
    if (matches.length != 1) {
      return AssistantPlan.answer(
        AssistantResult.stopped(
          matches.isEmpty ? '找不到這個書源' : '有同名的書源，請在書源管理選取',
        ),
      );
    }
    final url = matches.single.bookSourceUrl;
    if (matches.single.enabled == enable) {
      return AssistantPlan.answer(AssistantResult('書源已$action'));
    }
    Future<bool> change(bool to) => dao.transaction(() async {
      final now = await dao.getByUrl(url);
      if (now == null || now.bookSourceName != name || now.enabled == to) {
        return false;
      }
      await dao.updateEnabledByUrl(url, to);
      return true;
    });
    return AssistantPlan(() async {
      if (!await change(enable)) {
        return const AssistantResult.stopped('書源已變動，沒有執行');
      }
      return AssistantResult(
        '已$action書源「$name」',
        undo: () async {
          if (!await change(!enable)) throw StateError('書源已變動');
        },
      );
    });
  },
);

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
        var scope = args['scope']!;
        if (scope != '所有書') {
          // 規則照書名原字比對，用這本書存著的寫法，不照模型寫的。
          final title = normalizeSearchText(scope);
          final names = {
            for (final book in await getIt<BookDao>().getAll())
              if (normalizeSearchText(book.name) == title) book.name,
          };
          if (names.length != 1) {
            return AssistantPlan.answer(
              AssistantResult.stopped(
                names.isEmpty ? '找不到這本書' : '有寫法不同的同名書，請在閱讀器新增',
              ),
            );
          }
          scope = names.single;
        }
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
          impact: AssistantImpact(
            action: '新增規則',
            message: '$scope 的正文\n「${rule.pattern}」→「${rule.replacement}」',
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
        final scope = rule.scope?.isNotEmpty == true ? rule.scope! : '所有書';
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
          impact: AssistantImpact(
            action: action,
            message: '替換規則「${rule.name}」\n套用到$scope',
          ),
        );
      },
    ),
  ];
}
