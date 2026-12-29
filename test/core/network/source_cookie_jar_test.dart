import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/network/secret_text.dart';
import 'package:night_reader/core/network/source_cookie_jar.dart';

/// 書源的 Cookie 檔：重開 App 後，登入的網站照樣是登入的。
void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('nr-source-cookies');
    addTearDown(() => directory.delete(recursive: true));
  });

  /// 每開一次就像重開一次 App：記憶體是空的，只剩檔案。
  SourceCookieJar open() => SourceCookieJar(directory.path);

  Uri site(String name) => Uri.parse('https://$name.example/');

  Future<Map<String, String>> cookiesOf(CookieJar jar, String name) async => {
    for (final cookie in await jar.loadForRequest(site(name)))
      cookie.name: cookie.value,
  };

  test('很多網站同時回 Cookie（搜尋）：重開後每個網站的都還在', () async {
    // 原本的寫法不是每次都壞，多跑幾輪。
    for (var round = 0; round < 40; round++) {
      final jar = open();
      await jar.deleteAll();
      await jar.saveFromResponse(site('login'), [Cookie('sid', 'signed-in')]);
      await Future.wait([
        for (var i = 0; i < 100; i++)
          jar.saveFromResponse(site('s$i'), [Cookie('visit', '$i')]),
      ]);

      final reopened = open();
      expect(await cookiesOf(reopened, 'login'), {
        'sid': 'signed-in',
      }, reason: '第 $round 輪');
      for (var i = 0; i < 100; i++) {
        expect(await cookiesOf(reopened, 's$i'), {
          'visit': '$i',
        }, reason: '第 $round 輪');
      }
    }
  });

  test('重開後還沒讀過這個網站就收到它的 Cookie（轉址過去）：先前的登入留著', () async {
    await open().saveFromResponse(site('a'), [Cookie('sid', 'signed-in')]);

    await open().saveFromResponse(site('a'), [Cookie('last', '1')]);

    expect(await cookiesOf(open(), 'a'), {'sid': 'signed-in', 'last': '1'});
  });

  test('重開後第一次用就同時收到好幾個回應：每個 Cookie 都存到', () async {
    await open().saveFromResponse(site('a'), [Cookie('sid', 'signed-in')]);
    final jar = open();

    await Future.wait([
      for (var i = 0; i < 8; i++)
        jar.saveFromResponse(site('a'), [Cookie('c$i', '$i')]),
      for (var i = 0; i < 8; i++)
        jar.saveFromResponse(site('b$i'), [Cookie('visit', '$i')]),
    ]);

    final saved = {'sid': 'signed-in', for (var i = 0; i < 8; i++) 'c$i': '$i'};
    expect(await cookiesOf(jar, 'a'), saved);
    final reopened = open();
    expect(await cookiesOf(reopened, 'a'), saved);
    for (var i = 0; i < 8; i++) {
      expect(await cookiesOf(reopened, 'b$i'), {'visit': '$i'});
    }
  });

  test('登出緊接著重新登入：留下的是新的', () async {
    final jar = open();
    await jar.saveFromResponse(site('a'), [Cookie('old', '1')]);

    await Future.wait([
      jar.saveFromResponse(site('a'), [Cookie('old', '2')]),
      jar.delete(site('a'), true),
      jar.saveFromResponse(site('a'), [Cookie('sid', 'new')]),
    ]);

    expect(await cookiesOf(open(), 'a'), await cookiesOf(jar, 'a'));
    expect((await cookiesOf(open(), 'a'))['sid'], 'new');
  });

  for (final all in [false, true]) {
    test('重開後第一次讀到一半就登出：舊的登入不會放回來，全部清除 $all', () async {
      await open().saveFromResponse(site('a'), [Cookie('sid', 'signed-in')]);
      for (final saving in [false, true]) {
        final jar = open();
        // 先開好罐子，下面兩件事才會交錯。
        await jar.loadForRequest(site('other'));
        await Future.wait([
          saving
              ? jar.saveFromResponse(site('a'), [Cookie('extra', '1')])
              : jar.loadForRequest(site('a')),
          all ? jar.deleteAll() : jar.delete(site('a'), true),
        ]);
        expect((await cookiesOf(jar, 'a'))['sid'], isNull);
        expect((await cookiesOf(open(), 'a'))['sid'], isNull);
        await open().saveFromResponse(site('a'), [Cookie('sid', 'signed-in')]);
      }
    });
  }

  test('以前寫壞的檔：那個網站當成沒登入，請求照樣送得出去', () async {
    await open().saveFromResponse(site('a'), [Cookie('sid', 'signed-in')]);
    final file = directory
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((file) => file.path.endsWith('a.example'));
    file.writeAsStringSync('${file.readAsStringSync()}"]');

    final jar = open();
    expect(await cookiesOf(jar, 'a'), isEmpty);
    await jar.saveFromResponse(site('a'), [Cookie('sid', 'again')]);
    expect(await cookiesOf(open(), 'a'), {'sid': 'again'});
  });

  test('重開後從檔案讀回來的 Cookie，一條一條看得到（遮登入資料、比對登入都這樣讀）', () async {
    await open().saveFromResponse(site('a'), [Cookie('sid', 'signed-in')]);

    final jar = open();
    await jar.loadForRequest(site('a'));

    expect(
      [
        for (final byName in jar.hostCookies['a.example']!.values)
          for (final saved in byName.values) saved.cookie.value,
      ],
      ['signed-in'],
    );
  });

  test('AI 工作時連到一個網站：同網站其他子網域存著的也記進要遮的', () async {
    for (final (host, value) in [
      ('m.a.example', 'mobile-login'),
      ('www.a.example', 'desktop-login'),
      ('b.example', 'other-login'),
    ]) {
      await open().saveFromResponse(Uri.parse('https://$host/'), [
        Cookie('sid', value),
      ]);
    }
    final noted = <String>{};
    final jar = open();
    await jar.loadForRequest(Uri.parse('https://b.example/'));
    final stop = watchSecrets(noted);
    addTearDown(stop);

    await jar.loadForRequest(Uri.parse('https://m.a.example/page'));

    expect(noted, {'mobile-login', 'desktop-login'});
  });

  test('讀進整個網站：還沒用過的子網域也讀進來，別的網站不動', () async {
    Future<void> save(String host) => open().saveFromResponse(
      Uri.parse('https://$host/'),
      [Cookie('sid', 'signed-in')],
    );
    await save('a.example');
    await save('m.a.example');
    await save('ba.example');

    final jar = open();
    await jar.loadSites({'a.example'});

    expect(jar.hostCookies.keys, unorderedEquals(['a.example', 'm.a.example']));
  });

  test('一個子網域的檔一時讀不到：其他的照樣讀進來，錯誤交給呼叫端', () async {
    for (final host in ['bad.a.example', 'm.a.example']) {
      await open().saveFromResponse(Uri.parse('https://$host/'), [
        Cookie('sid', 'signed-in'),
      ]);
    }
    final file = directory
        .listSync(recursive: true)
        .whereType<File>()
        .singleWhere((file) => file.path.endsWith('bad.a.example'));
    await Process.run('chmod', ['000', file.path]);
    final jar = open();

    await expectLater(
      jar.loadSites({'a.example'}),
      throwsA(isA<FileSystemException>()),
    );
    expect(jar.hostCookies.keys, ['m.a.example']);
  }, skip: Platform.isWindows ? 'Windows 沒有 chmod' : false);
}
