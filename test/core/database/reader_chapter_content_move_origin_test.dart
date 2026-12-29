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

  Future<void> save(
    String origin,
    String text, {
    ReaderChapterContentStatus status = ReaderChapterContentStatus.ready,
  }) => dao.saveContent(
    contentKey: keyOf(origin),
    origin: origin,
    bookUrl: bookUrl,
    chapterUrl: chapterUrl,
    chapterIndex: 0,
    content: text,
    updatedAt: 1,
    status: status,
    failureMessage: status == ReaderChapterContentStatus.failed ? text : null,
  );

  ReaderChapterContentStatus status(bool failed) => failed
      ? ReaderChapterContentStatus.failed
      : ReaderChapterContentStatus.ready;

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
      await save(oldOrigin, '舊', status: status(c.oldFailed));
      await save(newOrigin, '新', status: status(c.newFailed));

      await dao.moveOrigin(oldOrigin, newOrigin);

      final got = await dao.getEntry(contentKey: keyOf(newOrigin));
      expect(got?.content, c.want);
      expect(await dao.getEntry(contentKey: keyOf(oldOrigin)), isNull);
    });
  }

  for (final (name, text, status) in [
    ('只有空白的', ' \u3000\n', ReaderChapterContentStatus.ready),
    ('沒抓完的', '半章', ReaderChapterContentStatus.notReady),
  ]) {
    test('搬過去的是$name、新鍵是好正文：好正文留著', () async {
      await save(oldOrigin, text, status: status);
      await save(newOrigin, '新');

      await dao.moveOrigin(oldOrigin, newOrigin);

      final got = await dao.getEntry(contentKey: keyOf(newOrigin));
      expect(got?.content, '新');
      expect(await dao.getEntry(contentKey: keyOf(oldOrigin)), isNull);
    });

    test('搬過去的是好正文、新鍵是$name：以搬過去的為準', () async {
      await save(oldOrigin, '舊');
      await save(newOrigin, text, status: status);

      await dao.moveOrigin(oldOrigin, newOrigin);

      final got = await dao.getEntry(contentKey: keyOf(newOrigin));
      expect(got?.content, '舊');
      expect(got?.isReadable, isTrue);
    });
  }

  test('新鍵沒有紀錄時失敗紀錄照樣搬過去', () async {
    await save(oldOrigin, '舊', status: status(true));
    await dao.moveOrigin(oldOrigin, newOrigin);
    final got = await dao.getEntry(contentKey: keyOf(newOrigin));
    expect(got?.status, ReaderChapterContentStatus.failed);
  });
}
