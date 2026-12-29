import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';

/// 一本書在這台的目錄，與這本書反轉了沒（反轉目錄，ADR 0085）。
typedef BookmarksToc = ({ChapterMatcher matcher, bool reversed});

typedef _Known = ({String? bookUrl, BookmarksToc toc});

/// 有書籤、標註的書在這台的目錄，排先後用。換過目錄的書才重讀章名。
class BookmarksTocs {
  final BookDao _bookDao = getIt<BookDao>();
  final ChapterDao _chapterDao = getIt<ChapterDao>();
  Map<String, _Known> _known = const {};
  Map<String, BookmarksToc> _tocs = const {};
  bool _booksChanged = false;
  bool _closed = false;
  Set<String> _titlesChanged = {};

  static String keyOf(String bookName, String bookAuthor) =>
      '$bookName\t$bookAuthor';

  /// 書架、閱讀時間等會改變選用哪本書，目錄的通知則直接記下要重讀哪幾本。
  Stream<void> get changes => _bookDao.attachedDatabase
      .tableUpdates()
      .where((updates) {
        final books = updates.any(
          (u) => u.table == _bookDao.books.actualTableName,
        );
        if (books) _booksChanged = true;
        final count = _titlesChanged.length;
        _titlesChanged.addAll(ChapterDao.changedTitleBooks(updates));
        return books || _titlesChanged.length != count;
      })
      .map((_) {});

  /// 已經送出的查詢無法撤回，失敗或離頁後不要再接著查下一本。
  void close() => _closed = true;

  /// 讀取中收到的變動留給下一輪。資料讀不出來時由頁面放棄整輪，重試重新讀取。
  Future<Map<String, BookmarksToc>> read(Set<(String, String)> books) async {
    final checkBooks = _booksChanged;
    final changed = _titlesChanged;
    _booksChanged = false;
    _titlesChanged = {};
    final next = <String, _Known>{};
    final onDevice = await _bookDao.getByRecordNames({
      for (final (name, author) in books)
        if (checkBooks || !_known.containsKey(keyOf(name, author))) name,
    });
    for (final (name, author) in books) {
      if (_closed) return _tocs;
      final key = keyOf(name, author);
      final known = _known[key];
      var url = known?.bookUrl;
      var reversed = known?.toc.reversed ?? false;
      if (known == null || checkBooks) {
        final book = _pick(onDevice[name]!, author);
        url = book?.bookUrl;
        reversed = book?.getReverseToc() ?? false;
      }
      if (known != null &&
          known.bookUrl == url &&
          known.toc.reversed == reversed &&
          !changed.contains(url)) {
        next[key] = known;
        continue;
      }
      next[key] = (
        bookUrl: url,
        toc: (
          matcher: ChapterMatcher.fromTitles(
            url == null ? const [] : await _chapterDao.titlesByBook(url),
          ),
          reversed: reversed,
        ),
      );
    }
    // 沒有換目錄時沿用同一份，畫面不用重新分組排序。
    if (next.length != _known.length ||
        next.entries.any((entry) => _known[entry.key] != entry.value)) {
      _known = next;
      _tocs = {for (final entry in next.entries) entry.key: entry.value.toc};
    }
    return _tocs;
  }

  /// 書籤與標註跟著書名加作者（ADR 0042）：手機上的這本書，書架上的優先，
  /// 其次最近讀的那本（同閱讀統計）。[name] 是記錄裡的書名，帶類別前綴
  /// （ADR 0053）。
  Future<Book?> findBook(String name, String author) async =>
      _pick(await _bookDao.getByRecordName(name), author);

  static Book? _pick(List<Book> candidates, String author) {
    Book? book;
    for (final candidate in candidates) {
      if (candidate.author != author) continue;
      if (book == null ||
          (candidate.isInBookshelf && !book.isInBookshelf) ||
          (candidate.isInBookshelf == book.isInBookshelf &&
              candidate.durChapterTime > book.durChapterTime)) {
        book = candidate;
      }
    }
    return book;
  }
}
