import 'dart:convert';

/// RuleDataInterface - 規則上下文數據介面
/// (原 Android model/analyzeRule/RuleDataInterface.kt)
abstract class RuleDataInterface {
  Map<String, String> get variableMap;

  void putVariable(String key, String? value);
  String getVariable(String key);
}

/// 規則變數存成 [variable] 這一欄 JSON 的書卡與章節；沒有變數時是 null。
mixin StoredRuleVariables implements RuleDataInterface {
  String? get variable;
  set variable(String? value);

  @override
  void putVariable(String key, String? value) {
    final map = variableMap;
    if (value == null) {
      map.remove(key);
    } else {
      map[key] = value;
    }
    variable = map.isEmpty ? null : jsonEncode(map);
  }

  @override
  String getVariable(String key) => variableMap[key] ?? '';
}
