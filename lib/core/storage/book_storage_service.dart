import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/storage/pending_book_removals.dart';
import 'package:synchronized/synchronized.dart';

import '../models/source/book_source.dart';
import 'book_asset_cleanup.dart';
import 'chapter_file_moves.dart';
import 'book_chapter_files.dart';
import 'book_illustration_storage.dart';
import 'reader_layout_cache.dart';

class BookStorageService {
  BookStorageService({
    BookDao? bookDao,
    ChapterDao? chapterDao,
    ReaderChapterContentDao? contentDao,
    DownloadDao? downloadDao,
    DownloadService? downloadService,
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
           (getIt.isRegistered<DownloadDao>() ? DownloadService() : null);

  final BookDao _bookDao;
  final ChapterDao _chapterDao;
  final ReaderChapterContentDao? _contentDao;
  final DownloadDao? _downloadDao;
  final DownloadService? _downloadService;
  late final _removals = PendingBookRemovals(_bookDao);

  /// 清除下載要等這本書已送出的工作停下。書架會補抓文字與漫畫，保留原有
  /// 暫停狀態；有聲書只接手動選取，連同還沒開始的選取一起撤掉。
  Future<void> clearDownloads(Book book) async {
    if (book.isLocal) return;
    final url = book.bookUrl;
    final audio = book.bookKind == BookSourceKind.audio;
    final revision = await _bookDao.revisionOf(url);
    final lease = audio
        ? await _downloadService?.quiesceForSourceSwitch(book)
        : null;
    final release = !audio ? await _downloadService?.holdBooks([url]) : null;
    var retired = false;
    try {
      if (await _bookDao.revisionOf(url) != revision) {
        throw BookNotRemovedException();
      }
      final current = await _bookDao.getByUrl(url);
      if (current == null && book.isInBookshelf ||
          current != null && current.origin != book.origin) {
        throw BookNotRemovedException();
      }
      if (audio && (lease != null || _downloadDao != null)) {
        final ok = await _bookDao.writeIfCurrent(revision, () async {
          if (lease != null) {
            await lease.retireInTransaction(_bookDao.appDatabase);
          } else {
            await _downloadDao!.deleteByUrl(url);
          }
          return true;
        });
        if (ok != true) throw BookNotRemovedException();
        retired = true;
      }
      if (audio || book.bookKind == BookSourceKind.comic) {
        await BookChapterFiles.deleteFor(book);
      }
      await ReaderLayoutCache.deleteBook(url);
      await BookIllustrationStorage.deleteFor(book);
      if (_contentDao != null) {
        await _bookDao.writeIfCurrent(
          revision,
          () => _contentDao.deleteByBook(book.origin, url),
        );
      }
    } finally {
      if (retired) {
        lease?.committed();
      } else {
        lease?.rolledBack();
      }
      release?.call();
    }
  }

  /// 使用者確認移出書架的那本書。確認框開著、或等下載停下的這段時間書可能
  /// 換了網址（本地書換到新檔案、換源），[currentUrl] 是它現在的網址，照它
  /// 移出。書早就不在書架上時什麼都不做；書還在卻移不掉時丟出
  /// [BookNotRemovedException]，不能當成移出了。
  Future<void> removeFromShelf(String Function() currentUrl) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      // 本地書換到新檔案和這筆紀錄一起寫進資料庫，不必等通知送到。
      final url = await _bookDao.currentUrlOf(currentUrl());
      final book = await _bookDao.getByUrl(url);
      if (book != null) {
        if (await discardBook(book)) return;
        continue;
      }
      // 換源的通知在資料庫寫好之後才送出，等它送到再看是不是換走了。
      await Future<void>.delayed(Duration.zero);
      if (await _bookDao.currentUrlOf(currentUrl()) == url) return;
    }
    throw BookNotRemovedException();
  }

  /// 刪掉 [book] 與它的目錄、正文、下載任務和檔案。資料庫裡已經沒有這本、
  /// 或等的途中換了一本時傳回 false。
  Future<bool> discardBook(
    Book book, {
    bool Function(Book stored)? keepIf,
  }) async {
    final done = LocalBookService.markDiscarding([book]);
    try {
      return await _discardBook(book, keepIf);
    } finally {
      done();
    }
  }

  Future<bool> _discardBook(
    Book book,
    bool Function(Book stored)? keepIf,
  ) async {
    final url = book.bookUrl;
    final revision = await _bookDao.revisionOf(url);
    // 下載收尾可能還要寫資料庫，先在交易外等。等到刪書提交才放行新任務。
    final lease = await _downloadService?.quiesceForSourceSwitch(book);
    int? removal;
    try {
      final removed = await _bookDao.writeIfCurrent(revision, () async {
        final stored = await _bookDao.getByUrl(url);
        if (stored != null &&
            (stored.origin != book.origin ||
                stored.isInBookshelf && !book.isInBookshelf ||
                (keepIf?.call(stored) ?? false))) {
          return false;
        }
        if (stored != null) removal = await _removals.record(stored);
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
        return false;
      }
      lease?.committed();
    } catch (_) {
      lease?.rolledBack();
      rethrow;
    }
    if (removal == null) return false;
    await _removals.finish(removal!, explicitlyRemoved: true);
    return true;
  }

  /// 清理沒有書的資料，與把整份備份寫進來，一次只做一件。可重入：還原最後
  /// 自己的那次清理直接跑。
  static final _cleaning = Lock(reentrant: true);

  /// 還原備份期間不清理：舊備份的正文與下載任務可能排在書的前面，這時清理
  /// 會把剛寫回來的當成沒有書的刪掉。已經在跑的清理先做完。
  static Future<T> withoutCleanup<T>(Future<T> Function() work) =>
      _cleaning.synchronized(work);

  /// 書架以外的書只在打開它的詳情或閱讀器時暫存，離開時就刪；沒刪到的
  /// （App 在那時被關掉、還原舊備份帶回來）連同不屬於書架上任何一本書的
  /// 目錄、正文與下載任務一起刪掉。開著的書（[BooksInUse]）不動。開 App
  /// 的進場播完、還原備份之後各跑一次。
  Future<void> discardUnshelvedBooks() =>
      _cleaning.synchronized(_discardAllUnshelved);

  Future<void> _discardAllUnshelved() async {
    // 先讀佇列再讀書架：讀的途中加入書架並排入下載的書，兩邊都看得到。
    final tasks = await _downloadDao?.getAll() ?? const <DownloadTask>[];
    final shelf = {
      for (final book in await _bookDao.getInBookshelf()) book.bookUrl,
    };
    for (final task in tasks) {
      if (!shelf.contains(task.bookUrl)) {
        await _retireOrphanDownload(task.bookUrl);
      }
    }
    await _removals.retry();
    void Function()? done;
    try {
      await _discardUnshelved((books) {
        done = LocalBookService.markDiscarding(books);
      });
    } finally {
      done?.call();
    }
    await ChapterFileMoves(_bookDao.appDatabase).sweep();
    await BookAssetCleanup(_bookDao).sweep();
  }

  /// 決定好要刪哪些、還沒動資料庫時呼叫 [onChosen]。
  Future<void> _discardUnshelved(void Function(List<Book>) onChosen) async {
    // 刪哪些照交易裡讀到的：清理途中加入書架、或剛打開的書都留著。
    final discarded = await _bookDao.appDatabase.transaction(() async {
      final inUse = BooksInUse.bookUrls;
      final books = [
        for (final book in await _bookDao.getAll())
          if (!book.isInBookshelf && !inUse.contains(book.bookUrl)) book,
      ];
      onChosen(books);
      final removals = <int>[];
      for (final book in books) {
        removals.add(await _removals.record(book));
        await _bookDao.deleteByUrl(book.bookUrl);
      }
      await _contentDao?.deleteNotOnShelf(except: inUse);
      await _chapterDao.deleteNotOnShelf(except: inUse);
      return removals;
    });
    for (final id in discarded) {
      await _removals.finish(id);
    }
  }

  /// 拿掉不屬於書架上任何一本書的下載任務，下載服務在跑時連同它記在記憶體
  /// 裡的一起。等正在跑的那一輪停住要一段時間，這本書可能正好加入書架或被
  /// 打開：停住之後在刪除的交易裡再看一次，還要用的就放行、照常下載。
  Future<void> _retireOrphanDownload(String bookUrl) async {
    if (BooksInUse.bookUrls.contains(bookUrl)) return;
    final lease = await _downloadService?.quiesceForSourceSwitch(
      Book(bookUrl: bookUrl),
    );
    var retired = false;
    try {
      retired = await _bookDao.appDatabase.transaction(() async {
        final stored = await _bookDao.getByUrl(bookUrl);
        if ((stored?.isInBookshelf ?? false) ||
            BooksInUse.bookUrls.contains(bookUrl)) {
          return false;
        }
        if (lease != null) {
          await lease.retireInTransaction(_bookDao.appDatabase);
        } else {
          await _downloadDao?.deleteByUrl(bookUrl);
        }
        return true;
      });
    } finally {
      if (retired) {
        lease?.committed();
      } else {
        lease?.rolledBack();
      }
    }
  }
}

/// 書還在書架上，這次沒能移出（[BookStorageService.removeFromShelf]）。
class BookNotRemovedException extends AppException {
  BookNotRemovedException() : super('這本書正在更新，請再試一次');
}
