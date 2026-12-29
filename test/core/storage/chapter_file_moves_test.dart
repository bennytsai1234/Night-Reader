import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/chapter_file_moves.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  late AppDatabase db;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    root = await Directory.systemTemp.createTemp('chapter_file_moves');
    AppStoragePaths.useRoots((
      documents: p.join(root.path, 'docs'),
      support: p.join(root.path, 'support'),
      temporary: p.join(root.path, 'cache'),
    ));
  });
  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  // 沒有書源的書在書那張表存成 NULL，待改名的紀錄存成空字串。
  for (final (name, origin) in [('有書源', 's'), ('沒有書源', '')]) {
    test('$name的書章節改網址後，存好的檔照新網址改名，移出後紀錄清掉', () async {
      final book = Book(
        bookUrl: 'a',
        origin: origin,
        type: BookType.audio,
        isInBookshelf: true,
      );
      await db.bookDao.upsert(book);
      await db.chapterDao.insertChapters([
        BookChapter(bookUrl: 'a', url: 'new', title: '一', index: 0),
      ]);
      final old = await BookChapterFiles.save(
        book,
        BookChapter(bookUrl: 'a', url: 'old'),
        '.mp3',
        (file) => file.writeAsString('聲音'),
      );
      final moves = ChapterFileMoves(db);
      Future<int> pending() async =>
          (await db.customSelect('SELECT 1 FROM chapter_file_moves').get())
              .length;
      Future<void> record() => moves.record(
        book,
        {'old': 'new'},
        {'new'},
        redirects: {'old': 'new'},
      );

      await record();
      await moves.sweep();

      expect(await old.exists(), isFalse);
      final files = await BookChapterFiles.filesOnDisk(book);
      expect(files.keys, [BookChapterFiles.baseNameForUrl('new')]);
      expect(await files.values.single.readAsString(), '聲音');
      expect(await pending(), 0);

      await record();
      await db.bookDao.deleteByUrl('a');
      await moves.sweep();
      expect(await pending(), 0);
    });
  }
}
