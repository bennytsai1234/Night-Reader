import 'package:drift/drift.dart';

import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/content_quality/book_title_validator.dart';

/// 把搜書找到的書準備成「加入書架但不自動下載」（ADR 0095）：
/// - 打 `noAutoDownload=true` 到 [Book.variable]（隨 books 既有同步／備份走）；
/// - 標為在書架、補上架時間。
///
/// 做成純函式，標記行為可獨立測試；真正寫入由 [writeFoundBookToShelf] 用
/// [BookDao.writeFields] 帶著 variable 一起寫（[BookDao.saveJoinedShelf] 不寫
/// variable，搜尋暫存書已存在時標記會不見，所以這裡自己寫）。
Book prepareFoundBook(SearchBook result) {
  final validation = const BookTitleValidator().validate(result.name);
  final book = result.toBook();
  if (validation.repaired.isNotEmpty) {
    book.name = validation.repaired;
  }
  book.putVariable('noAutoDownload', 'true');
  book.isInBookshelf = true;
  if (book.syncTime == 0) {
    book.syncTime = DateTime.now().millisecondsSinceEpoch;
  }
  return book;
}

/// 寫入書架：書名作者、書源、封面與 variable 標記一次寫好；已在書架的書
/// 只補 marked 標記，不覆蓋讀者既有資料。
Future<void> writeFoundBookToShelf(BookDao dao, Book book) => dao.writeFields(
  book,
  BooksCompanion(
    isInBookshelf: const Value(true),
    syncTime: Value(book.syncTime),
    variable: Value(book.variable),
  ),
);
