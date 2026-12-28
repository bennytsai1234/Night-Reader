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
    await old.close();

    // 結構已經寫入但版本沒寫回就被關掉，或退回舊版再升級。
    for (final version in [26, 23]) {
      final again = AppDatabase.forTesting(
        NativeDatabase(
          file,
          setup: (raw) => raw.execute('PRAGMA user_version = $version'),
        ),
      );
      expect((await again.readBookPrintDao.getAll()).single.print, [
        1,
        2,
        3,
        4,
      ]);
      expect((await again.bookDao.getInBookshelf()).single.name, '甲書');
      await again.close();
    }
    final previous = _PreviousDatabase(file);
    expect((await previous.bookDao.getInBookshelf()).single.name, '甲書');
    await previous.close();
    final reopened = AppDatabase.forTesting(NativeDatabase(file));
    addTearDown(reopened.close);
    expect((await reopened.readBookPrintDao.getAll()).single.readAt, 9);
  });

  test('升級寫不進去時不誤標新版本，解除後重開能接續，書架仍在', () async {
    final dir = await Directory.systemTemp.createTemp('nr-print-retry');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');
    final current = AppDatabase.forTesting(NativeDatabase(file));
    await current.bookDao.upsert(
      Book(bookUrl: 'https://a.test/1', name: '舊書', isInBookshelf: true),
    );
    await current.close();

    final blocked = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) => raw
          ..execute('DROP TABLE read_book_prints')
          ..execute('PRAGMA user_version = 26')
          ..execute('PRAGMA query_only = ON'),
      ),
    );
    await expectLater(
      blocked.bookDao.getInBookshelf(),
      throwsA(predicate((e) => e.toString().contains('readonly'))),
    );
    await blocked.close();

    final retry = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) {
          expect(raw.select('PRAGMA user_version').single.values.single, 26);
        },
      ),
    );
    addTearDown(retry.close);
    expect((await retry.bookDao.getInBookshelf()).single.name, '舊書');
    expect(await retry.readBookPrintDao.getAll(), isEmpty);
  });
}

/// 舊版只會將版號標回 26，不會刪掉不認識的表。
class _PreviousDatabase extends AppDatabase {
  _PreviousDatabase(File file) : super.forTesting(NativeDatabase(file));

  @override
  int get schemaVersion => 26;
}
