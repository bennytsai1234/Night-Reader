import 'package:night_reader/core/exception/app_exception.dart';

import 'js_engine.dart';

/// 替換規則的「替換為」寫 `@js:` 時跑的那段 JS（同 Legado
/// `RegexExtensions.replace`）：對到的字放在 `result`，傳回值轉成字串。每個
/// isolate 留一個引擎重複用（處理正文的背景 isolate、選字建規則與規則試跑
/// 各自的 isolate）。建不起 JS 引擎、或 JS 沒有傳回值時丟 [StateError]，這條
/// 規則不套（Legado 拿到 null 時同樣出錯）；執行太久或用掉太多記憶體時丟
/// [RuleJsResourceLimitException]（[JsEngine.evaluate]），引擎下次重建。
String runReplacementJs(String code, String matched) {
  final engine = _engine ??= JsEngine();
  if (!engine.isAvailable) throw StateError('JS 引擎不能用');
  final value = engine.evaluate(code, context: {'result': matched});
  if (value == null) throw StateError('JS 沒有傳回值');
  return '$value';
}

/// 收掉這個 isolate 的引擎（QuickJS 的記憶體在 isolate 結束時不會自己還）。
/// 只跑一次就結束的 isolate（選字建規則、規則試跑）在結束前呼叫。
void disposeReplacementJs() {
  _engine?.dispose();
  _engine = null;
}

JsEngine? _engine;
