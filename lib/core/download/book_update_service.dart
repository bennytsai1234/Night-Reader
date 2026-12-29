import 'dart:async';

import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_toc_replacer.dart';
import 'package:night_reader/core/storage/chapter_file_moves.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';

/// 把書架上一本書還沒下載的章節排進背景下載（ADR 0008）。
typedef ShelfBookDownloader = Future<void> Function(
  String bookUrl, {
  bool hasNewChapters,
});

class BookUpdateCheckResult {
  const BookUpdateCheckResult({
    required this.bookUrl,
    required this.newChapterCount,
    this.error,
  }) : skipped = false;

  /// 檢查途中書被移出書架或換了書源，查到的沒有寫入：不算失敗，也不能當成
  /// 沒有新章節。
  const BookUpdateCheckResult.skipped({required this.bookUrl})
    : newChapterCount = 0,
      error = null,
      skipped = true;

  final String bookUrl;
  final int newChapterCount;
  final Object? error;
  final bool skipped;

  bool get hasUpdate => newChapterCount > 0;
  bool get failed => error != null;
}

/// 從書源抓一本書的詳情與目錄寫回資料庫，寫好後交給書架自動下載。
///
/// 書架的下拉與開 App 檢查、書架上單本與多選的「檢查更新」、書籍詳情的
/// 「檢查更新」都走這裡。同一本書（網址＋書源）已在檢查時接上同一次：
/// 不重複發請求，後到的也不會因為先到的那次已寫入新目錄，就把新章節數算
/// 成 0。各入口只決定怎麼呈現結果。
class BookUpdateService {
  BookUpdateService({required this._keepDownloaded, BookDao? bookDao})
    : _bookDao = bookDao ?? getIt<BookDao>();

  final ShelfBookDownloader _keepDownloaded;
  final BookDao _bookDao;

  /// 進行中的檢查。書架與書籍詳情各自建立實例，所以放在 static 上共用。
  static final Map<(BookRevision, String), Future<BookUpdateCheckResult>>
  _checking = {};

  Future<BookUpdateCheckResult> check(Book book) async {
    if (book.isLocal) {
      return BookUpdateCheckResult(bookUrl: book.bookUrl, newChapterCount: 0);
    }
    final revision = await _bookDao.revisionOf(book.bookUrl);
    final key = (revision, book.origin);
    // 不能寫成 `=> _checking.remove(...)`：remove 回傳的就是這個 Future，
    // whenComplete 會等它，變成自己等自己。
    return _checking[key] ??= _check(book, revision).whenComplete(() {
      _checking.remove(key);
    });
  }

  Future<BookUpdateCheckResult> _check(Book book, BookRevision revision) async {
    final checkedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      final refreshed = await _refreshInSourceIsolate(
        book,
        checkedAt,
        revision,
      );
      if (refreshed == null ||
          await _bookDao.revisionOf(book.bookUrl) != revision) {
        return BookUpdateCheckResult.skipped(bookUrl: book.bookUrl);
      }
      final (:newCount, :moved) = refreshed;
      // 換了網址的章：開著的閱讀器存進度照它找到同一章。
      MovedChapters.record(book.bookUrl, moved);
      if (moved.isNotEmpty &&
          (book.bookKind == BookSourceKind.comic ||
              book.bookKind == BookSourceKind.audio)) {
        try {
          await ChapterFileMoves(_bookDao.appDatabase).finish(book);
        } catch (error, stack) {
          AppLog.e('目錄已更新，章節檔名下次接續', error: error, stackTrace: stack);
        }
      }
      // 目錄寫好了：新章節（或之前沒排到的章節）接著下載。不在書架上的書
      // 由下載服務略過。
      try {
        await _keepDownloaded(book.bookUrl, hasNewChapters: newCount > 0);
      } catch (error) {
        AppLog.w('書架自動下載排程失敗 ${book.bookUrl}: $error');
      }
      return BookUpdateCheckResult(
        bookUrl: book.bookUrl,
        newChapterCount: newCount,
      );
    } catch (e) {
      AppLog.w('檢查書籍更新失敗 ${book.name}: $e');
      await _bookDao.writeIfCurrent(revision, () async {
        final current = await _bookDao.getByUrl(book.bookUrl);
        if (current?.origin == book.origin) {
          await _bookDao.updateLastCheckTime(book.bookUrl, checkedAt);
        }
      });
      return BookUpdateCheckResult(
        bookUrl: book.bookUrl,
        newChapterCount: 0,
        error: e,
      );
    }
  }
}

/// 在書源 isolate 抓詳情與目錄並寫回資料庫，只把新章節數與換了網址的章
/// 傳回來：上千章的目錄不必複製回畫面執行緒，比對與寫入也不在畫面執行緒
/// 上做。工作會送進書源 isolate，所以在頂層函式裡建立，只捕捉書與時間。
Future<_Refreshed?> _refreshInSourceIsolate(
  Book book,
  int checkedAt,
  BookRevision revision,
) => SourceIsolate.run(
  (cancelToken) => _refreshFromSource(book, checkedAt, revision),
  affinity: book.origin,
);

/// 寫回資料庫並回傳新章節數與換了網址的章（舊網址 → 新網址，
/// [BookTocReplacer.replace]）；檢查期間書被移出書架或換了書源時不寫，回傳
/// null。
///
/// 網路請求期間使用者可能在讀這本書、改了設定或把它移出書架，所以寫回時
/// 以資料庫裡最新的一筆為準，只換掉書源給的欄位。
Future<_Refreshed?> _refreshFromSource(
  Book book,
  int checkedAt,
  BookRevision revision,
) async {
  final bookDao = getIt<BookDao>();
  final tocReplacer = BookTocReplacer(
    chapterDao: getIt<ChapterDao>(),
    contentDao: getIt.isRegistered<ReaderChapterContentDao>()
        ? getIt<ReaderChapterContentDao>()
        : null,
  );
  final sourceService = BookSourceService();
  final source = await getIt<BookSourceDao>().getByUrl(book.origin);
  if (source == null || !source.isReadingEnabledByRuntime) {
    throw StateError('找不到可閱讀書源');
  }
  final request = book.copyWith()
    ..infoHtml = book.infoHtml
    ..tocHtml = book.tocHtml;
  final info = await sourceService.getBookInfo(source, request);
  // 下面會用它換掉已存的目錄，所以目錄分頁要全部抓到；漏一頁或抓到空
  // 目錄就當這次檢查失敗，舊目錄不動。
  final chapters = await sourceService.getChapterList(
    source,
    info,
    requireComplete: true,
  );
  info.bookUrl = book.bookUrl;
  info.origin = book.origin;
  if (info.tocUrl.isEmpty) {
    info.tocUrl = book.tocUrl;
  }
  return bookDao.writeIfCurrent<_Refreshed?>(revision, () async {
    final stored = await bookDao.getByUrl(book.bookUrl);
    // 檢查期間移出書架或換了書源：不寫回，免得書又回到書架上。不在
    // 書架上的書（從搜尋或發現打開的詳情）照樣寫回。
    if (book.isInBookshelf && (stored == null || !stored.isInBookshelf) ||
        stored != null && stored.origin != book.origin) {
      return null;
    }
    final current = stored ?? book;
    // 詳情也可能被讀者編輯。等書源回覆時改過的欄位，以這台的編輯為準。
    if (current.name != book.name) info.name = current.name;
    if (current.author != book.author) info.author = current.author;
    if (current.kind != book.kind) info.kind = current.kind;
    if (current.tocUrl != book.tocUrl) info.tocUrl = current.tocUrl;
    info.originName = current.originName;
    // 別的書源給的封面不跟著這個書源的網址換。
    info.coverLocalPath =
        current.coverUrl == info.coverUrl ||
            BookCoverStorageService.isPicked(current.coverLocalPath)
        ? current.coverLocalPath
        : null;
    info.isInBookshelf = current.isInBookshelf;
    info.group = current.group;
    info.order = current.order;
    info.syncTime = current.syncTime;
    info.chapterIndex = current.chapterIndex;
    info.charOffset = current.charOffset;
    info.visualOffsetPx = current.visualOffsetPx;
    info.durChapterTitle = current.durChapterTitle;
    info.durChapterTime = current.durChapterTime;
    info.progressTime = current.progressTime;
    info.readerAnchorJson = current.readerAnchorJson;
    info.canUpdate = current.canUpdate;
    info.customCoverUrl = current.customCoverUrl;
    info.customCoverLocalPath = current.customCoverLocalPath;
    info.customIntro = current.customIntro;
    info.customTag = current.customTag;
    info.readConfig = current.readConfig;
    // 抓目錄的期間讀者切了反轉目錄（[BookTocReverser]）：抓到的是切之前的
    // 順序，照現在的翻過來才和存著的一致。
    final reversedSince =
        (book.readConfig?.reverseToc ?? false) !=
        (current.readConfig?.reverseToc ?? false);
    final (chapters: toc, progressMoved: _, :moved) = await tocReplacer.replace(
      info,
      reversedSince ? reversedToc(chapters) : chapters,
    );
    info.fillChapterTitle(toc);
    final oldTotal = current.totalChapterNum > 0
        ? current.totalChapterNum
        : toc.length;
    final newCount = toc.length > oldTotal ? toc.length - oldTotal : 0;
    info.lastCheckTime = checkedAt;
    info.lastCheckCount = newCount;
    info.totalChapterNum = toc.length;
    info.latestChapterTitle = toc.last.title;
    if (newCount > 0) {
      info.latestChapterTime = checkedAt;
    }
    await bookDao.upsert(info);
    return (newCount: newCount, moved: moved);
  });
}

typedef _Refreshed = ({int newCount, Map<String, String> moved});
