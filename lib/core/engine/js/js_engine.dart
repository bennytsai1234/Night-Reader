import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_js/flutter_js.dart';
import 'package:html/dom.dart' as dom;
import 'package:xpath_selector/xpath_selector.dart';
import 'package:night_reader/core/engine/rule_data_fields.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/source/base_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/response_limits.dart';
import 'package:night_reader/core/network/str_response.dart';

import 'extensions/js_blocking_tasks.dart';
import 'js_extensions.dart';
import 'js_response.dart';
import 'legacy_js_syntax.dart';
import 'rule_final_return.dart';
import 'rule_js_budget.dart';

/// JsEngine - JavaScript 執行引擎
/// (原 Android Rhino) JS Engine (modules/rhino)
///
/// 使用 flutter_js 套件在 Dart 中執行 JavaScript。規則 JS 一律同步執行：
/// `java.ajax` 這類要等的呼叫在書源 isolate 停住等結果（[BlockingCall]，
/// ADR 0034），和 Legado 的 Rhino 一樣。
class JsEngine {
  JavascriptRuntime? _runtime;
  bool _isAvailable = false;

  /// QuickJS 有沒有建起來；沒有時 [evaluate] 回傳模擬結果（給測試環境用）。
  bool get isAvailable => _isAvailable;
  JsExtensions? _extensions;
  final dynamic source;

  /// 規則 JS 裡 `java` 代表的 AnalyzeRule。同一次解析的逐項規則共用一個
  /// 引擎（見 `AnalyzeRuleBase.jsEngineOwner`），每次執行前換成當下那一項。
  dynamic get ruleContext => _ruleContext;
  set ruleContext(dynamic value) {
    _ruleContext = value;
    _extensions?.ruleContext = value;
  }

  dynamic _ruleContext;
  String? _loadedSourceJsLibKey;
  static final Map<String, String> _resolvedJsLibCache = <String, String>{};
  bool _isDisposed = false;

  /// 清除 session 級別的靜態快取，在批次校驗結束後呼叫以釋放記憶體。
  static void clearCaches() {
    _resolvedJsLibCache.clear();
  }

  JsEngine({this.source, this._ruleContext}) {
    _start();
  }

  /// QuickJS 的記憶體上限（iOS 的 JavaScriptCore 用系統自己的，沒有上限）。
  /// 圖片解密把整張圖以 JS 陣列交給規則：2026-12-02 在 Linux 量到解一張
  /// 1 MiB 的圖（逐位元組運算或 AES）要 18～20 MiB，約圖的 20 倍。照 issue
  /// 的量級取 256 MiB：8 MiB 的圖解得開（漫畫一張圖多在 2 MiB 內，條漫長圖
  /// 也少見超過 5 MiB），見 `test/core/engine/rule_js_limits_test.dart`。
  static const int defaultMemoryLimit = 256 * 1024 * 1024;

  @visibleForTesting
  static int memoryLimit = defaultMemoryLimit;

  /// 交給規則的值（[_injectContext]）解析時，每個字最多要用掉多少記憶體：
  /// 圖片的數字陣列一個位元組約 3.6 個字、要 20 位元組，約 5.5 倍，取 7。
  /// 超過 [memoryLimit] 除以它的不交給 QuickJS 解析：256 MiB 時約是
  /// 10 MiB 的圖。
  static const int _bytesPerLiteralChar = 7;

  /// 測試換成假的執行環境；null 時用平台的（iOS 是 JavaScriptCore，其他
  /// 平台是 QuickJS）。
  @visibleForTesting
  static JavascriptRuntime Function()? runtimeFactory;

  /// 建起 JS 環境。建不起來時（測試環境沒有函式庫）[evaluate] 回傳模擬結果。
  void _start() {
    try {
      // 不開 JS 引擎自己的 XMLHttpRequest、fetch：它們直接連線，不經書源
      // 的連線設定與區域網路的檢查（ADR 0089）；Legado 的 Rhino 也沒有。
      // 規則用 `java.ajax` 這類發請求。
      _runtime =
          runtimeFactory?.call() ??
          getJavascriptRuntime(xhr: false, memoryLimit: memoryLimit);
      _isAvailable = true;
      _extensions = JsExtensions(
        _runtime!,
        source: source,
        ruleContext: _ruleContext,
      );
      _extensions!.inject();
      final helpers = _runtime!.evaluate(_ruleGlobalsHelpers);
      // 在碰到上限的規則裡建的（規則經 `java.getString` 這類建新的規則）：
      // 上面這幾段沒跑完，第一次用之前重建。
      _broken = helpers.isTimeLimit || JsDeadline.passed;
    } catch (e) {
      // Library not available in some test environments
      AppLog.e('JS Engine init error: $e', error: e);
      _isAvailable = false;
    }
  }

  /// 這個 JS 環境不能再用：規則碰到上限（[RuleJsResourceLimitException]）
  /// 時被中途停下，`finally` 沒跑、全域狀態停在一半，或記憶體用光。沒有規則
  /// 在跑時丟掉（[_discardRuntime]），下次執行前重建乾淨的。
  bool _broken = false;

  void _discardRuntime() {
    _extensions?.dispose();
    _runtime?.dispose();
    _extensions = null;
    _runtime = null;
    _loadedSourceJsLibKey = null;
    _sourceInjected = false;
    _scopedObjectFactoryInstalled = false;
    _contextResponses.clear();
    _broken = false;
  }

  /// 執行規則 JS，傳回最後一個表達式的值。規則丟出、自己沒接住的錯誤以
  /// [RuleJsException] 丟出，和 Legado 一樣照規則失敗處理；碰到時間或記憶體
  /// 的上限（[RuleJsBudget]、[memoryLimit]）時是 [RuleJsResourceLimitException]。
  dynamic evaluate(String jsCode, {Map<String, dynamic>? context}) {
    if (_isDisposed) {
      throw StateError('JsEngine has been disposed');
    }
    if (_activeRules == 0 && (_broken || (_isAvailable && _runtime == null))) {
      _discardRuntime();
      _start();
    }
    if (!_isAvailable) {
      return _mockEvaluate(jsCode, context);
    }

    final normalizedJs = LegacyJsSyntax.normalize(jsCode);
    // 規則 JS 發的請求（含交給網路 isolate 的 `java.ajax` 這類）照這個書源
    // 擋本機與區域網路（ADR 0089）。
    final owner = source;
    if (owner is BaseSource) {
      return SourceNetPolicy.run(
        SourceNetPolicy.forSourceUrl(owner.getKey()),
        () => _evaluate(normalizedJs, jsCode, context),
      );
    }
    return _evaluate(normalizedJs, jsCode, context);
  }

  dynamic _evaluate(
    String normalizedJs,
    String jsCode,
    Map<String, dynamic>? context,
  ) {
    final budget = RuleJsBudget.enter();
    _activeRules++;
    try {
      // 同 Legado 的 RhinoContext.checkRecursive：規則 JS 呼叫 `java.getString`
      // 這類又跑回規則 JS 時算一層，第 10 層直接失敗。每一層都疊在 Dart 與
      // QuickJS 的原生堆疊上，不擋的話會撞穿整個程序的堆疊。
      if (_activeRules >= _maxRuleDepth) {
        throw RuleJsException('規則 JS 巢狀呼叫太深');
      }
      budget.check();
      _injectContext(context);
      _ensureSourceJsLibLoaded();
      final result = _evaluateRuleScript(normalizedJs, budget);
      // 被 JavaScriptCore 的時限停下：和 QuickJS 跑過頭一樣算執行太久。
      // 時限可能比 [JsDeadline] 早幾毫秒到，不看 [JsDeadline.passed]。
      if (result.isTimeLimit) budget.exceed(RuleJsLimit.time);
      // 規則自己接住了上限的錯誤（巢狀的規則、要等的呼叫丟的）也算。
      if (_outOfMemory(result)) budget.exceed(RuleJsLimit.memory);
      budget.check();
      if (result.isError) {
        throw RuleJsException(result.stringResult, code: jsCode);
      }
      return _decodeContextValue(_runtime!.dartValueOf(result));
    } on RuleJsResourceLimitException {
      _broken = true;
      rethrow;
    } on RuleJsStageTimeoutException {
      // 等網站等過了這一段工作的時間（[RuleJsBudget.waitTimedOut]），規則
      // 同樣被中途停下。
      _broken = true;
      rethrow;
    } finally {
      budget.exit();
      if (--_activeRules == 0) {
        _contextResponses.clear();
        if (_broken) _discardRuntime();
      }
    }
  }

  /// QuickJS 的記憶體用到 [memoryLimit]，規則沒接住。
  static bool _outOfMemory(JsEvalResult result) =>
      result.isError && result.stringResult.contains('out of memory');

  /// 網址 JS 跑完時 `java.url`、`java.headerMap` 的值（`AnalyzeUrl.applyJs`）；
  /// 不在網址裡跑時是 null。
  Object? urlState() {
    if (!_isAvailable || _isDisposed || _runtime == null) return null;
    final result = _runtime!.evaluate('__lrUrlStateJson()');
    return result.isError ? null : jsonDecode(result.stringResult);
  }

  /// 正在跑的規則數。規則 JS 裡呼叫 `java.getString` 這類會再跑別的規則；
  /// 交給 JS 的 Jsoup 元素只在沒有規則在跑時才清掉，外層規則手上的元素
  /// 不會在巢狀執行時失效。
  int _activeRules = 0;

  /// 規則 JS 最多同時幾層，同 Legado 的 RhinoContext.checkRecursive：第 10
  /// 層失敗，畫面照規則出錯處理。
  static const int _maxRuleDepth = 10;

  String? _extractSourceJsLib() {
    if (source is! BaseSource) {
      return null;
    }
    final jsLib = (source as BaseSource).jsLib?.trim();
    if (jsLib == null || jsLib.isEmpty) {
      return null;
    }
    return jsLib;
  }

  void _ensureSourceJsLibLoaded() {
    final jsLib = _extractSourceJsLib();
    if (jsLib == null || jsLib == _loadedSourceJsLibKey) {
      return;
    }
    final resolved = _resolveSourceJsLib(jsLib);
    if (resolved.trim().isEmpty) {
      return;
    }
    final result = _runtime!.evaluate(resolved);
    // 被 JavaScriptCore 的時限停下（時限到了、或上一次的還沒清掉）。
    if (result.isTimeLimit) RuleJsBudget.exceedCurrent(RuleJsLimit.time);
    if (result.isError) {
      AppLog.e('JsEngine source jsLib load error: ${result.stringResult}');
      return;
    }
    _loadedSourceJsLibKey = jsLib;
  }

  /// 書源的 jsLib：一段 JS，或 `{名稱: 網址}`；同 Legado `SharedJsScope`，
  /// 物件裡不是網址的值略過（不當成手機上的檔讀）。網址抓不到時丟出
  /// [RuleJsException]，這條規則失敗、下次執行再試：照跑的話，規則會停在
  /// 叫不到的函式上，錯誤看不出是程式庫沒抓到。
  String _resolveSourceJsLib(String jsLib) {
    final cached = _resolvedJsLibCache[jsLib];
    if (cached != null) {
      return cached;
    }
    final libMap = _decodeJsLibMap(jsLib);
    if (libMap == null) {
      return jsLib;
    }

    final buffers = <String>[];
    for (final value in libMap.values) {
      final resolved = _resolveJsLibFragment(value);
      if (resolved.trim().isNotEmpty) {
        buffers.add(resolved);
      }
    }
    final merged = buffers.join('\n');
    if (merged.isNotEmpty) {
      _resolvedJsLibCache[jsLib] = merged;
    }
    return merged;
  }

  Map<String, String>? _decodeJsLibMap(String jsLib) {
    final trimmed = jsLib.trim();
    if (!trimmed.startsWith('{') || !trimmed.endsWith('}')) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map) {
        return null;
      }
      return decoded.map(
        (key, value) => MapEntry(key.toString(), value?.toString() ?? ''),
      );
    } catch (_) {
      return null;
    }
  }

  String _resolveJsLibFragment(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return '';
    }
    final cached = _resolvedJsLibCache[trimmed];
    if (cached != null) {
      return cached;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      try {
        final content = BlockingCall.run(
          jsLibText(trimmed, limit: ResponseLimits.text),
        ) as String;
        _resolvedJsLibCache[trimmed] = content;
        return content;
      } catch (e) {
        if (BlockingCall.mustPropagate(e)) rethrow;
        AppLog.e('JsEngine source jsLib fetch error ($trimmed): $e');
        throw RuleJsException('書源程式庫（jsLib）下載失敗：$trimmed');
      }
    }
    return '';
  }

  /// 規則執行時新掛上全域的名稱（沒宣告就賦值的變數，例如 `seen = result`），
  /// 在規則結束後刪掉，下一次執行（下一章、下一筆結果）看不到；Legado 每次
  /// 執行都是新的作用域。規則的 JS 可能經 `java.getString` 再執行一段規則，
  /// 所以只在最外層記下與清除。脈絡、書源 jsLib 都在進入規則前寫好，不受影響。
  static const String _ruleGlobalsHelpers = '''
globalThis.__lrRuleDepth = 0;
globalThis.__lrEnterRule = function () {
  if (__lrRuleDepth++ === 0) globalThis.__lrGlobalsBefore = Object.keys(globalThis);
};
globalThis.__lrExitRule = function () {
  if (__lrRuleDepth === 0 || --__lrRuleDepth > 0) return;
  var keep = new Set(globalThis.__lrGlobalsBefore);
  Object.keys(globalThis).forEach(function (name) {
    if (!keep.has(name)) delete globalThis[name];
  });
};
globalThis.__lrRunRule = function (run) {
  __lrEnterRule();
  try { return run(); } finally { __lrExitRule(); }
};
globalThis.__lrStartedRule = -1;
''';

  /// 這個引擎下一次執行規則的編號，見 [_evaluateRuleScript]。
  int _nextRuleRun = 0;

  /// Legado 交給規則 JS 的變數（`AnalyzeRule.evalJS` 與網址 JS 的 bindings）。
  static const List<String> _ruleBindingNames = [
    'java',
    'cookie',
    'cache',
    'source',
    'book',
    'result',
    'baseUrl',
    'chapter',
    'title',
    'src',
    'nextChapterUrl',
    'rssArticle',
    'key',
    'page',
    'speakText',
    'speakSpeed',
  ];

  /// 包住規則的函式開頭先用同樣的名稱宣告區域變數、放進現在的值。Legado
  /// 的 bindings 和規則頂層的 `var` 在同一個作用域：`var src` 只是重新宣告，
  /// 值還是正文；`var result = result.trim()` 右邊讀到的是網頁。直接 eval 在
  /// 函式裡跑，`var` 會另開一個新的區域變數（一開始是 undefined）蓋掉外面
  /// 的值；先宣告好，eval 裡的 `var` 就只是重新宣告同一個變數。
  static final String _ruleBindingLocals =
      'var ${_ruleBindingNames.map((n) => '$n = globalThis.$n').join(', ')};';

  /// 規則 JS 包在函式裡用直接 eval 執行：規則裡 `var` 宣告的變數留在這次
  /// 執行，不會掛到全域讓下一次（下一章、下一筆結果）看到，與 Legado 每次
  /// 執行一個新作用域相同。沒宣告就賦值的變數由 `__lrRunRule` 在結束後清掉
  /// （見 [_ruleGlobalsHelpers]）。Legado 給的變數見 [_ruleBindingLocals]。
  JsEvalResult _evaluateRuleScript(String jsCode, RuleJsBudget budget) {
    // eval 先讀完整段、語法沒問題才開始執行，所以開頭這句跑到了就表示規則
    // 已經開始執行。`void 0` 讓結尾只有宣告的規則照樣得到 undefined。
    final run = _nextRuleRun++;
    final marked = jsonEncode('__lrStartedRule=$run;void 0;$jsCode');
    final wrapped =
        '__lrRunRule(function() { $_ruleBindingLocals '
        'return typeof __lrNormalizeRuleResult === "function" '
        '? __lrNormalizeRuleResult(eval($marked)) '
        ': eval($marked); })';
    final result = _runtime!.evaluate(wrapped);
    // 某些 legacy rule 在 eval(...) 路徑會被 QuickJS 誤判語法，
    // 改走 IIFE + final-return 注入，既保留最後表達式結果，也讓 normalize
    // 邏輯繼續生效。只在還沒開始執行時改走：執行到一半出錯（包括
    // `JSON.parse` 這類執行時才發生的 SyntaxError）再跑一次，請求與
    // `java.put` 這類動作會做兩次。執行中巢狀跑的規則編號比這次大，外層
    // 要先開始才跑得到，所以用「大於等於」判斷。碰到時間或記憶體上限的
    // 不改走：再跑一次一樣碰到，`__lrStartedRule` 也不能再問這個 runtime。
    if (!result.isError ||
        result.isTimeLimit ||
        budget.exceeded != null ||
        JsDeadline.passed ||
        _outOfMemory(result) ||
        _ruleStarted(run)) {
      return result;
    }
    final fallbackBody = RuleFinalReturn.inject(jsCode);
    final fallbackWrapped =
        '__lrRunRule(function() { return typeof __lrNormalizeRuleResult === "function" '
        '? __lrNormalizeRuleResult((function() {\n$_ruleBindingLocals\n{\n$fallbackBody\n}\n})()) '
        ': (function() {\n$_ruleBindingLocals\n{\n$fallbackBody\n}\n})(); })';
    return _runtime!.evaluate(fallbackWrapped);
  }

  bool _ruleStarted(int run) =>
      _runtime!.evaluate('__lrStartedRule >= $run').stringResult == 'true';

  /// 這個引擎的 JS 全域已經有 `source`。引擎只服務一個書源（[source]），
  /// 注入一次之後呼叫端可以省略，見 `AnalyzeRuleScript`。
  bool get sourceInjected => _sourceInjected;
  bool _sourceInjected = false;

  static const String _srcFromResult = 'var src = result;';

  /// 每次執行前把脈絡寫進 JS 全域。全部合成一段腳本一次執行：逐項分開執行
  /// 時，每次都要多付十幾次跨 FFI 的解析與執行。
  void _injectContext(Map<String, dynamic>? context) {
    if (context == null) return;
    // 先把 java、cookie、cache、source 重設回原本的物件：上一條規則把它們
    // 拿去存別的值時，這一條照樣拿到 Legado 給的物件。
    final statements = <String>[
      'if (typeof __lrRestoreBindings === "function") __lrRestoreBindings();',
    ];
    // 只剩這一條規則在跑（不是巢狀執行）：上一條規則交給 JS 的 Jsoup 元素
    // 不會再用，清掉。
    final jsoup = _extensions?.jsoup;
    if (_activeRules == 1 && jsoup != null && !jsoup.isEmpty) {
      jsoup.clear();
      statements.add('__lrJsoupForget();');
    }
    _contextBaseUrl = context['baseUrl']?.toString();
    // 先估：太大的值（整張圖的位元組）在編成字面值之前就擋下，不先在 Dart
    // 這邊組出幾百 MB 的字串。
    if (memoryLimit > 0) {
      final maxLiteral = memoryLimit ~/ _bytesPerLiteralChar;
      var estimate = 0;
      for (final value in context.values) {
        estimate += _literalEstimate(value, maxLiteral - estimate);
        if (estimate > maxLiteral) {
          RuleJsBudget.exceedCurrent(RuleJsLimit.memory);
        }
      }
    }
    Object? writtenResult;
    context.forEach((key, value) {
      switch (key) {
        case 'java':
        case 'cookie':
        case 'cache':
          return;
        case 'source':
          final jsLiteral = _encodeContextValue(value);
          _ensureScopedObjectFactory();
          statements.add(
            'var __lrSourceSeed = $jsLiteral; '
            'if (typeof source === "object" && source !== null) { '
            'Object.assign(source, __lrSourceSeed); '
            '} else { var source = __lrSourceSeed; } '
            '__lrBeanMethods(source, __lrSourceSeed, {}, []);',
          );
          _sourceInjected = true;
          return;
        case 'book':
        case 'chapter':
          final jsLiteral = _encodeScopedObject(key, value);
          statements.add('var $key = $jsLiteral;');
          return;
        case '__lrUrl':
          statements.add('__lrUseUrl(${_encodeJsonContextValue(value)});');
          return;
        case 'src' when value is String && value == writtenResult:
          // 整頁直接交給規則 JS 時，`src` 和 `result` 是同一份字，不再編碼、
          // 解析第二次。
          statements.add(_srcFromResult);
          return;
        default:
          final jsLiteral = _encodeContextValue(value);
          statements.add('var $key = $jsLiteral;');
          if (key == 'result') writtenResult = value;
      }
    });
    if (statements.isEmpty) return;
    final script = statements.join('\n');
    // 交給規則的值寫成 JS 字面值給 QuickJS 解析（圖片解密的整張圖是一個
    // 數字陣列）。解析到一半用光記憶體時 QuickJS 有時直接讓整個程序當掉，
    // 所以太大的先在這裡擋下，不交給它。
    if (memoryLimit > 0 &&
        script.length > memoryLimit ~/ _bytesPerLiteralChar) {
      RuleJsBudget.exceedCurrent(RuleJsLimit.memory);
    }
    final batch = _runtime!.evaluate(script);
    // 被 JavaScriptCore 的時限停下，後面不必再逐句寫一次。
    if (batch.isTimeLimit) RuleJsBudget.exceedCurrent(RuleJsLimit.time);
    if (!batch.isError) return;
    // 用光記憶體的 runtime 不再碰（逐句再寫一次就是再解析一次）。很大的
    // 一段失敗也一樣：解析時用光記憶體，QuickJS 有時回報成語法錯誤。
    if (_outOfMemory(batch) ||
        (memoryLimit > 0 &&
            script.length > memoryLimit ~/ (_bytesPerLiteralChar * 4))) {
      RuleJsBudget.exceedCurrent(RuleJsLimit.memory);
    }
    // 合成的腳本中途出錯時，後面的變數會停在上一次執行的值；共用引擎時
    // 那是上一章的。逐句再寫一次，壞掉的那句不影響其他。
    AppLog.w('JS 脈絡注入失敗，改逐項寫入：${batch.stringResult}');
    for (final statement in statements) {
      // 逐句寫時 `result` 那句可能就是壞掉的，`src` 照原文寫。
      _runtime!.evaluate(
        statement == _srcFromResult
            ? 'var src = ${_encodeContextValue(context['src'])};'
            : statement,
      );
    }
  }

  /// [value] 編成 JS 字面值（[_encodeContextValue]）大約幾個字。只為了擋
  /// 太大的值：超過 [budget] 就不再往下數，傳回已經數到的。
  static int _literalEstimate(Object? value, int budget) {
    switch (value) {
      case String():
        return value.length + 2;
      // 一個位元組最多是「255,」四個字。
      case List<int>():
        return value.length * 4 + 2;
      case StrResponse():
        return value.body.length + 256;
      case Iterable():
        var sum = 2;
        for (final item in value) {
          sum += _literalEstimate(item, budget - sum) + 1;
          if (sum > budget) break;
        }
        return sum;
      case Map():
        var sum = 2;
        for (final MapEntry(:key, :value) in value.entries) {
          sum += _literalEstimate(key, budget - sum) + 1;
          sum += _literalEstimate(value, budget - sum) + 1;
          if (sum > budget) break;
        }
        return sum;
      default:
        return 16;
    }
  }

  String _encodeContextValue(dynamic value) {
    if (value == null) {
      return 'null';
    }
    if (value is dom.Element || value is dom.Document) {
      return _encodeElement(value as dom.Node);
    }
    if (value is XPathNode) {
      final node = value.node;
      if (node is dom.Element || node is dom.Document) {
        return _encodeElement(node);
      }
      return jsonEncode(value.text ?? '');
    }
    if (value is StrResponse) {
      final id = _nextResponseId++;
      _contextResponses[id] = value;
      final data = {...responseToJs(value), _responseIdKey: id};
      return 'buildHttpResponse(${jsonEncode(data)})';
    }
    if (value is Iterable) {
      final nodes = _elementNodes(value);
      if (nodes != null) return _encodeElements(nodes);
      // Legado 交的 result 是什麼就是什麼：上一段規則 JS 交回的陣列還是
      // JS 陣列；Dart 這邊取到的清單（CSS、JSON 規則的結果）是 Java 的 List，
      // 轉成文字是 `[a, b]`。見 __lrJavaList。
      final encodedItems = value.map(_encodeContextValue).join(',');
      final jsArray = value is _JsArray ? ', true' : '';
      return '__lrJavaList([$encodedItems]$jsArray)';
    }
    try {
      return jsonEncode(value);
    } on JsonUnsupportedObjectError {
      // 裡面包著要換成 JS 物件的值（例如上一條規則傳回的 `{reply: 回應}`），
      // 和 [_decodeContextValue] 一樣逐項處理。
      if (value is Map) {
        final entries = value.entries.map(
          (e) =>
              '${jsonEncode(e.key.toString())}:'
              '${_encodeContextValue(e.value)}',
        );
        return '({${entries.join(',')}})';
      }
      // 轉成文字，規則 JS 拿到的就不是它要的物件（`result.body()` 這類
      // 呼叫會失敗）；新的型別要像上面一樣給它對應的 JS 物件。
      assert(false, '交給規則 JS 的 ${value.runtimeType} 沒有對應的 JS 物件');
      return jsonEncode(value.toString());
    }
  }

  /// 這次規則執行交給 JS 的回應。規則原樣傳回時換回同一個，保留跳轉紀錄
  /// 這些 JS 看不到的資料；最外層的規則結束時清掉。
  final _contextResponses = <int, StrResponse>{};
  int _nextResponseId = 0;
  static const _responseIdKey = '__lrResponseId';

  String _encodeJsonContextValue(dynamic value) {
    try {
      return jsonEncode(value);
    } catch (_) {
      return jsonEncode(value.toString());
    }
  }

  /// `book`、`chapter` 的包裝：欄位寫入時通知 Dart，另附 `getVariable` 等
  /// 方法。建構函式每個引擎只定義一次，之後每次執行只傳資料；整段建構程式
  /// 每次重新送進引擎解析，逐章執行時佔了大半時間。
  static const String _scopedObjectFactory = '''
// Legado 的欄位名與夜讀不同的，兩個名字都能讀寫。
var __lrFieldAliases = {
  book: { durChapterIndex: 'chapterIndex', durChapterPos: 'charOffset' }
};
// Legado AppPattern.authorRegex：作者欄常帶的「作者：」「著」這類字樣。
var __lrAuthorNoise = /^\\s*作\\s*者[:：\\s]+|\\s+著/g;
// Legado 裡是 Boolean、夜讀存成 0／1 的欄位：getter 照 Java 傳回布林。
var __lrBooleanFields = ['canUpdate', 'enabled', 'enabledExplore', 'enabledCookieJar'];
// Java 物件的 getXxx()／setXxx()（Kotlin 的 isXxx 是 isXxx()／setXxx()），
// 書源照 Legado 寫 source.getConcurrentRate()、book.setName(...)。setter 只給
// 夜讀會寫回的欄位（[writable]，Dart 的 bookRuleFields、chapterRuleFields），
// 其他欄位寫了也不會留下，不給 setter。已經有同名方法的不蓋（例如
// source.getVariable 是讀書源變數）。
var __lrBeanMethods = function(obj, seed, aliases, writable) {
  if (obj == null || seed == null || typeof seed !== 'object') return;
  var names = Object.keys(seed);
  Object.keys(aliases).forEach(function(alias) {
    var target = aliases[alias];
    if (alias in obj || !(target in obj)) return;
    Object.defineProperty(obj, alias, {
      configurable: true,
      get: function() { return obj[target]; },
      set: function(value) { obj[target] = value; }
    });
    names.push(alias);
  });
  names.forEach(function(prop) {
    var flag = /^is([A-Z].*)\$/.exec(prop);
    var cap = flag ? flag[1] : prop.charAt(0).toUpperCase() + prop.slice(1);
    if (!flag && typeof obj['get' + cap] === 'undefined') {
      obj['get' + cap] = __lrBooleanFields.indexOf(prop) >= 0
        ? function() { var v = obj[prop]; return v == null ? null : !!v; }
        : function() { return obj[prop]; };
    }
    var field = aliases[prop] || prop;
    if (writable.indexOf(field) >= 0 && typeof obj['set' + cap] === 'undefined') {
      obj['set' + cap] = function(value) { obj[prop] = value; return null; };
    }
  });
};
var __lrScopedObject = function(scope, seed) {
  if (seed == null || typeof seed !== 'object') {
    return seed;
  }
  var obj = {};
  var field = function(prop, getter) {
    Object.defineProperty(obj, prop, {
      enumerable: true,
      configurable: true,
      get: getter,
      set: function(value) {
        values[prop] = value;
        sendMessage('scopedObjectSetField', JSON.stringify([scope, prop, value]));
      }
    });
  };
  var values = {};
  Object.keys(seed).forEach(function(prop) {
    values[prop] = seed[prop];
    // Kotlin 的 isVip、isVolume 在 Java 是方法 isVip()、屬性 vip，書源照
    // Legado 寫 chapter.isVip()；Legado 裡 chapter.isVip 是方法（永遠為真）。
    var flag = /^is([A-Z])(.*)\$/.exec(prop);
    if (flag) {
      field(prop, function() {
        return function() { return !!values[prop]; };
      });
      var bean = flag[1].toLowerCase() + flag[2];
      if (!(bean in seed)) {
        Object.defineProperty(obj, bean, {
          configurable: true,
          get: function() { return !!values[prop]; },
          set: function(value) { obj[prop] = value; }
        });
      }
    } else {
      field(prop, function() { return values[prop]; });
    }
  });
  // Kotlin 的 variable 欄位 getVariable() 和 RuleDataInterface 的
  // getVariable(key) 是兩個多載：不帶參數時是整份變數 JSON。
  obj.getVariable = function(key) {
    if (arguments.length === 0) return values.variable;
    var value = sendMessage(
      'scopedObjectGetVariable',
      JSON.stringify([scope, key])
    );
    return value == null ? '' : value;
  };
  obj.putVariable = function(key, value) {
    sendMessage(
      'scopedObjectPutVariable',
      JSON.stringify([scope, key, value])
    );
    return null;
  };
  // BaseBook：自訂變數是 key 為 custom 的變數。
  obj.putCustomVariable = function(value) {
    return obj.putVariable('custom', value);
  };
  obj.getCustomVariable = function() { return obj.getVariable('custom'); };
  if (scope === "book") {
    obj.getRealAuthor = function() {
      return String(obj.author || '').replace(__lrAuthorNoise, '');
    };
    obj.getDisplayCover = function() {
      return obj.customCoverUrl ? obj.customCoverUrl : obj.coverUrl;
    };
    obj.getDisplayIntro = function() {
      return obj.customIntro ? obj.customIntro : obj.intro;
    };
    // BaseBook.getKindList：字數（不是空白時）加上分類，傳回 Java List。
    obj.getKindList = function() {
      var kinds = [];
      if (obj.wordCount && String(obj.wordCount).trim()) {
        kinds.push(String(obj.wordCount));
      }
      String(obj.kind || '').split(/[,\\n]/).forEach(function(kind) {
        if (kind.trim()) kinds.push(kind.trim());
      });
      return new Packages.java.util.ArrayList(kinds);
    };
    obj.getUnreadChapterNum = function() {
      return Math.max((obj.totalChapterNum || 0) - (obj.chapterIndex || 0) - 1, 0);
    };
    obj.setReverseToc = function(value) {
      sendMessage(
        'scopedObjectSetField',
        JSON.stringify([scope, 'reverseToc', !!value])
      );
      return null;
    };
    obj.getReverseToc = function() {
      return !!sendMessage(
        'scopedObjectGetField',
        JSON.stringify([scope, 'reverseToc'])
      );
    };
    obj.setUseReplaceRule = function(value) {
      sendMessage(
        'scopedObjectSetField',
        JSON.stringify([scope, 'useReplaceRule', !!value])
      );
      return null;
    };
    obj.getUseReplaceRule = function() {
      return !!sendMessage(
        'scopedObjectGetField',
        JSON.stringify([scope, 'useReplaceRule'])
      );
    };
  }
  __lrBeanMethods(obj, seed, __lrFieldAliases[scope] || {}, __lrWritableFields[scope] || []);
  return obj;
};
''';

  bool _scopedObjectFactoryInstalled = false;

  void _ensureScopedObjectFactory() {
    if (_scopedObjectFactoryInstalled) return;
    // 規則寫了會留下的欄位（setter 只給這些）。
    _runtime!.evaluate(
      'var __lrWritableFields = ${jsonEncode({'book': bookRuleFields.keys.toList(), 'chapter': chapterRuleFields.keys.toList()})};',
    );
    _runtime!.evaluate(_scopedObjectFactory);
    _scopedObjectFactoryInstalled = true;
  }

  String _encodeScopedObject(String scopeName, dynamic value) {
    _ensureScopedObjectFactory();
    final payload = _encodeJsonContextValue(value);
    return '__lrScopedObject(${jsonEncode(scopeName)}, $payload)';
  }

  /// 這次執行的頁面網址，交給 JS 的元素用它算 `abs:` 屬性。
  String? _contextBaseUrl;

  /// 元素交給 JS 時是真的 Jsoup 元素（`JsoupBridge`），和 `java.getElements`
  /// 拿到的一樣。元素已經有自己網址的（`java.setContent` 交來的文件）
  /// 照它，沒有時才用這次執行的頁面網址。
  String _encodeElement(dom.Node element) {
    final jsoup = _extensions!.jsoup;
    if (jsoup.baseUriOf(element).isEmpty) {
      jsoup.setBaseUri(element, _contextBaseUrl);
    }
    return '__lrJsoupDecode(${jsonEncode(jsoup.toJs(element))})';
  }

  /// 元素清單（例如列表規則選到的元素）交給 JS 時是 Jsoup 的 `Elements`，
  /// 和 Legado 一樣能 `select`、`attr`、`text`，也能 `sort`、`[i]`。
  String _encodeElements(List<dom.Node> nodes) {
    final jsoup = _extensions!.jsoup;
    for (final node in nodes) {
      if (jsoup.baseUriOf(node).isEmpty) {
        jsoup.setBaseUri(node, _contextBaseUrl);
      }
    }
    return '__lrJsoupDecode(${jsonEncode(jsoup.toJs(nodes))})';
  }

  /// [values] 是元素清單時傳回它們的節點，否則傳回 null。CSS 選取的結果
  /// 是 `List<Element>`，空的也當元素清單（同 [JsoupBridge.toJs]）；其他
  /// 清單（XPath 的結果）要有內容且全是元素，空的 JSON 清單照一般陣列。
  static List<dom.Node>? _elementNodes(Iterable<dynamic> values) {
    if (values is Iterable<dom.Node>) return values.toList();
    if (values.isEmpty) return null;
    final nodes = <dom.Node>[];
    for (final value in values) {
      final node = value is XPathNode ? value.node : value;
      if (node is! dom.Element && node is! dom.Document) return null;
      nodes.add(node as dom.Node);
    }
    return nodes;
  }

  dynamic _decodeContextValue(dynamic value) {
    if (value is List) {
      return _JsArray(value.map(_decodeContextValue).toList());
    }
    if (value is Map) {
      final response = value['__lrResponse'];
      if (response is Map) {
        final id = (response[_responseIdKey] as num?)?.toInt();
        return _contextResponses[id] ?? responseFromJs(response);
      }
      final elementId = value['__lrElementId'];
      if (elementId is num) {
        final node = _extensions?.jsoup.node(elementId.toInt());
        // Jsoup 的 Document 也是元素；後面的規則解析拿 <html> 接著選。
        if (node is dom.Document) return node.documentElement ?? value;
        return node ?? value;
      }
      final decoded = <dynamic, dynamic>{};
      value.forEach((key, entry) {
        decoded[key] = _decodeContextValue(entry);
      });
      return decoded;
    }
    // QuickJS 的數字超過 32 位元整數就以浮點數交出（Lofter 的貼文編號
    // 11702988684），Dart 端印成 `11702988684.0`，拿去組網址就錯了。JS 的
    // 數字沒有整數與浮點之分，Legado 的 Rhino 交回的資料物件也原樣留著
    // Long，所以整數值一律還原成整數；超過 2^53 的本來就不精確，維持原樣。
    if (value is double &&
        value.isFinite &&
        value == value.truncateToDouble() &&
        value.abs() <= _maxSafeInteger) {
      return value.toInt();
    }
    return value;
  }

  static const double _maxSafeInteger = 9007199254740991;

  dynamic _mockEvaluate(String jsCode, Map<String, dynamic>? context) {
    final trimmedJs = jsCode.trim();
    if (trimmedJs == 'key') return context?['key'] ?? 'key';
    if (trimmedJs == 'page') return context?['page'] ?? 'page';
    if (trimmedJs == 'result') return context?['result'] ?? 'result';
    if (trimmedJs == 'baseUrl') return context?['baseUrl'] ?? 'baseUrl';

    if (jsCode.contains("'https://api.example.com/book/' + result")) {
      return 'https://api.example.com/book/${context?['result']}';
    }
    return 'JS_ERROR: Library not available';
  }

  /// Dispose the JS runtime
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    _extensions?.dispose();
    _runtime?.dispose();
    _extensions = null;
    _runtime = null;
    _isAvailable = false;
  }
}

/// 規則 JS 交回的陣列。再交給下一段規則 JS 時還是 JS 陣列（同 Legado），
/// 不當成 Java 的 List，見 [JsEngine._encodeContextValue]。
class _JsArray extends ListBase<dynamic> {
  _JsArray(this._items);

  final List<dynamic> _items;

  @override
  int get length => _items.length;

  @override
  set length(int value) => _items.length = value;

  @override
  dynamic operator [](int index) => _items[index];

  @override
  void operator []=(int index, dynamic value) => _items[index] = value;
}
