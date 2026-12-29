import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/storage/books_in_use.dart';

/// 書源沒有提供卷首網址時，目錄以卷名加序號作為識別。
bool isTitleOnlyVolume(BookChapter chapter) =>
    chapter.isVolume &&
    (chapter.url.isEmpty || chapter.url.startsWith(chapter.title));

/// 有網址的普通章節。分卷即使有卷首語，也只在閱讀時按需抓取。
bool chapterHasContent(BookChapter chapter) =>
    !chapter.isVolume && chapter.url.isNotEmpty;

/// [index] 之後第一個有正文的章節的網址；後面都沒有時是 null。
String? nextReadableChapterUrl(List<BookChapter> chapters, int index) =>
    chapters.skip(index + 1).where(chapterHasContent).firstOrNull?.url;

/// 要下載的章節：有正文，而且不是付費還沒買的（網站只會回付費提示）。
bool chapterIsDownloadable(BookChapter chapter) =>
    chapterHasContent(chapter) && !chapter.isLocked;

/// [chapters] 中要下載、但網址不在 [storedUrls] 裡的章節。
List<BookChapter> chaptersMissingContent(
  List<BookChapter> chapters,
  Set<String> storedUrls,
) => chapters
    .where((c) => chapterIsDownloadable(c) && !storedUrls.contains(c.url))
    .toList();

class ReaderChapterContentStore {
  ReaderChapterContentStore({
    this.inUse,
    required this.chapterDao,
    required this.contentDao,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ChapterDao chapterDao;
  final BookInUse? inUse;
  final ReaderChapterContentDao contentDao;
  final DateTime Function() _now;

  Future<ReaderChapterContentEntry?> getContentEntry({
    required Book book,
    required BookChapter chapter,
  }) {
    return contentDao.getEntry(
      contentKey: contentKeyFor(book: book, chapter: chapter),
    );
  }

  /// 存這一章的正文，存了是 true。[replaceStored] 是使用者明確要換掉的
  /// （重新取得本章、單章借源）；其他是自動補抓，這一章已經有存好的正文
  /// 時不蓋（[ReaderChapterContentDao.fillContent]，ADR 0080）。
  Future<bool> saveRawContent({
    required Book book,
    required BookChapter chapter,
    required String content,
    bool saveChapterMetadata = true,
    bool replaceStored = false,
  }) async {
    if (content.trim().isEmpty) return false;
    return _unlessLocked(book, chapter, () async {
      final contentKey = contentKeyFor(book: book, chapter: chapter);
      final updatedAt = _now().millisecondsSinceEpoch;
      if (replaceStored) {
        await contentDao.saveContent(
          contentKey: contentKey,
          origin: book.origin,
          bookUrl: book.bookUrl,
          chapterUrl: chapter.url,
          chapterIndex: chapter.index,
          content: content,
          updatedAt: updatedAt,
        );
      } else if (!await contentDao.fillContent(
        contentKey: contentKey,
        origin: book.origin,
        bookUrl: book.bookUrl,
        chapterUrl: chapter.url,
        chapterIndex: chapter.index,
        content: content,
        updatedAt: updatedAt,
      )) {
        return false;
      }
      if (saveChapterMetadata) {
        await chapterDao.updateFetchedChapter(chapter);
      }
      return true;
    });
  }

  Future<void> saveFailure({
    required Book book,
    required BookChapter chapter,
    required String message,
    bool saveChapterMetadata = true,
  }) async {
    if (message.isEmpty) return;
    await _unlessLocked(book, chapter, () async {
      // 重抓失敗不蓋掉已經存好的正文：正文只在使用者明確的動作中刪除
      // （ADR 0008）。
      final existing = await getContentEntry(book: book, chapter: chapter);
      if (existing != null &&
          existing.hasDisplayContent &&
          !existing.isFailed) {
        return false;
      }
      if (saveChapterMetadata) {
        await chapterDao.updateFetchedChapter(chapter);
      }
      await contentDao.saveFailure(
        contentKey: contentKeyFor(book: book, chapter: chapter),
        origin: book.origin,
        bookUrl: book.bookUrl,
        chapterUrl: chapter.url,
        chapterIndex: chapter.index,
        message: message,
        updatedAt: _now().millisecondsSinceEpoch,
      );
      return true;
    });
  }

  /// 付費還沒買的章節不存：網站回的是付費提示，買了之後還會重抓；之前
  /// 免費時存的正文也不被它蓋掉。以資料庫目前的目錄為準，閱讀器與下載手上
  /// 的章節可能是改付費之前的快照；判斷與寫入在同一個交易裡，中間不會被
  /// 換目錄。
  Future<bool> _unlessLocked(
    Book book,
    BookChapter chapter,
    Future<bool> Function() save,
  ) {
    return chapterDao.transaction(() async {
      // 讀這一章的途中書換了位置：正文是照舊網址存的，不留在舊網址底下。
      if (inUse case final opened?
          when await opened.currentUrl(chapterDao.attachedDatabase.bookDao) !=
              book.bookUrl) {
        return false;
      }
      final current = await chapterDao.getByUrl(chapter.bookUrl, chapter.url);
      // 查詢進行中已換成另一份目錄：不把舊網址的章節存回去。試讀剛開始
      // 還沒有任何目錄時仍可先存正文。
      if (current == null &&
          await chapterDao.getChapter(book.bookUrl, 0) != null) {
        return false;
      }
      if ((current ?? chapter).isLocked) return false;
      return save();
    });
  }

  Future<void> deleteStoredContentForBook({required Book book}) async {
    await contentDao.deleteByBook(book.origin, book.bookUrl);
  }

  static String contentKeyFor({
    required Book book,
    required BookChapter chapter,
  }) => ReaderChapterContentDao.contentKey(
    origin: book.origin,
    bookUrl: book.bookUrl,
    chapterUrl: chapter.url,
  );

  /// [key] 那一章已經在抓時等同一份，沒有才用 [start] 抓；抓完就從
  /// [inFlight] 拿掉。
  static Future<T> joinInFlight<T>(
    Map<String, Future<T>> inFlight,
    String key,
    Future<T> Function() start,
  ) {
    if (inFlight[key] case final existing?) return existing;
    final request = inFlight[key] = start();
    return request.whenComplete(() {
      if (identical(inFlight[key], request)) inFlight.remove(key);
    });
  }

  static String inFlightKeyFor({
    required Book book,
    required BookChapter chapter,
    required int chapterIndex,
    required BookSource? sourceOverride,
    required bool forceRefresh,
    required bool saveChapterMetadata,
    required int maxAttempts,
  }) {
    final sourceKey = sourceOverride?.bookSourceUrl.trim() ?? '';
    final attempts = maxAttempts < 1 ? 1 : maxAttempts;
    return '${contentKeyFor(book: book, chapter: chapter)}\n'
        'source=$sourceKey\n'
        'index=$chapterIndex\n'
        'refresh=$forceRefresh\n'
        'metadata=$saveChapterMetadata\n'
        'attempts=$attempts';
  }
}
