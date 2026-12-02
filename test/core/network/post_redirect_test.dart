import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/network/http_client.dart';
import 'package:night_reader/core/network/network_service.dart';

import '../../test_helper.dart';

class _MinimalServicesBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {
  static _MinimalServicesBinding? _instance;

  static _MinimalServicesBinding ensureInitialized() {
    return _instance ??= _MinimalServicesBinding();
  }
}

void main() {
  setupTestDI();
  _MinimalServicesBinding.ensureInitialized();

  late HttpServer server;
  late String baseUrl;
  late Future<void> Function(HttpRequest request) requestHandler;

  setUpAll(() async {
    await NetworkService().init();
    requestHandler = (_) async {};
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://${server.address.address}:${server.port}';
    // 測試的網站在本機：這個檔案的請求當成網址在本機的書源發的（ADR 0089）。
    NetworkService().dio.options.extra.addAll(
      SourceNetPolicy.forSourceUrl(baseUrl).toExtra(),
    );
    server.listen((request) async {
      await requestHandler(request);
    });
  });

  tearDownAll(() async {
    await server.close(force: true);
  });

  test('the cookie the source sends follows a GET redirect to another site, '
      'like Legado', () async {
    // 2026-11-13 美亿言情：書源帶 Cookie __sc_clearance=1 過網站的檢查頁，
    // http 轉到 https 時 Cookie 被丟掉，照樣被擋。Legado（OkHttp）轉址只拿掉
    // Authorization。這裡用另一個連接埠當成換了網址的開頭。
    final other = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => other.close(force: true));
    final otherUrl = 'http://${other.address.address}:${other.port}';
    String? cookieThere;
    String? authorizationThere;
    other.listen((request) async {
      cookieThere = request.headers.value(HttpHeaders.cookieHeader);
      authorizationThere = request.headers.value(
        HttpHeaders.authorizationHeader,
      );
      request.response.write('passed');
      await request.response.close();
    });
    requestHandler = (request) async {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set(HttpHeaders.locationHeader, '$otherUrl/s');
      await request.response.close();
    };

    final response = await _asLocalSource(
      baseUrl,
      () => AnalyzeUrl(
        '$baseUrl/s,{"headers":{"Cookie":"__sc_clearance=1",'
        '"Authorization":"Bearer x"}}',
      ).getStrResponse(),
    );

    expect(response.body, 'passed');
    expect(cookieThere, contains('__sc_clearance=1'));
    expect(authorizationThere, isNull, reason: '換了網址只拿掉 Authorization');
    expect(response.isRedirect, isTrue);
  });

  test('AnalyzeUrl follows POST 302 redirect as GET', () async {
    final requests = <String>[];
    String? postBody;
    String? resultMethod;
    requestHandler = (request) async {
      requests.add('${request.method} ${request.uri}');
      if (request.uri.path == '/search') {
        postBody = await utf8.decoder.bind(request).join();
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          '/result?q=${Uri.encodeQueryComponent('我的')}',
        );
        await request.response.close();
        return;
      }
      if (request.uri.path == '/result') {
        resultMethod = request.method;
        request.response.write('found=${request.uri.queryParameters['q']}');
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    };

    final analyzeUrl = AnalyzeUrl(
      '$baseUrl/search, {"method":"POST", "body":"q={{key}}"}',
      key: '我的',
    );
    final response = await _asLocalSource(baseUrl, analyzeUrl.getStrResponse);

    expect(response.body, 'found=我的');
    expect(response.url, '$baseUrl/result?q=%E6%88%91%E7%9A%84');
    expect(response.isRedirect, isTrue);
    expect(postBody, 'q=%E6%88%91%E7%9A%84');
    expect(resultMethod, 'GET');
    expect(requests, <String>[
      'POST /search',
      'GET /result?q=%E6%88%91%E7%9A%84',
    ]);
  });

  test(
    'AnalyzeUrl reports the full URL after relative GET redirects',
    () async {
      // HTTP 套件自己走的轉址，Location 是相對網址；第二跳要以第一跳為準。
      requestHandler = (request) async {
        final location = switch (request.uri.path) {
          '/a/start' => '/b/next',
          '/b/next' => 'end',
          _ => null,
        };
        if (location != null) {
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(HttpHeaders.locationHeader, location);
        } else {
          request.response.write('page=${request.uri.path}');
        }
        await request.response.close();
      };

      final response = await _asLocalSource(
        baseUrl,
        AnalyzeUrl('$baseUrl/a/start').getStrResponse,
      );

      expect(response.body, 'page=/b/end');
      expect(response.url, '$baseUrl/b/end');
    },
  );

  test(
    'HttpClient follows POST 302 redirect and exposes redirect chain',
    () async {
      final requests = <String>[];
      String? postBody;
      String? resultMethod;
      requestHandler = (request) async {
        requests.add('${request.method} ${request.uri}');
        if (request.uri.path == '/submit') {
          postBody = await utf8.decoder.bind(request).join();
          request.response.statusCode = HttpStatus.found;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            '/done?name=redirect',
          );
          await request.response.close();
          return;
        }
        if (request.uri.path == '/done') {
          resultMethod = request.method;
          request.response.write('done=${request.uri.queryParameters['name']}');
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      };

      final response = await HttpClient().client.post<String>(
        '$baseUrl/submit',
        data: 'name=redirect',
        options: Options(
          responseType: ResponseType.plain,
          headers: <String, dynamic>{
            Headers.contentTypeHeader:
                'application/x-www-form-urlencoded; charset=utf-8',
          },
        ),
      );

      expect(response.data, 'done=redirect');
      expect(response.realUri.toString(), '$baseUrl/done?name=redirect');
      expect(postBody, 'name=redirect');
      expect(resultMethod, 'GET');
      expect(response.extra['_manualRedirectChain'], <String>[
        '$baseUrl/done?name=redirect',
      ]);
      expect(requests, <String>['POST /submit', 'GET /done?name=redirect']);
    },
  );

  test(
    'HttpClient sends a 302 response cookie once on the same-origin redirect',
    () async {
      final startUri = Uri.parse('$baseUrl/start');
      final cookieJar = NetworkService().cookieJar;
      await cookieJar.delete(startUri, true);
      addTearDown(() => cookieJar.delete(startUri, true));

      final requests = <String>[];
      List<String>? redirectedCookieHeaders;
      requestHandler = (request) async {
        requests.add('${request.method} ${request.uri}');
        if (request.uri.path == '/start') {
          request.response.statusCode = HttpStatus.found;
          request.response.headers
            ..set(HttpHeaders.locationHeader, '/done')
            ..set(HttpHeaders.setCookieHeader, 'sid=redirect; Path=/');
          await request.response.close();
          return;
        }
        if (request.uri.path == '/done') {
          redirectedCookieHeaders = List<String>.from(
            request.headers[HttpHeaders.cookieHeader] ?? const <String>[],
          );
          request.response.write('redirect complete');
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      };

      final response = await HttpClient().client.get<String>(
        startUri.toString(),
        options: Options(
          followRedirects: false,
          persistentConnection: false,
          responseType: ResponseType.plain,
        ),
      );

      final redirectedCookies = (redirectedCookieHeaders ?? const <String>[])
          .expand((header) => header.split(';'))
          .map((cookie) => cookie.trim())
          .where((cookie) => cookie.isNotEmpty)
          .toList();
      expect(response.data, 'redirect complete');
      expect(response.realUri.toString(), '$baseUrl/done');
      expect(response.extra['_manualRedirectChain'], <String>['$baseUrl/done']);
      expect(requests, <String>['GET /start', 'GET /done']);
      expect(
        redirectedCookies.where((cookie) => cookie == 'sid=redirect'),
        hasLength(1),
      );
    },
  );

  test(
    'HttpClient stops a redirect loop after visiting each URI once',
    () async {
      final requests = <String>[];
      requestHandler = (request) async {
        requests.add('${request.method} ${request.uri}');
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set(
          HttpHeaders.locationHeader,
          request.uri.path == '/loop-a' ? '/loop-b' : '/loop-a',
        );
        await request.response.close();
      };

      await expectLater(
        HttpClient().client.get<void>(
          '$baseUrl/loop-a',
          options: Options(followRedirects: false),
        ),
        throwsA(isA<DioException>()),
      );

      expect(requests, <String>['GET /loop-a', 'GET /loop-b']);
    },
  );
}

/// 在網址是 [sourceUrl]（測試的網站，在本機）的書源的工作裡跑 [body]
/// （ADR 0089）。
Future<T> _asLocalSource<T>(String sourceUrl, Future<T> Function() body) =>
    SourceNetPolicy.run(SourceNetPolicy.forSourceUrl(sourceUrl), body);
