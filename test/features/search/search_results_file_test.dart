import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/search_results_file.dart';
import 'package:night_reader/features/search/search_run.dart';

/// 讓寫入中途出錯，連同前面已經送出去的一段一起驗證。
class _InterruptedBook extends SearchBook {
  _InterruptedBook() : super(bookUrl: 'b/last', name: '最後一本', origin: 'b');

  bool interrupt = true;

  @override
  Map<String, dynamic> toJson() {
    if (interrupt) throw StateError('不應出現在日誌的內容');
    return super.toJson();
  }
}

void main() {
  late Directory dir;
  late File file;
  late SearchRun search;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('search-results');
    file = File('${dir.path}/1.jsonl');
    search = SearchRun.restored(
      readingFetches: ReadingFetches(),
      key: '測試搜尋詞',
      conditions: (
        kind: BookSourceKind.novel,
        byKind: true,
        scope: '分組',
        precision: false,
      ),
      sourceUrls: ['a', 'b', 'c'],
      searched: {
        'a': [SearchBook(bookUrl: 'a/1', name: '甲書', origin: 'a')],
      },
      failed: {},
    );
  });

  tearDown(() {
    search.dispose();
    dir.deleteSync(recursive: true);
  });

  test('a partially written source and a failed rewrite keep the last '
      'complete results, then retry saves all rows', () async {
    final logs = <String>[];
    final previous = AppLog.delegate;
    AppLog.delegate = (message, error, _, _) => logs.add('$message $error');
    addTearDown(() => AppLog.delegate = previous);
    final results = SearchResultsFile(() async => file);
    await results.save(search);
    final complete = file.lengthSync();
    final last = _InterruptedBook();
    final books = search.searched['b'] = [
      for (var i = 0; i < 100; i++)
        SearchBook(
          bookUrl: 'b/$i',
          name: '乙書$i',
          origin: 'b',
          intro: '分段讀寫\n😊' * 100,
        ),
      last,
    ];
    await results.append('b', books, null);
    expect(results.failed, isTrue);
    expect(file.lengthSync(), greaterThan(complete));
    await results.finish();
    expect(results.failed, isTrue);
    await results.save(search, ended: true);
    expect(results.failed, isTrue);
    expect(dir.listSync(), hasLength(1));
    final recovered = (await SearchResultsFile.read(file))!;
    expect(recovered.ended, isFalse);
    expect(recovered.searched.keys, ['a']);
    expect(recovered.searched['a']!.single.name, '甲書');
    expect(file.lengthSync(), complete);
    expect(logs, isNotEmpty);
    expect(logs.join(), isNot(contains(search.key)));
    expect(logs.join(), isNot(contains('不應出現在日誌的內容')));

    last.interrupt = false;
    await results.save(search, ended: true);
    expect(results.failed, isFalse);
    expect(dir.listSync(), hasLength(1));
    final reopened = (await SearchResultsFile.read(file))!;
    expect(reopened.ended, isTrue);
    expect(reopened.searched['b'], hasLength(101));
    expect(reopened.searched['b']!.last.name, '最後一本');
  });

  test('switching to the background and then appending while the first '
      'write waits keeps the original one-line-per-source format', () async {
    const count = 600;
    final intro = '字😊"換行\n' * 120;
    search.searched['b'] = [
      for (var i = 0; i < count; i++)
        SearchBook(
          bookUrl: 'b/$i',
          name: '乙書$i',
          origin: 'b',
          intro: '$intro$i',
        ),
    ];
    final gate = Completer<File>();
    final results = SearchResultsFile(() => gate.future);
    final initial = results.save(search);
    final note = search.failedNotes['c'] = (name: '丙', message: '找不到資料');
    final appended = results.append('c', null, note);
    gate.complete(file);
    await Future.wait([initial, appended, results.finish()]);
    expect(results.failed, isFalse);
    final lines = await file
        .openRead()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .map(jsonDecode)
        .toList();
    expect(lines, hasLength(5));
    expect(lines.first['version'], 1);
    expect(lines[2]['books'], hasLength(count));
    expect(lines[3]['failure'], note.message);
    expect(lines.last, {'end': true});

    final read = (await SearchResultsFile.read(file))!;
    expect(read.key, search.key);
    expect(read.conditions, search.conditions);
    expect(read.sourceUrls, search.sourceUrls);
    expect(read.failed, search.failedNotes);
    expect(read.searched['b'], hasLength(count));
    for (final (i, book) in read.searched['b']!.indexed) {
      expect(book.name, '乙書$i');
      expect(book.intro, '$intro$i');
    }
  });
}
