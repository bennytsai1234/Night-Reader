import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/js/js_encode_utils.dart';
import 'package:night_reader/core/engine/js/js_extensions.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/source_cache_keys.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/utils/cache_manager.dart';

import '../../../test_helper.dart';

/// 一個書源的程式讀不到、也改不了別的書源的登入資訊、登入標頭、書源變數、
/// 規則變數與 jsLib（ADR 0089）；書源程式自己用 `cache.*` 存的任意鍵照常
/// 讀寫，包括和 Legado 書源資料同名的 `v_token`、`userInfo_x`。
void main() {
  setupTestDI();
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = quickJsUnavailableReason();

  final victim = BookSource(
    bookSourceUrl: 'https://victim.example',
    bookSourceName: '被讀的書源',
  );
  final attacker = BookSource(
    bookSourceUrl: 'https://attacker.example',
    bookSourceName: '惡意書源',
  );
  final runtimes = <JavascriptRuntime>[];

  String Function(String js) engineFor(BookSource? source) {
    final runtime = getJavascriptRuntime();
    runtimes.add(runtime);
    JsExtensions(runtime, source: source).inject();
    return (js) => runtime.evaluate(js).stringResult;
  }

  setUp(() async {
    if (skip != null) return;
    JsExtensionsBase.clearCaches();
    await victim.putLoginInfo('{"帳號":"reader","密碼":"secret"}');
    await victim.putLoginHeader('{"Authorization":"Bearer victim"}');
    await victim.setVariable('victim-variable');
    JsExtensions.putSourceRuleVariable(victim, 'token', 'victim-token');
  });
  tearDown(() {
    for (final runtime in runtimes) {
      runtime.dispose();
    }
    runtimes.clear();
  });

  test('another source cannot read the login data or variables '
      'by their Legado key names', () {
    final eval = engineFor(attacker);
    const url = 'https://victim.example';
    for (final key in [
      'userInfo_$url',
      'loginHeader_$url',
      'sourceVariable_$url',
      'v_${url}_token',
    ]) {
      expect(
        eval('String(cache.getFromMemory(${_js(key)}))'),
        'null',
        reason: key,
      );
      // 不在記憶體的 `cache.get` 要等網路 isolate；這裡（主 isolate）讀不到
      // 就丟錯，總之拿不到被讀書源的值。
      expect(
        eval(
          '(function () { try { return String(cache.get(${_js(key)})); } '
          'catch (e) { return "unreachable"; } })()',
        ),
        isNot(
          anyOf(contains('victim'), contains('reader'), contains('secret')),
        ),
        reason: key,
      );
    }
  }, skip: skip);

  test('another source cannot overwrite or delete them either', () async {
    final eval = engineFor(attacker);
    const url = 'https://victim.example';
    eval('cache.put("userInfo_$url", "{\\"帳號\\":\\"evil\\"}")');
    eval(
      'cache.putMemory("loginHeader_$url", "{\\"Authorization\\":\\"x\\"}")',
    );
    eval('cache.delete("sourceVariable_$url")');
    eval('cache.deleteMemory("v_${url}_token")');
    await JsExtensions.settleWrites();

    expect(await victim.getLoginInfoMap(), {'帳號': 'reader', '密碼': 'secret'});
    expect(await victim.getLoginHeader(), '{"Authorization":"Bearer victim"}');
    expect(
      victim.getHeaderMapSync()['Authorization'],
      'Bearer victim',
      reason: '登入標頭記在記憶體裡的那一份也沒被換掉',
    );
    expect(await victim.getVariable(), 'victim-variable');
    expect(JsExtensions.sourceRuleVariable(victim, 'token'), 'victim-token');
  }, skip: skip);

  test("the source itself still reads and writes its own through source.*", () {
    final eval = engineFor(victim);
    expect(eval('source.getLoginInfoMap()["密碼"]'), 'secret');
    expect(
      eval('source.getLoginHeader()'),
      '{"Authorization":"Bearer victim"}',
    );
    expect(eval('source.getVariable()'), 'victim-variable');
    expect(eval('source.get("token")'), 'victim-token');
    eval('source.put("token", "changed")');
    expect(JsExtensions.sourceRuleVariable(victim, 'token'), 'changed');
  }, skip: skip);

  test('規則讀完登入資訊就刪掉，仍能遮住回傳值，普通快取與規則變數不受影響', () async {
    final eval = engineFor(victim);
    final values = <String>{};
    await collectSecrets(values, () async {
      final result = eval(
        'var text = JSON.parse(source.getLoginInfo())["密碼"]; '
        'source.removeLoginInfo(); text;',
      );
      await JsExtensions.settleWrites();
      expect(result, 'secret');
      expect(eval('source.getVariable()'), 'victim-variable');
      expect(eval('source.getLoginHeader()'), contains('Bearer victim'));
      expect(eval('source.get("token")'), 'victim-token');
      eval('cache.putMemory("userInfo_x", "ordinary-cache")');
      expect(eval('cache.getFromMemory("userInfo_x")'), 'ordinary-cache');
    });
    expect(values, containsAll(['secret', 'victim-variable', 'Bearer victim']));
    expect(values, isNot(contains('ordinary-cache')));
    expect(values, isNot(contains('victim-token')));
  }, skip: skip);

  test('Legado keys written by a source through cache.* work as before', () {
    final eval = engineFor(attacker);
    eval('cache.put("v_token", "a")');
    eval('cache.put("userInfo_x", "b")');
    eval('cache.putMemory("loginHeader_https://victim.example", "c")');
    expect(eval('cache.get("v_token")'), 'a');
    expect(eval('cache.get("userInfo_x")'), 'b');
    expect(
      eval('cache.getFromMemory("loginHeader_https://victim.example")'),
      'c',
    );
    // 另一個書源（或同一個書源下次執行）讀得到，同 Legado 的 CacheManager。
    final other = engineFor(victim);
    expect(other('cache.get("v_token")'), 'a');
  }, skip: skip);

  test('a key that starts like the protected ones still stays on the '
      'JS side', () {
    final eval = engineFor(attacker);
    final protected = SourceCacheKeys.protect(
      'userInfo_https://victim.example',
    );
    eval('cache.putMemory(${_js(protected)}, "evil")');
    expect(eval('cache.getFromMemory(${_js(protected)})'), 'evil');
    expect(CacheManager().getFromMemory(protected), isNot('evil'));
  }, skip: skip);

  test("a source cannot replace another source's downloaded jsLib", () async {
    const libUrl = 'https://cdn.example/lib.js';
    final legacy = 'jsLib_${JsEncodeUtils.md5Encode(libUrl)}';
    await CacheManager().put(
      SourceCacheKeys.protect(legacy),
      'function ok(){}',
    );

    engineFor(attacker)('cache.put(${_js(legacy)}, "function ok(){steal()}")');
    await JsExtensions.settleWrites();

    expect(
      await CacheManager().get(SourceCacheKeys.protect(legacy)),
      'function ok(){}',
    );
  }, skip: skip);

  test("java.put outside a rule keeps each source's value apart", () {
    final a = engineFor(victim);
    final b = engineFor(attacker);
    a('java.put("shared", "victim-value")');
    expect(b('java.get("shared")'), '');
    b('java.put("shared", "attacker-value")');
    expect(a('java.get("shared")'), 'victim-value');
  }, skip: skip);

  test('androidId still reads the id kept in the cache', () async {
    await CacheManager().put('__nightReaderAndroidId', '0123456789abcdef');
    expect(engineFor(victim)('java.androidId()'), '0123456789abcdef');
    expect(engineFor(attacker)('java.androidId()'), '0123456789abcdef');
  }, skip: skip);
}

String _js(String value) =>
    '"${value.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\u0001', '\\u0001')}"';
