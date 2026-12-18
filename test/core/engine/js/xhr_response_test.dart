import 'dart:io';

import 'package:flutter_js/extensions/xhr.dart';
import 'package:flutter_js/flutter_js.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../test_helper.dart';

/// 網站回的內容交給規則 JS 時是一段字，不會被當成程式執行（#686）。
void main() {
  final skip = quickJsUnavailableReason();
  late HttpServer server;
  late String baseUrl;
  // 回應的內文是查詢字串的 text。
  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    server.listen((request) {
      request.response
        ..write(request.uri.queryParameters['text'] ?? '')
        ..close();
    });
  });
  tearDownAll(() => server.close(force: true));

  Future<String> responseTextOf(String body) async {
    final runtime = getJavascriptRuntime(xhr: false)..enableXhr();
    addTearDown(runtime.dispose);
    final url = Uri.parse('$baseUrl/body')
        .replace(queryParameters: {'text': body});
    final started = runtime.evaluate('''
      globalThis.got = undefined;
      var xhr = new XMLHttpRequest();
      xhr.open("GET", "$url");
      xhr.onload = function () { globalThis.got = xhr.responseText; };
      xhr.onerror = function () { globalThis.got = "error"; };
      xhr.send();
    ''');
    expect(started.isError, isFalse, reason: started.stringResult);
    for (var i = 0; i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final got = runtime.evaluate(
        'globalThis.got === undefined ? "" : "got:" + globalThis.got',
      );
      if (got.stringResult.startsWith('got:')) {
        expect(
          runtime.evaluate('String(globalThis.pwned)').stringResult,
          'undefined',
        );
        return got.stringResult.substring(4);
      }
    }
    fail('XMLHttpRequest 沒有回呼');
  }

  for (final body in [
    r'${globalThis.pwned = 1}',
    r'`+(globalThis.pwned = 1)+`',
    r'a\`b ${x} A \n',
    '{"a": "\${globalThis.pwned = 1}"}',
  ]) {
    test('the response arrives as text: $body', () async {
      expect(await responseTextOf(body), body);
    }, skip: skip);
  }
}
