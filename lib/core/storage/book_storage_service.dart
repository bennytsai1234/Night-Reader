import 'dart:io';

import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/reader_layout_cache.dart';
import 'package:path/path.dart' as p;

class BookStorageService {
  BookStorageService({
    BookDao? bookDao,
    ChapterDao? chapterDao,
    ReaderChapterContentDao? contentDao,
    DownloadDao? downloadDao,
    DownloadService? downloadService,
    BookCoverStorageService? coverStorage,
  }) : _bookDao = bookDao ?? getIt<BookDao>(),
       _chapterDao = chapterDao ?? getIt<ChapterDao>(),
       _contentDao =
           contentDao ??
           (getIt.isRegistered<ReaderChapterContentDao>()
               ? getIt<ReaderChapterContentDao>()
               : null),
       _downloadDao =
           downloadDao ??
           (getIt.isRegistered<DownloadDao>() ? getIt<DownloadDao>() : null),
       _downloadService =
           downloadService ??
           (getIt.isRegistered<DownloadDao>() ? DownloadService() : null),
       _coverStorage = coverStorage ?? BookCoverStorageService();

  final BookDao _bookDao;
  final ChapterDao _chapterDao;
  final ReaderChapterContentDao? _contentDao;
  final DownloadDao? _downloadDao;
  final DownloadService? _downloadService;
  final BookCoverStorageService _coverStorage;

  Future<void> discardBook(Book book) async {
    final url = book.bookUrl;
    final revision = await _bookDao.revisionOf(url);
    // 下載收尾可能還要寫資料庫，先在交易外等。等到刪書提交才放行新任務。
    final lease = await _downloadService?.quiesceForSourceSwitch(book);
    try {
      final removed = await _bookDao.writeIfCurrent(revision, () async {
        final stored = await _bookDao.getByUrl(url);
        if (stored != null &&
            (stored.origin != book.origin ||
                stored.isInBookshelf && !book.isInBookshelf)) {
          return false;
        }
        if (lease != null) {
          await lease.retireInTransaction(_bookDao.appDatabase);
        } else {
          await _downloadDao?.deleteByUrl(url);
        }
        await _contentDao?.deleteByBook(book.origin, url);
        await _chapterDao.deleteByBook(url);
        await _bookDao.deleteByUrl(url);
        return true;
      });
      if (removed != true) {
        lease?.rolledBack();
        return;
      }
      lease?.committed();
    } catch (_) {
      lease?.rolledBack();
      rethrow;
    }
    await _discardFiles(book);
  }

  /// 書架以外的書只在打開它的詳情或閱讀器時暫存，離開時就刪；沒刪到的
  /// （App 在那時被關掉、還原舊備份帶回來）連同不屬於書架上任何一本書的
  /// 目錄、正文與下載任務一起刪掉。開著的書（[BooksInUse]）不動。開 App
  /// 的進場播完、還原備份之後各跑一次。
  Future<void> discardUnshelvedBooks() async {
    final shelf = {
      for (final book in await _bookDao.getInBookshelf()) book.bookUrl,
    };
    for (final task in await _downloadDao?.getAll() ?? const <DownloadTask>[]) {
      if (shelf.contains(task.bookUrl) ||
          BooksInUse.bookUrls.contains(task.bookUrl)) {
        continue;
      }
      await _retireDownload(task.bookUrl);
    }
    // 刪哪些照交易裡讀到的：清理途中加入書架、或剛打開的書都留著。
    final discarded = await _bookDao.appDatabase.transaction(() async {
      final inUse = BooksInUse.bookUrls;
      final books = [
        for (final book in await _bookDao.getAll())
          if (!book.isInBookshelf && !inUse.contains(book.bookUrl)) book,
      ];
      for (final book in books) {
        await _bookDao.deleteByUrl(book.bookUrl);
      }
      await _contentDao?.deleteNotOnShelf(except: inUse);
      await _chapterDao.deleteNotOnShelf(except: inUse);
      return books;
    });
    for (final book in discarded) {
      await _discardFiles(book);
    }
  }

  /// 下載服務在跑時連同它記在記憶體裡的任務一起退掉。
  Future<void> _retireDownload(String bookUrl) async {
    if (_downloadService != null) {
      await _downloadService.retireBook(bookUrl);
    } else {
      await _downloadDao?.deleteByUrl(bookUrl);
    }
  }

  Future<void> _discardFiles(Book book) async {
    await _coverStorage.deleteBookAssets(book);
    await ReaderLayoutCache.deleteBook(book.bookUrl);
    if (book.isLocal) await _deleteLocalOriginal(book);
  }

  /// 本地書移出書架後，App 資料夾裡那份原檔沒有別的書用就跟著刪掉；不在
  /// App 資料夾裡的（很舊的版本直接指著選檔器給的檔）不動。本地漫畫的原檔
  /// 是一個資料夾（一話一個 CBZ，ADR 0052），整個刪掉。
  Future<void> _deleteLocalOriginal(Book book) async {
    final path = LocalBookService.filePathOf(book);
    try {
      final dir = await AppStoragePaths.localBooksDir();
      if (!p.isWithin(dir.path, path)) return;
      // 還原的舊資料可能有兩本書指著同一個檔。
      for (final other in await _bookDao.getAll()) {
        if (other.isLocal &&
            p.equals(LocalBookService.filePathOf(other), path)) {
          return;
        }
      }
      final file = File(path);
      if (await file.exists()) await file.delete();
      final folder = Directory(path);
      if (await folder.exists()) await folder.delete(recursive: true);
    } on FileSystemException catch (error) {
      AppLog.e('刪除本地書原檔失敗', error: error);
    }
  }
}
