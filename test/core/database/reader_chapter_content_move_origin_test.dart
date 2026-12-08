import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';

void main() {
  late AppDatabase db;
  late ReaderChapterContentDao dao;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = db.readerChapterContentDao;
  });
  tearDown(() => db.close());

  const oldOrigin = 'https://old.example.com';
  const newOrigin = 'https://new.example.com';
  const bookUrl = 'https://book.example.com/1';
  const chapterUrl = 'https://book.example.com/1/c1';

  String keyOf(String origin) => ReaderChapterContentDao.contentKey(
    origin: origin,
    bookUrl: bookUrl,
    chapterUrl: chapterUrl,
  );

  Future<void> save(String origin, String text, {required bool failed}) =>
      dao.saveContent(
        contentKey: keyOf(origin),
        origin: origin,
        bookUrl: bookUrl,
        chapterUrl: chapterUrl,
        chapterIndex: 0,
        content: text,
        updatedAt: 1,
        status: failed
            ? ReaderChapterContentStatus.failed
            : ReaderChapterContentStatus.ready,
        failureMessage: failed ? text : null,
      );

  for (final c in [
    (
      name: '搬過去的是失敗紀錄、新鍵是好正文：好正文留著',
      oldFailed: true,
      newFailed: false,
      want: '新',
    ),
    (
      name: '搬過去的是好正文、新鍵是失敗紀錄：以搬過去的為準',
      oldFailed: false,
      newFailed: true,
      want: '舊',
    ),
    (name: '兩邊都是好正文：以搬過去的為準', oldFailed: false, newFailed: false, want: '舊'),
    (name: '兩邊都是失敗紀錄：以搬過去的為準', oldFailed: true, newFailed: true, want: '舊'),
  ]) {
    test(c.name, () async {
      await save(oldOrigin, '舊', failed: c.oldFailed);
      await save(newOrigin, '新', failed: c.newFailed);

      await dao.moveOrigin(oldOrigin, newOrigin);

      final got = await dao.getEntry(contentKey: keyOf(newOrigin));
      expect(got?.content, c.want);
      expect(await dao.getEntry(contentKey: keyOf(oldOrigin)), isNull);
    });
  }

  test('新鍵沒有紀錄時失敗紀錄照樣搬過去', () async {
    await save(oldOrigin, '舊', failed: true);
    await dao.moveOrigin(oldOrigin, newOrigin);
    final got = await dao.getEntry(contentKey: keyOf(newOrigin));
    expect(got?.status, ReaderChapterContentStatus.failed);
  });
}
