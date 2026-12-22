import 'dart:convert';

import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';

class ReaderSessionFacade {
  const ReaderSessionFacade();

  Future<void> addCurrentBookToBookshelf({
    required Book book,
    required List<BookChapter> chapters,
    required ReaderLocation location,
    required String chapterTitle,
    required BookDao bookDao,
    required ChapterDao chapterDao,
    BookInUse? inUse,
    void Function()? onCompleted,
  }) async {
    // 寫入失敗仍留在原頁，原書的收藏狀態和進度要能原樣重試。
    final entry = book.copyWith(
      chapterIndex: location.chapterIndex,
      charOffset: location.charOffset,
      visualOffsetPx: location.visualOffsetPx,
      durChapterTitle: chapterTitle,
      isInBookshelf: true,
    );
    // 重開時照前後文字找回同一句（ADR 0042）：[location] 自己帶著就用它的，
    // 沒帶時留下退出前剛存、指著同一個位置的那份；都沒有才只存章節與字數。
    final anchor = location.hasContentIdentity
        ? location
        : ReaderOpenTarget.resume(entry).location;
    final saved = await bookDao.transaction(() async {
      final bookUrl = inUse == null
          ? entry.bookUrl
          : await inUse.currentUrl(bookDao);
      if (bookUrl == null) throw StateError('書籍已變更，請重新開啟');
      entry.bookUrl = bookUrl;
      // 閱讀中在書籍詳情檢查過更新時，資料庫已經是新目錄：照它，閱讀位置照
      // 章節網址對到新目錄的序號；還沒有目錄才存閱讀器手上這份。
      final storedChapters = await chapterDao.insertChaptersIfNone(
        entry.bookUrl,
        chapters,
      );
      final index = location.chapterIndex;
      if (!storedChapters && index >= 0 && index < chapters.length) {
        final moved = await MovedChapters.indexOf(
          chapterDao,
          entry.bookUrl,
          chapters[index].url,
        );
        if (moved != null) entry.chapterIndex = moved;
      }
      if (storedChapters) entry.totalChapterNum = chapters.length;
      entry.readerAnchorJson = anchor.hasContentIdentity
          ? jsonEncode(
              anchor
                  .copyWith(
                    chapterIndex: entry.chapterIndex,
                    visualOffsetPx: location.visualOffsetPx,
                  )
                  .toJson(),
            )
          : null;
      // 只寫閱讀器管的這幾欄：閱讀中在書籍詳情改的書名、封面不被手上這份
      // 蓋回去。
      return bookDao.saveShelfEntry(entry, withChapterCount: storedChapters);
    });
    book
      ..chapterIndex = saved.chapterIndex
      ..charOffset = saved.charOffset
      ..visualOffsetPx = saved.visualOffsetPx
      ..durChapterTitle = saved.durChapterTitle
      ..readerAnchorJson = saved.readerAnchorJson
      ..totalChapterNum = saved.totalChapterNum
      ..durChapterTime = saved.durChapterTime
      ..progressTime = saved.progressTime
      ..syncTime = saved.syncTime
      ..isInBookshelf = saved.isInBookshelf;
    AppEventBus().fire(AppEventBus.upBookshelf, data: book.bookUrl);
    onCompleted?.call();
  }
}
