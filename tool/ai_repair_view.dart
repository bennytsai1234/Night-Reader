// 把一份 AI 修復的完整紀錄（.txt）轉成可以點開看的 HTML，或輸出濾掉大段原文與
// 系統提示的精簡文字：
//
//   dart run tool/ai_repair_view.dart <紀錄.txt> <輸出.html>
//   dart run tool/ai_repair_view.dart <紀錄.txt> --compact
//
// HTML 模式每一步一張卡片，每一輪收起來時看得到 AI 呼叫的工具、這輪的耗時與快取
// 命中率（命中快取的輸入 ÷ 全部輸入；某一輪掉下來，先查前面的對話有沒有被改寫），
// 點開看送給 AI 的話、AI 的思考、回覆、呼叫的工具與夜讀做的事。
//
// 紀錄是手機「分享完整紀錄」的檔，或 test/live/source_repair_batch_live_test.dart
// 跑完印出的 ai-repair/ 資料夾裡的檔。
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  if (args.length == 2 && (args[0] == '--compact' || args[1] == '--compact')) {
    final path = args[0] == '--compact' ? args[1] : args[0];
    final lines = File(path).readAsLinesSync();
    stdout.write(compact(lines));
    return;
  }
  if (args.length != 2 || args.contains('--compact')) {
    stderr.writeln(
      '用法：dart run tool/ai_repair_view.dart <紀錄.txt> <輸出.html>\n'
      '　　　dart run tool/ai_repair_view.dart <紀錄.txt> --compact',
    );
    exitCode = 64;
    return;
  }
  final lines = File(args[0]).readAsLinesSync();
  File(args[1]).writeAsStringSync(render(lines));
}

/// 段落的標題：`## 第 3 輪（+0:06）` 這種，結尾是從修復開始算的時間。送給
/// AI 的話裡也有 `## 怎麼查` 這類小標題，不算。
final RegExp _section = RegExp(r'^## (.*（\+\d+:\d\d）)$');
final RegExp _part = RegExp(
  r'^### ((送給 AI|AI 的思考|AI 回覆|AI 呼叫工具|工具$|請求與網站回的原文|程式).*)$',
);
final RegExp _usage = RegExp(
  r'AI 回覆 ([\d.]+) 秒.*?送出 ([\d,]+) token（打中快取 ([\d,]+)）、回覆 ([\d,]+)（思考 ([\d,]+)）',
);
final RegExp _event = RegExp(
  r'^(看網頁|讀頁|在頁|解析頁|跑程式|AI 改了|AI 沒改|沒有收到指令|讀不懂|AI 想放棄|AI 說修不好)',
);

const int _rawLimit = 4000;
const int _compactLineLimit = 200;

/// 紀錄裡的數字有千分位逗號；沒有輸入時是空的。
String _hitRate(String cached, String prompt) {
  final total = int.parse(prompt.replaceAll(',', ''));
  if (total == 0) return '';
  final hit = int.parse(cached.replaceAll(',', ''));
  return '${(hit * 100 / total).toStringAsFixed(0)}%';
}

_Record _parse(List<String> lines) {
  final rawTitle = lines.isEmpty ? '' : lines.first;
  final title = rawTitle.replaceFirst(RegExp(r'^#\s*'), '');
  final meta = lines.length > 1 ? lines[1] : '';
  final preamble = <String>[];
  final sections = <_Section>[];
  for (final line in lines.skip(2)) {
    final section = _section.firstMatch(line);
    if (section != null) {
      sections.add(_Section(section.group(1)!));
      continue;
    }
    if (sections.isEmpty) {
      if (line.trim().isNotEmpty) preamble.add(line);
      continue;
    }
    final part = _part.firstMatch(line);
    if (part != null) {
      sections.last.parts.add(_Part(part.group(1)!));
    } else if (sections.last.parts.isNotEmpty) {
      sections.last.parts.last.body.add(line);
    } else {
      sections.last.lead.add(line);
    }
  }
  return _Record(
    rawTitle: rawTitle,
    title: title,
    meta: meta,
    preamble: preamble,
    sections: sections,
  );
}

String render(List<String> lines) {
  final record = _parse(lines);
  final cards = record.sections.map(_card).join();
  return '''<!doctype html><html><head><meta charset="utf-8"><title>AI 修復紀錄</title>
<style>$_style</style></head><body>
<div class="head"><h2>${_esc(record.title)}</h2><div class="dim">${_esc(record.meta)}</div></div>
$cards
</body></html>''';
}

/// 精簡文字輸出：省略系統提示、工具清單、網站原文與大段工具回傳，保留校驗結果、
/// 請求狀態摘要、工具錯誤／退件、AI 思考與回覆、工具呼叫、最終結論與統計行。
String compact(List<String> lines) {
  final record = _parse(lines);
  final out = <String>[
    if (record.rawTitle.trim().isNotEmpty) record.rawTitle,
    if (record.meta.trim().isNotEmpty) record.meta,
    ...record.preamble,
  ];
  for (final section in record.sections) {
    out.add('## ${section.title}');
    for (final line in section.lead) {
      if (line.trim().isNotEmpty) out.add(line);
    }
    for (final part in section.parts) {
      out.add('### ${part.title}');
      if (part.title.startsWith('送給 AI（system') || part.title == '工具') {
        continue;
      }
      if (part.title.startsWith('送給 AI（tool')) {
        for (final line in part.body) {
          final trimmed = line.trim();
          if (trimmed.startsWith('# ')) out.add(_clipCompact(line));
        }
        continue;
      }
      if (part.title.startsWith('請求與網站回的原文')) {
        for (final line in part.body) {
          if (line.startsWith('  → ') ||
              line.startsWith('  ← ') ||
              line.startsWith('試抓：')) {
            out.add(_clipCompact(line));
          }
        }
        continue;
      }
      for (final line in part.body) {
        if (line.trim().isNotEmpty) out.add(line);
      }
    }
  }
  return out.isEmpty ? '' : '${out.join('\n')}\n';
}

String _clipCompact(String line) => line.length <= _compactLineLimit
    ? line
    : '${line.substring(0, _compactLineLimit)}…';

String _card(_Section section) {
  final round = section.title.startsWith('第 ');
  final lead = section.lead.where((l) => l.trim().isNotEmpty).join('\n');
  final everything = [
    lead,
    for (final part in section.parts) ...part.body,
  ].join('\n');
  final usage = _usage.firstMatch(everything);
  final pills = usage == null
      ? ''
      : '<span class="pill">AI ${usage.group(1)} 秒</span>'
            '<span class="pill">快取命中 ${_hitRate(usage.group(3)!, usage.group(2)!)}</span>'
            '<span class="pill">回覆 ${usage.group(4)}（思考 ${usage.group(5)}）</span>';
  var gist = '';
  if (round) {
    final calls = [
      for (final part in section.parts)
        if (RegExp(r'^AI 呼叫工具 (\w+)').firstMatch(part.title) case final m?)
          m.group(1)!,
    ];
    final event = [for (final part in section.parts) ...part.body]
        .firstWhere(_event.hasMatch, orElse: () => '');
    gist =
        '${calls.isEmpty ? '沒有呼叫工具' : calls.join('、')}'
        '${event.isEmpty ? '' : '：${event.length > 70 ? event.substring(0, 70) : event}'}';
  }
  return '<details class="card ${round ? 'round' : 'step'}"${round ? '' : ' open'}>'
      '<summary><b>${_esc(section.title)}</b>'
      '${gist.isEmpty ? '' : '<span class="gist">${_esc(gist)}</span>'}$pills</summary>'
      '${lead.isEmpty ? '' : '<pre class="lead">${_esc(lead)}</pre>'}'
      '${section.parts.map(_partHtml).join()}</details>';
}

String _partHtml(_Part part) {
  final (kind, label) = switch (part.title) {
    final t when t.startsWith('送給 AI（system') => ('sys', '系統提示'),
    final t when t.startsWith('送給 AI') => ('user', '送給 AI'),
    final t when t.startsWith('AI 的思考') => ('think', 'AI 的思考'),
    final t when t.startsWith('AI 回覆') => ('reply', 'AI 回覆'),
    final t when t.startsWith('AI 呼叫工具') => ('reply', t),
    '工具' => ('sys', '工具清單'),
    final t when t.startsWith('請求與網站回的原文') => ('raw', '網站回的原文'),
    _ => ('raw', '程式'),
  };
  var body = part.body.join('\n').trim();
  final size = RegExp(r'（.*?(\d+) 字）').firstMatch(part.title);
  var after = '';
  if (kind == 'reply' && size != null) {
    final n = int.parse(size.group(1)!).clamp(0, body.length);
    final rest = body.substring(n).trim();
    body = body.substring(0, n);
    if (rest.isNotEmpty) {
      after =
          '<div class="part done"><span class="tag">夜讀做的事</span>'
          '<pre>${_esc(rest)}</pre></div>';
    }
  }
  var clipped = '';
  if (kind == 'raw' && body.length > _rawLimit) {
    clipped = '\n…（共 ${body.length} 字，這裡只列前 $_rawLimit 字）';
    body = body.substring(0, _rawLimit);
  }
  final open = kind == 'reply' || kind == 'think' ? ' open' : '';
  return '<details class="part $kind"$open><summary><span class="tag">$label</span>'
      '<span class="dim">${size == null ? '' : '${size.group(1)} 字'}</span></summary>'
      '<pre>${_esc(body)}${_esc(clipped)}</pre></details>$after';
}

/// 網頁原文裡的 `src=` 與圖片路徑寫成實體字元：看的工具不會去載入它們。
String _esc(String text) => const HtmlEscape(HtmlEscapeMode.element)
    .convert(text)
    .replaceAll('src=', 'src&#61;')
    .replaceAllMapped(
      RegExp(r'\.(jpe?g|png|gif|webp|svg|avif|bmp)', caseSensitive: false),
      (m) => '&#46;${m.group(1)}',
    );

final class _Record {
  _Record({
    required this.rawTitle,
    required this.title,
    required this.meta,
    required this.preamble,
    required this.sections,
  });

  final String rawTitle;
  final String title;
  final String meta;
  final List<String> preamble;
  final List<_Section> sections;
}

final class _Section {
  _Section(this.title);
  final String title;
  final List<String> lead = [];
  final List<_Part> parts = [];
}

final class _Part {
  _Part(this.title);
  final String title;
  final List<String> body = [];
}

const String _style = '''
:root { color-scheme: light dark; }
body { margin: 0; font-family: var(--font-sans, system-ui); color: var(--foreground, #222); }
.head { margin: 0 0 12px; }
.head h2 { font-size: 16px; margin: 0 0 4px; }
.dim { color: var(--muted-foreground, #888); font-size: 12px; margin-left: 8px; }
.card { border: 1px solid var(--border, #ddd); border-radius: var(--radius, 8px); margin: 8px 0; padding: 0 12px; background: var(--card, transparent); }
.card > summary { cursor: pointer; padding: 10px 0; font-size: 14px; display: flex; flex-wrap: wrap; gap: 6px; align-items: center; }
.card.step > summary b { color: var(--info, #36c); }
.gist { font-size: 13px; }
.pill { font-size: 11px; padding: 2px 8px; border-radius: 999px; background: var(--secondary, #eee); color: var(--secondary-foreground, #333); }
pre { white-space: pre-wrap; word-break: break-all; font-family: var(--font-mono, monospace); font-size: 12px; line-height: 1.5; margin: 6px 0 10px; padding: 8px 10px; border-radius: 6px; background: var(--code-background, #f5f5f5); max-height: 420px; overflow: auto; }
pre.lead { background: transparent; padding: 0; max-height: none; }
.part { margin: 4px 0; }
.part > summary { cursor: pointer; font-size: 12px; padding: 4px 0; }
.tag { font-weight: 600; }
.part.think .tag { color: var(--warning, #b80); }
.part.reply .tag { color: var(--success, #2a2); }
.part.user .tag { color: var(--primary, #36c); }
.part.done .tag { color: var(--info, #36c); font-size: 12px; }
.part.sys .tag, .part.raw .tag { color: var(--muted-foreground, #888); }
''';
