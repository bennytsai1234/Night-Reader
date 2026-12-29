import 'dart:convert';

import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/sync/replace_rule_sync.dart';

// 替換規則的匯入、匯出與複製貼上用的 JSON（同 Legado 的 `ReplaceRule`）。
// 匯出、複製寫 Legado 讀得懂的樣子（[ReplaceRule.toLegadoJson]）；讀的時候
// 開關寫 `1`／`0` 或 `true`／`false` 都認得。

/// 匯出一批規則：一個陣列，順序照傳進來的（套用的順序）。
String encodeReplaceRules(Iterable<ReplaceRule> rules) =>
    jsonEncode([for (final rule in rules) rule.toLegadoJson()]);

/// 複製一條規則：一個物件（同 Legado 編輯頁的「複製規則」）。
String encodeReplaceRule(ReplaceRule rule) => jsonEncode(rule.toLegadoJson());

/// 讀匯入的規則：一個陣列，或只有一條的物件。不是 JSON、不是物件或陣列
/// 時丟出 [FormatException]；陣列裡不是物件的跳過。
List<ReplaceRule> decodeReplaceRules(String text) {
  final decoded = jsonDecode(text.trim());
  final items = switch (decoded) {
    Map() => [decoded],
    List() => decoded,
    _ => throw const FormatException('替換規則格式不正確'),
  };
  return [
    for (final item in items)
      if (item is Map) ReplaceRule.fromJson(Map<String, dynamic>.from(item)),
  ];
}

/// 從剪貼簿貼上一條規則：一個物件，或只有一條的陣列。不是規則（讀不成
/// JSON、沒有「替換內容」、不只一條）時回傳 null。
ReplaceRule? decodeOneReplaceRule(String? text) {
  if (text == null || text.trim().isEmpty) return null;
  final List<ReplaceRule> rules;
  try {
    rules = decodeReplaceRules(text);
  } on FormatException {
    return null;
  }
  if (rules.length != 1 || rules.single.pattern.isEmpty) return null;
  return rules.single;
}

/// 匯入預覽裡一條規則和這台的關係（Legado 匯入規則的「新增」「更新」
/// 「已有」）：用編號對，撞號的另看規則本身（[_importItems]）。
enum ReplaceRuleImportState {
  /// 這台沒有這一條：沒有這個編號，或編號撞到這台或檔案裡的另一條規則（會配
  /// 新編號）。
  added('新增'),

  /// 這台有同一條，有任何一欄不一樣（名稱、分組、開關也算，順序不算）：
  /// 匯入會蓋掉這台的。
  updated('更新'),

  /// 這台有同一條，每一欄都一樣（順序不算）。
  unchanged('已有');

  const ReplaceRuleImportState(this.label);

  final String label;
}

class ReplaceRuleImportItem {
  const ReplaceRuleImportItem(this.rule, this.state);

  final ReplaceRule rule;
  final ReplaceRuleImportState state;

  /// 預設只勾新的；這台已有的多半是改過的，不預設蓋掉（同 Legado）。
  bool get selectedByDefault => state == ReplaceRuleImportState.added;
}

class ReplaceRuleImportPreview {
  const ReplaceRuleImportPreview({
    required this.items,
    required this.invalidCount,
  });

  /// 檔案裡每一條能用的規則，照檔案的順序。
  final List<ReplaceRuleImportItem> items;

  /// 空的或正則寫錯的規則（`ReplaceRule.isValid`），不列、不匯入。
  final int invalidCount;
}

/// 解析 [text]、和這台的規則對編號，給匯入預覽用。格式不對時丟出
/// [FormatException]。
Future<ReplaceRuleImportPreview> previewReplaceRuleImport(
  String text,
  ReplaceRuleDao dao,
) async {
  final rules = decodeReplaceRules(text);
  final valid = [
    for (final rule in rules)
      if (rule.isValid()) rule,
  ];
  final local = {for (final rule in await dao.getAll()) rule.id: rule};
  return ReplaceRuleImportPreview(
    items: _importItems(valid, local),
    invalidCount: rules.length - valid.length,
  );
}

/// 檔案自己也可能有兩條用同一個編號（手動合併過的規則檔）：照編號存會後面
/// 蓋掉前面。只有一條用這個編號，別條規則撞號、另外找編號；同一條寫了兩次的
/// 只列一次。用這個編號的依序是：和這台每一欄都一樣的、只差開關的、這台沒有
/// 同一條的（別條這台已經有了，這台占著編號的那條多半是它改過的）、排在前面
/// 的。
///
/// 和這台同號的，舊流水號（1、2、3……）又不是同一條規則時也算撞號，不蓋掉
/// 這台的那條（同同步的做法，ADR 0039、[ReplaceRuleSync.reconcile]）。
///
/// 撞號的先看這台還沒被認走的規則裡有沒有同一條，有就用它的編號（上次匯入時
/// 配的），重匯同一份檔案才不會每次多一條；沒有就清成 0，寫入時配新的。
List<ReplaceRuleImportItem> _importItems(
  List<ReplaceRule> rules,
  Map<int, ReplaceRule> local,
) {
  final identities = Map<ReplaceRule, String>.identity();
  String identityOf(ReplaceRule rule) => identities[rule] ??=
      ReplaceRuleSync.identityOf(ReplaceRuleSync.recordOf(rule));

  final holders = <int, ReplaceRule>{};
  late final known = {for (final mine in local.values) identityOf(mine)};
  for (final claims in [
    _sameContent,
    (ReplaceRule mine, ReplaceRule rule) =>
        identityOf(mine) == identityOf(rule),
    (ReplaceRule mine, ReplaceRule rule) =>
        rule.id >= ReplaceRuleSync.firstTimeId &&
        !known.contains(identityOf(rule)),
  ]) {
    for (final rule in rules) {
      final mine = local[rule.id];
      if (mine == null || holders.containsKey(rule.id)) continue;
      if (claims(mine, rule)) holders[rule.id] = rule;
    }
  }

  final listed = <ReplaceRule>[];
  final displaced = Set<ReplaceRule>.identity();
  final seen = <(int, String)>{};
  for (final rule in rules) {
    final mine = local[rule.id];
    final holder = holders[rule.id] ?? mine;
    final collides =
        holder != null &&
        !identical(holder, rule) &&
        (!identical(holder, mine) || rule.id < ReplaceRuleSync.firstTimeId) &&
        identityOf(holder) != identityOf(rule);
    if (collides) {
      if (!seen.add((rule.id, identityOf(rule)))) continue;
      displaced.add(rule);
    } else if (rule.id > 0) {
      if (!identical(holders[rule.id] ??= rule, rule)) continue;
    }
    listed.add(rule);
  }

  // 沒撞號的先認走自己的編號，撞號的才從剩下的裡找。
  final free = <String, List<ReplaceRule>>{};
  if (displaced.isNotEmpty) {
    for (final mine in local.values) {
      if (holders.containsKey(mine.id)) continue;
      (free[identityOf(mine)] ??= []).add(mine);
    }
  }
  ReplaceRule? rehomed(ReplaceRule rule) {
    final mine = free[identityOf(rule)] ?? [];
    // 認成同一條的只差在開關：有好幾條時挑開關也一樣的。
    final same = mine.indexWhere((mine) => mine.isEnabled == rule.isEnabled);
    final found = mine.isEmpty ? null : mine.removeAt(same < 0 ? 0 : same);
    rule.id = found?.id ?? 0;
    return found;
  }

  return [
    for (final rule in listed)
      ReplaceRuleImportItem(
        rule,
        _stateOf(
          rule,
          displaced.contains(rule) ? rehomed(rule) : local[rule.id],
        ),
      ),
  ];
}

/// [incoming] 和這台同號的 [mine] 是什麼關係。
ReplaceRuleImportState _stateOf(ReplaceRule incoming, ReplaceRule? mine) {
  if (mine == null) return ReplaceRuleImportState.added;
  return _sameContent(mine, incoming)
      ? ReplaceRuleImportState.unchanged
      : ReplaceRuleImportState.updated;
}

/// 寫入勾選的規則：照各自的編號存，已有的蓋掉，沒有編號的配新的；回傳
/// 寫了幾條。
Future<int> importReplaceRules(
  List<ReplaceRule> rules,
  ReplaceRuleDao dao,
) async {
  if (rules.isEmpty) return 0;
  await dao.upsertAll(rules);
  return rules.length;
}

bool _sameContent(ReplaceRule a, ReplaceRule b) {
  Map<String, dynamic> content(ReplaceRule rule) =>
      rule.toJson()..remove('order');
  final left = content(a);
  final right = content(b);
  return left.length == right.length &&
      left.entries.every((entry) => right[entry.key] == entry.value);
}
