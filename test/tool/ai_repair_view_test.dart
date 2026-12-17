import 'package:flutter_test/flutter_test.dart';

import '../../tool/ai_repair_view.dart';

void main() {
  const sample = <String>[
    '# AI 修復：範例書源（https://example.com）',
    '夜讀 0.4.5 · deepseek · 提示詞 v1 · 2026-12-17 15:00',
    '',
    '## 校驗原本的書源（+0:00）',
    '1.2 秒：搜尋失敗（找不到書名）',
    '診斷：ruleSearch.name 回傳空字串',
    '',
    '## 試抓原本的書源（+0:01）',
    '0.8 秒：抓到搜尋頁，但解析 0 本',
    '### 請求與網站回的原文',
    '  → GET https://example.com/search?q=test',
    '  ← https://example.com/search?q=test 200，12 KB',
    '<html><body><div>極長網頁原文不應出現在精簡輸出</div></body></html>',
    '試抓：正文頁有指向同一章下一頁的連結（/p2），ruleContent 沒有 nextContentUrl',
    '',
    '## 第 1 輪（+0:02）',
    '### 工具',
    '[{"name":"fetch"},{"name":"submit"}]',
    '### 送給 AI（system，500 字）',
    '系統提示開頭',
    '## 怎麼查',
    '這段系統提示裡的二級標題不能讓精簡模式誤取消略過',
    '### 送給 AI（user，80 字）',
    '書源名稱：範例書源',
    '開場事實：搜尋頁回傳 200 但規則未命中',
    '### AI 的思考（30 字）',
    '先看搜尋結果的節點名稱',
    '### AI 呼叫工具 read（20 字）',
    '{"page":1,"from":0}',
    '讀頁 1：回傳前 2000 字',
    'AI 回覆 1.5 秒，送出 1,000 token（打中快取 500）、回覆 120（思考 40）',
    '',
    '## 第 2 輪（+0:05）',
    '### 送給 AI（tool，3000 字）',
    '<html>大量回傳片段應省略</html>',
    '# 書源校驗沒過：正文頁缺下一頁規則',
    '### AI 回覆（25 字）',
    '已補上 nextContentUrl 並交出',
    '### AI 呼叫工具 submit（40 字）',
    '{"change":{"ruleContent":{"nextContentUrl":"a.next@href"}}}',
    '改了 ruleContent.nextContentUrl，交出',
    '',
    '## 結果（+0:10）',
    '修復成功，已通過完整校驗',
    '問了 AI 2 輪；用量：送出 2,000 token（打中快取 1,000）、回覆 200（思考 60）',
    '',
    '## 統計（+0:10）',
    'NR-AI-REPAIR-STATS {"outcome":"repaired","rounds":2}',
  ];

  group('compact', () {
    test('濾掉系統提示、工具清單與大段網頁原文，且不被系統提示內二級標題干擾', () {
      final out = compact(sample);

      expect(out, isNot(contains('系統提示開頭')));
      expect(out, isNot(contains('## 怎麼查')));
      expect(out, isNot(contains('不能讓精簡模式誤取消略過')));
      expect(out, isNot(contains('[{"name":"fetch"}')));
      expect(out, isNot(contains('極長網頁原文不應出現在精簡輸出')));
      expect(out, isNot(contains('大量回傳片段應省略')));
    });

    test('保留校驗結果、請求狀態、試抓警告、工具錯誤、AI 思考決策、結論與統計行', () {
      final out = compact(sample);

      expect(out, contains('# AI 修復：範例書源（https://example.com）'));
      expect(out, contains('## 校驗原本的書源（+0:00）'));
      expect(out, contains('1.2 秒：搜尋失敗（找不到書名）'));
      expect(out, contains('診斷：ruleSearch.name 回傳空字串'));
      expect(out, contains('### 請求與網站回的原文'));
      expect(out, contains('  → GET https://example.com/search?q=test'));
      expect(out, contains('  ← https://example.com/search?q=test 200，12 KB'));
      expect(out, contains('試抓：正文頁有指向同一章下一頁的連結（/p2）'));
      expect(out, contains('### 送給 AI（user，80 字）'));
      expect(out, contains('開場事實：搜尋頁回傳 200 但規則未命中'));
      expect(out, contains('### AI 的思考（30 字）'));
      expect(out, contains('先看搜尋結果的節點名稱'));
      expect(out, contains('讀頁 1：回傳前 2000 字'));
      expect(out, contains('# 書源校驗沒過：正文頁缺下一頁規則'));
      expect(out, contains('已補上 nextContentUrl 並交出'));
      expect(out, contains('改了 ruleContent.nextContentUrl，交出'));
      expect(out, contains('修復成功，已通過完整校驗'));
      expect(
        out,
        contains('NR-AI-REPAIR-STATS {"outcome":"repaired","rounds":2}'),
      );
    });

    test('請求狀態行過長時截斷，不把單行內嵌正文整段輸出', () {
      final longStatus = '  ← https://example.com/ 200：${'x' * 500}';
      final out = compact([
        '# AI 修復：長回應',
        'meta',
        '## 抓頁（+0:00）',
        '### 請求與網站回的原文',
        longStatus,
      ]);

      expect(out, contains('  ← https://example.com/ 200：'));
      expect(out, contains('…'));
      expect(out.length, lessThan(400));
    });
  });

  group('render', () {
    test('HTML 輸出維持既有結構與快取命中率計算', () {
      final html = render(sample);

      expect(html, contains('<!doctype html>'));
      expect(html, contains('範例書源'));
      expect(html, contains('快取命中 50%'));
      expect(html, contains('第 1 輪（+0:02）'));
    });
  });
}
