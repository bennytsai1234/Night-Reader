import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';

import '../../support/ai_logs.dart';

void main() {
  late AiLogs logs;
  late Directory directory;

  setUp(() => directory = (logs = useAiLogs()).directory);

  AiRepairLog log() => logs.track(
    AiRepairLog(
      sourceName: '范例小说网',
      sourceUrl: 'https://www.demo-zhizhu.test',
      directory: () async => directory,
    ),
  );

  test('finishing a log prunes the folder again, keeping this one', () async {
    // 審查：上限原本只在開新檔前檢查，寫完後合計可以一直超過。
    final old = File('${directory.path}/20260101-000000-000-old.txt')
      ..writeAsBytesSync(List.filled(49 * 1024 * 1024, 32));
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    final record = log()..section('大' * (2 * 1024 * 1024));
    final file = (await record.file())!;
    record.finish();
    await record.file();

    expect(file.existsSync(), isTrue);
    expect(old.existsSync(), isFalse);
  });

  test('the summary keeps the start of each response and writes a repeated '
      'one only once; the full log keeps the whole page', () async {
    final page = '<p>${'大家都在搜索' * 100}</p>';
    final record = log()
      ..header('AI：api.example · m')
      ..section('抓網頁')
      ..requests(
        [
          'POST https://www.demo-zhizhu.test/search/ 送出：searchkey=%E6%88%91',
          '  ← https://www.demo-zhizhu.test/search/ 200 text/html，10837 位元組：$page',
          'https://www.demo-zhizhu.test/search/?searchkey=x',
          '  ← https://www.demo-zhizhu.test/search/ 200 text/html，10837 位元組：$page',
        ],
        pages: [
          (line: 'POST https://www.demo-zhizhu.test/search/', body: null),
          (
            line: '  ← https://www.demo-zhizhu.test/search/ 200 text/html',
            body: page,
          ),
        ],
      );

    final summary = record.summary;
    expect(summary, contains('送出：searchkey=%E6%88%91'));
    expect(summary, contains('（內容同前）'));
    expect(summary.length, lessThan(page.length));
    final full = (await record.file())!.readAsStringSync();
    expect(full, contains(page));
  });

  test('a long summary drops rounds from the middle and says which', () async {
    final record = log()..header('AI：api.example · m');
    for (var round = 1; round <= 20; round++) {
      record
        ..section('第 $round 輪', round: true)
        ..reply('{"action":"test","note":"${'改了規則' * 150}"}');
    }
    record
      ..section('結果')
      ..both('沒修好');

    await record.file();
    final summary = record.summary;
    expect(summary.length, lessThanOrEqualTo(AiRepairLog.summaryLength));
    expect(summary, contains('## 第 1 輪'));
    expect(summary, contains('## 第 20 輪'));
    expect(summary, contains('## 結果'));
    expect(summary, matches(RegExp(r'（省略 \d+ 輪：第 \d+ 輪')));
  });

  test('every piece is redacted before it is kept', () async {
    final record = log()
      ..redact = ((text) => text.replaceAll('sk-secret', '«已遮蔽»'))
      ..header('AI：api.example · m')
      ..section('第 1 輪', round: true)
      ..message('user', 'cookie=sk-secret')
      ..reply('看到 sk-secret');

    expect(record.summary, isNot(contains('sk-secret')));
    final full = (await record.file())!.readAsStringSync();
    expect(full, isNot(contains('sk-secret')));
    expect(full, contains('cookie=«已遮蔽»'));
  });

  // 摘要裡的回應、工具參數與 AI 的話截短前先遮：秘密跨過截字的地方時，
  // 截下的半段認不出來（#529 第 47 條）。
  test('the summary hides a secret before cutting it short', () async {
    const left = 'LEFTq7Wk';
    const right = 'RIGHTz3Pm';
    final record = log()
      ..redact = ((text) => text.replaceAll('$left$right', '«已遮蔽»'))
      ..requests(['  ← https://site.example/ 200，3 KB：${'x' * 195}$left$right'])
      ..toolCall('read', '${'a' * 795}$left$right')
      ..reply('${'b' * 795}$left$right');

    expect(record.summary, isNot(contains(left.substring(0, 4))));
    expect(record.summary, isNot(contains(right)));
  });

  test('only the newest logs are kept', () async {
    for (var i = 0; i < 105; i++) {
      final n = i.toString().padLeft(3, '0');
      File('${directory.path}/20260101-000000-$n-old.txt')
          .writeAsStringSync('舊的');
    }
    final record = log()..header('AI：api.example · m');
    final file = (await record.file())!;

    String name(File f) => f.uri.pathSegments.last;
    final left = directory.listSync().whereType<File>().map(name).toList();
    expect(left, hasLength(100));
    expect(left, contains(name(file)));
    expect(
      left,
      isNot(contains('20260101-000000-005-old.txt')),
      reason: '最舊的刪掉',
    );
    expect(left, contains('20260101-000000-006-old.txt'));
  });

  // 整批修復同時修好幾件：較早那件還在寫，後面開新檔時修剪不刪它，分享
  // 這批的全部紀錄才有開頭。
  test('opening a new log does not delete one still being written', () async {
    final earlier = log()..section('開頭');
    final file = (await earlier.file())!;
    for (var i = 0; i < 99; i++) {
      final n = i.toString().padLeft(3, '0');
      File('${directory.path}/20991231-000000-$n-new.txt')
          .writeAsStringSync('較新的');
    }
    final later = log()..header('AI：api.example · m');
    await later.file();

    expect(file.existsSync(), isTrue);
    earlier.section('結尾');
    await earlier.file();
    final text = file.readAsStringSync();
    expect(text, contains('開頭'));
    expect(text, contains('結尾'));

    // 寫完了就照上限修剪。
    earlier.finish();
    later.finish();
    await earlier.file();
    await later.file();
    expect(file.existsSync(), isFalse);
  });
}
