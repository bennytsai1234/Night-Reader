import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/interceptors/lenient_cookie_manager.dart';
import 'package:night_reader/core/network/request_log.dart';
import 'package:night_reader/core/network/secret_text.dart';

Response<dynamic> _response(String url, int status, Object? data) =>
    Response<dynamic>(
      requestOptions: RequestOptions(path: url),
      statusCode: status,
      data: data,
    );

void main() {
  group('審查補的邊界', () {
    test('經過幾層快取、同一個快取標頭有好幾個值時照樣記，不丟出例外', () async {
      final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
      await log.run(() async {
        recordResponse(
          Response<dynamic>(
            requestOptions: RequestOptions(path: 'https://site.example/s'),
            statusCode: 200,
            data: 'ok',
            headers: Headers.fromMap({
              'x-cache': ['MISS', 'HIT'],
              'age': ['3', '5'],
            }),
          ),
        );
      });
      expect(log.lines.single, contains('（快取 MISS、HIT，存了 3、5 秒）'));
    });

    test('慢的回應寫出花了幾秒，快的不寫', () async {
      // 2026-11-13 范例书屋：搜尋要 48 秒，AI 看不到時間，猜了五輪。
      Response<dynamic> sent(String path, Duration ago) => Response<dynamic>(
        requestOptions: RequestOptions(
          path: path,
          extra: {
            requestStartedKey: DateTime.now()
                .subtract(ago)
                .microsecondsSinceEpoch,
          },
        ),
        statusCode: 200,
        data: 'ok',
      );
      final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
      await log.run(() async {
        recordResponse(
          sent('https://site.example/slow', const Duration(seconds: 3)),
        );
        recordResponse(sent('https://site.example/fast', Duration.zero));
      });
      expect(log.lines.first, matches(RegExp(r'200，花了 3\.\d 秒，')));
      expect(log.lines.last, isNot(contains('花了')));
    });

    test('空字串、空位元組與全是空白的回應寫成沒有內容', () async {
      final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
      await log.run(() async {
        for (final data in <Object>['', <int>[], '  \n ']) {
          recordResponse(_response('https://site.example/all', 200, data));
        }
      });
      expect(log.lines, hasLength(3));
      expect(log.lines, everyElement(contains('，沒有內容')));
    });

    // 跨過截字處的秘密兩半都不留（#529 第 47 條）：先遮再截。
    group('秘密先遮再截', () {
      test('POST 的值本身含分隔符號，不留下截掉的半段', () async {
        for (final delimiter in [',', '&', ' ']) {
          final secret = 'FAKEFIRST${delimiter}FAKELAST';
          final log = RequestLog(
            responsePreview: RequestLog.diagnosisPreview,
            secrets: {secret},
          );
          await log.run(() async {
            recordRequestUrl(
              'POST',
              Uri.parse('https://site.example/s'),
              body: {'login': '${'z' * 1980}$secret'},
            );
          });
          expect(log.lines.single, contains(hiddenSecret));
          expect(log.lines.single, isNot(contains('FAKEFIRST')));
        }
      });

      test('換行與連續空格在排成一行前就遮，整頁原文還能解析', () async {
        const secret = 'fake-first  \nfake-last';
        final log = RequestLog(
          responsePreview: 160,
          secrets: {secret},
          keepPages: true,
        );
        await log.run(() async {
          const url = 'https://site.example/s';
          recordRequestUrl('POST', Uri.parse(url), body: 'name=$secret');
          recordResponse(_response(url, 200, '回覆 $secret'));
        });
        expect(log.lines, everyElement(contains(hiddenSecret)));
        expect(log.lines, everyElement(isNot(contains('fake-first'))));
        expect(log.pages.last.body, '回覆 $secret');
      });

      test('位元組回應解碼到一半的長值，在預覽也不留開頭', () async {
        final secret = 'fake-first${'a' * 700}fake-last';
        final log = RequestLog(
          responsePreview: RequestLog.diagnosisPreview,
          secrets: {secret},
        );
        await log.run(() async {
          for (final tail in ['', 'z' * 4000]) {
            recordResponse(
              _response(
                'https://site.example/s',
                200,
                utf8.encode('ok $secret$tail'),
              ),
            );
          }
        });
        expect(log.lines, hasLength(2));
        expect(log.lines, everyElement(contains('ok $hiddenSecret')));
        expect(log.lines, everyElement(isNot(contains('fake-first'))));
      });

      test('網頁屬性值先遮再縮短，完整頁仍可讀取', () async {
        final secret = 'fake-start${'a' * 44}fake-end';
        final html = '<a href="${'x' * 89}$secret">下一頁</a>';
        final log = RequestLog(
          responsePreview: 160,
          digestPages: true,
          keepPages: true,
          secrets: {secret},
        );
        await log.run(() async {
          recordResponse(_response('https://site.example/s', 200, html));
        });
        expect(log.lines.single, contains(hiddenSecret));
        expect(log.lines.single, isNot(contains('fake-start')));
        expect(log.pages.single.body, html);
      });

      const left = 'LEFTq7Wk';
      const right = 'RIGHTz3Pm';
      const secrets = {'$left$right'};
      void hidden(String line) {
        expect(line, isNot(contains(left.substring(0, 4))));
        expect(line, isNot(contains(right)));
      }

      test('回應的開頭', () async {
        final log = RequestLog(
          responsePreview: RequestLog.diagnosisPreview,
          secrets: secrets,
        );
        await log.run(() async {
          recordResponse(
            _response(
              'https://site.example/s',
              200,
              '${'x' * (RequestLog.diagnosisPreview - 4)}$left$right',
            ),
          );
        });
        hidden(log.lines.single);
      });

      // 規則 JS 的請求在網路 isolate 照帶過去的設定記。
      test('網路 isolate 照帶過去的設定記', () async {
        final log = RequestLog(
          responsePreview: RequestLog.diagnosisPreview,
          secrets: secrets,
        );
        final there = RequestLog.from(log.settingsFor(forwardsDirectly: false));
        await there.run(() async {
          recordResponse(
            _response(
              'https://site.example/s',
              200,
              '${'x' * (RequestLog.diagnosisPreview - 4)}$left$right',
            ),
          );
        });
        hidden(there.lines.single);
      });
    });

    test('POST 的內容太長時截在欄位之間，不切在值的中間', () async {
      const secret = 'PRIVATEPASSWORD123456789';
      final body = '${'x' * 1985}&password=$secret';
      final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
      await log.run(() async {
        recordRequestUrl(
          'POST',
          Uri.parse('https://site.example/login'),
          body: body,
        );
      });
      expect(log.lines.single, isNot(contains('PRIVA')));
      expect(log.lines.single, endsWith('…'));
    });
  });

  test('網站寫了 Cookie、書源沒開 Cookie 罐時，回應那一行寫出沒存的 Cookie 名稱', () async {
    Response<dynamic> withCookie({required bool jar}) => Response<dynamic>(
      requestOptions: RequestOptions(
        path: 'http://m.site.example/shuku/1.html',
        extra: LenientCookieManager.sourceExtra(jar),
      ),
      statusCode: 200,
      data: 'ok',
      headers: Headers.fromMap({
        HttpHeaders.setCookieHeader: ['PHPSESSID=abc; path=/', 'v=1'],
      }),
    );
    final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    await log.run(() async {
      recordResponse(withCookie(jar: false));
      recordResponse(withCookie(jar: true));
    });

    expect(log.lines, [
      '  ← http://m.site.example/shuku/1.html 200 '
          '（網站寫了 Cookie PHPSESSID、v，書源沒開 Cookie 罐，沒存），2 字：ok',
      '  ← http://m.site.example/shuku/1.html 200，2 字：ok',
    ]);
  });

  test('each response names its URL, since replies can come back out of '
      'order', () async {
    final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    await log.run(() async {
      recordResponse(_response('https://site.example/fast', 200, 'FAST'));
      recordResponse(_response('https://site.example/slow', 200, 'SLOW'));
    });

    expect(log.lines, [
      '  ← https://site.example/fast 200，4 字：FAST',
      '  ← https://site.example/slow 200，4 字：SLOW',
    ]);
  });

  test(
    'the AI repair log writes the headers sent, cookies by name only',
    () async {
      final log = RequestLog(responsePreview: 6000, sentHeaders: true);
      await log.run(() async {
        recordRequestUrl(
          'GET',
          Uri.parse('https://m.site.example/s?q=1'),
          headers: {
            'User-Agent': 'Mobile',
            'cookie': 'search_pass=1; PHPSESSID=abc123',
            'Authorization': 'Bearer sk-secret',
          },
        );
      });
      final plain = RequestLog(responsePreview: 6000);
      await plain.run(() async {
        recordRequestUrl(
          'GET',
          Uri.parse('https://m.site.example/s'),
          headers: {'cookie': 'a=1'},
        );
      });

      expect(
        log.lines.single,
        'https://m.site.example/s?q=1 標頭：User-Agent: Mobile；'
        'Cookie（search_pass、PHPSESSID）；Authorization（有送，值不列）',
      );
      expect(
        plain.lines.single,
        'https://m.site.example/s',
        reason: '只有 AI 修復記',
      );
    },
  );

  test(
    'the AI repair log keeps general header values and hides custom ones',
    () async {
      final log = RequestLog(responsePreview: 6000, sentHeaders: true);
      await log.run(() async {
        recordRequestUrl(
          'GET',
          Uri.parse('https://m.site.example/s'),
          headers: {
            'User-Agent': 'Mobile',
            'Accept': '*/*',
            'Sec-Fetch-Site': 'same-origin',
            'X-Requested-With': 'XMLHttpRequest',
            'X-Auth-Token': 'secret-token-123',
          },
        );
      });

      expect(
        log.lines.single,
        'https://m.site.example/s 標頭：User-Agent: Mobile；Accept: */*；'
        'Sec-Fetch-Site: same-origin；X-Requested-With: XMLHttpRequest；'
        'X-Auth-Token（有送，值不列）',
      );
    },
  );

  test('a page that is only a redirect script shows its text instead of an '
      'empty digest', () async {
    final log = RequestLog(responsePreview: 6000, digestPages: true);
    await log.run(() async {
      recordResponse(
        _response(
          'https://site.example/',
          200,
          '<html><head><script>location.href="https://new.example/"</script>'
              '</head><body></body></html>',
        ),
      );
    });

    expect(
      log.lines.single,
      startsWith(
        '  ← https://site.example/ 200，92 字，太短不精簡：<html><head><script>',
      ),
    );
  });

  test('a tiny page that is only a script shows its text instead of an empty '
      'digest', () async {
    final log = RequestLog(responsePreview: 6000, digestPages: true);
    await log.run(() async {
      recordResponse(
        _response(
          'https://site.example/search/',
          200,
          '<script>alert("搜索间隔: 30 秒");window.history.go(-1);</script>',
        ),
      );
    });

    expect(
      log.lines.single,
      '  ← https://site.example/search/ 200，59 字，太短不精簡：'
      '<script>alert("搜索间隔: 30 秒");window.history.go(-1);</script>',
    );
  });

  test('a reply from a cache in front of the site says so', () async {
    final log = RequestLog(responsePreview: 6000, digestPages: true);
    await log.run(() async {
      recordResponse(
        Response<dynamic>(
          requestOptions: RequestOptions(path: 'https://site.example/search/'),
          statusCode: 200,
          data: '<p>搜索间隔</p>',
          headers: Headers.fromMap({
            'x-cache': ['HIT'],
            'age': ['120'],
          }),
        ),
      );
    });

    expect(
      log.lines.single,
      startsWith('  ← https://site.example/search/ 200 （快取 HIT，存了 120 秒）'),
    );
  });

  test('busy, empty and unreachable count as the site faltering', () async {
    final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    await log.run(() async {
      recordResponse(_response('https://a.example', 200, '<p>正常</p>'));
      recordResponse(_response('https://b.example', 503, 'busy'));
      recordResponse(_response('https://c.example', 200, '  '));
      recordResponse(
        null,
        error: DioException(
          requestOptions: RequestOptions(path: 'https://d.example'),
          type: DioExceptionType.unknown,
          error: const SocketException('reset'),
        ),
      );
      // 網站擋下夜讀（Cloudflare）也包成 unknown，但不是網路斷掉。
      recordResponse(
        null,
        error: DioException(
          requestOptions: RequestOptions(path: 'https://e.example'),
          type: DioExceptionType.unknown,
          error: StateError('blocked'),
        ),
      );
    });

    expect(log.transientResponses, 3);
    expect(log.lines[3], '  ← https://d.example 沒有回應（unknown）');
  });

  test('a rendered page says it has no status code', () async {
    final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    await log.run(() async {
      recordRenderedPage('https://site.example/page', '');
    });

    expect(log.lines.single, contains('網頁渲染（沒有狀態碼）'));
    expect(log.transientResponses, 1);
  });

  test('source debugging records URLs only', () async {
    final log = RequestLog();
    await log.run(() async {
      recordRequestUrl('GET', Uri.parse('https://site.example/a#x'));
      recordResponse(_response('https://site.example/a', 503, 'busy'));
      recordRenderedPage('https://site.example/a', '');
    });

    expect(log.lines, ['https://site.example/a']);
    expect(log.transientResponses, 0);
  });

  test('a POST shows what it sent when responses are recorded too', () async {
    final checked = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    final debugged = RequestLog();
    for (final log in [checked, debugged]) {
      await log.run(() async {
        recordRequestUrl(
          'POST',
          Uri.parse('https://site.example/search/'),
          body: 'searchkey=%E6%88%91&searchtype=all&submit=',
        );
        recordRequestUrl('GET', Uri.parse('https://site.example/'), body: '');
      });
    }

    expect(checked.lines, [
      'POST https://site.example/search/ 送出：'
          'searchkey=%E6%88%91&searchtype=all&submit=',
      'https://site.example/',
    ]);
    expect(debugged.lines.first, 'POST https://site.example/search/');
  });

  test('the full copy keeps the whole page as sent, the preview stays short '
      'and digested', () async {
    final page =
        '<html><head><script>go()</script></head>'
        '<body><p>${'正文' * 4000}</p></body></html>';
    final log = RequestLog(
      responsePreview: 100,
      digestPages: true,
      keepPages: true,
    );
    await log.run(() async {
      recordRequestUrl('GET', Uri.parse('https://site.example/c/1'));
      recordResponse(_response('https://site.example/c/1', 200, page));
    });

    expect(log.pages, hasLength(log.lines.length), reason: '一筆對一筆');
    expect(log.pages.first, (line: 'https://site.example/c/1', body: null));
    expect(log.pages.last.line, log.lines.last);
    expect(log.pages.last.body, page);
    expect(
      log.lines.last,
      matches(
        RegExp(
          '^  ← https://site.example/c/1 200，${page.length} 字，精簡後 \\d+ 字：',
        ),
      ),
      reason: 'AI 看得到精簡後整頁有多長',
    );
    expect(log.lines.last, isNot(contains('go()')));
    expect(log.lines.last.length, lessThan(200));
  });

  // 試抓的整頁原文一邊跑一邊交給主 isolate；網路 isolate 已經直接交了，就不
  // 再跟著結果帶回 worker（每頁最多 2 MiB）。
  test('a live log takes whole pages back only when nobody got them yet', () {
    final log = RequestLog(responsePreview: 6000, keepPages: true, live: true);

    expect(log.settingsFor(forwardsDirectly: true).returnsPages, isFalse);
    expect(log.settingsFor(forwardsDirectly: false).returnsPages, isTrue);
    expect(
      RequestLog(
        responsePreview: 6000,
        keepPages: true,
      ).settingsFor(forwardsDirectly: true).returnsPages,
      isTrue,
      reason: '不是 live 的紀錄自己要留整頁',
    );
  });

  test('whole pages are kept only for the part that asks, and only that '
      'part\'s requests', () async {
    // 書源校驗只在抓正文時要整頁（找同一章下一頁的連結）。
    final page = '<a href="1_2.html">下一页</a>${'正文' * 400}';
    final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    final content = <LoggedPage>[];
    await log.run(() async {
      recordRequestUrl('GET', Uri.parse('https://site.example/search'));
      recordResponse(_response('https://site.example/search', 200, page));
      await log.keepingPages(content, () async {
        expect(
          log.settingsFor(forwardsDirectly: false).keepPages,
          isTrue,
          reason: '規則 JS 的請求也記整頁',
        );
        recordRequestUrl('GET', Uri.parse('https://site.example/c/1'));
        recordResponse(_response('https://site.example/c/1', 200, page));
      });
      recordRequestUrl('GET', Uri.parse('https://site.example/c/9'));
    });

    expect(log.lines, hasLength(5), reason: '每一段照常記');
    expect(log.pages, isEmpty);
    expect(log.settingsFor(forwardsDirectly: false).keepPages, isFalse);
    expect(content, [
      (line: 'https://site.example/c/1', body: null),
      (line: log.lines[3], body: page),
    ]);
  });

  test('a GBK page reads as Chinese, not mojibake', () async {
    final log = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    await log.run(() async {
      recordResponse(
        _response(
          'https://gbk.example',
          200,
          gbk.encode('<meta charset="gbk"><p>第一章 夜雨</p>'),
        ),
      );
    });

    expect(log.lines.single, contains('第一章 夜雨'));
  });

  test('the preview keeps as many characters as asked', () async {
    final page = 'x' * 5000;
    final short = RequestLog(responsePreview: RequestLog.diagnosisPreview);
    final long = RequestLog(responsePreview: 4000);
    for (final log in [short, long]) {
      await log.run(() async {
        recordResponse(_response('https://site.example', 200, page));
      });
    }

    expect(short.lines.single, endsWith('${'x' * 160}…'));
    expect(long.lines.single, endsWith('${'x' * 4000}…'));
    expect(long.lines.single, isNot(contains('x' * 4001)));
  });

  // 確認圖片能不能下載時只回格式與大小：位元組當文字解開是幾萬字亂碼，佔掉
  // 上下文，AI 也讀不出東西（ADR 0054；2026-11-25 清單第 3 項）。
  group('a picture reply is its format and size, never its bytes as text', () {
    Response<dynamic> reply(List<int> data, {String? type}) =>
        Response<dynamic>(
          requestOptions: RequestOptions(path: 'https://site.example/a.jpg'),
          statusCode: 200,
          data: data,
          headers: type == null
              ? null
              : Headers.fromMap({
                  Headers.contentTypeHeader: [type],
                }),
        );

    Future<RequestLog> recorded(Response<dynamic> response) async {
      final log = RequestLog(
        responsePreview: 6000,
        digestPages: true,
        keepPages: true,
      );
      await log.run(() async => recordResponse(response));
      return log;
    }

    test('Content-Type says image/*', () async {
      final png = [
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
        ...List.filled(59, 0xAB),
      ];
      final log = await recorded(reply(png, type: 'image/png'));

      expect(
        log.lines.single,
        '  ← https://site.example/a.jpg 200 image/png，圖片 PNG，67 位元組',
      );
      expect(log.pages.single.body, isNull, reason: '圖片的位元組不當成一頁留給讀頁、找字');
    });

    test('no Content-Type, the JPEG header is enough', () async {
      final jpeg = [0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(48209, 0xAB)];
      final log = await recorded(reply(jpeg));

      expect(
        log.lines.single,
        '  ← https://site.example/a.jpg 200，圖片 JPEG，48,213 位元組',
      );
    });

    test('the other common picture headers are recognized', () async {
      final pictures = <String, List<int>>{
        'GIF': [...'GIF89a'.codeUnits, 1, 2],
        'WebP': [...'RIFF'.codeUnits, 0, 0, 0, 0, ...'WEBP'.codeUnits, 9],
        'AVIF': [0, 0, 0, 0x1C, ...'ftyp'.codeUnits, ...'avif'.codeUnits, 1],
        'BMP': [0x42, 0x4D, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
      };
      for (final MapEntry(key: format, value: bytes) in pictures.entries) {
        final log = await recorded(
          reply(bytes, type: 'application/octet-stream'),
        );
        expect(log.lines.single, contains('圖片 $format，'), reason: format);
      }
    });

    test('a page stays text', () async {
      final log = await recorded(
        reply('<p>正常</p>'.codeUnits, type: 'text/html'),
      );

      expect(log.lines.single, contains('9 位元組'));
      expect(log.lines.single, isNot(contains('圖片')));
    });
  });
}
