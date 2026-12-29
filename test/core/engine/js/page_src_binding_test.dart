import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/analyze_rule.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../../test_helper.dart';

/// 規則 JS 的 `src` 是整頁內容、`result` 是上一段的結果。整頁直接交給 JS 時
/// 兩個是同一份字，只送一次；規則看到的值要和各送一次時一樣。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setupTestDI();

  AnalyzeRule rule(String page, {String? jsLib}) {
    final rule = AnalyzeRule(
      source: BookSource.fromJson({
        'bookSourceName': '整頁',
        'bookSourceUrl': 'https://page.test',
        'jsLib': ?jsLib,
      }),
    )..setContent(page, baseUrl: 'https://page.test/1');
    addTearDown(rule.dispose);
    return rule;
  }

  // 引號、換行、`</script>`、零字元與落單的半個字都要原樣送到。
  const page = '<p>甲"乙\'\\\n\u2028</p></script>\u0000尾\ud800';

  test('整頁直接交給 JS 時，src 和 result 都是完整的原文', () {
    final page1 = rule(page);
    const codes =
        '[result === src, src.length, src.charCodeAt(src.length - 1), '
        'src.indexOf("尾")].join("|")';
    final expected = 'true|${page.length}|55296|${page.indexOf('尾')}';
    expect(page1.evalJS(codes, page), expected);
    expect(page1.evalJS('eval(${jsonEncode(codes)})', page), expected);
  });

  test('改了其中一個，另一個與下一段都不受影響', () {
    final page1 = rule('原文');
    expect(page1.evalJS('result = "改"; src', '原文'), '原文');
    expect(page1.evalJS('src = "改"; result', '原文'), '原文');
    expect(
      page1.evalJS('var src = src; var result = result; src + result', '原文'),
      '原文原文',
    );
    expect(page1.evalJS('src + result', '原文'), '原文原文');
    expect(page1.evalJS('src + result', '上一段'), '原文上一段');
    expect(page1.evalJS('src + result', '原文'), '原文原文');
  });

  test('換頁後讀到的是新的一頁', () {
    final page1 = rule('第一頁');
    expect(page1.evalJS('src', '第一頁'), '第一頁');
    page1.setContent('第二頁', baseUrl: 'https://page.test/2');
    expect(page1.evalJS('src', '第一頁'), '第二頁');
    expect(page1.evalJS('src + result', '第二頁'), '第二頁第二頁');
  });

  test('規則裡再跑別的規則時，裡外各看到自己的 result', () {
    final page1 = rule('<p>甲</p>');
    expect(
      page1.evalJS(
        'java.getString("p@text@js:result + src.length") + result + src',
        '<p>甲</p>',
      ),
      '甲8<p>甲</p><p>甲</p>',
    );
  });

  test('書源程式庫自己宣告了 result 時，src 仍是整頁', () {
    final page1 = rule('整頁', jsLib: 'let result = "程式庫";');
    for (var i = 0; i < 2; i++) {
      expect(page1.evalJS('src', '整頁'), '整頁');
    }
  });

  test('結果不是文字時照原樣', () {
    final page1 = rule('整頁');
    expect(page1.evalJS('typeof result + src', null), 'object整頁');
    expect(page1.evalJS('result.length + src', ['整頁']), '1整頁');
  });
}
