import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
  });

  BookChapter chapter(int i) =>
      BookChapter(bookUrl: 'book', url: 'u$i', title: '第$i章', index: i);

  test('watchers receive the complete list and the final values for duplicate keys', () async {
    final dao = db.chapterDao;
    final changes = StreamIterator(dao.watchByBook('book'));
    addTearDown(changes.cancel);
    expect(await changes.moveNext(), isTrue);
    expect(changes.current, isEmpty);

    final first = chapter(0).copyWith(
      title: "讀者的 '書'",
      baseUrl: 'https://books.test/',
      isVolume: true,
      isVip: true,
      isPay: true,
      resourceUrl: 'track',
      tag: 'tag',
      wordCount: '1234',
      start: 5,
      end: 20,
      startFragmentId: 'a',
      endFragmentId: 'b',
      variable: '{"v":"1"}',
    );
    await dao.insertChapters([]);
    await dao.insertChapters([
      for (var i = 0; i < 2000; i++) chapter(i),
      first,
    ]);
    expect(await changes.moveNext(), isTrue);
    expect(changes.current, hasLength(2000));
    expect(changes.current.first.toJson(), first.toJson());

    await dao.insertChapters([chapter(0)]);
    expect(await changes.moveNext(), isTrue);
    expect(changes.current, hasLength(2000));
    expect(changes.current.first.toJson(), chapter(0).toJson());
  });

  test('all batches use the values supplied at call time', () async {
    final input = List.generate(401, chapter);
    final pending = db.chapterDao.insertChapters(input);
    input.last.title = '已修改';
    input.clear();
    await pending;
    final saved = await db.chapterDao.getByBook('book');
    expect(saved, hasLength(401));
    expect(saved.last.title, chapter(400).title);
  });

  test('failure at the end rolls back both inserts and updates', () async {
    final dao = db.chapterDao;
    final original = chapter(0).copyWith(title: '原有章節');
    await dao.insertChapters([original]);
    await db.customStatement("""
      CREATE TEMP TRIGGER fail_last BEFORE INSERT ON chapters
      WHEN NEW.url = 'u1999'
      BEGIN SELECT RAISE(ABORT, 'fail_last'); END
    """);

    await expectLater(
      dao.insertChapters([for (var i = 0; i < 2000; i++) chapter(i)]),
      throwsA(predicate((e) => e.toString().contains('fail_last'))),
    );
    expect((await dao.getByBook('book')).single.toJson(), original.toJson());
  });
}
