import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_header.dart';
import 'package:night_reader/core/ai_repair/ai_repair_prompt.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/secret_text.dart';

BookSource _source(String header) => BookSource(
  bookSourceUrl: 'https://site.example',
  bookSourceName: '範例站',
  header: header,
);

void main() {
  test('the header view keeps general headers and hides every other value', () {
    final shown = aiRepairHeaderView(
      jsonEncode({
        'User-Agent': 'UA',
        'Referer': 'https://site.example/',
        'Accept': '*/*',
        'Accept-Language': 'zh-TW',
        'Content-Type': 'text/html',
        'Origin': 'https://site.example',
        'X-Requested-With': 'XMLHttpRequest',
        'Cache-Control': 'no-cache',
        'Pragma': 'no-cache',
        'Sec-Fetch-Site': 'same-origin',
        'Sec-CH-UA': 'Chromium',
        'Upgrade-Insecure-Requests': '1',
        'DNT': '1',
        'Token': 'token-abc123',
        'Cookie': 'sid=cookie-abc123',
      }),
    );

    expect(shown, contains('"User-Agent":"UA"'));
    expect(shown, contains('"Referer":"https://site.example/"'));
    expect(shown, contains('"Accept":"*/*"'));
    expect(shown, contains('"Accept-Language":"zh-TW"'));
    expect(shown, contains('"Content-Type":"text/html"'));
    expect(shown, contains('"Origin":"https://site.example"'));
    expect(shown, contains('"X-Requested-With":"XMLHttpRequest"'));
    expect(shown, contains('"Cache-Control":"no-cache"'));
    expect(shown, contains('"Pragma":"no-cache"'));
    expect(shown, contains('"Sec-Fetch-Site":"same-origin"'));
    expect(shown, contains('"Sec-CH-UA":"Chromium"'));
    expect(shown, contains('"Upgrade-Insecure-Requests":"1"'));
    expect(shown, contains('"DNT":"1"'));
    expect(shown, isNot(contains('token-abc123')));
    expect(shown, isNot(contains('cookie-abc123')));
    expect(shown, contains('"Token":"$hiddenSecret"'));
    expect(shown, contains('"Cookie":"$hiddenSecret"'));
  });

  test(
    'a lenient header is read as well; dynamic headers are hidden whole',
    () {
      final shown = aiRepairHeaderView(
        "{User-Agent:'UA', Token:'token-abc123'}",
      );
      expect(shown, contains('"User-Agent":"UA"'));
      expect(shown, isNot(contains('token-abc123')));
      expect(shown, contains('"Token":"$hiddenSecret"'));

      expect(
        aiRepairHeaderView('@js:java.put("t", "token-abc123")'),
        hiddenSecret,
      );
      expect(
        aiRepairHeaderView('<js>java.put("t", "token-abc123")</js>'),
        hiddenSecret,
      );
    },
  );

  test('a source copied back with hidden header values is restored, so the '
      'source is not written with the mask; a value the AI changed stays', () {
    final original = _source(
      '{"User-Agent":"UA","Token":"token-abc123","Referer":"https://site.example/"}',
    );
    final copied = sourceForAi(original)
      ..['header'] = aiRepairHeaderView(original.header!);
    final candidate = candidateFrom(original, copied);

    expect(candidate.header, original.header);
    expect(changedParts(original, candidate), isNot(contains('標頭')));

    final changed = sourceForAi(original)
      ..['header'] = jsonEncode({
        'User-Agent': 'AI-UA',
        'Token': hiddenSecret,
        'Referer': 'https://site.example/',
      });
    final fixed = candidateFrom(original, changed);
    final header = jsonDecode(fixed.header!) as Map<String, dynamic>;
    expect(header['User-Agent'], 'AI-UA');
    expect(header['Token'], 'token-abc123');

    final wrapped = sourceForAi(original)
      ..['header'] = jsonEncode({
        'User-Agent': 'UA',
        'Token': 'Bearer $hiddenSecret',
        'Referer': 'https://site.example/',
      });
    final wrappedHeader = jsonDecode(
      candidateFrom(original, wrapped).header!,
    ) as Map<String, dynamic>;
    expect(wrappedHeader['Token'], 'token-abc123');
  });

  test(
    'a copied dynamic header is restored, not turned back as unreadable',
    () {
      final original = _source('@js:JSON.stringify({Token: "token-abc123"})');
      final shown = sourceForAiShown(original);
      expect(shown['header'], aiRepairHeaderHidden);
      expect(aiChangeProblem((source: shown, patch: null)), isNull);

      final candidate = candidateFrom(original, shown);
      expect(candidate.header, original.header);
    },
  );

  test('the opening shows the masked header, not the hidden value', () {
    final source = _source('{"User-Agent":"UA","Token":"token-abc123"}');
    final opening = aiRepairOpening(
      source: source,
      checkResult: '沒有問題',
      probe: const SourceProbeReport(logs: [], requests: []),
    ).last.content;

    expect(opening, contains('User-Agent'));
    expect(opening, contains(hiddenSecret));
    expect(opening, isNot(contains('token-abc123')));
  });
}
