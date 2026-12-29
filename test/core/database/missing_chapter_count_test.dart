// 資料庫數的「缺幾章」與程式判斷的完全相同：要下載的條件寫在 SQL 與
// chapterIsDownloadable 兩處，期望值一律用原本的程式算。

import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  const origin = 'https://source.example';

  /// 存一章的正文，不經過 DAO：連不會再寫進去的舊資料（NULL、空字串）也試。
  Future<void> store(
    BookChapter chapter,
    String? content, {
    String from = origin,
    int status = 1,
  }) => db.customStatement(
    'INSERT INTO reader_chapter_contents(contentKey, origin, bookUrl, '
    'chapterUrl, chapterIndex, content, status, updatedAt) '
    'VALUES (?, ?, ?, ?, ?, ?, ?, 1)',
    [
      '$from ${chapter.bookUrl} ${chapter.index}',
      from,
      chapter.bookUrl,
      chapter.url,
      chapter.index,
      content,
      status,
    ],
  );

  /// 兩種算法對 [bookUrl] 的結果相同，傳回缺的章數。
  Future<int> expectSame(String bookUrl) async {
    final chapters = await db.chapterDao.getByBook(bookUrl);
    final stored = await db.readerChapterContentDao.getStoredChapterUrls(
      origin: origin,
      bookUrl: bookUrl,
    );
    final expected = (
      total: chapters.length,
      downloadable: chapters.where(chapterIsDownloadable).length,
      missing: chaptersMissingContent(chapters, stored).length,
    );
    expect(
      await db.readerChapterContentDao.countMissingChapters(
        origin: origin,
        bookUrl: bookUrl,
      ),
      expected,
      reason: bookUrl,
    );
    return expected.missing;
  }

  test('分卷、付費、已購與網址的每一種組合，各自與放在一起都一樣', () async {
    final all = <BookChapter>[];
    var n = 0;
    for (final isVolume in [false, true]) {
      for (final isVip in [false, true]) {
        for (final isPay in [false, true]) {
          for (final url in ['', ' ', 'c']) {
            BookChapter chapter(String bookUrl) => BookChapter(
              bookUrl: bookUrl,
              url: url == 'c' ? 'c$n' : url,
              index: n,
              title: '章$n',
              isVolume: isVolume,
              isVip: isVip,
              isPay: isPay,
            );
            final alone = chapter('https://books.example/alone/$n');
            await db.chapterDao.replaceByBook(alone.bookUrl, [alone]);
            await expectSame(alone.bookUrl);
            await store(alone, '正文');
            expect(await expectSame(alone.bookUrl), 0);
            all.add(chapter('https://books.example/all'));
            n++;
          }
        }
      }
    }
    await db.chapterDao.replaceByBook('https://books.example/all', all);
    expect(await expectSame('https://books.example/all'), greaterThan(0));
  });

  test('沒有正文、只有空白、失敗、只在舊書源有的都算缺', () async {
    const bookUrl = 'https://books.example/content';
    BookChapter chapter(int index) => BookChapter(
      bookUrl: bookUrl,
      url: 'c$index',
      index: index,
      title: '章$index',
    );
    await db.chapterDao.replaceByBook(bookUrl, [
      for (var i = 0; i < 12; i++) chapter(i),
    ]);
    expect(await expectSame(bookUrl), 12);
    await store(chapter(0), null);
    await store(chapter(1), '');
    await store(chapter(2), '抓不到', status: 2);
    await store(chapter(3), '舊的正文', from: 'https://old.example');
    expect(await expectSame(bookUrl), 12);
    for (final (i, blank) in [' ', '\t\n', '　　', '\u00A0', '\uFEFF'].indexed) {
      await store(chapter(4 + i), blank);
    }
    expect(await expectSame(bookUrl), 12);
    await store(chapter(9), '\u0000');
    await store(chapter(10), ' 正文\n');
    // 比三千位元組長的不讀出來看，只會是舊版留下的，打開那一章時照樣重抓。
    await store(chapter(11), ' ' * 3001);
    expect(await expectSame(bookUrl), 9);
  });

  test('隨機的整本書逐本相同', () async {
    final random = Random(20261229);
    var missing = 0;
    for (var i = 0; i < 200; i++) {
      final bookUrl = 'https://books.example/random/$i';
      final count = random.nextInt(30);
      await db.chapterDao.replaceByBook(bookUrl, [
        for (var c = 0; c < count; c++)
          BookChapter(
            bookUrl: bookUrl,
            url: switch (random.nextInt(18)) {
              0 => '',
              1 => ' ',
              2 when c > 0 => 'c${c - 1}',
              _ => 'c$c',
            },
            index: c,
            title: '章$c',
            isVolume: random.nextInt(6) == 0,
            isVip: random.nextBool(),
            isPay: random.nextBool(),
          ),
      ]);
      for (final chapter in await db.chapterDao.getByBook(bookUrl)) {
        final kind = random.nextInt(8);
        if (kind == 0) continue;
        await store(
          chapter,
          switch (kind) {
            1 => null,
            2 => '',
            3 => ' \n',
            _ => '正文' * random.nextInt(2000),
          },
          from: kind == 4 ? 'https://old.example' : origin,
          status: kind == 5 ? 2 : 1,
        );
      }
      missing += await expectSame(bookUrl);
    }
    expect(missing, greaterThan(100));
  });
}
