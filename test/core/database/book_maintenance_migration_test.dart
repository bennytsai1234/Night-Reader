import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/download_task.dart';

void main() {
  for (final version in [24, 25]) {
    test('書庫 $version 升級和再開能接續原有下載與未完成清理', () async {
      final dir = await Directory.systemTemp.createTemp('nr-maintenance-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/app.db');
      final db = AppDatabase.forTesting(NativeDatabase(file));
      final previous = DownloadTask(
        bookUrl: 'https://books.example/a',
        bookName: '書',
        status: DownloadTask.statusPaused,
        startChapterUrl: 'a1',
        endChapterUrl: 'a3',
      );
      await db.downloadDao.upsert(previous);
      // 公開版還沒有任何清理清單，開發過程中的 25 已有待刪書籍。
      await db.customStatement('DROP TABLE chapter_file_moves');
      await db.customStatement('DROP TABLE download_ranges');
      if (version == 24) {
        await db.customStatement('DROP TABLE pending_book_removals');
      } else {
        await db.customStatement(
          "INSERT INTO pending_book_removals(url,origin) VALUES ('b','old')",
        );
      }
      await db.customStatement('PRAGMA user_version = $version');
      await db.close();

      for (var i = 0; i < 2; i++) {
        final reopened = AppDatabase.forTesting(NativeDatabase(file));
        try {
          final tasks = await reopened.downloadDao.getAll();
          expect(tasks.single.toJson(), previous.toJson());
          expect(
            await reopened
                .customSelect('SELECT * FROM chapter_file_moves')
                .get(),
            isEmpty,
          );
          final held = await reopened
              .customSelect('SELECT url FROM pending_book_removals')
              .get();
          expect(
            held.map((row) => row.read<String>('url')),
            version == 24 ? <String>[] : ['b'],
          );
        } finally {
          await reopened.close();
        }
      }
    });
  }
}
