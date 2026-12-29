import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:path/path.dart' as p;

import '../../support/temp_roots.dart';

/// 還原大備份後，資料庫的日誌檔不一直佔著和正文一樣大的空間。
void main() {
  const limit = 32 * 1024 * 1024;

  test('舊的資料庫重開也套用，大筆寫入完成、沒有人在讀之後縮回上限', () async {
    final path = p.join((await tempFolder()).path, 'app.db');
    final old = AppDatabase.forTesting(NativeDatabase(File(path)));
    await old.bookDao.upsert(Book(bookUrl: 'kept', name: '原有的書'));
    await old.close();

    final isolate = await spawnDatabaseIsolate(path);
    final app = AppDatabase.connected(await isolate.connect());
    final source = AppDatabase.separateConnection(path);
    addTearDown(() async {
      await app.close();
      await source.close();
      await isolate.shutdownAll();
    });
    for (final db in [app, source]) {
      expect((await db.bookDao.getByUrl('kept'))?.name, '原有的書');
      final row = await db
          .customSelect('PRAGMA journal_size_limit')
          .getSingle();
      expect(row.data.values.single, limit);
      // 落盤的保障照舊。
      final sync = await db.customSelect('PRAGMA synchronous').getSingle();
      expect(sync.data.values.single, 2);
    }

    final wal = File('$path-wal');
    await app.customStatement('CREATE TABLE pad (data BLOB)');
    await source.customStatement('BEGIN');
    await source.customSelect('SELECT count(*) FROM pad').get();
    await app.customStatement('INSERT INTO pad VALUES (zeroblob(50331648))');
    await app.customStatement('INSERT INTO pad VALUES (NULL)');
    expect(await wal.length(), greaterThan(limit), reason: '還有人在讀，不能縮');

    await source.customStatement('COMMIT');
    // 讀的人放手後，先寫回主檔，再下一筆從頭重用日誌時才截短。
    await app.customStatement('INSERT INTO pad VALUES (NULL)');
    await app.customStatement('INSERT INTO pad VALUES (NULL)');
    expect(await wal.length(), lessThanOrEqualTo(limit));
    final rows = await source
        .customSelect(
          'SELECT count(*) AS n, max(length(data)) AS size FROM pad',
        )
        .getSingle();
    expect(rows.data, {'n': 4, 'size': 50331648});
  });
}
