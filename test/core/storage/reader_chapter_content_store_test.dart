import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

void main() {
  late AppDatabase db;
  late ReaderChapterContentStore store;

  final book = Book(
    bookUrl: 'https://s.example/book/1',
    origin: 'https://s.example',
    name: '書',
  );

  BookChapter chapter(int index, String url, {bool isVolume = false}) =>
      BookChapter(
        url: url,
        title: url,
        index: index,
        bookUrl: book.bookUrl,
        isVolume: isVolume,
      );

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = ReaderChapterContentStore(
      chapterDao: ChapterDao(db),
      contentDao: ReaderChapterContentDao(db),
    );
  });

  tearDown(() => db.close());

  test('a chapter inserted mid-TOC does not hide what is missing', () async {
    final a = chapter(0, '/c/a.html');
    final b = chapter(1, '/c/b.html');
    await store.saveRawContent(book: book, chapter: a, content: '甲');
    await store.saveRawContent(book: book, chapter: b, content: '乙');

    // 書源在 a 與 b 之間補了一章：b 的序號從 1 變成 2。
    final updated = [
      chapter(0, '/c/a.html'),
      chapter(1, '/c/x.html'),
      chapter(2, '/c/b.html'),
    ];

    final stored = await store.contentDao.getStoredChapterUrls(
      origin: book.origin,
      bookUrl: book.bookUrl,
    );
    final missing = chaptersMissingContent(updated, stored);

    expect(missing.map((c) => c.url), ['/c/x.html']);
  });

  test(
    'saving content from a stale snapshot keeps the current index',
    () async {
      final chapterDao = ChapterDao(db);
      final a = chapter(0, '/c/a.html');
      final b = chapter(1, '/c/b.html');
      await chapterDao.insertChapters([a, b]);
      // 下載拿到 b 的快照（序號 1）之後，書架檢查在 a、b 之間插了一章。
      await chapterDao.insertChapters([
        chapter(1, '/c/x.html'),
        chapter(2, '/c/b.html'),
      ]);

      await store.saveRawContent(
        book: book,
        chapter: b..variable = '{"k":"v"}',
        content: '乙',
      );
      await store.saveFailure(
        book: book,
        chapter: chapter(0, '/c/gone.html'),
        message: '失敗',
      );

      final rows = await chapterDao.getByBook(book.bookUrl);
      expect(rows.map((c) => (c.index, c.url)), [
        (0, '/c/a.html'),
        (1, '/c/x.html'),
        (2, '/c/b.html'),
      ]);
      expect(rows.last.variable, '{"k":"v"}');
    },
  );

  test('an automatic fetch that arrives late keeps text the reader borrowed '
      'or refetched in the meantime', () async {
    final a = chapter(0, '/c/a.html');
    await ChapterDao(db).insertChapters([a]);
    expect(
      await store.saveRawContent(
        book: book,
        chapter: a,
        content: '借來的正文',
        replaceStored: true,
      ),
      isTrue,
    );

    expect(
      await store.saveRawContent(book: book, chapter: a, content: '主書源的防盜章'),
      isFalse,
    );

    expect(
      (await store.getContentEntry(book: book, chapter: a))?.content,
      '借來的正文',
    );
  });

  test('refetching the chapter replaces the stored text', () async {
    final a = chapter(0, '/c/a.html');
    await ChapterDao(db).insertChapters([a]);
    await store.saveRawContent(book: book, chapter: a, content: '借來的正文');

    await store.saveRawContent(
      book: book,
      chapter: a,
      content: '主書源修好的正文',
      replaceStored: true,
    );

    expect(
      (await store.getContentEntry(book: book, chapter: a))?.content,
      '主書源修好的正文',
    );
  });

  test('an automatic fetch replaces a recorded failure', () async {
    final a = chapter(0, '/c/a.html');
    await ChapterDao(db).insertChapters([a]);
    await store.saveFailure(book: book, chapter: a, message: '伺服器回應 503');

    expect(
      await store.saveRawContent(book: book, chapter: a, content: '甲'),
      isTrue,
    );

    final entry = await store.getContentEntry(book: book, chapter: a);
    expect(entry?.isFailed, isFalse);
    expect(entry?.content, '甲');
  });

  test('a failed refetch keeps the stored text', () async {
    final a = chapter(0, '/c/a.html');
    await ChapterDao(db).insertChapters([a]);
    await store.saveRawContent(book: book, chapter: a, content: '甲');

    await store.saveFailure(book: book, chapter: a, message: '伺服器回應 503');

    final entry = await store.getContentEntry(book: book, chapter: a);
    expect(entry?.isFailed, isFalse);
    expect(entry?.content, '甲');
  });

  test('a failure is still recorded when nothing was stored', () async {
    final a = chapter(0, '/c/a.html');
    await ChapterDao(db).insertChapters([a]);

    await store.saveFailure(book: book, chapter: a, message: '伺服器回應 503');

    final entry = await store.getContentEntry(book: book, chapter: a);
    expect(entry?.isFailed, isTrue);
  });

  test('只有空白的不存成正文，之前存下的空白由補抓的換掉', () async {
    final a = chapter(0, '/c/a.html');
    Future<String?> stored() async =>
        (await store.getContentEntry(book: book, chapter: a))?.content;
    expect(
      await store.saveRawContent(book: book, chapter: a, content: ' \u3000\n'),
      isFalse,
    );
    expect(await stored(), isNull);

    // 舊版或書架檔留下的。
    await store.contentDao.saveContent(
      contentKey: ReaderChapterContentStore.contentKeyFor(
        book: book,
        chapter: a,
      ),
      origin: book.origin,
      bookUrl: book.bookUrl,
      chapterUrl: a.url,
      chapterIndex: 0,
      content: '\u3000\n',
      updatedAt: 1,
    );
    expect(
      chaptersMissingContent(
        [a],
        await store.contentDao.getStoredChapterUrls(
          origin: book.origin,
          bookUrl: book.bookUrl,
        ),
      ),
      [a],
    );
    expect(
      await store.saveRawContent(book: book, chapter: a, content: '正文'),
      isTrue,
    );
    expect(await stored(), '正文');
  });

  test('volume headings and chapters without a URL are never missing', () {
    final missing = chaptersMissingContent([
      chapter(0, '第一卷', isVolume: true),
      chapter(1, ''),
      chapter(2, '/c/1.html'),
    ], const <String>{});

    expect(missing.map((c) => c.url), ['/c/1.html']);
  });

  test('chapters the source marks paid and not bought are not downloaded', () {
    final missing = chaptersMissingContent([
      chapter(0, '/c/free.html'),
      chapter(1, '/c/vip.html')..isVip = true,
      chapter(2, '/c/bought.html')
        ..isVip = true
        ..isPay = true,
    ], const <String>{});

    expect(missing.map((c) => c.url), ['/c/free.html', '/c/bought.html']);
  });
}
