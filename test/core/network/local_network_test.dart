import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/analyze_url.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/local_network.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/network/source_tls.dart';
import 'package:night_reader/core/network/source_webview_guard.dart';

import '../../test_helper.dart';

class _MinimalServicesBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {
  static _MinimalServicesBinding? _instance;

  static _MinimalServicesBinding ensureInitialized() {
    return _instance ??= _MinimalServicesBinding();
  }
}

/// 書源只有網址本身在本機或區域網路的，才連得到本機與區域網路（ADR 0089）。
/// 測試的網站在本機（127.0.0.1）：網址在外面的書源連它都會被擋；查 DNS 換成
/// 假的（[lookupHost]），查到的位址照樣經過檢查。
void main() {
  setupTestDI();
  _MinimalServicesBinding.ensureInitialized();

  late HttpServer server;
  late String home;
  final paths = <String>[];
  final lookups = <String>[];

  setUpAll(() async {
    await NetworkService().init(ephemeral: true);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    home = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      paths.add(request.uri.path);
      final response = request.response;
      switch (request.uri.path) {
        case '/to-loopback':
          await response.redirect(Uri.parse('$home/secret'));
        case '/to-home':
          await response.redirect(
            Uri.parse('http://home.test:${server.port}/secret'),
          );
        case '/to-int':
          await response.redirect(
            Uri.parse('http://2130706433:${server.port}/secret'),
          );
        case '/to-hex':
          await response.redirect(
            Uri.parse('http://0x7f.0.0.1:${server.port}/secret'),
          );
        case '/to-short':
          await response.redirect(
            Uri.parse('http://127.1:${server.port}/secret'),
          );
        default:
          response.write('書庫');
          await response.close();
      }
    });
  });
  tearDownAll(() => server.close(force: true));

  setUp(() {
    paths.clear();
    lookups.clear();
    lookupHost = (host) async {
      lookups.add(host);
      return switch (host) {
        'home.test' => [InternetAddress('192.168.1.20')],
        // 外面一個、家裡一個：連線可能落到家裡那個。
        'mixed.test' => [
          InternetAddress('93.184.216.34'),
          InternetAddress.loopbackIPv4,
        ],
        _ => [InternetAddress('93.184.216.34')],
      };
    };
  });
  tearDown(() => lookupHost = InternetAddress.lookup);

  group('this phone and the home network are', () {
    for (final address in [
      '0.0.0.0',
      '127.0.0.1',
      '10.0.0.1',
      '100.64.0.1',
      '169.254.169.254',
      '172.16.0.1',
      '172.31.255.255',
      '192.168.1.1',
      '224.0.0.251',
      '255.255.255.255',
      '::',
      '::1',
      '::ffff:127.0.0.1',
      '::ffff:192.168.1.1',
      '::127.0.0.1',
      '64:ff9b::a00:1', // NAT64 的 10.0.0.1
      '64:ff9b:1::1',
      '2002:c0a8:101::1', // 6to4 的 192.168.1.1
      'fd00::1',
      'fe80::1',
      'ff02::1',
    ]) {
      test(address, () {
        expect(isLocalNetworkAddress(InternetAddress(address)), isTrue);
      });
    }
  });

  group('outside are', () {
    for (final address in [
      '8.8.8.8',
      '93.184.216.34',
      '100.128.0.1',
      '172.32.0.1',
      '192.169.0.1',
      '2606:4700:4700::1111',
      '::ffff:8.8.8.8',
      '64:ff9b::808:808', // NAT64 的 8.8.8.8
      '2002:808:808::1',
    ]) {
      test(address, () {
        expect(isLocalNetworkAddress(InternetAddress(address)), isFalse);
      });
    }
  });

  test('a source reaches the home network when its own url is there', () {
    for (final url in [
      'http://127.0.0.1:1122',
      '192.168.1.5',
      'http://[::1]:8080/',
      'http://[fd00::1]',
      'http://localhost:5000',
      'http://my-nas:5000/book',
      'https://nas.local',
      'http://books.lan/',
      'http://shelf.home.arpa',
      'http://srv.internal',
      // 系統與瀏覽器接受的 IPv4 寫法；只看點分十進位會漏掉。
      'http://127.1',
      'http://0177.0.0.1',
      'http://2130706433',
      'http://0x7f.0.0.1',
      'http://0x7f000001',
      'http://127.0.0.1.',
      'http://[::ffff:127.0.0.1]',
    ]) {
      expect(isLocalNetworkSourceUrl(url), isTrue, reason: url);
      expect(SourceNetPolicy.forSourceUrl(url), SourceNetPolicy.anyNetwork);
    }
    // 只看網址寫的，不查 DNS：指到家裡的網域洗不成區域網路的書源。
    for (final url in [
      'https://www.example.com',
      'http://192.168.1.5.example.com',
      'https://home.test',
      '',
    ]) {
      expect(isLocalNetworkSourceUrl(url), isFalse, reason: url);
    }
    expect(lookups, isEmpty);
    expect(SourceNetPolicy.forSourceUrl(null), SourceNetPolicy.publicOnly);
  });

  test('non-standard IPv4 spellings count as this phone without DNS', () async {
    for (final host in [
      '127.1',
      '0177.0.0.1',
      '2130706433',
      '0x7f.0.0.1',
      '0x7f000001',
      '127.0.0.1.',
      '::ffff:127.0.0.1',
    ]) {
      await expectLater(
        publicAddressesOf(host),
        throwsA(isA<LocalNetworkBlockedException>()),
        reason: host,
      );
    }
    expect(lookups, isEmpty, reason: 'IP 字面值不查 DNS');
  });

  group('a source on the internet', () {
    final outside = BookSource(
      bookSourceUrl: 'https://site.test',
      bookSourceName: '外面',
    );

    test('tries a home address once and says why', () async {
      Object? error;
      try {
        await AnalyzeUrl(
          'http://home.test:${server.port}/a',
          source: outside,
        ).getStrResponse();
      } catch (e) {
        error = e;
      }
      expect(userErrorReason(error!), '這個書源不能連到區域網路（home.test）');
      expect(lookups, ['home.test'], reason: '不重試');
    });

    test('cannot reach this phone by an IPv4 address inside IPv6', () async {
      await expectLater(
        AnalyzeUrl(
          'http://[::ffff:127.0.0.1]:${server.port}/a',
          source: outside,
        ).getStrResponse(),
        throwsA(
          predicate((Object e) => userErrorReason(e).contains('不能連到區域網路')),
        ),
      );
      expect(paths, isEmpty);
    });

    test('cannot reach a host that has any address at home', () async {
      await expectLater(
        AnalyzeUrl(
          'http://mixed.test:${server.port}/a',
          source: outside,
        ).getStrResponse(),
        throwsA(
          predicate(
            (Object e) => userErrorReason(e) == '這個書源不能連到區域網路（mixed.test）',
          ),
        ),
      );
      expect(paths, isEmpty);
    });

    test('is stopped at a redirect to the home network', () async {
      // site.test 是外面的網站（這裡接到本機的測試網站），轉址到家裡的
      // 那一跳照樣檢查。
      final dio = Dio()
        ..httpClientAdapter = IOHttpClientAdapter(
          createHttpClient: () => sourceHttpClient()
            ..connectionFactory = (uri, proxyHost, proxyPort) =>
                uri.host == 'site.test'
                ? Socket.startConnect(InternetAddress.loopbackIPv4, server.port)
                : guardedConnection(uri, proxyHost, proxyPort),
        );
      addTearDown(dio.close);
      for (final (path, host) in [
        ('/to-loopback', '127.0.0.1'),
        ('/to-home', 'home.test'),
        ('/to-int', '2130706433'),
        ('/to-hex', '0x7f.0.0.1'),
        ('/to-short', '127.1'),
      ]) {
        await expectLater(
          dio.get<String>('http://site.test:${server.port}$path'),
          throwsA(
            predicate(
              (Object e) => userErrorReason(e) == '這個書源不能連到區域網路（$host）',
            ),
          ),
          reason: path,
        );
      }
      expect(paths, [
        '/to-loopback',
        '/to-home',
        '/to-int',
        '/to-hex',
        '/to-short',
      ], reason: '沒有連到 /secret');
    });

    test(
      'pinned public-only also stops a redirect when the source is at home',
      () async {
        final dio = Dio()
          ..httpClientAdapter = IOHttpClientAdapter(
            createHttpClient: () => sourceHttpClient()
              ..connectionFactory = (uri, proxyHost, proxyPort) =>
                  uri.host == 'site.test'
                  ? Socket.startConnect(
                      InternetAddress.loopbackIPv4,
                      server.port,
                    )
                  : guardedConnection(uri, proxyHost, proxyPort),
          );
        addTearDown(dio.close);
        await SourceNetPolicy.run(SourceNetPolicy.publicOnlyPinned, () async {
          expect(
            SourceNetPolicy.forSourceUrl('http://192.168.1.20'),
            SourceNetPolicy.publicOnlyPinned,
            reason: '貼網址找書時不因書源在區域網路而放寬',
          );
          await expectLater(
            dio.get<String>('http://site.test:${server.port}/to-home'),
            throwsA(
              predicate(
                (Object e) => userErrorReason(e) == '這個書源不能連到區域網路（home.test）',
              ),
            ),
            reason: '轉址的每一跳都照固定下來的規則',
          );
        });
        expect(paths, ['/to-home'], reason: '沒有連到 /secret');
      },
    );

    test('does not open background pages at home', () async {
      for (final url in [
        'http://192.168.1.1/',
        'http://home.test/',
        'https://mixed.test/',
      ]) {
        expect(
          await backgroundPageBlocked(url, policy: SourceNetPolicy.publicOnly),
          isA<LocalNetworkBlockedException>(),
          reason: url,
        );
      }
      expect(
        await backgroundPageBlocked(
          'https://site.test/',
          policy: SourceNetPolicy.publicOnly,
        ),
        isNull,
      );
      // 中文網域查的是 punycode，不是 `Uri` 百分比編碼後的樣子。
      lookups.clear();
      expect(
        await backgroundPageBlocked(
          'https://例子.tw/',
          policy: SourceNetPolicy.publicOnly,
        ),
        isNull,
      );
      expect(lookups, ['xn--fsqu00a.tw']);
      // 查不到位址的也不開：WebView 自己再查時可能查到家裡。
      lookupHost = (_) async => throw const SocketException('查不到');
      expect(
        await backgroundPageBlocked(
          'https://gone.test/',
          policy: SourceNetPolicy.publicOnly,
        ),
        isNotNull,
      );
    });
  });

  test(
    'a first address that never answers does not hold up the next one',
    () async {
      // 10.255.255.1 沒有人回（或馬上連不上）：照系統的做法，等一下就同時試
      // 下一個位址，不卡到逾時。
      final task = connectToAny([
        InternetAddress('10.255.255.1'),
        InternetAddress.loopbackIPv4,
      ], server.port);
      final socket = await task.socket.timeout(const Duration(seconds: 3));
      addTearDown(socket.destroy);
      expect(socket.remoteAddress, InternetAddress.loopbackIPv4);
    },
  );

  test('a source whose url is at home reaches it', () async {
    final response = await AnalyzeUrl(
      '$home/a',
      source: BookSource(bookSourceUrl: home, bookSourceName: '家裡'),
    ).getStrResponse();
    expect(response.body, '書庫');
    expect(
      await backgroundPageBlocked(
        'http://home.test/',
        policy: SourceNetPolicy.anyNetwork,
      ),
      isNull,
    );
  });
}
