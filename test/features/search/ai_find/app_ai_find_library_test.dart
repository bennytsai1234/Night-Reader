import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/features/search/ai_find/app_ai_find_library.dart';
import 'package:night_reader/features/search/models/search_scope.dart';

void main() {
  test('chapter text for the AI keeps the words, marks pictures and drops '
      'tags and blank lines', () {
    expect(
      aiFindPlainText('　　第一段<b>粗體</b>\n\n<img src="a.jpg" alt="x">\n  第二段  \n'),
      '第一段粗體\n（插圖）\n第二段',
    );
  });

  // 范例书阁 demoshuge 的簡介原文寫著反斜線加 n；只有這個的簡介不算有簡介。
  test('a literal backslash-n from the site is a line break for the AI', () {
    expect(aiFindPlainText(r'第一行\n第二行'), '第一行\n第二行');
    expect(aiFindPlainText(r'\n'), isEmpty);
  });

  test('network failures say what the site did', () {
    final options = RequestOptions();
    expect(
      aiFindNetworkFailure(
        DioException.badResponse(
          statusCode: 503,
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: 503),
        ),
      ),
      '網站回應 503',
    );
    expect(
      aiFindNetworkFailure(
        DioException.connectionTimeout(
          timeout: const Duration(seconds: 5),
          requestOptions: options,
        ),
      ),
      '連線逾時',
    );
  });

  test('a work name looks up its Wikipedia entry, follows a search when the '
      'name is not a title, and reads the title in each region', () async {
    final asked = <String>[];
    final dio = Dio()..httpClientAdapter = _Wiki(asked);
    final library = AppAiFindLibrary(scope: SearchScope(), wikipedia: dio);

    final names = await library.workNames('符回', CancelToken());
    expect(names!.title, '符術迴響');
    expect(names.names, {'台灣': '符術迴響', '中國大陸': '符术回响', '香港': '符術迴響'});
    expect(names.intro, startsWith('《符術迴響》'));
    expect(names.aliases, ['符术回响', '符術廻響']);
    expect(names.others, isEmpty, reason: '搜到的就是查到的那個條目');
    expect(
      asked,
      contains(contains('summary/%E7%AC%A6%E5%9B%9E')),
      reason: '照名稱拿過',
    );
    expect(asked, contains(contains('srsearch=')), reason: '沒有條目再搜尋');

    expect(await library.workNames('完全沒有', CancelToken()), isNull);
  });
}

/// 假的中文維基百科：只有「符術迴響」一個條目，搜「符回」會搜到它。
class _Wiki implements HttpClientAdapter {
  _Wiki(this.asked);
  final List<String> asked;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final uri = options.uri.toString();
    asked.add(uri);
    ResponseBody json(Object body, [int status = 200]) =>
        ResponseBody.fromString(
          jsonEncode(body),
          status,
          headers: {
            Headers.contentTypeHeader: [Headers.jsonContentType],
          },
        );
    if (uri.contains('prop=redirects')) {
      return json({
        'query': {
          'pages': {
            '1': {
              'title': '符術迴響',
              'redirects': [
                {'title': '符术回响'},
                {'title': '符術廻響'},
              ],
            },
          },
        },
      });
    }
    if (uri.contains('srsearch=')) {
      return json({
        'query': {
          'search': uri.contains(Uri.encodeQueryComponent('符回'))
              ? [
                  {'title': '符術迴響'},
                ]
              : [],
        },
      });
    }
    if (uri.contains(Uri.encodeComponent('符術迴響'))) {
      final variant = options.headers['Accept-Language'];
      return json({
        'title': '符術迴響',
        'displaytitle': variant == 'zh-cn'
            ? '<span class="mw-page-title-main">符术回响</span>'
            : '<span class="mw-page-title-main">符術迴響</span>',
        'extract': '《符術迴響》是岩見下下創作的漫畫。',
      });
    }
    return json({'title': 'Not found.'}, 404);
  }

  @override
  void close({bool force = false}) {}
}
