import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/read_book_print.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/read_books/opening_print.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

/// 一本小說的開頭：哪一本、開頭幾章的網址，以及讀到了多少。只有字串與數字，
/// 送得進書源 isolate。
typedef NovelOpening = ({
  String name,
  String author,
  String origin,
  String bookUrl,
  bool onShelf,
  List<String> chapterUrls,

  /// 讀過開頭第一章了（只有一章的書一律是）。
  bool pastFirstChapter,

  /// 上次讀它的時刻（毫秒）；0 是現在才開始讀。
  int lastRead,
});

/// [readAs] 是當時的書名，沒用別的書名看過是 null。[compared] 是存著的正文
/// 夠不夠比；[settled] 是指紋已經照完整的開頭記好，這次開書不必再看。
/// [recordAfter] 是還要讀多久才能留下指紋，換章前就讀滿時也要記。
typedef OpeningCheck = ({
  String? readAs,
  bool compared,
  bool settled,
  Duration? recordAfter,
});

/// 指紋只看開頭這麼多章。
const int _openingChapters = 20;

/// 累計讀滿這麼久才算讀過，點進去看一眼的不留指紋。
const Duration minReadTime = Duration(minutes: 1);

/// [book] 的開頭；不是小說、或目錄還沒有正文章節時是 null。漫畫與有聲書沒有
/// 文字可以比。[chapterIndex] 是讀到第幾章。
NovelOpening? novelOpeningOf(
  Book book,
  List<BookChapter> chapters, {
  required int chapterIndex,
  required int lastRead,
}) {
  if (book.bookKind != BookSourceKind.novel || book.name.isEmpty) return null;
  final opening = chapters
      .where(chapterIsDownloadable)
      .take(_openingChapters)
      .toList();
  if (opening.isEmpty) return null;
  return (
    name: book.name,
    author: book.author,
    origin: book.origin,
    bookUrl: book.bookUrl,
    onShelf: book.isInBookshelf,
    chapterUrls: [for (final chapter in opening) chapter.url],
    pastFirstChapter: opening.length == 1 || chapterIndex > opening.first.index,
    lastRead: lastRead,
  );
}

/// 開著的這本小說以前是不是用別的書名看過；讀過了就順便記下它的指紋。
/// [session] 是尚未記入統計的這段閱讀時間。讀正文、轉簡體與比對都在書源 isolate
/// （ADR 0018、0028），主 isolate 只收書名。
Future<OpeningCheck> checkOpening(NovelOpening opening, Duration session) =>
    SourceIsolate.run((_) => _checkOpening(opening, session));

/// 書架上讀過、還沒有指紋的小說補記（這一版以前讀的、還原或同步來的）。
/// 一本一件工作，中間讓得出書源 isolate。
Future<void> recordShelfOpenings({Future<bool> Function()? canContinue}) async {
  for (final bookUrl in await _unrecordedOnShelf()) {
    await ReadingFetches.instance.idle();
    if (canContinue != null && !await canContinue()) return;
    try {
      await _recordShelfOpening(bookUrl);
    } catch (error, stackTrace) {
      AppLog.e('補記一本讀過的書失敗', error: error, stackTrace: stackTrace);
    }
  }
}

// 以下三個送進書源 isolate 的閉包都在頂層函式裡建立，只捕捉字串與數字。
Future<List<String>> _unrecordedOnShelf() => SourceIsolate.run(
  (_) => getIt<ReadBookPrintDao>().unrecordedOnShelf(minReadTime),
);

Future<void> _recordShelfOpening(String bookUrl) =>
    SourceIsolate.run((_) async {
      final book = await getIt<BookDao>().getByUrl(bookUrl);
      if (book == null || !book.isInBookshelf) return;
      final opening = novelOpeningOf(
        book,
        await getIt<ChapterDao>().getFirst(bookUrl, _openingChapters * 2),
        chapterIndex: book.chapterIndex,
        lastRead: book.durChapterTime,
      );
      if (opening == null || !opening.pastFirstChapter) return;
      await _record(opening, Duration.zero);
    });

Future<OpeningCheck> _checkOpening(
  NovelOpening opening,
  Duration session,
) async {
  final recorded = await _record(opening, session);
  if (recorded == null) {
    return (readAs: null, compared: false, settled: false, recordAfter: null);
  }
  final (:own, :print, :complete, :recordAfter) = recorded;
  final settled = complete && (own?.print.isNotEmpty ?? false);
  final compared = print.isComparable;
  final notSeen = (
    readAs: null,
    compared: compared,
    settled: settled,
    recordAfter: recordAfter,
  );
  if (!compared || (own?.acknowledged ?? false)) return notSeen;
  final title = _titleKey(opening.name);
  final readAt = own?.readAt ?? 0;
  ReadBookPrint? found;
  for (final other in await getIt<ReadBookPrintDao>().getAll()) {
    if (other.print.isEmpty) continue;
    final sameTitle = _titleKey(other.bookName) == title;
    if (sameTitle && other.bookAuthor == opening.author) continue;
    // 兩本都讀過時，只在後讀的那一本提醒。
    if (!sameTitle && readAt > 0 && other.readAt >= readAt) continue;
    if (!print.matches(OpeningPrint.fromBytes(other.print))) continue;
    // 用這個書名看過了，只是作者寫法不同。
    if (sameTitle) return notSeen;
    if (found == null || other.readAt > found.readAt) found = other;
  }
  if (found == null || !await _isCurrent(opening)) return notSeen;
  return (
    readAs: found.bookName,
    compared: true,
    settled: settled,
    recordAfter: recordAfter,
  );
}

typedef _RecordedOpening = ({
  ReadBookPrint? own,
  OpeningPrint print,
  bool complete,
  Duration? recordAfter,
});

/// 算 [opening] 的指紋，讀過了就存。傳回存著的那一筆（沒讀過多半是 null）、
/// 拿來比的指紋，與開頭幾章是不是都看到了；繁簡字典沒載入時是 null，那時算
/// 的指紋和別本對不上。
Future<_RecordedOpening?> _record(
  NovelOpening opening,
  Duration session,
) async {
  if (!ChineseUtils.isInitialized) return null;
  final prints = getIt<ReadBookPrintDao>();
  final own = await prints.get(opening.name, opening.author);
  final (:texts, :complete) = await _storedOpening(opening);
  // 只看到一章時分不出是正文，還是網站每章都回的同一頁，等第二章。
  final enough = texts.length > 1 || opening.chapterUrls.length == 1;
  final fresh = OpeningPrint.of(enough ? texts : const []);
  // 相同書名、作者都空白的兩本小說也可能是不同作品。只要有正文就照正文比，
  // 不能因為舊紀錄較長而拿它代替眼前這本。多留的舊指紋由 merge 保護。
  final print = texts.isEmpty && own != null
      ? OpeningPrint.fromBytes(own.print)
      : fresh;
  if (!print.isComparable ||
      print.length <= (own?.print.length ?? 0) ~/ 4 ||
      !opening.pastFirstChapter) {
    return (own: own, print: print, complete: complete, recordAfter: null);
  }
  // 讀正文與比對期間，可能已改名、換源、清除閱讀紀錄。寫入前在同一筆
  // 交易核對，避免舊工作寫回舊書名。
  return prints.transaction(() async {
    if (!await _isCurrent(opening)) return null;
    final remaining = await _remainingReadTime(opening, session);
    if (remaining > Duration.zero) {
      return (
        own: own,
        print: print,
        complete: complete,
        recordAfter: remaining,
      );
    }
    await prints.merge(
      ReadBookPrint(
        bookName: opening.name,
        bookAuthor: opening.author,
        print: print.toBytes(),
        readAt: opening.lastRead > 0
            ? opening.lastRead
            : DateTime.now().millisecondsSinceEpoch,
      ),
    );
    return (
      own: await prints.get(opening.name, opening.author),
      print: print,
      complete: complete,
      recordAfter: null,
    );
  });
}

Future<bool> _isCurrent(NovelOpening opening) async {
  final current = await getIt<BookDao>().getByUrl(opening.bookUrl);
  if (current == null) return !opening.onShelf;
  return current.name == opening.name &&
      current.author == opening.author &&
      current.origin == opening.origin &&
      current.bookKind == BookSourceKind.novel;
}

/// 已經存在手機裡的開頭幾章正文；不為了指紋另外連網。
Future<({List<String> texts, bool complete})> _storedOpening(
  NovelOpening opening,
) async {
  final contents = getIt<ReaderChapterContentDao>();
  final texts = <String>[];
  // 標點與空白不算字數，多讀一半。
  var left = OpeningPrint.maxLength * 3 ~/ 2;
  var complete = true;
  for (final url in opening.chapterUrls) {
    if (left <= 0) break;
    final text = await contents.contentPrefix(
      ReaderChapterContentDao.contentKey(
        origin: opening.origin,
        bookUrl: opening.bookUrl,
        chapterUrl: url,
      ),
      left,
    );
    if (text == null || text.isEmpty) {
      complete = false;
      continue;
    }
    texts.add(text);
    left -= text.length;
  }
  return (texts: texts, complete: complete);
}

/// 前景累計讀滿 [minReadTime] 才算讀過。
Future<Duration> _remainingReadTime(
  NovelOpening opening,
  Duration session,
) async {
  final left = minReadTime - session;
  if (left <= Duration.zero) return Duration.zero;
  final record = await getIt<ReadRecordDao>().getByBookName(opening.name);
  if (record == null) return left;
  // 統計只有書名，兩位作者的同名小說共用一筆。無法歸屬時只計這次實讀。
  final books = await getIt<BookDao>().getByRecordName(opening.name);
  if (books.any((book) => book.author != opening.author)) return left;
  return left - Duration(seconds: record.readTime);
}

final RegExp _note = RegExp(r'[(\[【〔][^)\]】〕]*[)\]】〕]');
final RegExp _punctuation = RegExp(r'[^\p{L}\p{N}]+', unicode: true);

/// 比書名用的寫法：不分簡繁、全形半形與標點，「（精校版）」這類括號裡的
/// 附註不算。整個書名都在括號裡時照原樣比。
String _titleKey(String name) {
  final text = normalizeSearchText(name);
  final bare = text.replaceAll(_note, '').replaceAll(_punctuation, '');
  return bare.isEmpty ? text : bare;
}

/// 開 App 之後補記書架上讀過的書；失敗不影響其他工作，下次開 App 再補。
Future<void> recordShelfOpeningsQuietly(
  Future<bool> Function() canContinue,
) async {
  try {
    await recordShelfOpenings(canContinue: canContinue);
  } catch (error, stackTrace) {
    AppLog.e('補記讀過的書失敗', error: error, stackTrace: stackTrace);
  }
}
