import 'package:drift/drift.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';

/// 一本書在這台的目錄，與這本書反轉了沒（反轉目錄，ADR 0085）。
typedef BookmarksToc = ({ChapterMatcher matcher, bool reversed});

/// 讀過的目錄是哪一份：[last] 是它最後存進去的那一列（沒有目錄是 null），
/// [atEnd] 時它也是整張表的最後一列。
typedef _Known = ({String? bookUrl, int? last, bool atEnd, BookmarksToc toc});

/// 有書籤、標註的書在這台的目錄，排先後用。換過目錄的書才重讀章名。
class BookmarksTocs {
  final BookDao _bookDao = getIt<BookDao>();
  final ChapterDao _chapterDao = getIt<ChapterDao>();

  Map<String, _Known> _known = const {};
  Map<String, BookmarksToc> _tocs = const {};

  /// 上次讀過之後，有哪一本的目錄整份換過。
  bool _replaced = false;
  bool _recheck = false;

  static String keyOf(String bookName, String bookAuthor) =>
      '$bookName\t$bookAuthor';

  /// 書或目錄改過：反轉、檢查更新、同步、換源、移出書架。
  Stream<void> get changes => _bookDao.attachedDatabase
      .tableUpdates(
        TableUpdateQuery.onAllTables([_bookDao.books, _chapterDao.chapters]),
      )
      .map((updates) {
        // 換目錄是整份刪掉再存。只寫不刪的是抓正文時改一章的欄位，或第一次
        // 存目錄（[_Known.last] 是 null 的書每次都會再看）。
        _replaced =
            _replaced ||
            updates.any(
              (update) =>
                  update.table == _chapterDao.chapters.actualTableName &&
                  update.kind != UpdateKind.insert,
            );
      });

  /// 下一次 [read] 重新核對讀過的每一本。[changes] 之後由頁面挑時候叫，沒叫
  /// 就沿用手上的：閱讀中加書籤不必每次重查所有書。
  void recheck() => _recheck = true;

  /// [books]（書名與作者）的目錄，照 [keyOf] 查。都沒變時傳回同一份。
  Future<Map<String, BookmarksToc>> read(Set<(String, String)> books) async {
    final recheck = _recheck;
    final replaced = recheck && _replaced;
    if (recheck) _recheck = _replaced = false;
    try {
      final next = <String, _Known>{};
      final found = <String, Book?>{};
      for (final (name, author) in books) {
        final key = keyOf(name, author);
        if (_known[key] case final known? when !recheck) {
          next[key] = known;
        } else {
          found[key] = await findBook(name, author);
        }
      }
      bool sameBook(String key, Book? book) {
        final known = _known[key];
        return known != null &&
            known.bookUrl == book?.bookUrl &&
            known.toc.reversed == (book?.getReverseToc() ?? false);
      }

      final (:lasts, :end) = await _lastRows([
        for (final MapEntry(:key, value: book) in found.entries)
          if (book != null &&
              (replaced || !sameBook(key, book) || _known[key]!.last == null))
            book.bookUrl,
      ]);
      for (final MapEntry(:key, value: book) in found.entries) {
        final known = _known[key];
        final url = book?.bookUrl;
        final last = lasts.containsKey(url) ? lasts[url] : known?.last;
        final atEnd = lasts.containsKey(url)
            ? last != null && last == end
            : known?.atEnd ?? false;
        // 換過目錄的列編號一定更大，只有本來就在表尾的那本可能用回同樣的
        // 編號，分不出來就重讀。
        if (sameBook(key, book) &&
            known!.last == last &&
            !(replaced && known.atEnd)) {
          next[key] = (bookUrl: url, last: last, atEnd: atEnd, toc: known.toc);
          continue;
        }
        next[key] = (
          bookUrl: url,
          last: last,
          atEnd: atEnd,
          toc: (
            matcher: ChapterMatcher.fromTitles(
              url == null ? const [] : await _chapterDao.titlesByBook(url),
            ),
            reversed: book?.getReverseToc() ?? false,
          ),
        );
      }
      final same =
          next.length == _known.length &&
          next.entries.every(
            (entry) => _known[entry.key]?.toc == entry.value.toc,
          );
      if (!same) {
        _tocs = {
          for (final MapEntry(:key, :value) in next.entries) key: value.toc,
        };
      }
      _known = next;
      return _tocs;
    } catch (_) {
      _recheck = _recheck || recheck;
      _replaced = _replaced || replaced;
      rethrow;
    }
  }

  /// [urls] 各自的目錄最後存進去的那一列，與整張表的最後一列。只看索引，
  /// 不讀章名。
  Future<({Map<String, int?> lasts, int? end})> _lastRows(
    List<String> urls,
  ) async {
    if (urls.isEmpty) return (lasts: const <String, int?>{}, end: null);
    final chapters = _chapterDao.chapters;
    final last = chapters.rowId.max();
    final query = _chapterDao.selectOnly(chapters)
      ..addColumns([chapters.bookUrl, last])
      ..where(chapters.bookUrl.isIn(urls))
      ..groupBy([chapters.bookUrl]);
    final lasts = <String, int?>{for (final url in urls) url: null};
    for (final row in await query.get()) {
      lasts[row.read(chapters.bookUrl)!] = row.read(last);
    }
    final whole = _chapterDao.selectOnly(chapters)..addColumns([last]);
    return (lasts: lasts, end: (await whole.getSingle()).read(last));
  }

  /// 書籤與標註跟著書名加作者（ADR 0042）：手機上的這本書，書架上的優先，
  /// 其次最近讀的那本（同閱讀統計）。[name] 是記錄裡的書名，帶類別前綴
  /// （ADR 0053）。
  Future<Book?> findBook(String name, String author) async {
    Book? book;
    for (final candidate in await _bookDao.getByRecordName(name)) {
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
