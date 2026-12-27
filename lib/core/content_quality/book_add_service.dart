import 'package:drift/drift.dart';

import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';

import 'book_preflight_service.dart';
import 'book_title_validator.dart';

/// 加入失敗時帶到畫面的原因（讓找書／匯入畫面顯示明確理由）。
class BookAddRejectedException implements Exception {
  const BookAddRejectedException(this.message);
  final String message;

  @override
  String toString() => message;
}

class BookAddOutcome {
  const BookAddOutcome({required this.ok, required this.result, this.book});
  final bool ok;
  final PreflightResult result;
  final Book? book;
}

/// 搜尋／找書結果直接加入書架前先檢查書名、詳情、目錄與第一章，
/// 通過才寫入書架；不通過則回報原因讓畫面提示或手動略過。
class BookAddService {
  BookAddService({
    BookDao? bookDao,
    ChapterDao? chapterDao,
    BookPreflightService? preflight,
  }) : _bookDao = bookDao ?? getIt<BookDao>(),
       _chapterDao =
           chapterDao ??
           (getIt.isRegistered<ChapterDao>() ? getIt<ChapterDao>() : null),
       _preflight =
           preflight ??
           BookPreflightService(
             sourceByUrl: getIt.isRegistered<BookSourceDao>()
                 ? getIt<BookSourceDao>().getByUrl
                 : null,
             enabledSources: getIt.isRegistered<BookSourceDao>()
                 ? getIt<BookSourceDao>().getEnabled
                 : null,
           );

  final BookDao _bookDao;
  final ChapterDao? _chapterDao;
  final BookPreflightService _preflight;

  Future<BookAddOutcome> addBook(
    Book book, {
    List<SearchBook>? candidates,
    bool allowFallback = true,
    bool force = false,
  }) async {
    final PreflightResult result;
    if (force) {
      final validation = const BookTitleValidator().validate(book.name);
      final fixed = book.copyWith(
        name: validation.isValid || validation.repaired.isEmpty
            ? book.name
            : validation.repaired,
      );
      result = PreflightResult(ok: true, book: fixed);
    } else {
      result = await _preflight.prepare(
        book,
        candidates: candidates,
        allowFallback: allowFallback,
      );
      if (!result.ok) {
        return BookAddOutcome(ok: false, result: result);
      }
    }
    final saved = result.book;
    saved.isInBookshelf = true;
    if (saved.syncTime == 0) {
      saved.syncTime = DateTime.now().millisecondsSinceEpoch;
    }
    final previous = await _bookDao.getByUrl(saved.bookUrl);
    await _bookDao.writeFields(
      saved,
      BooksCompanion(
        isInBookshelf: const Value(true),
        syncTime: Value(saved.syncTime),
        variable: Value(saved.variable),
      ),
    );
    if (result.chapters.isNotEmpty && _chapterDao != null) {
      await _chapterDao.replaceByBook(saved.bookUrl, result.chapters);
    }
    // 補上最新的書籍資訊（書名作者、封面、簡介）。
    if (previous != null) {
      await _bookDao.saveFetchedInfo(saved, before: previous);
    }
    return BookAddOutcome(ok: true, result: result, book: saved);
  }
}
