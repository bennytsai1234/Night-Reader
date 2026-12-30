import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:pool/pool.dart';

import '../diagnostics/app_log_service.dart';
import '../source/book_source_service.dart';
import '../source/chapter_content_kind.dart';
import 'same_book.dart';
import 'source_switch_operation_lease.dart';

/// 手動換源與借源遇到本機讀寫失敗，也要留在面板說明原因。自動換源
/// 仍只把網站失敗當成可略過的候選，本機儲存錯誤要另外記錄。
bool isSourceSwitchUnavailable(Object error) =>
    isStorageFailure(error) || _sourceUnavailable(error);

bool _sourceUnavailable(Object error) {
  if (error is DioException) return error.type != DioExceptionType.cancel;
  return error is AppException || error is TimeoutException;
}

/// 自動換源（ADR 0069）能換過去的書源：啟用、和書同一類（聚合源不算，ADR
/// 0056 照 Legado 只用同一類）、沒有校驗的狀態標記（含付費、需要登入、需要
/// 驗證：背景不等人，ADR 0038）與「AI 修不好」。
bool autoSwitchCandidateSource(BookSource source, BookSourceKind kind) =>
    source.isSearchableFor(kind) &&
    !source.isAggregateSource &&
    !source.groupTags.any(
      (tag) =>
          sourceRuntimeStatusTags.contains(tag) ||
          tag == aiUnfixableSourceGroupTag,
    );

/// 詳情、目錄與正文規則都能改動書籍。自動換源每次拿到新的書籍資料，
/// 都要認得出同一本書、同一個候選來源，才能繼續。
bool _sameAutomaticBook(
  Book original,
  Book candidate,
  BookSource source,
  SearchBook hit, {
  ({String name, String author})? parsed,
}) =>
    source.bookSourceUrl == hit.origin &&
    candidate.origin == hit.origin &&
    candidate.bookKind == original.bookKind &&
    isSameBookAfterDetails(
      candidate.name,
      candidate.author,
      original.name,
      original.author,
      parsed: parsed,
    );

/// 書單可能把整頁網址填在每一本書上，詳情規則也能改寫網址。
/// 保留點選前的書名與作者，讓目錄、進行中的請求及選取列認同一筆結果。
typedef SourceCandidateKey = ({
  String origin,
  String url,
  String name,
  String author,
  bool missingLink,
});

SourceCandidateKey sourceCandidateKey(SearchBook hit) => (
  origin: hit.origin,
  url: hit.bookUrl.trim(),
  name: hit.name,
  author: hit.author ?? '',
  missingLink: BookListEntry.missing(hit),
);

bool _matchesChoice(Book book, SearchBook hit) =>
    book.origin == hit.origin &&
    isSameBookAfterDetails(
      book.name,
      book.author,
      hit.name,
      // 書單缺作者時容許詳情補上，沒有勾校驗作者時仍要用選中的那本。
      (hit.author ?? '').trim().isEmpty ? book.author : hit.author,
      parsed: book.detailIdentity,
    );

/// 新書源上這本書的詳情與目錄（[loadSourceToc]）：換源清單抓來寫章數，
/// 選它換源時交給 [SourceSwitchService.prepareSwitch]，不用再抓一次。
class SourceToc {
  const SourceToc(this.book, this.chapters) : _request = null;
  const SourceToc._loaded(this.book, this.chapters, this._request);

  final SourceCandidateKey? _request;

  bool matches(SearchBook hit) =>
      (_request == null
          ? !BookListEntry.missing(hit) && book.bookUrl == hit.bookUrl
          : _request == sourceCandidateKey(hit)) &&
      _matchesChoice(book, hit);

  /// 照詳情頁補好的書。
  final Book book;

  /// 目錄，不是空的。
  final List<BookChapter> chapters;
}

/// 抓 [candidate] 在書源 [source] 上的詳情與目錄；目錄是空的時丟出
/// [SourceException]（換不過去）。[requireComplete] 時目錄哪一頁抓不到就
/// 整份失敗（[BookSourceService.getChapterList]），不給少了幾頁的目錄。
Future<SourceToc> loadSourceToc(
  BookSourceService service,
  BookSource source,
  SearchBook candidate, {
  required bool requireComplete,
  CancelToken? cancelToken,
}) async {
  final request = sourceCandidateKey(candidate);
  final book = await service.getBookInfo(
    source,
    candidate.toBook(),
    cancelToken: cancelToken,
  );
  final chapters = await service.getChapterList(
    source,
    book,
    requireComplete: requireComplete,
    cancelToken: cancelToken,
  );
  if (chapters.isEmpty) {
    throw SourceException('新來源沒有可用目錄', sourceUrl: candidate.origin);
  }
  final result = SourceToc._loaded(book, chapters, request);
  if (source.bookSourceUrl != candidate.origin || !result.matches(candidate)) {
    throw SourceException('目錄與選取的書籍不符', sourceUrl: request.origin);
  }
  return result;
}

class PreparedSourceSwitch {
  final SearchBook searchBook;
  final BookSource source;
  final Book migratedBook;
  final BookRevision? fromRevision;
  final BookRevision? toRevision;
  final List<BookChapter> chapters;
  final int targetChapterIndex;
  final BookChapter targetChapter;
  final String validatedContent;

  PreparedSourceSwitch({
    required this.searchBook,
    required this.source,
    required this.migratedBook,
    required this.chapters,
    required this.targetChapterIndex,
    required this.validatedContent,
    this.fromRevision,
    this.toRevision,
  }) : targetChapter = chapters[targetChapterIndex] {
    if (!chapterContentUsable(migratedBook.bookKind, validatedContent)) {
      throw ArgumentError.value(
        validatedContent,
        'validatedContent',
        'Prepared source switch requires readable validated target content',
      );
    }
    if (chapters.any((chapter) => chapter.bookUrl != migratedBook.bookUrl)) {
      throw ArgumentError(
        'Prepared source switch chapters do not belong to migrated book',
      );
    }
  }
}

/// 換源對好目錄、還沒確認正文的那一半（[SourceSwitchService._align]）。
class _AlignedSwitch {
  _AlignedSwitch({
    required this.searchBook,
    required this.source,
    required this.migratedBook,
    required this.detailIdentity,
    required this.chapters,
    required this.targetIndex,
  }) : targetChapter = chapters[targetIndex];

  final SearchBook searchBook;
  final BookSource source;
  final Book migratedBook;
  final ({String name, String author})? detailIdentity;
  final List<BookChapter> chapters;
  final int targetIndex;
  final BookChapter targetChapter;

  bool matches(Book original, String title) =>
      _sameAutomaticBook(
        original,
        migratedBook,
        source,
        searchBook,
        parsed: detailIdentity,
      ) &&
      sameChapterTitle(targetChapter.title, title);
}

/// 自動換源的一個候選：照 [chapterCount] 排名；[aligned] 是 null 時目錄沒留在
/// 手上，輪到它再抓。
class _RankedSwitch {
  _RankedSwitch(this.hit, _AlignedSwitch this.aligned)
    : chapterCount = aligned.chapters.length;

  final SearchBook hit;
  int chapterCount;
  _AlignedSwitch? aligned;

  void update(_AlignedSwitch fetched) {
    aligned = fetched;
    chapterCount = fetched.chapters.length;
  }
}

/// 排書架自動下載（`DownloadService.keepShelfBookDownloaded`，ADR 0008）。
typedef SourceSwitchShelfDownload = Future<void> Function(String bookUrl);

class SourceSwitchService {
  SourceSwitchService({
    BookSourceService? service,
    BookSourceDao? sourceDao,
    this._operationQuiescer,
    this._assetRetirer,
    this._keepShelfDownloaded,
  }) : _service = service ?? BookSourceService(),
       _sourceDao = sourceDao ?? getIt<BookSourceDao>();

  static const int _maxConcurrentSearches = 6;

  /// 自動換源挑書源時手上最多留幾章的目錄（同換源面板的上限）：熱門書上百個
  /// 書源都有，整份留著是幾十萬章。排在前面的留著，其他只記章數，輪到它時
  /// 再抓一次。
  static const int _maxKeptChapters = 30000;

  final BookSourceService _service;
  final BookSourceDao _sourceDao;
  final SourceSwitchOperationQuiescer? _operationQuiescer;
  final SourceSwitchAssetRetirer? _assetRetirer;

  /// 換好之後，書架上的網路書照新書源整本重抓（ADR 0008、0069）：舊書源的
  /// 正文換源時刪掉了，只剩新書源讀到的那一章。手動換源（書籍詳情、閱讀器、
  /// 漫畫、有聲書）與自動換源都經 [commitSwitch]，在這裡排一次。
  final SourceSwitchShelfDownload? _keepShelfDownloaded;

  /// 自動換源（ADR 0069）：在書源被刪掉的 [book] 之外，從啟用、同一類、
  /// 沒有狀態標記與「AI 修不好」的書源（[autoSwitchCandidateSource]）裡找
  /// 書名與完整作者都一樣的這本書。讀到的那一章 [chapterTitle] 在新目錄裡對得上
  /// （[sameChapterTitle]）、那一章抓得到的才算；幾個都算時挑目錄章數最多
  /// 的，一樣多照書源排序。沒有一個算是 null。
  ///
  /// 某個書源搜不到、抓不到（[isSourceSwitchUnavailable]）只跳過那一個；
  /// [cancelToken] 取消時傳回 null。
  Future<PreparedSourceSwitch?> prepareAutomaticSwitch(
    Book book, {
    required String chapterTitle,
    CancelToken? cancelToken,
  }) async {
    // 已照書源管理排序，順序值相同時也保留加入的先後。
    final sources = await _sourceDao.readEnabled(
      wanted: (source) =>
          source.bookSourceUrl != book.origin &&
          autoSwitchCandidateSource(source, book.bookKind),
      stopped: () => cancelToken?.isCancelled ?? false,
    );
    if (sources.isEmpty) return null;
    // 章數一樣時照書源管理的排序（上面排好的順序）。
    final rank = {
      for (final (i, source) in sources.indexed) source.bookSourceUrl: i,
    };
    final pool = Pool(_maxConcurrentSearches);
    try {
      // 背景沒人看：一個書源出了任何錯都只跳過它，不讓整本書放棄；
      // 沒預期的錯記下來。
      Future<T?> skipFailed<T>(String origin, Future<T> Function() work) =>
          pool.withResource(() async {
            if (cancelToken?.isCancelled ?? false) return null;
            try {
              return await work();
            } catch (error, stack) {
              _logUnexpected(origin, error, stack, cancelToken);
              return null;
            }
          });

      // 搜法同手動換源：繁簡兩種書名都搜，書名、作者照 [isSameBook] 比。
      final names = searchKeyVariants(book.name);
      final found = await Future.wait([
        for (final source in sources)
          for (final name in names)
            skipFailed(
              source.bookSourceUrl,
              () => _service.searchBooks(
                source,
                name,
                filter: sameBookFilter(
                  book.name,
                  book.author,
                  checkAuthor: true,
                ),
                shouldBreak: stopAtFirstSearchResult,
                cancelToken: cancelToken,
              ),
            ),
      ]);
      final seen = <String>{};
      final hits = [
        for (final results in found)
          for (final hit in results ?? const <SearchBook>[])
            if (seen.add('${hit.origin}\u0000${hit.bookUrl}')) hit,
      ];

      /// [hit] 對好目錄的樣子；已經不是這本書、書源不能用了、讀到的那一章
      /// 對不上時是 null。
      Future<_AlignedSwitch?> align(SearchBook hit) async {
        final candidate = await _align(
          book,
          hit,
          targetChapterTitle: chapterTitle,
          cancelToken: cancelToken,
        );
        // 初查與重抓都以同樣的書名、完整作者、類別和章名確認。
        return autoSwitchCandidateSource(candidate.source, book.bookKind) &&
                candidate.matches(book, chapterTitle)
            ? candidate
            : null;
      }

      final candidates = <_RankedSwitch>[];
      void sort() => candidates.sort((a, b) {
        final byChapters = b.chapterCount.compareTo(a.chapterCount);
        if (byChapters != 0) return byChapters;
        return rank[a.hit.origin]!.compareTo(rank[b.hit.origin]!);
      });
      await Future.wait([
        for (final hit in hits)
          skipFailed(hit.origin, () async {
            final aligned = await align(hit);
            if (aligned == null) return;
            candidates.add(_RankedSwitch(hit, aligned));
            sort();
            var kept = 0;
            for (final (i, candidate) in candidates.indexed) {
              kept += candidate.chapterCount;
              if (i > 0 && kept > _maxKeptChapters) candidate.aligned = null;
            }
          }),
      ]);

      while (candidates.isNotEmpty) {
        if (cancelToken?.isCancelled ?? false) return null;
        final best = candidates.first;
        try {
          if (best.aligned case final aligned?) {
            candidates.removeAt(0);
            final verified = await _validate(aligned, cancelToken: cancelToken);
            // 正文、音訊或插圖規則也能改書名、作者與書源。
            if (aligned.matches(book, chapterTitle)) return verified;
            continue;
          }
          // 目錄沒留著，重抓：這段時間網站可能換成別本或少了章節。照新的
          // 章數重新排，還排最前才確認正文；留著這一份，不再抓第二次。
          final again = await align(best.hit);
          if (again == null) {
            candidates.removeAt(0);
          } else {
            best.update(again);
            sort();
          }
        } catch (error, stack) {
          candidates.remove(best);
          _logUnexpected(best.hit.origin, error, stack, cancelToken);
        }
      }
      return null;
    } finally {
      await pool.close();
    }
  }

  /// 自動換源跳過的候選出的錯：書源搜不到、抓不到、整件被取消是平常的事，
  /// 其他的記下來。
  static void _logUnexpected(
    String origin,
    Object error,
    StackTrace stack,
    CancelToken? cancelToken,
  ) {
    if (_sourceUnavailable(error) || (cancelToken?.isCancelled ?? false)) {
      return;
    }
    AppLog.e('自動換源：書源 $origin 出錯，跳過', error: error, stackTrace: stack);
  }

  /// 自動換源寫回前與等待舊下載結束後，都要重讀書架。編輯書名或作者
  /// 不會換掉這本書的版本，不能拿編輯前的搜尋結果覆蓋它。
  PreparedSourceSwitch? rebaseAutomatic(
    PreparedSourceSwitch prepared,
    Book latest, {
    required String? targetChapterTitle,
  }) {
    if (!_sameAutomaticBook(
      latest,
      prepared.migratedBook,
      prepared.source,
      prepared.searchBook,
    )) {
      return null;
    }
    return rebase(prepared, latest, targetChapterTitle: targetChapterTitle);
  }

  /// [prepared] 改照 [latest] 寫回：準備時用的那份書之後被改過（分組、排序、
  /// 封面、閱讀設定、閱讀時間這類）時，寫回的要是最新的。讀到的那一章
  /// [targetChapterTitle]（沒給照書記的）對到的不是準備好的那一章、或那一章
  /// 的章名不一樣（照比例估到同一個位置）時是 null，要重新準備。
  PreparedSourceSwitch? rebase(
    PreparedSourceSwitch prepared,
    Book latest, {
    String? targetChapterTitle,
  }) {
    final title = targetChapterTitle ?? latest.durChapterTitle;
    if (title == null) return null;
    final alignment = latest.copyWith(durChapterTitle: title);
    // 準備的途中切了反轉目錄（另一台同步來的）：準備好的目錄照最新的開關
    // 翻過來再對章，存下的目錄方向才和開關一致（[BookTocReverser]）。
    final reverse =
        _migratedReverseToc(latest, prepared.migratedBook) !=
        prepared.migratedBook.getReverseToc();
    final chapters = reverse
        ? reversedToc(prepared.chapters)
        : prepared.chapters;
    final target = reverse
        ? chapters.length - 1 - prepared.targetChapterIndex
        : prepared.targetChapterIndex;
    final migrated = _migrate(alignment, prepared.migratedBook, chapters);
    if (migrated.index != target ||
        !sameChapterTitle(chapters[migrated.index].title, title)) {
      return null;
    }
    return PreparedSourceSwitch(
      searchBook: prepared.searchBook,
      fromRevision: prepared.fromRevision,
      toRevision: prepared.toRevision,
      source: prepared.source,
      migratedBook: migrated.book,
      chapters: chapters,
      targetChapterIndex: migrated.index,
      validatedContent: prepared.validatedContent,
    );
  }

  /// [from] 搬到 [to] 之後（[Book.migrateTo]）這本書的反轉目錄：帶著 [from]
  /// 的閱讀設定，[from] 沒有時留著 [to] 的。
  static bool _migratedReverseToc(Book from, Book to) =>
      (from.readConfig ?? to.readConfig)?.reverseToc ?? false;

  /// [from] 的閱讀進度與書架上的設定搬到新書源的 [to]（[Book.migrateTo]）；
  /// [index] 是讀到的那一章在 [chapters] 的位置。
  static ({Book book, int index}) _migrate(
    Book from,
    Book to,
    List<BookChapter> chapters,
  ) {
    final book = from.migrateTo(to, chapters);
    final index = book.chapterIndex.clamp(0, chapters.length - 1);
    // 有聲書對到同一集就接著聽到的那一秒（charOffset 存毫秒，ADR 0055），
    // 文字書的位置規則不適用。
    if (book.bookKind == BookSourceKind.audio &&
        chapters[index].title == from.durChapterTitle) {
      book.charOffset = from.charOffset;
    }
    return (book: book, index: index);
  }

  /// 換到 [candidate]。清單已抓好的 [toc] 與這一筆相符才沿用。
  Future<PreparedSourceSwitch> prepareSwitch(
    Book currentBook,
    SearchBook candidate, {
    int? targetChapterIndex,
    String? targetChapterTitle,
    SourceToc? toc,
  }) async {
    final books = _sourceDao.attachedDatabase.bookDao;
    final from = await books.revisionOf(currentBook.bookUrl);
    final to = await books.revisionOf(candidate.bookUrl);
    final aligned = await _align(
      currentBook,
      candidate,
      targetChapterIndex: targetChapterIndex,
      targetChapterTitle: targetChapterTitle,
      toc: toc,
    );
    final target = aligned.migratedBook.bookUrl;
    final prepared = await _validate(
      aligned,
      from: from,
      to: target == to.url ? to : await books.revisionOf(target),
    );
    if (!_matchesChoice(prepared.migratedBook, candidate)) {
      throw SourceException('正文與選取的書籍不符', sourceUrl: candidate.origin);
    }
    return prepared;
  }

  /// 換源的前一半：新書源的詳情與目錄，進度照章名對到新目錄
  /// （[Book.migrateTo]）。
  Future<_AlignedSwitch> _align(
    Book currentBook,
    SearchBook candidate, {
    int? targetChapterIndex,
    String? targetChapterTitle,
    SourceToc? toc,
    CancelToken? cancelToken,
  }) async {
    final source = await _sourceDao.getByUrl(candidate.origin);
    if (source == null) {
      throw SourceException('找不到對應書源', sourceUrl: candidate.origin);
    }

    final alignmentBook = currentBook.copyWith(
      chapterIndex: targetChapterIndex ?? currentBook.chapterIndex,
      durChapterTitle: targetChapterTitle ?? currentBook.durChapterTitle,
    );
    final SourceToc(
      book: hydratedBook,
      chapters: fetched,
    ) = toc == null || !toc.matches(candidate)
        ? await loadSourceToc(
            _service,
            source,
            candidate,
            // 自動換源或清單未保留目錄時，重抓的結果會取代原書目錄。
            requireComplete: true,
            cancelToken: cancelToken,
          )
        // 清單留著的那份不改：抓正文時規則會改章節的欄位，換不成再點一次
        // 要用原本的。
        : SourceToc(toc.book, [
            for (final chapter in toc.chapters) chapter.copyWith(),
          ]);
    // 換過去的書帶著這本書的閱讀設定（[Book.migrateTo]，同 Legado），存著的
    // 目錄要照它的反轉目錄排（[BookTocReverser]）；新書源的目錄是照抓的那
    // 一份的設定抓的。
    final chapters =
        _migratedReverseToc(currentBook, hydratedBook) ==
            hydratedBook.getReverseToc()
        ? fetched
        : reversedToc(fetched);

    final migrated = _migrate(alignmentBook, hydratedBook, chapters);
    return _AlignedSwitch(
      detailIdentity: hydratedBook.detailIdentity,
      searchBook: candidate,
      source: source,
      migratedBook: migrated.book,
      chapters: chapters,
      targetIndex: migrated.index,
    );
  }

  /// 換源的後一半：新書源讀到的那一章抓得到才算。
  Future<PreparedSourceSwitch> _validate(
    _AlignedSwitch aligned, {
    CancelToken? cancelToken,
    BookRevision? from,
    BookRevision? to,
  }) async {
    final _AlignedSwitch(
      :source,
      :migratedBook,
      :chapters,
      :targetIndex,
      :targetChapter,
    ) = aligned;
    // 有聲書照播放時同一個入口拿音訊網址（正文規則空著時章節網址就是音訊），
    // 不跑文字正文。
    final validatedContent = migratedBook.bookKind == BookSourceKind.audio
        ? (await _service.getAudioRequest(
            source,
            migratedBook,
            targetChapter,
            cancelToken: cancelToken,
          )).url
        : await _service.getContent(
            source,
            migratedBook,
            targetChapter,
            nextChapterUrl: nextReadableChapterUrl(chapters, targetIndex),
            cancelToken: cancelToken,
          );
    if (!chapterContentUsable(migratedBook.bookKind, validatedContent)) {
      throw SourceException('目標章節內容不可讀', sourceUrl: source.bookSourceUrl);
    }
    // 漫畫的圖由漫畫閱讀器照書源抓（ADR 0052），不當插圖存。
    if (migratedBook.bookKind == BookSourceKind.novel &&
        validatedContent.contains('<img')) {
      // 暫時連不上的圖留記號，書架自動下載之後再補（同閱讀器抓正文）。
      final pending = await _service.fetchIllustrations(
        source,
        migratedBook,
        validatedContent,
        dir: await BookIllustrationStorage.dirFor(migratedBook),
        cancelToken: cancelToken,
      );
      if (pending > 0) {
        await BookIllustrationStorage.markUnfetched(migratedBook);
      }
    }

    return PreparedSourceSwitch(
      searchBook: aligned.searchBook,
      fromRevision: from,
      toRevision: to,
      source: source,
      migratedBook: migratedBook,
      chapters: chapters,
      targetChapterIndex: targetIndex,
      validatedContent: validatedContent,
    );
  }

  /// Commit a fully prepared source switch and hand the validated target
  /// content to the new reader world in the same database transaction.
  ///
  /// Only a [PreparedSourceSwitch] can cross this boundary: target content
  /// validation has already succeeded, so commit publishes book metadata,
  /// chapters and that exact target body as one authoritative world, while
  /// obsolete source-owned content is retired and the book's bookmarks and
  /// highlights are realigned to the new chapter list in the same
  /// transaction; any failure rolls the whole handoff back to the old world.
  ///
  /// [refresh] 在等完舊書源的工作收尾（下載，可能等很久）、動手改書與刪
  /// 舊資料之前呼叫，傳回要換的那本現在的樣子與照它重新對好的結果，換源
  /// 照這一份寫；傳回 null 就放回原狀、不換，傳回 false。自動換源用：等的
  /// 這段時間讀者可能打開過這本、讀了幾頁，或現在還開著。換成了傳回 true。
  /// 沒傳 [refresh] 的手動換源沒換成時丟 [SourceException]，訊息說明是換
  /// 到的書源已有同一本在書架上，還是書被別的操作改過。
  Future<bool> commitSwitch(
    Book oldBook,
    PreparedSourceSwitch prepared, {
    BookDao? bookDao,
    ChapterDao? chapterDao,
    Future<({Book book, PreparedSourceSwitch prepared})?> Function()? refresh,
  }) async {
    final books = bookDao ?? getIt<BookDao>();
    final db = books.appDatabase;
    final chaptersDao = chapterDao ?? ChapterDao(db);
    final contentDao = ReaderChapterContentDao(db);
    final sourceIdentityChanged =
        oldBook.origin != prepared.migratedBook.origin ||
        oldBook.bookUrl != prepared.migratedBook.bookUrl;
    final from =
        prepared.fromRevision ?? await books.revisionOf(oldBook.bookUrl);
    final targetUrl = prepared.migratedBook.bookUrl;
    final to = prepared.toRevision ?? await books.revisionOf(targetUrl);
    final operationLease = sourceIdentityChanged
        ? await _operationQuiescer?.call(oldBook)
        : null;
    late final BookRevision published;
    // 新來源的同一本書已經在書架上：兩本各有自己的進度，都要留著。
    Future<bool> targetOnShelf() async =>
        targetUrl != oldBook.bookUrl &&
        (await books.getByUrl(targetUrl))?.isInBookshelf == true;
    try {
      final committed = await books.writeIfCurrent(from, () async {
        if (from.url != oldBook.bookUrl ||
            await books.revisionOf(targetUrl) != to) {
          return false;
        }
        if (await targetOnShelf()) return false;
        if (refresh != null) {
          final current = await refresh();
          if (current == null ||
              current.book.bookUrl != oldBook.bookUrl ||
              current.book.origin != oldBook.origin ||
              current.prepared.migratedBook.bookUrl != targetUrl ||
              current.prepared.migratedBook.origin !=
                  prepared.migratedBook.origin ||
              // 寫進去的正文與章節要是驗過的那一份。
              current.prepared.targetChapter.url !=
                  prepared.targetChapter.url ||
              current.prepared.validatedContent != prepared.validatedContent) {
            return false;
          }
          (oldBook, prepared) = (current.book, current.prepared);
        } else {
          final stored = await books.getByUrl(oldBook.bookUrl);
          if (stored == null
              ? oldBook.isInBookshelf
              : stored.origin != oldBook.origin) {
            return false;
          }
          if (stored != null) {
            final next = prepared.migratedBook;
            // 目錄的章號可能變了。進度真的移動時，只能交給已驗過正文的那一章。
            if (stored.progressTime != next.progressTime) {
              final latest = rebase(prepared, stored);
              if (latest == null ||
                  latest.targetChapter.url != prepared.targetChapter.url) {
                return false;
              }
              next
                ..charOffset = latest.migratedBook.charOffset
                ..visualOffsetPx = latest.migratedBook.visualOffsetPx
                ..readerAnchorJson = latest.migratedBook.readerAnchorJson
                ..progressTime = stored.progressTime;
            }
            if (stored.getReverseToc() != oldBook.getReverseToc()) return false;
            oldBook = stored;
            next
              ..group = stored.group
              ..order = stored.order
              ..syncTime = stored.syncTime
              ..durChapterTime = stored.durChapterTime
              ..isInBookshelf = stored.isInBookshelf
              ..canUpdate = stored.canUpdate
              ..customCoverUrl = stored.customCoverUrl
              ..customIntro = stored.customIntro
              ..customTag = stored.customTag
              ..readConfig = stored.readConfig ?? next.readConfig;
          }
        }
        final migratedBook = prepared.migratedBook;
        await operationLease?.retireInTransaction(db);
        await books.invalidateWrites(targetUrl);
        published = await books.revisionOf(targetUrl);
        await chaptersDao.deleteByBook(migratedBook.bookUrl);
        await books.upsert(migratedBook);
        await chaptersDao.insertChapters(prepared.chapters);
        for (final moveToSource in [
          BookmarkDao(db).moveToSource,
          HighlightDao(db).moveToSource,
        ]) {
          await moveToSource(
            fromName: oldBook.recordName,
            fromAuthor: oldBook.author,
            toName: migratedBook.recordName,
            toAuthor: migratedBook.author,
            oldTotalCount: oldBook.totalChapterNum,
            fromReversed: oldBook.getReverseToc(),
            toReversed: migratedBook.getReverseToc(),
            chapters: prepared.chapters,
          );
        }
        if (oldBook.bookKind == BookSourceKind.novel) {
          await ReadBookPrintDao(db).renameBook(
            fromName: oldBook.name,
            fromAuthor: oldBook.author,
            toName: migratedBook.name,
            toAuthor: migratedBook.author,
          );
          // 讀過的地方不必先對章：閱讀器打開新目錄時照章名與每一段的字去認。
          await db.chapterTraceDao.renameBook(
            fromName: oldBook.name,
            fromAuthor: oldBook.author,
            toName: migratedBook.name,
            toAuthor: migratedBook.author,
          );
        }

        final targetChapter = prepared.targetChapter;
        // 漫畫的章節存成 CBZ（ADR 0052），不進正文快取。
        if (migratedBook.bookKind != BookSourceKind.comic) {
          await contentDao.saveContent(
            contentKey: ReaderChapterContentDao.contentKey(
              origin: migratedBook.origin,
              bookUrl: migratedBook.bookUrl,
              chapterUrl: targetChapter.url,
            ),
            origin: migratedBook.origin,
            bookUrl: migratedBook.bookUrl,
            chapterUrl: targetChapter.url,
            chapterIndex: targetChapter.index,
            content: prepared.validatedContent,
            updatedAt: DateTime.now().millisecondsSinceEpoch,
          );
        }

        if (sourceIdentityChanged) {
          await contentDao.deleteByBook(oldBook.origin, oldBook.bookUrl);
        }

        if (migratedBook.bookUrl != oldBook.bookUrl) {
          await chaptersDao.deleteByBook(oldBook.bookUrl);
          await books.deleteByUrl(oldBook.bookUrl);
        }
        return true;
      });
      if (committed != true) {
        // 已在書架上時重試也換不成，書同時被改過也先說這個。
        if (refresh == null) {
          throw SourceException(
            await targetOnShelf() ? '這個書源的同一本書已在書架上' : '書籍已變更，請重新換源',
          );
        }
        operationLease?.rolledBack();
        return false;
      }
    } catch (_) {
      operationLease?.rolledBack();
      rethrow;
    }

    operationLease?.committed();
    final migratedBook = prepared.migratedBook;

    // 從別頁開的閱讀器換源時，那一頁手上還是舊的書（例如書籍詳情）；確認移出
    // 的視窗也可能正開著。資料寫好就馬上通知，不等搬封面。封面搬好後由呼叫端
    // 要書架重讀（[AppEventBus.upBookshelf]）。
    AppEventBus().fire(
      AppEventBus.bookSwitched,
      data: BookSwitchedEvent(
        fromBookUrl: oldBook.bookUrl,
        toBookUrl: migratedBook.bookUrl,
      ),
    );

    // Cover files are derived storage, not part of database-world validity.
    // Retire them only after the authoritative handoff has committed.
    final retireAssets = _assetRetirer;
    if (sourceIdentityChanged && retireAssets != null) {
      try {
        final previousPath = migratedBook.customCoverLocalPath;
        await retireAssets(oldBook, migratedBook);
        if (previousPath != migratedBook.customCoverLocalPath) {
          await books.saveMovedCover(
            migratedBook,
            revision: published,
            previousPath: previousPath,
          );
          // 搬封面的途中書被移出了：剛複製過去的封面沒有人會再清。
          if (await books.getByUrl(targetUrl) == null) {
            await BookCoverStorageService().deleteBookAssets(
              migratedBook.copyWith(),
            );
          }
        }
      } catch (error, stackTrace) {
        AppLog.e(
          'Source switch committed but old source assets could not be retired: '
          '$error',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    if (await books.revisionOf(targetUrl) != published) return true;
    // 書架上的書照新書源整本重抓（[_keepShelfDownloaded]）。
    final keepDownloaded = _keepShelfDownloaded;
    if (keepDownloaded != null &&
        migratedBook.isInBookshelf &&
        !migratedBook.isLocal) {
      unawaited(keepDownloaded(migratedBook.bookUrl));
    }
    return true;
  }
}
