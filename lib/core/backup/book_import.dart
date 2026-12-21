import 'package:drift/drift.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/core/sync/progress_sync.dart';

/// 從書架檔或備份加入書。書、閱讀位置、目錄方向與舊工作的版本一起提交。
extension BookImport on BookDao {
  /// 匯入書架檔時保留已經在架上的書，只補缺的目錄。還原則以備份為準。
  Future<({bool written, int chapters})> importBook(
    Book book, {
    required bool keepShelfBook,
    List<BookChapter> toc = const [],
  }) => transaction(() async {
    final url = book.bookUrl;
    final existing = await getByUrl(url);
    final flip =
        existing != null && existing.getReverseToc() != book.getReverseToc();
    final chapters = appDatabase.chapterDao;
    if (keepShelfBook && existing != null && existing.isInBookshelf) {
      final filled =
          toc.isNotEmpty &&
          await chapters.insertChaptersIfNone(
            url,
            flip ? reversedToc(toc) : toc,
          );
      if (filled) {
        // 本機進度可能來自少了幾章的舊目錄。只改對位，不把它算成剛讀過。
        final oldIndex = existing.chapterIndex;
        await _alignToStoredToc(existing);
        if (existing.chapterIndex != oldIndex) {
          await writeFields(
            existing,
            BooksCompanion(
              chapterIndex: Value(existing.chapterIndex),
              durChapterTitle: Value(existing.durChapterTitle),
              readerAnchorJson: Value(existing.readerAnchorJson),
            ),
          );
        }
      }
      return (written: false, chapters: filled ? toc.length : 0);
    }

    if (flip) {
      // 舊書籤與標註要記住翻轉之前的方向，即使檔案另帶整份目錄也一樣。
      await BookTocReverser(
        bookDao: this,
        chapterDao: chapters,
        bookmarkDao: appDatabase.bookmarkDao,
        highlightDao: appDatabase.highlightDao,
      ).setReversed(existing, book.getReverseToc());
    }
    if (toc.isNotEmpty) {
      await chapters.replaceByBook(url, toc);
    } else if (existing != null) {
      await _alignToStoredToc(book);
    }
    await invalidateWrites(url);
    await upsert(book);
    return (written: true, chapters: toc.length);
  });

  /// 匯入的 [book] 的閱讀進度是另一台目錄的章節序號；檔裡沒有目錄時，這台
  /// 存著的目錄（書源版本不同、插過章）同一個序號可能是別章，開書時就停在
  /// 錯的那一章（續讀不帶章名再對）。照同步的做法
  /// （[SyncedProgress.chapterIndexIn]）先找同名、離原序號最近的章；章名對
  /// 不到時序號照匯入的，等開書讀到目錄再說。目錄已照匯入的方向翻好，序號
  /// 不用再換方向。
  Future<void> _alignToStoredToc(Book book) async {
    final wanted = book.durChapterTitle?.trim() ?? '';
    if (wanted.isEmpty) return;
    final titles = await appDatabase.chapterDao.titlesByBook(book.bookUrl);
    if (titles.isEmpty) return;
    final position = SyncedProgress(
      chapterIndex: book.chapterIndex,
      charOffset: book.charOffset,
      chapterTitle: wanted,
      time: 0,
    );
    final index = position.chapterIndexIn(
      titles,
      reversed: book.getReverseToc(),
    );
    if (index == book.chapterIndex || titles[index].trim() != wanted) return;
    // 錨點記的是另一個序號，開書時本來就不會採用；同步套進度時也清掉。
    book
      ..chapterIndex = index
      ..durChapterTitle = titles[index]
      ..readerAnchorJson = null;
  }
}
