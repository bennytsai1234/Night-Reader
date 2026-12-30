import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart' show SqliteException;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/diagnostics/crash_trail.dart';

import '../../support/settle_io.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('crash_trail');
    CrashTrail.resetForTesting();
  });

  tearDown(() async {
    // 正在寫的那一次寫完才刪資料夾：Windows 刪不掉開著的檔案。
    await CrashTrail.flushForTesting();
    CrashTrail.resetForTesting();
    await directory.delete(recursive: true);
  });

  test('a burst of logs does not push the actions out', () {
    CrashTrail.action('按了停止：修復異常書源');
    for (var i = 0; i < 200; i++) {
      CrashTrail.log('書源訊息 $i');
    }

    final text = CrashTrail.render();
    expect(text, contains('按了停止：修復異常書源'));
    expect(text, contains('書源訊息 199'));
    expect(text, isNot(contains('書源訊息 139')));
    expect('書源訊息 '.allMatches(text), hasLength(CrashTrail.maxLogs));
  });

  test('errors are kept apart from the logs, and only actions and errors go '
      'into a crash log', () {
    AppLog.e('書源 isolate 未處理的錯誤: StateError');
    AppLog.put('讀快取失敗', error: const FormatException('壞掉的 JSON'));
    for (var i = 0; i < 200; i++) {
      AppLog.d('書源訊息 $i');
    }

    final all = CrashTrail.render();
    expect(all, contains('書源 isolate 未處理的錯誤: StateError'));
    expect(all, contains('讀快取失敗: FormatException: 壞掉的 JSON'));
    expect(all, contains('書源訊息 199'));

    final forCrash = CrashTrail.renderForCrash();
    expect(forCrash, contains('書源 isolate 未處理的錯誤: StateError'));
    expect(forCrash, isNot(contains('書源訊息')));
  });

  test('an error keeps the top of its stack, so it shows where it broke', () {
    AppLog.e(
      '書源校驗失敗 [某書源]',
      error: StateError('壞了'),
      stackTrace: StackTrace.fromString(
        '#0      SourceChecker._run (package:night_reader/a.dart:10:3)\n'
        '#1      SourceChecker.run (package:night_reader/a.dart:20:5)\n'
        '#2      _checkTask (package:night_reader/b.dart:30:7)\n'
        '#3      Worker.run (package:night_reader/c.dart:40:9)\n',
      ),
    );

    final line = CrashTrail.renderForCrash()
        .split('\n')
        .firstWhere((line) => line.contains('書源校驗失敗'));
    expect(line, contains('Bad state: 壞了'));
    expect(line, contains('a.dart:10:3'));
    expect(line, contains('b.dart:30:7'));
    expect(line, isNot(contains('c.dart')));
  });

  test('the logs section is cut from what was stored, old or new layout', () {
    const stored =
        '開啟夜讀：2026-11-18 10:00:00\n\n'
        '--- 最近的動作 ---\n10:00:01 回到前景\n\n'
        '--- 最近的錯誤 ---\n10:00:02 讀快取失敗\n\n'
        '--- 最近的日誌 ---\n10:00:03 書源訊息';
    expect(
      CrashTrail.withoutLogs(stored),
      allOf(contains('回到前景'), contains('讀快取失敗'), isNot(contains('書源訊息'))),
    );
    // 這一版之前存的沒有錯誤那段。
    const old =
        '開啟夜讀：2026-11-18 10:00:00\n\n'
        '--- 最近的動作 ---\n10:00:01 回到前景\n\n'
        '--- 最近的日誌 ---\n10:00:03 書源訊息';
    expect(
      CrashTrail.withoutLogs(old),
      allOf(contains('回到前景'), isNot(contains('書源訊息'))),
    );
  });

  test(
    'the App log shows this time and last time; clearing empties both',
    () async {
      await CrashTrail.start(directory);
      CrashTrail.action('開始校驗書源（199 個）');
      await CrashTrail.flushForTesting();
      CrashTrail.resetForTesting();
      await CrashTrail.start(directory);
      CrashTrail.action('系統播放按了 播放');

      final text = CrashTrail.renderWithPrevious();
      expect(text.indexOf('系統播放按了 播放'), lessThan(text.indexOf('=== 上次開啟 ===')));
      expect(
        text.indexOf('=== 上次開啟 ==='),
        lessThan(text.indexOf('開始校驗書源（199 個）')),
      );

      await CrashTrail.clear();
      expect(CrashTrail.renderWithPrevious(), isEmpty);
      expect(
        File('${directory.path}/${CrashTrail.fileName}').readAsStringSync(),
        isNot(contains('系統播放按了')),
      );
    },
  );

  test('a line that only mentions the logs header does not move the cut', () {
    const stored =
        '開啟夜讀：2026-11-18 10:00:00\n\n'
        '--- 最近的動作 ---\n10:00:01 開始 AI 修復：--- 最近的日誌 --- 書源\n\n'
        '--- 最近的錯誤 ---\n10:00:02 讀快取失敗\n\n'
        '--- 最近的日誌 ---\n10:00:03 書源訊息';
    final cut = CrashTrail.withoutLogs(stored);
    expect(cut, contains('開始 AI 修復：--- 最近的日誌 --- 書源'));
    expect(cut, contains('讀快取失敗'));
    expect(cut, isNot(contains('書源訊息')));
  });

  test('nothing recorded shows no App log, and an empty last time is '
      'not shown as one', () async {
    expect(CrashTrail.renderWithPrevious(), isEmpty);

    await CrashTrail.start(directory);
    await CrashTrail.flushForTesting();
    CrashTrail.resetForTesting();
    await CrashTrail.start(directory);
    expect(CrashTrail.previous, isNull);
    expect(CrashTrail.renderWithPrevious(), isEmpty);
  });

  test('clearing reports a write that did not land', () async {
    await CrashTrail.start(directory);
    CrashTrail.action('開始校驗書源（199 個）');
    await CrashTrail.flushForTesting();
    // 暫存檔的位置被一個資料夾佔著：寫不進去。
    Directory('${directory.path}/${CrashTrail.fileName}.tmp').createSync();

    await expectLater(CrashTrail.clear(), throwsA(isA<FileSystemException>()));
    expect(
      File('${directory.path}/${CrashTrail.fileName}').readAsStringSync(),
      contains('開始校驗書源（199 個）'),
    );
    Directory('${directory.path}/${CrashTrail.fileName}.tmp').deleteSync();
  });

  test('a long or multi-line log is cut to one short line', () {
    CrashTrail.log('第一行\n第二行${'字' * 500}');

    final line = CrashTrail.render()
        .split('\n')
        .firstWhere((line) => line.contains('第一行'));
    expect(line, contains('第一行 第二行'));
    expect(line.length, lessThan(CrashTrail.maxLineLength + 20));
  });

  test('login details in URLs and headers are masked', () {
    CrashTrail.log(
      'Network Request: [GET] https://user:pass@example.com/api'
      '?q=夜雨&token=abc123&page=2&Password=hunter2',
    );
    CrashTrail.log('書源標頭 {"Cookie": "sid=xyz; uid=42", "User-Agent": "夜讀"}');
    CrashTrail.log('Authorization: Bearer secret-value');

    final text = CrashTrail.render();
    for (final secret in [
      'user:pass',
      'abc123',
      'hunter2',
      'sid=xyz',
      'uid=42',
      'secret-value',
    ]) {
      expect(text, isNot(contains(secret)));
    }
    expect(text, contains('q=夜雨'));
    expect(text, contains('page=2'));
    expect(text, contains('"User-Agent": "夜讀"'));
  });

  /// 登入值不會進紀錄，[kept] 這些查問題要看的還在。
  void expectMasked(
    String line, {
    required List<String> secrets,
    List<String> kept = const [],
  }) {
    CrashTrail.resetForTesting();
    CrashTrail.log(line);
    final text = CrashTrail.render();
    for (final secret in secrets) {
      expect(text, isNot(contains(secret)), reason: line);
    }
    for (final part in kept) {
      expect(text, contains(part), reason: line);
    }
  }

  test('login values are masked however the text writes them', () {
    // JSON、跳脫過的 JSON、JS 物件與 Dart 的 Map。
    expectMasked(
      '網站回了 {"code":401,"data":{"access_token":"abc\\"123","msg":"過期"}}',
      secrets: ['abc', '123'],
      kept: ['"code":401', '"msg":"過期"'],
    );
    expectMasked(
      r'header: {\"X-Auth-Token\":\"tok-1\",\"Cookie\":\"sid=ck-1; b=ck-2\"}',
      secrets: ['tok-1', 'ck-1', 'ck-2'],
    );
    expectMasked(
      "{username: 'reader-1', password: 'pw-1,2', page: 3}",
      secrets: ['reader-1', 'pw-1', ',2'],
      kept: ['page: 3'],
    );
    expectMasked(
      '{user-agent: 夜讀, refresh_token: rt-1, accept: text/html}',
      secrets: ['rt-1'],
      kept: ['user-agent: 夜讀', 'accept: text/html'],
    );
    // 表單的第一格前面沒有 ?、&。
    expectMasked(
      '送出 password=pw-1&page=2',
      secrets: ['pw-1'],
      kept: ['page=2'],
    );
    expectMasked(
      'GET https://a.test/api?refresh_token=rt-1&client_secret=cs-1&q=夜雨',
      secrets: ['rt-1', 'cs-1'],
      kept: ['q=夜雨'],
    );
    expectMasked('帶了 Bearer abcdefgh12345678', secrets: ['abcdefgh']);
    expectMasked('Cookie: a="ck-1"; b=ck-2', secrets: ['ck-1', 'ck-2']);
  });

  test('每種登入欄位接哪一種寫法都遮，前面有沒有別的字都一樣', () {
    const names = [
      'token', 'refresh_token', 'X-Auth-Token', 'password', 'passwd', 'pwd', //
      'secret', 'session_id', 'sessionId', 'signature', 'api_key', 'apikey',
      'credential', 'credentials', 'cookie', 'authorization', 'username',
      'auth', 'sid', 'ticket', 'sign', 'account', 'pass', 'phone', 'telephone',
      'mobile', 'email', 'TOKEN', 'Email', '帳號', '账号', '密碼', '密码',
    ];
    for (final name in names) {
      for (final text in [
        '$name=hidden9',
        '檢查更新失敗 https://a.test/?q=1&$name=hidden9',
        '{"$name":"hidden9"}',
        "{'$name' : 'hidden9'}",
        '{$name: hidden9}',
        '{$name : hidden9}',
        '{$name\n: hidden9}',
        r'{\"'
            '$name'
            r'\":\"hidden9\"}',
      ]) {
        expect(
          CrashTrail.redact(text),
          isNot(contains('hidden9')),
          reason: text,
        );
      }
    }
  });

  test('login values inside an encoded link are masked', () {
    expectMasked(
      '處理外部連結: legado://import/bookSource?src=https%3A%2F%2Fme%3Apw-1%40'
      'a.test%2Fs.json%3Ftoken%3Dtok-1%26page%3D2',
      secrets: ['pw-1', 'tok-1'],
      kept: ['a.test%2Fs.json', 'page%3D2'],
    );
  });

  test('proxy accounts and passwords with an @ are masked', () {
    expectMasked(
      '代理 socks5://10.0.0.1:1080@me-1@pw-1 連不上',
      secrets: ['me-1', 'pw-1'],
      kept: ['連不上'],
    );
    expectMasked(
      'https://me-1:p@w-1@a.test/dav 沒有回應',
      secrets: ['me-1', 'w-1'],
      kept: ['沒有回應'],
    );
  });

  test('what a source puts after a URL is left out, the URL stays', () {
    expectMasked(
      'java.ajax(https://a.test/login,{"method":"POST","body":"u=me-1&p={x}pw-1",'
      '"headers":{"X-Id":"id-1"}}) error 逾時',
      secrets: ['me-1', 'pw-1', 'id-1'],
      kept: ['https://a.test/login', 'error 逾時'],
    );
    // 截斷的選項找不到結尾，後面都不留。
    expectMasked(
      'https://a.test/login , {"body":"u=me-1',
      secrets: ['me-1'],
      kept: ['https://a.test/login'],
    );
  });

  test('an error that carries a whole page is masked before it is cut', () {
    expectMasked(
      '網站回了 {"token":"${'tok-1' * 1500}"} ${'字' * 5000}',
      secrets: ['tok-1'],
      kept: ['網站回了'],
    );
  });

  test('ordinary messages are left as they are', () {
    for (final line in [
      'SyntaxError: unexpected token in expression: 0',
      '備份略過讀不懂的 Cookie 檔 a.test: FormatException',
      '{"max_tokens":1234,"tokens":56,"key":"夜雨"}',
      'GET https://a.test/search?key=夜雨&page=2&code=7',
      '同步各類耗時（ms）：shelf=12、marks=3',
      'https://a.test/a, https://a.test/b',
      'https://a.test/@author/12?mail=x@y',
    ]) {
      expect(CrashTrail.redact(line), line);
    }
  });

  test(
    'a format error keeps its reason and place, not what was read',
    () async {
      Object errorOf(void Function() body) {
        try {
          body();
        } catch (error) {
          return error;
        }
        fail('應該要丟出錯誤');
      }

      final json = errorOf(() => jsonDecode('{"note":"合成備忘",\n "a": 合成正文}'));
      AppLog.w('讀不懂：$json');
      AppLog.e('讀取失敗: $json', error: json);
      // 沒寫位置的錯誤把讀到的內容直接接在下一行。
      AppLog.w('讀不懂：${const FormatException('有一筆格式不對', '合成登入\n合成密碼')}');
      // Dart 送出請求前檢查標頭，把整個值寫進錯誤的說明裡。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final client = HttpClient();
      final request = await client.get('127.0.0.1', server.port, '/');
      final header = errorOf(() => request.headers.set('X-Id', 'id"合成標頭'));
      request.abort();
      client.close(force: true);
      await server.close(force: true);
      AppLog.e('Network Error: $header', error: header);

      final text = CrashTrail.render();
      expect(text, isNot(contains('合成')));
      expect(text, isNot(contains('id"')));
      expect(text, contains('讀不懂：FormatException: Unexpected character (at '));
      expect(
        text,
        contains('讀取失敗: FormatException: Unexpected character (at '),
      );
      expect(text, contains('FormatException: 有一筆格式不對'));
      expect(text, contains('Invalid HTTP header field value: *** (at '));
    },
  );

  test(
    'a header value cut off before its closing quote is masked too',
    () async {
      const reason = 'FormatException: Invalid HTTP header field value:';
      final cookie = 'SESS=${'合成值' * 300}';
      // 舊版截到固定字數就存，結尾的引號不在了。
      File('${directory.path}/${CrashTrail.fileName}').writeAsStringSync(
        'session 1000\n--- 最近的日誌 ---\n'
        '12:00:00 讀不到: $reason "${cookie.substring(0, 250)}…\n'
        '12:00:01 接著的紀錄\n',
      );
      await CrashTrail.start(directory);
      final stored = CrashTrail.previous!.text;
      expect(stored, isNot(contains('SESS')));
      expect(stored, contains('$reason ***'));
      expect(stored, contains('12:00:01 接著的紀錄'));

      // 這一版先截開頭再遮，很長的值一樣沒有結尾的引號。
      AppLog.w('讀不到: $reason "${cookie * 6}" (at character 6)\n原文');
      expect(CrashTrail.render(), contains('讀不到: $reason ***'));
      expect(CrashTrail.render(), isNot(contains('SESS')));
    },
  );

  test('keys written with a dash, in Chinese or as a header are masked', () {
    for (final line in [
      'GET https://a.test/x?api-key=合成值&page=2',
      '書源訊息: {"X-Api-Key":"合成值"}',
      '書源訊息: {"账号":"合成值","密码":"合成值"}',
      '書源訊息: {"帳號":"合成值","密碼":"合成值"}',
      '書源訊息: 密码=合成值',
      '書源訊息: {"telephone":"合成值"}',
      '書源訊息: user=a&pass=合成值',
      'X-API-Key: 合成值',
    ]) {
      expect(CrashTrail.redact(line), isNot(contains('合成值')), reason: line);
      expect(CrashTrail.redact(line), contains('***'), reason: line);
    }
  });

  test('a long line without spaces keeps its beginning', () {
    AppLog.w('書源回應: ${'字' * 5000}');
    expect(CrashTrail.render(), contains('字' * 200));
  });

  test('a typed text has a login only when a value is there', () {
    for (final text in [
      '把 https://a.test/book, {"webView":true} 建成書源',
      '幫我建立書源 https://a.test/,{"charset":"gbk"}',
      '建立書源 https://a.test/search?account=abc&email=',
      '建立替換規則 把 mobile=手機 換掉',
      '找書 {account: 會計}',
      '把 {sign: 1} 加到雷點',
    ]) {
      expect(CrashTrail.hasCredential(text), isFalse, reason: text);
    }
    for (final text in [
      '代理用 socks5://user:合成密碼@a.test:1',
      '建立書源 https://a.test/x?refresh_token=合成值',
      '用 {"X-Auth-Token":"合成值"} 建立書源',
      'https://a.test/,{"headers":{"Cookie":"SESS=合成值"}}',
      '標頭是 Bearer abc123def456',
    ]) {
      expect(CrashTrail.hasCredential(text), isTrue, reason: text);
    }
  });

  test(
    'what an older version stored is masked by the rules of today',
    () async {
      File('${directory.path}/${CrashTrail.fileName}').writeAsStringSync(
        'session 1000\n--- 最近的錯誤 ---\n'
        '12:00:00 讀不懂: FormatException: Unexpected character (at character 5) '
        '{"note":合成備忘} ^ ← #0 read\n'
        '12:00:01 讀不懂: FormatException: Unexpected character (at character 5) '
        '合成截斷…\n'
        '12:00:02 網站回了 {"token":"tok-1"}\n12:00:03 接著的錯誤\n',
      );
      await CrashTrail.start(directory);

      final text = CrashTrail.previous!.text;
      expect(text, isNot(contains('合成')));
      expect(text, isNot(contains('tok-1')));
      expect(text, contains('Unexpected character (at character 5)'));
      expect(text, contains('#0 read'));
      expect(text, contains('12:00:03 接著的錯誤'));
    },
  );

  test('what the reader wrote never lands in the log when a save fails', () {
    final error = SqliteException(
      extendedResultCode: 8,
      message: 'attempt to write a readonly database',
      causingStatement: 'UPDATE "highlights" SET "note" = ? WHERE "id" = ?',
      parametersToStatement: ['合成草稿\n第二行, parameters: 又一段', 300],
    );
    AppLog.e(
      '儲存標註失敗: $error',
      error: error,
      stackTrace: StackTrace.fromString('#0 save (package:a.dart:1:2)'),
    );
    AppLog.d('晚點再試: $error');

    final text = CrashTrail.render();
    expect(text, contains('儲存標註失敗: SqliteException(8)'));
    expect(text, contains('UPDATE "highlights"'));
    expect(text, contains('#0 save (package:a.dart:1:2)'));
    expect(text, isNot(contains('合成草稿')));
    expect(text, isNot(contains('第二行')));
    expect(text, isNot(contains('又一段')));
  });

  test(
    'what an older version stored is read back without the written values',
    () async {
      File('${directory.path}/${CrashTrail.fileName}').writeAsStringSync(
        'session 1000\n--- 最近的錯誤 ---\n'
        '12:00:00 存不進去: Causing statement: UPDATE "a" SET "x" = ?, '
        'parameters: 合成草稿 ← #0 save\n12:00:01 接著的錯誤\n',
      );
      await CrashTrail.start(directory);

      final text = CrashTrail.previous!.text;
      expect(text, contains('UPDATE "a"'));
      expect(text, contains('12:00:01 接著的錯誤'));
      expect(text, isNot(contains('合成草稿')));
    },
  );

  test('written values with lines that look like headers are all dropped', () {
    const stored =
        '=== Error Info ===\n'
        'Error: Causing statement: UPDATE "a" SET "x" = ?, parameters: 合成一\n'
        '--- 合成分隔 ---\n'
        '=== 合成標題 ===\n'
        '合成二\n'
        '\n=== StackTrace ===\n'
        '#0 save\n'
        '========================================';

    final text = CrashTrail.withoutStoredValues(stored);

    expect(text, isNot(contains('合成')));
    expect(text, contains('#0 save'));
    expect(text, endsWith('========================================'));
  });

  test('the next start reads back when the last session began, in '
      'milliseconds', () async {
    await CrashTrail.start(directory);
    CrashTrail.action('開始校驗書源（199 個）');
    await CrashTrail.flushForTesting();

    CrashTrail.resetForTesting();
    await CrashTrail.start(directory);

    final previous = CrashTrail.previous;
    expect(previous, isNotNull);
    // 崩潰記錄拿它跟系統的毫秒時間比，單位錯了（例如秒）就對不上。
    final now = DateTime.now().millisecondsSinceEpoch;
    expect(
      previous!.start,
      allOf(
        lessThanOrEqualTo(now),
        greaterThan(now - const Duration(hours: 1).inMilliseconds),
      ),
    );
  });

  // 倒數由測試接手，不看真的時間：寫檔多快看磁碟，機器忙時量秒數會誤報。
  // 看的是排了多久、有沒有重排；到期由測試按下。
  group('多久存一次', () {
    late File file;
    late HeldTimers countdowns;

    setUp(() async {
      await CrashTrail.start(directory);
      await CrashTrail.flushForTesting();
      file = File('${directory.path}/${CrashTrail.fileName}');
      countdowns = HeldTimers();
    });

    /// 在接手倒數的地方記日誌；寫完接著排的下一次也在裡面。
    void record(void Function() body) => countdowns.run(body);

    String saved() => file.readAsStringSync();
    Future<void> untilSaved(String text) =>
        waitUntil(() => saved().contains(text), '「$text」存進檔案');

    test('只有一般日誌時五秒內存一次，中間不寫，後來的不會往後推', () async {
      record(() => CrashTrail.log('第一個請求'));
      final first = countdowns.all.single;
      expect(first.duration, lessThanOrEqualTo(CrashTrail.logWriteDelay));
      expect(first.duration, greaterThan(CrashTrail.errorWriteDelay));
      for (var i = 0; i < 20; i++) {
        record(() => CrashTrail.log('請求 $i'));
        await pumpEventQueue();
        expect(saved(), isNot(contains('請求')));
      }
      expect(countdowns.all, [first], reason: '後來的不重排');
      expect(first.isActive, isTrue);

      first.fire();
      await untilSaved('請求 19');
      expect(saved(), contains('第一個請求'));
    });

    test('混進錯誤就照半秒的期限，從這一批的第一則算起', () async {
      const waited = Duration(milliseconds: 100);
      record(() => CrashTrail.log('剛送出請求'));
      // 多等一點點：計時器可能早不到一毫秒到期。
      await Future<void>.delayed(waited + const Duration(milliseconds: 10));
      record(() => CrashTrail.error('書源沒有回應'));

      expect(countdowns.all.first.isActive, isFalse, reason: '不再等五秒');
      // 機器很忙、已經等超過半秒時會馬上存，不再排。
      for (final countdown in countdowns.all.skip(1).toList()) {
        expect(
          countdown.duration,
          lessThanOrEqualTo(CrashTrail.errorWriteDelay - waited),
        );
        expect(saved(), isNot(contains('書源沒有回應')));
        countdown.fire();
      }
      await untilSaved('書源沒有回應');
    });

    test('一般日誌已經等超過半秒，錯誤一來馬上存', () async {
      record(() => CrashTrail.log('剛送出請求'));
      await Future<void>.delayed(
        CrashTrail.errorWriteDelay + const Duration(milliseconds: 100),
      );
      expect(saved(), isNot(contains('剛送出請求')));
      record(() => CrashTrail.error('書源沒有回應'));

      expect(countdowns.all, hasLength(1), reason: '不再排，直接存');
      expect(countdowns.all.single.isActive, isFalse);
      await untilSaved('書源沒有回應');
      expect(saved(), contains('剛送出請求'));
    });

    test('正在寫的時候來的動作，寫完馬上接著存', () async {
      record(() {
        CrashTrail.action('進到背景');
        CrashTrail.log('寫的時候的請求');
        CrashTrail.action('回到前景');
      });
      await untilSaved('回到前景');
      expect(saved(), contains('寫的時候的請求'));
      expect(countdowns.all, isEmpty, reason: '寫完直接接著寫，不等期限');
    });
  });
}
