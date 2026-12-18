import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/features/reader/text_view/progress/reader_chapter_shares.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/text_view/progress/progress_calculator.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

/// 全書進度照各章實際長度算，不照章數平均。
void main() {
  double bookPercent(ReaderChapterShares? shares, int chapter, int offset) =>
      ProgressCalculator(chapterCount: 4, shares: shares)
          .progressForLocation(
            ReaderLocation(chapterIndex: chapter, charOffset: offset),
            chapterLength: 100,
          )
          .bookPercent;

  test('沒有長度時和原本一樣照章數平均', () {
    expect(bookPercent(null, 2, 50), closeTo(62.5, 1e-9));
    expect(
      bookPercent(const ReaderChapterShares.even(4), 2, 50),
      closeTo(62.5, 1e-9),
    );
  });

  test('照各章長度：長的一章佔得多', () {
    // 第一章 1000、其他三章各 100：讀完第一章已經是 1000/1300。
    final shares = ReaderChapterShares.fromLengths([1000, 100, 100, 100]);
    expect(bookPercent(shares, 1, 0), closeTo(1000 / 1300 * 100, 1e-9));
    expect(bookPercent(shares, 0, 50), closeTo(500 / 1300 * 100, 1e-9));
    expect(bookPercent(shares, 3, 100), closeTo(100, 1e-9));
  });

  test('還沒下載的章照已下載的平均，分卷佔 0', () {
    final shares = ReaderChapterShares.fromLengths([0, 300, null, 100]);
    // 已知平均 200：0 + 300 + 200 + 100 = 600。
    expect(shares.startOf(1), 0);
    expect(shares.shareOf(1), closeTo(0.5, 1e-9));
    expect(shares.startOf(3), closeTo(500 / 600, 1e-9));
    expect(shares.startOf(3) + shares.shareOf(3), closeTo(1, 1e-9));
  });

  test('一章都還沒下載：還不知道的章各算一份，分卷照樣佔 0', () {
    final shares = ReaderChapterShares.fromLengths([0, null, null]);
    expect(shares.shareOf(0), 0);
    expect(shares.shareOf(1), closeTo(0.5, 1e-9));
    expect(shares.startOf(2), closeTo(0.5, 1e-9));
  });

  group('載入中頁首頁尾的進度（ReaderInfoTarget.progressFrom）', () {
    final shares = ReaderChapterShares.fromLengths([100, 1000, 1000, 1000]);
    // 上次照章數平均存的骨架頁：第二章章首 25%。
    const saved = ProgressSnapshot(
      chapterIndex: 1,
      chapterCount: 4,
      chapterPercent: 0,
    );

    test('同一章：章內比例沿用，權重用這次讀到的', () {
      final target = ReaderInfoTarget(
        chapterIndex: 1,
        chapterCount: 4,
        title: '第二章',
        shares: shares,
      );
      expect(
        target.progressFrom(saved).bookPercent,
        closeTo(100 / 3100 * 100, 1e-9),
      );
    });

    test('這次的權重還沒讀到：用上次存的', () {
      const weighted = ProgressSnapshot(
        chapterIndex: 1,
        chapterCount: 4,
        chapterPercent: 50,
        chapterStart: 0.1,
        chapterShare: 0.3,
      );
      const target = ReaderInfoTarget(
        chapterIndex: 1,
        chapterCount: 4,
        title: '第二章',
      );
      expect(target.progressFrom(weighted).bookPercent, closeTo(25, 1e-9));
    });

    test('章數變了：不沿用上次的權重', () {
      final target = ReaderInfoTarget(
        chapterIndex: 1,
        chapterCount: 5,
        title: '第二章',
      );
      expect(target.progressFrom(saved).bookPercent, closeTo(20, 1e-9));
    });
  });

  test('資料庫讀得到每章正文的位元組數，失敗的與別本書的不算', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final dao = ReaderChapterContentDao(db);
    Future<void> save(String book, String url, String content) =>
        dao.saveContent(
          contentKey: '$book$url',
          origin: 'o',
          bookUrl: book,
          chapterUrl: url,
          chapterIndex: 0,
          content: content,
          updatedAt: 0,
        );
    await save('b', 'c1', '雨是從傍晚開始下的。');
    await save('b', 'c2', 'abc');
    await save('other', 'c1', '別本書');
    await dao.saveFailure(
      contentKey: 'bc3',
      origin: 'o',
      bookUrl: 'b',
      chapterUrl: 'c3',
      chapterIndex: 2,
      message: '取不到',
      updatedAt: 0,
    );
    expect(await dao.getStoredContentBytes(origin: 'o', bookUrl: 'b'), {
      'c1': 30,
      'c2': 3,
    });
  });

  test('已存的卷首語不改變普通章節的全書進度', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final book = Book(bookUrl: 'b', origin: 'o', name: '書');
    final repository = ReaderChapterRepository(
      book: book,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      contentDao: db.readerChapterContentDao,
      initialChapters: [
        for (final (index, title) in ['第一卷', '一', '二'].indexed)
          BookChapter(
            bookUrl: 'b',
            url: 'https://s.example/$index',
            title: title,
            index: index,
            isVolume: index == 0,
          ),
      ],
    );
    addTearDown(repository.dispose);
    for (final chapter in repository.chapters) {
      await db.readerChapterContentDao.saveContent(
        contentKey: chapter.url,
        origin: book.origin,
        bookUrl: book.bookUrl,
        chapterUrl: chapter.url,
        chapterIndex: chapter.index,
        content: ['卷首語', '甲', '乙乙乙'][chapter.index],
        updatedAt: 0,
      );
    }
    final shares = await repository.loadChapterShares();
    expect(shares.shareOf(0), 0);
    expect(shares.startOf(2), 0.25);
  });

  test('章數和目錄對不上（目錄剛更新）時照章數平均，不用舊的長度', () {
    final shares = ReaderChapterShares.fromLengths([1000, 100, 100]);
    expect(bookPercent(shares, 2, 50), closeTo(62.5, 1e-9));
  });
}
