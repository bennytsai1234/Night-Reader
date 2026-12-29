import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/secret_text.dart';

void main() {
  test('規則算出的標頭，Cookie 要分開遮，保留一般標頭', () async {
    final values = <String>{};
    await collectSecrets(values, () async {
      noteHeaderSecrets({
        'cOOkie': 'a=fake-first; b=fake-second==',
        'User-Agent': 'ordinary-browser',
      });
    });
    expect(values, containsAll(['fake-first', 'fake-second==']));
    expect(values, isNot(contains('ordinary-browser')));
  });

  test('cookies the site set in the network cookie jar are secrets too: a '
      'page that prints them back does not hand them to the AI', () async {
    await NetworkService().init(ephemeral: true);
    await NetworkService().cookieJar.saveFromResponse(
      Uri.parse('https://www.site.example/'),
      [Cookie('sid', 'jar-cookie-value-123')],
    );

    final secrets = await aiRepairSecretsOf(
      BookSource(
        bookSourceUrl: 'https://www.site.example',
        bookSourceName: '範例書站',
      ),
    );

    expect(secrets, contains('jar-cookie-value-123'));
    expect(
      redactAiRepairSecrets('你的工作階段：jar-cookie-value-123', secrets),
      '你的工作階段：$aiRepairRedacted',
    );
  });

  test('cookies limited to another path or subdomain of the site are secrets, '
      'those of other sites are not', () async {
    await NetworkService().init(ephemeral: true);
    final jar = NetworkService().cookieJar;
    Future<void> save(String url, Cookie cookie) =>
        jar.saveFromResponse(Uri.parse(url), [cookie]);
    await save(
      'https://www.paths.example/member/1',
      Cookie('sid', 'path-cookie-123')..path = '/member',
    );
    await save(
      'https://m.paths.example/',
      Cookie('sid', 'subdomain-cookie-123')..path = '/',
    );
    await save(
      'https://otherpaths.example/',
      Cookie('sid', 'other-site-cookie-123')..path = '/',
    );

    final secrets = await aiRepairSecretsOf(
      BookSource(
        bookSourceUrl: 'https://www.paths.example',
        bookSourceName: '範例書站',
      ),
    );

    expect(secrets, containsAll(['path-cookie-123', 'subdomain-cookie-123']));
    expect(secrets, isNot(contains('other-site-cookie-123')));
  });

  test('a lenient header with a custom token is a secret too', () async {
    await NetworkService().init(ephemeral: true);
    final secrets = await aiRepairSecretsOf(
      BookSource(
        bookSourceUrl: 'https://header.example',
        bookSourceName: '標頭書站',
        header: "{User-Agent:'UA', Token:'token-abc123'}",
      ),
    );

    expect(secrets, contains('token-abc123'));
    expect(
      redactAiRepairSecrets('送出的 token：token-abc123', secrets),
      '送出的 token：$aiRepairRedacted',
    );
  });

  // 書源標頭的代理可能帶帳號密碼：書源 JSON、試抓的紀錄都會出現它。
  test(
    'the proxy in the source header is a secret, credentials and all',
    () async {
      await NetworkService().init(ephemeral: true);
      const proxy = 'http://10.0.0.1:8080@reader@pass-word-99';
      final secrets = await aiRepairSecretsOf(
        BookSource(
          bookSourceUrl: 'https://proxy.example',
          bookSourceName: '代理書站',
          header: '{"proxy":"$proxy","Referer":"https://proxy.example/"}',
        ),
      );

      expect(
        secrets,
        containsAll([proxy, 'pass-word-99', '@reader@pass-word-99']),
      );
      final redacted = redactAiRepairSecrets(
        '"header":"{\\"proxy\\":\\"$proxy\\"}"',
        secrets,
      );
      expect(redacted, isNot(contains('pass-word-99')));
      expect(redacted, isNot(contains('reader')));
    },
  );
}
