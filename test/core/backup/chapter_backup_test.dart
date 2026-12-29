import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/backup/chapter_backup.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:path/path.dart' as p;

import '../../support/temp_roots.dart';

const _shelf = {'book': 'source'};

class _Chapters extends Fake implements ReaderChapterContentDao {
  _Chapters(this.text);

  final String text;
  var reads = 0;
  ReaderChapterContentEntry get row => ReaderChapterContentEntry(
    contentKey: 'key',
    origin: 'source',
    bookUrl: 'book',
    chapterUrl: 'chapter',
    chapterIndex: 0,
    status: ReaderChapterContentStatus.ready,
    content: text,
    updatedAt: 1,
  );

  @override
  Stream<List<ReaderChapterContentEntry>> readyBatches(
    Map<String, String> shelfOrigins, {
    required int batchBytes,
    void Function(int bytes)? checkEntrySize,
  }) async* {
    checkEntrySize?.call(utf8.encode(text).length);
    reads++;
    yield [row];
  }
}

/// 備份拿到第一批正文之後，把 [index] 那一章刪掉再原樣存回：書庫前後都不缺
/// 任何一章。
class _RewriteDuringBackup extends QueryInterceptor {
  _RewriteDuringBackup(this.index);

  final int index;
  bool done = false;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    if (!done && rows.any((row) => row['content'] != null)) {
      done = true;
      await executor.runCustom(
        'INSERT OR REPLACE INTO reader_chapter_contents '
        'SELECT * FROM reader_chapter_contents WHERE chapterIndex = ?',
        [index],
      );
    }
    return rows;
  }
}

void main() {
  test('原文已經超過單項上限，不從書庫搬出整章', () async {
    final folder = tempFolderSync();
    final chapters = _Chapters('雲' * 400);
    await expectLater(
      ChapterBackup.write(
        folder,
        chapters,
        _shelf,
        const ArchiveLimit(maxTotalBytes: 4096, maxEntryBytes: 1024),
      ),
      throwsA(isA<ArchiveLimitException>()),
    );
    expect(chapters.reads, 0);
    expect(folder.listSync(), isEmpty);
  });

  test('單章按輸出的實際位元組計算，跳脫和清單括號剛好放得下就可還原', () async {
    final chapters = _Chapters('\u0001' * 700000 + '"雲\\🌙');
    final bytes = utf8.encode(jsonEncode([chapters.row.toJson()]));
    Future<List<int>> write(Directory folder, int limit) => ChapterBackup.write(
      folder,
      chapters,
      _shelf,
      ArchiveLimit(maxTotalBytes: bytes.length, maxEntryBytes: limit),
    );
    final small = tempFolderSync();
    await expectLater(
      write(small, bytes.length - 1),
      throwsA(isA<ArchiveLimitException>()),
    );
    expect(small.listSync(), isEmpty);
    final exact = tempFolderSync();
    expect(await write(exact, bytes.length), [1]);
    final file = File(p.join(exact.path, ChapterBackup.fileName));
    expect(await file.length(), bytes.length);
    final rows = ChapterBackup.checked(
      jsonDecode(await file.readAsString()),
      1,
    );
    expect(
      ReaderChapterContentEntry.fromJson(rows.single as Map<String, dynamic>)
          .content,
      chapters.text,
    );
  });

  for (final (shelf, rewritten) in [
    ({'a': 's'}, 275),
    ({'a': 's', 'b': 's'}, 2),
  ]) {
    test('備份${shelf.length}本時，途中第 $rewritten 章刪掉又下載回來，每章剛好一份', () async {
      final rewrite = _RewriteDuringBackup(rewritten);
      final db = AppDatabase.forTesting(
        NativeDatabase.memory().interceptWith(rewrite),
      );
      addTearDown(db.close);
      await db.batch((batch) {
        for (var i = 0; i < 300; i++) {
          batch.customStatement(
            'INSERT INTO reader_chapter_contents (contentKey, origin, bookUrl, '
            'chapterUrl, chapterIndex, content, status, updatedAt) '
            'VALUES (?, ?, ?, ?, ?, ?, 1, ?)',
            ['$i'.padLeft(4, '0'), 's', 'a', 'c$i', i, '第$i章', i],
          );
        }
      });
      final folder = await tempFolder();

      final counts = await ChapterBackup.write(
        folder,
        db.readerChapterContentDao,
        shelf,
        ArchiveLimits.backup,
      );

      expect(rewrite.done, isTrue);
      expect(counts, [300]);
      final rows = jsonDecode(
        await File(p.join(folder.path, ChapterBackup.fileName)).readAsString(),
      ) as List;
      expect(
        {for (final row in rows) row['chapterIndex']: row['content']},
        {for (var i = 0; i < 300; i++) i: '第$i章'},
      );
    });
  }

  test('完整書庫中間有一章比一批還長，前後各章不重複也不遺漏', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = db.readerChapterContentDao;
    final contents = ['前', 'x' * ChapterBackup.partBytes, '後'];
    for (final (i, text) in contents.indexed) {
      await dao.saveContent(
        contentKey: 'key-$i',
        origin: 'source',
        bookUrl: 'book',
        chapterUrl: 'chapter-$i',
        chapterIndex: i,
        content: text,
        updatedAt: 1,
      );
    }
    final folder = tempFolderSync();
    final counts = await ChapterBackup.write(
      folder,
      dao,
      _shelf,
      ArchiveLimits.backup,
    );
    expect(counts, [1, 1, 1]);
    for (final (i, text) in contents.indexed) {
      final file = File(p.join(folder.path, ChapterBackup.partName(i)));
      final rows = ChapterBackup.checked(
        jsonDecode(await file.readAsString()),
        counts[i],
      );
      expect(rows.single, containsPair('content', text));
    }
  });
}
