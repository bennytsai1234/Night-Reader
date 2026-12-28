import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/reading/read_book_print.dart';

/// 讀過的書的開頭指紋（schema 27，ADR 0103）。
void main() {
  // 同一個檔案先後開兩次（建好、再照舊版本重開），是刻意的。
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  test('從 schema 26 升級：多一張空的指紋表，書架留著', () async {
    final dir = await Directory.systemTemp.createTemp('nr-read-book-print');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');

    final current = AppDatabase.forTesting(NativeDatabase(file));
    await current.bookDao.upsert(
      Book(bookUrl: 'https://a.test/1', name: '甲書', isInBookshelf: true),
    );
    await current.close();

    final old = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) => raw
          ..execute('DROP TABLE read_book_prints')
          ..execute('PRAGMA user_version = 26'),
      ),
    );
    addTearDown(old.close);

    expect((await old.bookDao.getInBookshelf()).single.name, '甲書');
    final dao = old.readBookPrintDao;
    expect(await dao.getAll(), isEmpty);
    await dao.merge(
      ReadBookPrint(
        bookName: '甲書',
        print: Uint8List.fromList([1, 2, 3, 4]),
        readAt: 9,
      ),
    );
    expect((await dao.getAll()).single.print, [1, 2, 3, 4]);
  });
}
