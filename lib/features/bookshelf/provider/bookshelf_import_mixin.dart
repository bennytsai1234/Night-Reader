import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:path/path.dart' as p;

import 'bookshelf_provider_base.dart';

/// 書架上已經有同名、同格式的本地書，要不要更新那本（傳回 true 是更新，
/// [LocalBookService.addToShelf]）。
typedef AskLocalBookUpdate = Future<bool> Function(Book existing);

/// BookshelfProvider 的本地書籍匯入邏輯擴展
mixin BookshelfImportMixin on BookshelfProviderBase {
  /// 書架上已經有同一個檔（原檔指紋相同）也算成功，不再加一次。有同名、
  /// 同格式、內容不同的書時問 [askUpdate]。
  Future<bool> importLocalBookPath(
    String path, {
    AskLocalBookUpdate? askUpdate,
  }) async {
    isLoading = true;
    notifyListeners();
    try {
      if (await _importOne(path, askUpdate) == null) return false;
      await loadBooks();
      return true;
    } finally {
      isLoading = false;
      notifyListeners();
    }
  }

  /// 一次加入選好的好幾個檔（書架「加入本地書」的多選）。其中一個失敗不
  /// 影響其他：每一本各自匯入，最後只重讀一次書架。傳回成功的本數與失敗的
  /// 檔名（不含副檔名）和原因（`檔名：原因`）；書架上本來就有同一個檔的
  /// 不算新加的，列在 `existing`（書名）。[onProgress] 每做完一本（含失敗的）
  /// 呼叫一次。
  Future<({int added, List<String> failed, List<String> existing})>
  importLocalBookPaths(
    List<String> paths, {
    void Function(int done, int total)? onProgress,
    AskLocalBookUpdate? askUpdate,
  }) async {
    isLoading = true;
    notifyListeners();
    var added = 0;
    var done = 0;
    final failed = <String>[];
    final existing = <String>[];
    try {
      // 匯入前書架上每本書的原檔指紋：傳回的書本來就在、指紋沒變，就是同一個
      // 檔（更新同名的那本時指紋會換）。
      final shelfFingerprints = {
        for (final book in await bookDao.getInBookshelf())
          book.bookUrl: book.fileFingerprint,
      };
      onProgress?.call(done, paths.length);
      for (final path in paths) {
        try {
          final book = await _importOne(path, askUpdate);
          if (book == null) {
            failed.add('${p.basenameWithoutExtension(path)}：讀不出書的內容');
          } else if (shelfFingerprints.containsKey(book.bookUrl) &&
              !ComicChapterFiles.isArchive(path) &&
              (shelfFingerprints[book.bookUrl] == null ||
                  shelfFingerprints[book.bookUrl] == book.fileFingerprint)) {
            existing.add(book.name);
          } else {
            added += 1;
            shelfFingerprints[book.bookUrl] = book.fileFingerprint;
          }
        } catch (error, stackTrace) {
          AppLog.e('匯入本地書失敗: $error', error: error, stackTrace: stackTrace);
          failed.add(
            '${p.basenameWithoutExtension(path)}：${userErrorReason(error)}',
          );
        } finally {
          done += 1;
          onProgress?.call(done, paths.length);
        }
      }
      await loadBooks();
    } finally {
      isLoading = false;
      notifyListeners();
    }
    return (added: added, failed: failed, existing: existing);
  }

  /// 一個檔加入書架：單一個 CBZ／ZIP 是只有一話的本地漫畫（ADR 0052），
  /// 其他照 TXT／EPUB 匯入。成功傳回書架上的那本（包含書架上已經有同一個
  /// 檔、選了更新同名的那本），讀不出內容傳回 null。
  Future<Book?> _importOne(String path, AskLocalBookUpdate? askUpdate) async {
    if (ComicChapterFiles.isArchive(path)) return importLocalComic(path);
    return LocalBookService().addToShelf(
      path,
      bookDao: bookDao,
      chapterDao: chapterDao,
      contentDao: getIt.isRegistered<ReaderChapterContentDao>()
          ? getIt<ReaderChapterContentDao>()
          : null,
      askUpdate: askUpdate,
    );
  }

  /// 匯入本地漫畫（作品資料夾或單一個 CBZ／ZIP），傳回書架上的那本；裡面
  /// 沒有漫畫時傳回 null。[onProgress] 每整理好一話呼叫一次。
  Future<Book?> importLocalComic(
    String path, {
    void Function(int done, int total)? onProgress,
  }) async {
    final book = await LocalComicService(
      bookDao: bookDao,
      chapterDao: chapterDao,
    ).importPath(path, onProgress: onProgress);
    if (book != null) await loadBooks();
    return book;
  }
}
