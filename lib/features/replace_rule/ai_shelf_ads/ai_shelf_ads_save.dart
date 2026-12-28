import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_session.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/replace_rule/ai_replace_rule_suggestion_view.dart';

/// 依勾選與範圍一起試套。核對現有書架、排除重複與新增放在同一筆交易裡，
/// 只有這次真正寫入的編號能拿來復原。
class AiShelfAdsSave {
  const AiShelfAdsSave(this.dao);

  final ReplaceRuleDao dao;

  // 分號只是分隔顯示，實際比對是整串包含。保留原本各項，儲存時核對
  // 比對到的每本書都在讀者選的範圍，不能拆字串反推（書名也可能有分號）。
  static ({Set<String> names, Set<String> origins}) _targets(
    AiShelfAdsSession session,
    AiReplaceRuleScope scope,
    AiShelfAdsCandidate item,
  ) {
    final names = <String>{};
    final origins = <String>{};
    for (final at in item.books) {
      final book = session.books[at];
      if (scope == AiReplaceRuleScope.source && !book.isLocal) {
        origins.add(book.origin);
      } else {
        names.add(book.name);
      }
    }
    return (names: names, origins: origins);
  }

  Future<({String? problem, List<int> ids})> save(
    AiShelfAdsSession session,
    List<AiShelfAdsCandidate> picked,
    AiReplaceRuleScope scope,
  ) async {
    if (picked.isEmpty || picked.any((item) => !item.suggestion.canSave)) {
      return (problem: '沒有可儲存的規則', ids: const <int>[]);
    }
    final targets = {
      for (final item in picked) item: _targets(session, scope, item),
    };
    String? scopeOf(AiShelfAdsCandidate item) {
      if (scope == AiReplaceRuleScope.all) return null;
      final target = targets[item]!;
      return [...target.origins, ...target.names].join(';');
    }

    if (scope != AiReplaceRuleScope.all &&
        targets.values.any(
          (target) =>
              (target.names.isEmpty && target.origins.isEmpty) ||
              [
                ...target.names,
                ...target.origins,
              ].any((value) => value.trim().isEmpty),
        )) {
      return (problem: '${scope.label}缺少名稱或網址，請改選套用範圍', ids: const <int>[]);
    }

    final problem = await session.checkTogether(picked, scopeOf: scopeOf);
    if (problem != null) {
      return (problem: problem, ids: const <int>[]);
    }
    final rules = aiShelfAdsRules(picked, scopeOf: scopeOf);
    final ids = await dao.transaction(() async {
      if (scope != AiReplaceRuleScope.all) {
        final shelf = await dao
            .customSelect(
              'SELECT name, origin, type FROM books WHERE isInBookshelf',
            )
            .get();
        for (final (i, rule) in rules.indexed) {
          final target = targets[picked[i]]!;
          for (final row in shelf) {
            if (BookSourceKind.ofBookType(row.read<int>('type')) !=
                BookSourceKind.novel) {
              continue;
            }
            final name = row.read<String>('name');
            final origin = row.readNullable<String>('origin') ?? '';
            if (!target.names.contains(name) &&
                !target.origins.contains(origin) &&
                rule.matchesScope(bookName: name, bookOrigin: origin)) {
              return null;
            }
          }
        }
      }
      final existing = await dao.getAll();
      return [
        for (final rule in rules)
          if (!existing.any((old) => _sameContentRule(old, rule)))
            await dao.append(rule),
      ];
    });
    if (ids == null) {
      return (problem: '${scope.label}會套到其他書，請改選套用範圍', ids: const <int>[]);
    }
    return (problem: null, ids: ids);
  }

  static bool _sameContentRule(ReplaceRule old, ReplaceRule rule) =>
      old.isEnabled &&
      old.scopeContent &&
      (old.excludeScope ?? '').isEmpty &&
      old.pattern == rule.pattern &&
      old.replacement == rule.replacement &&
      old.isRegex == rule.isRegex &&
      (old.scope ?? '') == (rule.scope ?? '');
}
