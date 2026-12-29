import 'dart:math';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';

void main() {
  test('a long table of contents is read whole and in order', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = ChapterDao(db);
    // 分批讀（一批 200）跨過好幾批，最後一批不滿；另一本書的章節不混進來。
    const count = 450;
    await dao.insertChapters([
      for (var i = count - 1; i >= 0; i--)
        BookChapter(url: 'u$i', title: '第$i章', bookUrl: 'book', index: i),
      BookChapter(url: 'other', title: '別本', bookUrl: 'other', index: 0),
    ]);

    final chapters = await dao.getByBook('book');

    expect(chapters.map((c) => c.index), [for (var i = 0; i < count; i++) i]);
    expect(chapters.map((c) => c.bookUrl).toSet(), {'book'});
  });

  test('序號重複、跳號的長目錄，分批讀和一次讀完一樣', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    for (final count in [0, 199, 200, 201, 400, 611, 1001]) {
      final chapters = [
        for (var i = 0; i < count; i++)
          BookChapter(
            bookUrl: 'book',
            url: '${['a', 'A', '書', '𐐷'][i % 4]}$i',
            title: '$i',
            // 前 411 章同一個序號，跨過兩批；後面跳號。
            index: i < 411 ? 0 : i ~/ 17 * 9,
          ),
      ]..shuffle(Random(count));
      await db.chapterDao.replaceByBook('book', chapters);
      final whole = await db
          .customSelect(
            'SELECT url FROM chapters WHERE bookUrl = ? ORDER BY "index", url',
            variables: [Variable.withString('book')],
          )
          .get();

      final batched = await db.chapterDao.getByBook('book');

      expect(
        batched.map((chapter) => chapter.url),
        whole.map((row) => row.read<String>('url')),
        reason: '$count 章',
      );
    }
  });

  test(
    'two books with the same chapter URL each keep their own chapter',
    () async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final dao = ChapterDao(db);
      // 沒有連結的分卷由章名與序號補網址，兩本書的「第一卷」都是 `第一卷0`。
      BookChapter volume(String book) => BookChapter(
        url: '第一卷0',
        title: '第一卷',
        bookUrl: book,
        index: 0,
        isVolume: true,
      );
      await dao.insertChapters([volume('book-A')]);
      await dao.replaceByBook('book-B', [volume('book-B')]);

      await dao.updateFetchedChapter(
        volume('book-B').copyWith(variable: '{"from":"B"}', index: 5),
      );

      final a = (await dao.getByBook('book-A')).single;
      final b = (await dao.getByBook('book-B')).single;
      expect(a.variable, isNull, reason: '另一本書的寫回不改這一本');
      expect(b.variable, '{"from":"B"}');
      expect(b.index, 0, reason: '序號沿用資料庫的');
      expect((await dao.getByUrl('book-A', '第一卷0'))?.bookUrl, 'book-A');
    },
  );
}
