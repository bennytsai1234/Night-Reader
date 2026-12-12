/// 替換規則編輯畫面上的欄位（不含試跑用的範例文字）。
typedef ReplaceRuleForm = ({
  String name,
  String group,
  String timeout,
  String pattern,
  String replacement,
  String scope,
  String excludeScope,
  bool isEnabled,
  bool isRegex,
  bool scopeTitle,
  bool scopeContent,
});

/// 編輯畫面收起時還沒存的內容：這次打開 App 期間留著，下次開同一條規則
/// （新增也算一條）時帶回來，存好或改回原樣才清掉。
///
/// 草稿記著它是從哪份內容改出來的（[ReplaceRuleForm] 的原樣）：下次打開時
/// 內容不一樣（規則被改過、選字替換先填了別的字）就不套用。
class ReplaceRuleDrafts {
  ReplaceRuleDrafts._();

  static final ReplaceRuleDrafts instance = ReplaceRuleDrafts._();

  final Map<int, ({ReplaceRuleForm baseline, ReplaceRuleForm values})> _drafts =
      {};

  /// 規則 [id]（新增是 0）的草稿；沒有、或打開時的原樣已經不一樣時是 null。
  ReplaceRuleForm? restore(int id, ReplaceRuleForm baseline) {
    final draft = _drafts[id];
    return draft != null && draft.baseline == baseline ? draft.values : null;
  }

  /// 收起時留下 [current]；和原樣一樣就是沒有可留的，清掉舊的。
  void keep(int id, ReplaceRuleForm baseline, ReplaceRuleForm current) {
    if (current == baseline) {
      _drafts.remove(id);
    } else {
      _drafts[id] = (baseline: baseline, values: current);
    }
  }

  void discard(int id) => _drafts.remove(id);

  void clear() => _drafts.clear();
}
