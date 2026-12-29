import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';

void main() {
  test('隨機書庫：留下的剛好是書架上（正文還要同一個書源）與開著的書', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final random = Random(20261229);
    // 大小寫、尾端空格、空字串與不同寫法的同一個字都是不同的書。
    const urls = [
      '', 'a', 'A', 'a ', 'a0', '章', '章一', 'é', 'e\u0301', '𐐷',
      'https://a.example/a', 'https://A.example/a', 'Q?x=1', 'Q?X=1', //
    ];
    const origins = ['', 's', 'S', 'S ', '源', '舊', 'é', 'e\u0301'];
    var deleted = 0;
    for (var round = 0; round < 128; round++) {
      final except = <String>{};
      final keptChapters = <(String, String)>{};
      final keptContents = <String>{};
      await db.transaction(() async {
        for (final table in ['books', 'chapters', 'reader_chapter_contents']) {
          await db.customStatement('DELETE FROM $table');
        }
        var id = 0;
        for (final url in urls) {
          if (round % 5 != 0 && random.nextBool()) except.add(url);
          String? shelfOrigin;
          if (round % 7 != 0 && random.nextBool()) {
            // 沒有書源的書存成 NULL。
            final origin = origins[random.nextInt(origins.length)];
            final onShelf = random.nextBool();
            if (onShelf) shelfOrigin = origin;
            await db.customStatement(
              'INSERT INTO books (bookUrl, origin, name, isInBookshelf) '
              'VALUES (?, ?, ?, ?)',
              [url, origin.isEmpty ? null : origin, 'n', onShelf ? 1 : 0],
            );
          }
          if (round % 13 == 0) continue;
          for (var i = 0; i < random.nextInt(4); i++) {
            await db.customStatement(
              'INSERT INTO chapters (bookUrl, url, title, "index") '
              'VALUES (?, ?, ?, ?)',
              [url, 'x$i', 't', i],
            );
            if (shelfOrigin != null || except.contains(url)) {
              keptChapters.add((url, 'x$i'));
            }
          }
          for (final origin in origins) {
            if (random.nextInt(3) != 0) continue;
            await db.customStatement(
              'INSERT INTO reader_chapter_contents (contentKey, origin, '
              'bookUrl, chapterUrl, chapterIndex, content, status, updatedAt) '
              'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
              ['k${id++}', origin, url, 'c', 0, '字', random.nextInt(3), 1],
            );
            if (shelfOrigin == origin || except.contains(url)) {
              keptContents.add('k${id - 1}');
            }
          }
        }
        deleted += await db.readerChapterContentDao.deleteNotOnShelf(
          except: except,
        );
        deleted += await db.chapterDao.deleteNotOnShelf(except: except);
        expect({
          for (final row in await db.select(db.chapters).get())
            (row.bookUrl, row.url),
        }, keptChapters);
        expect({
          for (final row in await db.select(db.readerChapterContents).get())
            row.contentKey,
        }, keptContents);
      });
    }
    expect(deleted, greaterThan(1000));
  });
}
