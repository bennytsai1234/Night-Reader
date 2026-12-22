import 'dart:async';

import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';

/// 正開著的書：書籍詳情與閱讀器開著時各登記一筆，關掉時放掉。清掉書架以外
/// 的書時跳過這些（`BookStorageService.discardUnshelvedBooks`）：開 App 後
/// 清理還在跑時就能打開書，從閱讀器也能進設定還原備份。照書的網址記，換源
/// 或本地書換到新檔案（[AppEventBus.bookSwitched]）時跟著換成新網址。
class BooksInUse {
  BooksInUse._();

  static final Set<BookInUse> _held = {};
  static StreamSubscription<AppEvent>? _switches;

  static BookInUse hold(String bookUrl) {
    _switches ??= AppEventBus().onName(AppEventBus.bookSwitched).listen((
      event,
    ) {
      final switched = event.data as BookSwitchedEvent;
      for (final book in _held) {
        if (book.bookUrl == switched.fromBookUrl) {
          book.bookUrl = switched.toBookUrl;
        }
      }
    });
    final book = BookInUse._(bookUrl);
    _held.add(book);
    return book;
  }

  /// 現在開著的書的網址。
  static Set<String> get bookUrls => {for (final book in _held) book.bookUrl};

  static final StreamController<String> _released =
      StreamController<String>.broadcast();

  /// 一本書關掉了（沒有別的頁面還開著它）：傳出它的網址。開著時不能自動換源
  /// 的書，關掉後接著換（ADR 0069）。
  static Stream<String> get released => _released.stream;
}

/// [BooksInUse.hold] 登記的一筆。
final class BookInUse {
  BookInUse._(this.bookUrl)
    : revision = getIt.isRegistered<AppDatabase>()
          ? getIt<AppDatabase>().bookDao.revisionOf(bookUrl)
          : null {
    // 頁面可能在第一次寫入前關掉；真正要寫的呼叫端仍會等到查詢結果或錯誤。
    revision?.ignore();
  }

  String bookUrl;

  /// 清理用的網址跟著換源，已經開始的讀寫仍屬於開書時的那一本。
  final Future<BookRevision>? revision;

  /// 開書時的那本書現在的網址，在寫入的交易中問。本地書換到新檔案還是同一
  /// 本，是新的網址；移出、換源或還原成另一本之後是 null，不能再寫。關閉後
  /// 仍要讓最後一筆進度寫完。
  Future<String?> currentUrl(BookDao books) async {
    final opened = await revision;
    return opened == null ? bookUrl : (await books.locate(opened))?.url;
  }

  /// 手上的書還能不能寫（[currentUrl]）。
  Future<bool> isCurrent(BookDao books) async =>
      await currentUrl(books) != null;

  /// 從設定回到閱讀器時，已還原的書要用還原後的進度重新開啟。本地書換了檔案
  /// 還是同一本，不重開。
  Future<Book?> replacement(BookDao books) async =>
      await isCurrent(books) ? null : books.getByUrl(bookUrl);

  void release() {
    if (!BooksInUse._held.remove(this)) return;
    if (!BooksInUse.bookUrls.contains(bookUrl)) {
      BooksInUse._released.add(bookUrl);
    }
  }
}
