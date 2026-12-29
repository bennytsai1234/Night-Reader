import 'dart:io';

import 'package:drift/drift.dart' show Variable;

import '../database/dao/book_dao.dart';
import '../diagnostics/app_log_service.dart';
import '../local_book/local_book_service.dart';
import '../models/book/book.dart';
import 'app_storage_paths.dart';
import 'book_asset_cleanup.dart';
import 'book_cover_storage_service.dart';
import 'books_in_use.dart';
import 'reader_layout_cache.dart';

/// 書已移出、檔案還沒收完。移出交易沒有提交就不會留下紀錄；檔案已經刪掉
/// 而程式還沒銷帳時被關掉，重試也只處理原來的那份。
class PendingBookRemovals {
  PendingBookRemovals(this._books);

  final BookDao _books;

  Future<int> record(Book book) async {
    final stamp = book.isLocal
        ? await LocalBookService.originalStamp(
            LocalBookService.filePathOf(book),
          )
        : null;
    return _books.appDatabase.customInsert(
      'INSERT OR REPLACE INTO pending_book_removals (url, origin, original_stamp) VALUES (?, ?, ?)',
      variables: [
        Variable.withString(book.bookUrl),
        Variable.withString(book.origin),
        Variable<String>(stamp),
      ],
    );
  }

  Future<void> retry() async {
    final rows = await _books.appDatabase
        .customSelect('SELECT id FROM pending_book_removals ORDER BY id')
        .get();
    for (final row in rows) {
      await finish(row.read<int>('id'));
    }
  }

  /// 自動清理和上次沒做完的項目，都可能在等檔案時又開了書。
  /// 只有明確移出時，詳情或閱讀器本身還開著也照常收尾。
  Future<void> finish(int id, {bool explicitlyRemoved = false}) async {
    try {
      final db = _books.appDatabase;
      final row = await db
          .customSelect(
            'SELECT * FROM pending_book_removals WHERE id = ?',
            variables: [Variable.withInt(id)],
          )
          .getSingleOrNull();
      if (row == null) return;
      final book = Book(
        bookUrl: row.read<String>('url'),
        origin: row.read<String>('origin'),
      );
      bool waiting() =>
          !explicitlyRemoved &&
          (BooksInUse.bookUrls.contains(book.bookUrl) ||
              LocalBookService.isPlaceClaimed(book));
      if (waiting()) return;
      final done = LocalBookService.markDiscarding([book]);
      try {
        final current = await _books.getByUrl(book.bookUrl);
        if (current == null || current.origin != book.origin) {
          final stamp = row.readNullable<String>('original_stamp');
          if (!await _discard(book, stamp, waiting)) return;
        }
        await db.customStatement(
          'DELETE FROM pending_book_removals WHERE id = ?',
          [id],
        );
      } finally {
        done();
      }
    } catch (error, stack) {
      // 書已移出，連清單讀寫暫時出錯也留在下次重試。
      AppLog.e('移出書架後補清檔案失敗', error: error, stackTrace: stack);
    }
  }

  /// 檔案都收完、可以銷帳是 true。[waiting] 是 true 時這本又被打開或正要
  /// 放進來，下次再收。
  Future<bool> _discard(
    Book book,
    String? stamp,
    bool Function() waiting,
  ) async {
    var complete = true;
    for (final step in [
      () async {
        // 還沒有資料夾時也要擋住晚到的封面，否則下載完成又會建回來。
        BookCoverStorageService.retireAssets(book);
        final dir = await AppStoragePaths.bookAssetDir(
          BookCoverStorageService.bookStorageKey(book),
        );
        await BookAssetCleanup(_books).discardUnused(
          dir,
          ready: () {
            if (waiting()) {
              complete = false;
              return false;
            }
            return true;
          },
        );
      },
      () => ReaderLayoutCache.deleteBook(book.bookUrl),
      if (stamp != null && book.isLocal)
        () => LocalBookService.deleteUnusedOriginal(
          LocalBookService.filePathOf(book),
          _books,
          expectedStamp: stamp,
        ),
    ]) {
      if (waiting()) return false;
      try {
        await step();
      } on FileSystemException catch (error, stack) {
        complete = false;
        AppLog.e('移出書架後刪檔失敗，稍後再試', error: error, stackTrace: stack);
      }
    }
    return complete;
  }
}
