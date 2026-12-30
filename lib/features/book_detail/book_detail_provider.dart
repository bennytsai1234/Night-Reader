import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:path/path.dart' as p;
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/engine/web_book/cover_fetcher.dart';
import 'package:night_reader/core/download/audio_chapter_download.dart';

import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/book/book_reading_state.dart';
import 'package:night_reader/core/models/book/toc_search.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_asset_cleanup.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/download/book_update_service.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/features/search/search_covers.dart';
import 'package:night_reader/features/search/search_model.dart'
    show searchResultOriginal;
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';

class StorageDownloadQueueResult {
  const StorageDownloadQueueResult._({
    required this.queuedChapterCount,
    required this.message,
  });

  final int queuedChapterCount;
  final String message;

  /// [unit] 是章節的量詞：有聲書是「集」。
  factory StorageDownloadQueueResult.queued(
    int count, {
    bool joinedShelf = false,
    String unit = '章',
  }) {
    return StorageDownloadQueueResult._(
      queuedChapterCount: count,
      message: joinedShelf
          ? '已加入書架與背景下載佇列，共 $count $unit'
          : '已加入背景下載佇列，共 $count $unit',
    );
  }

  /// 這本書已經在下載（排隊中或在跑）：這次選的章節等這一輪結束後再排。
  factory StorageDownloadQueueResult.afterCurrentRun(
    int count, {
    bool joinedShelf = false,
    String unit = '章',
  }) {
    return StorageDownloadQueueResult._(
      queuedChapterCount: count,
      message: joinedShelf
          ? '已加入書架，這輪下載完再下載這 $count $unit'
          : '這輪下載完再下載這 $count $unit',
    );
  }

  factory StorageDownloadQueueResult.blocked(String message) {
    return StorageDownloadQueueResult._(
      queuedChapterCount: 0,
      message: message,
    );
  }
}

/// 兩份目錄是不是同一份：閱讀進度、檢查更新之後從資料庫重讀的目錄多半只是
/// 換了 List 實例，內容一樣就不換手上的，畫面才不用整份重排。
bool _sameChapterList(List<BookChapter> a, List<BookChapter> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i];
    final y = b[i];
    if (x.url != y.url ||
        x.title != y.title ||
        x.isVolume != y.isVolume ||
        x.baseUrl != y.baseUrl ||
        x.bookUrl != y.bookUrl ||
        x.index != y.index ||
        x.isVip != y.isVip ||
        x.isPay != y.isPay ||
        x.resourceUrl != y.resourceUrl ||
        x.tag != y.tag ||
        x.wordCount != y.wordCount ||
        x.start != y.start ||
        x.end != y.end ||
        x.startFragmentId != y.startFragmentId ||
        x.endFragmentId != y.endFragmentId ||
        x.variable != y.variable) {
      return false;
    }
  }
  return true;
}

/// 換源換好後的提示：換到 [sourceName]，並寫出換過去後落在的那一章
/// [chapterTitle]（ADR 0080：換錯了讀者看得到）；章名取不到或是空的只寫書源。
String sourceSwitchedNotice(String sourceName, String? chapterTitle) {
  final title = chapterTitle?.trim() ?? '';
  return title.isEmpty ? '已切換到 $sourceName' : '已切換到 $sourceName：$title';
}

class BookDetailOperationResult {
  const BookDetailOperationResult({
    required this.success,
    required this.message,
    this.bookRemoved = false,
  });

  final bool success;
  final String message;

  /// 沒做成是因為書已經不在書架上（多半是別台移出、同步過來的）。
  final bool bookRemoved;

  factory BookDetailOperationResult.success(String message) {
    return BookDetailOperationResult(success: true, message: message);
  }

  factory BookDetailOperationResult.failure(String message) {
    return BookDetailOperationResult(success: false, message: message);
  }
}

class BookDetailUpdateResult {
  const BookDetailUpdateResult({
    required this.success,
    required this.newChapterCount,
    required this.totalChapterCount,
    required this.message,
  });

  final bool success;
  final int newChapterCount;
  final int totalChapterCount;
  final String message;

  bool get hasUpdate => newChapterCount > 0;
}

class BookDetailCacheStatus {
  const BookDetailCacheStatus({
    required this.storedChapterCount,
    required this.contentBytes,
    this.partialBytes,
    this.mediaChapterCount,
    this.exportableChapterCount = 0,
    this.exportMissingCount = 0,
  });

  final int storedChapterCount;

  /// 漫畫與音訊只算實際存成媒體的話／集。舊版留的正文影響容量和
  /// 匯出統計，但不等於已經下載了可以看的圖片或收聽的音訊。
  final int? mediaChapterCount;
  int get completeCount => mediaChapterCount ?? storedChapterCount;

  /// 匯出寫得進檔案的章：付費還沒買的不算（匯出跳過它們）。
  final int exportableChapterCount;

  /// [exportableChapterCount] 裡還沒下載、要補抓的章。
  final int exportMissingCount;

  /// 清除時會移除的正文、插圖、漫畫與音訊，包含未完成的部分。
  final int contentBytes;

  /// null 是沒有未完成檔案，0 是未完成的空檔案。
  final int? partialBytes;

  bool get hasContentCache =>
      storedChapterCount > 0 || contentBytes > 0 || partialBytes != null;

  bool get onlyPartial => completeCount == 0 && partialBytes == contentBytes;

  static const empty = BookDetailCacheStatus(
    storedChapterCount: 0,
    contentBytes: 0,
  );
}

/// 這一輪載入到哪：載入中是骨架，載入失敗是錯誤頁與「重試」，可以操作時
/// 才有選單與閱讀鈕。
enum BookDetailWorldState { initializing, ready, sharedLink, unavailable }

/// 檢查更新、換源、加入或移出書架：三件可以同時進行，各自進行中再按一次
/// 只回「正在…」，不重複開始（[BookDetailProvider.isRunning]）。
enum BookDetailAction {
  checkUpdate,
  changeSource,
  updateBookshelf,
  clearContent,
}

/// 這一輪向書源抓書籍資訊與目錄的結果；書源問題那一列照它寫，書源本身
/// 不能讀時改寫書源的健康狀態（[BookDetailProvider.sourceIssueMessage]）。
enum _FetchIssue {
  none(null),
  staleInfo('書籍資訊更新失敗，目前顯示已儲存內容'),
  tocFailed('目前來源目錄載入失敗，建議換源後再試'),

  /// 目錄擋在登入牆後；書源有登入時那一列點了去登入（ADR 0038），沒有時
  /// 照目錄沒抓到寫（[BookDetailProvider._shownFetchIssue]）。
  tocNeedsLogin('目錄需要登入後閱讀');

  const _FetchIssue(this.message);

  final String? message;

  bool get isToc => this == tocFailed || this == tocNeedsLogin;
}

class BookDetailProvider extends ChangeNotifier {
  final BookDao _bookDao;
  final ReadRecordDao? _readRecordDao;
  final ChapterDao _chapterDao;
  final BookSourceDao _sourceDao;
  final ReaderChapterContentDao? _chapterContentDao;
  final BookSourceService _service;
  final BookCoverStorageService _coverStorage;
  late final SourceSwitchService _sourceSwitchService;
  late final BookStorageService _bookStorageService;
  late final BookUpdateService _updates;
  DownloadService? _downloadService;

  late Book _book;
  List<BookChapter> _allChapters = [];
  List<BookChapter> _displayChapters = [];
  BookDetailWorldState _worldState = BookDetailWorldState.initializing;
  BookSource? _currentSource;
  BookSource? get currentSource => _currentSource;
  _FetchIssue _fetchIssue = _FetchIssue.none;

  /// 書源問題那一列寫什麼；null 是沒有這一列。書源本身不能讀時寫它的健康
  /// 狀態，蓋過這一輪抓書源的結果。
  String? get sourceIssueMessage => sharedLink
      ? _sharedLinkMessage
      : _sourceUnreadableReason ?? _shownFetchIssue.message;

  /// [sourceIssueMessage] 那一列點了去登入（ADR 0038）。
  bool get loginRequired =>
      _sourceUnreadableReason == null &&
      _shownFetchIssue == _FetchIssue.tocNeedsLogin;

  /// 這一輪抓書源的結果照現在手上的書源與目錄怎麼寫：目錄已經有了（重抓
  /// 到、別處存好、檢查更新帶回來）就不寫目錄的問題；擋在登入牆後、書源卻
  /// 沒有（或已經拿掉）登入時，寫成目錄沒抓到。
  _FetchIssue get _shownFetchIssue => switch (_fetchIssue) {
    _ when _fetchIssue.isToc && _allChapters.isNotEmpty => _FetchIssue.none,
    _FetchIssue.tocNeedsLogin when !(_currentSource?.hasLogin ?? false) =>
      _FetchIssue.tocFailed,
    final issue => issue,
  };

  String? get _sourceUnreadableReason {
    final health = _currentSource?.runtimeHealth;
    if (health == null ||
        health.category == SourceHealthCategory.healthy ||
        health.allowsReading) {
      return null;
    }
    return health.description;
  }

  BookDetailCacheStatus _cacheStatus = BookDetailCacheStatus.empty;
  final Set<BookDetailAction> _running = {};

  /// 這頁換了一本書（換源，這頁自己換的或從閱讀器回來時發現的）就加一。
  /// 等網路或資料庫的結果是照換之前那本抓的：回來時這個數字變了就不算，
  /// 不蓋掉換好的目錄、不把舊書的章節寫進已經刪掉的書。
  int _bookEpoch = 0;

  /// 換源正在寫進資料庫（[_changeSource]）時，寫完（成不成都算）才完成。
  /// 加入書架抓目錄回來時換源還在寫，等它寫完再照換好的書存。
  Future<void>? _switchCommitting;

  Book get book => _book;

  /// 這一輪載入中的骨架照哪本書排：
  /// 進頁時手上是書架上的書才有依據（[_init] 照資料庫那本顯示，不向書源重抓
  /// 書籍資訊）；搜尋結果、發現書單與不在書架上的書，詳情要向書源抓，是
  /// null，骨架留白。每次開始載入（[_init]）時照目前手上的書記下一份，載入中
  /// 不變。
  Book? get skeletonBook => _skeletonBook;
  Book? _skeletonBook;
  List<BookChapter> get filteredChapters => _displayChapters;
  List<BookChapter> get allChapters => List.unmodifiable(_allChapters);
  int get totalChapterCount => _allChapters.length;
  BookDetailWorldState get worldState => _worldState;
  bool get isLoading => _worldState == BookDetailWorldState.initializing;
  bool get hasReadyWorld => _worldState == BookDetailWorldState.ready;

  /// 書單只有整頁網址且已由另一本書使用。只預覽點進來的書，不能把
  /// 另一筆的目錄、進度和檔案拿來用，也不能把這本的資料寫到另一筆。
  bool get sharedLink => _worldState == BookDetailWorldState.sharedLink;
  String get _sharedLinkMessage => switch (_sharedShelfBook) {
    final book? =>
      '書源沒有提供這本書的獨立連結，無法確認是不是書架上的'
          '《${book.name}》（${book.author}）。是的話按「打開」，不是就回到搜尋結果'
          '改選其他書源。',
    null => '書源沒有提供這本書的獨立連結，同一網址已存有另一本書。請回到搜尋結果改選其他書源。',
  };

  /// 占用同一網址的那本在書架上：可能就是這本，只是讀者改過書名或作者，
  /// 讓讀者自己打開它。
  Book? get sharedShelfBook => sharedLink ? _sharedShelfBook : null;
  Book? _sharedShelfBook;
  String? get loadErrorMessage =>
      _worldState == BookDetailWorldState.unavailable ? '書籍詳情載入失敗，請重試' : null;
  bool get isInBookshelf => _book.isInBookshelf;
  BookDetailCacheStatus get cacheStatus => _cacheStatus;

  /// [action] 正在進行。
  bool isRunning(BookDetailAction action) => _running.contains(action);
  bool get supportsBackgroundDownload => !_book.isLocal;
  DownloadService get _resolvedDownloadService =>
      _downloadService ??= DownloadService();

  /// 書源狀態照校驗結果寫（同讀書這一側，不看「啟用」：停用只管搜尋，在
  /// 書源管理看得到）。
  String get sourceStatusLabel {
    if (_book.isLocal) return '本地';
    final source = _currentSource;
    if (source == null) return '找不到書源';
    return source.runtimeHealth.label;
  }

  String get sourceStatusDescription {
    if (_book.isLocal) return '本地書籍不依賴線上書源';
    final source = _currentSource;
    if (source == null) return '目前找不到這本書對應的書源';
    return source.runtimeHealth.description;
  }

  bool get sourceStatusIsHealthy =>
      _book.isLocal ||
      (_currentSource != null &&
          _currentSource!.runtimeHealth.category ==
              SourceHealthCategory.healthy);

  String _searchQuery = '';
  final TocSearch _tocSearch = TocSearch();
  bool _isReversed = false;
  bool _disposed = false;
  bool get isReversed => _isReversed;
  String get tocSearchQuery => _searchQuery;
  bool get hasActiveTocSearch => _searchQuery.isNotEmpty;

  Timer? _debounce;

  /// [cover] 是點進來的那張卡上正在畫的封面。
  BookDetailProvider(
    AggregatedSearchBook searchBook, {
    required Future<void> entrance,
    CoverRef? cover,
    this._cancelVolumeMotion,
    BookDao? bookDao,
    ChapterDao? chapterDao,
    BookSourceDao? sourceDao,
    ReaderChapterContentDao? chapterContentDao,
    BookSourceService? service,
    SourceSwitchService? sourceSwitchService,
    BookCoverStorageService? coverStorage,
    this._downloadService,
    BookStorageService? bookStorageService,
    BookUpdateService? updates,
    ReadRecordDao? readRecordDao,
  }) : _bookDao = bookDao ?? getIt<BookDao>(),
       _readRecordDao =
           readRecordDao ??
           (getIt.isRegistered<ReadRecordDao>()
               ? getIt<ReadRecordDao>()
               : null),
       _chapterDao = chapterDao ?? getIt<ChapterDao>(),
       _sourceDao = sourceDao ?? getIt<BookSourceDao>(),
       _chapterContentDao =
           chapterContentDao ??
           (getIt.isRegistered<ReaderChapterContentDao>()
               ? getIt<ReaderChapterContentDao>()
               : null),
       _service = service ?? BookSourceService(),
       _coverStorage = coverStorage ?? BookCoverStorageService() {
    _sourceSwitchService =
        sourceSwitchService ??
        SourceSwitchService(
          service: _service,
          sourceDao: _sourceDao,
          operationQuiescer: (oldBook) =>
              _resolvedDownloadService.quiesceForSourceSwitch(oldBook),
          assetRetirer: _coverStorage.handoffSourceSwitchAssets,
          keepShelfDownloaded: (bookUrl) =>
              _resolvedDownloadService.keepShelfBookDownloaded(bookUrl),
        );
    _updates =
        updates ??
        BookUpdateService(
          keepDownloaded: (bookUrl, {hasNewChapters = false}) =>
              _resolvedDownloadService.keepShelfBookDownloaded(
                bookUrl,
                hasNewChapters: hasNewChapters,
              ),
          bookDao: _bookDao,
        );
    _bookStorageService =
        bookStorageService ??
        BookStorageService(
          bookDao: _bookDao,
          chapterDao: _chapterDao,
          contentDao: _chapterContentDao,
          downloadService: _downloadService,
        );
    final entry = searchBook.book;
    _searchCard = entry is SearchBook ? entry : null;
    final original = entry is SearchBook ? searchResultOriginal(entry) : null;
    _listLink = original != null && BookListEntry.missing(original);
    _book = entry is Book ? entry : _bookFromSearch(entry as SearchBook);
    if (_listLink) {
      // 沒有獨立連結時只能靠書名與作者認書：照這個書源自己寫的，別的書源
      // 補的作者這次有、下次沒有，會把同一本認成兩本。
      _book
        ..name = original!.name
        ..author = original.author ?? '未知';
    }
    if (entry is SearchBook && cover != null) {
      if (CoverFetcher.isNetworkCover(cover.url)) {
        _searchCover = cover;
      } else if (SearchCovers.takeChosenOwner(entry, cover) case final owner?
          when owner.bookUrl != entry.bookUrl) {
        _pickedOnCard = (owner: owner, cover: cover);
      }
    }
    _skeletonBook = entry is Book && entry.isInBookshelf
        ? _book.copyWith()
        : null;
    _inUse = BooksInUse.hold(_book.bookUrl);
    _switchSub = AppEventBus()
        .onName(AppEventBus.bookSwitched)
        .listen((event) => _followSwitch(event.data as BookSwitchedEvent));
    _moveSub = AppEventBus()
        .onName(AppEventBus.sourceMoved)
        .listen((event) => _followMove(event.data as SourceMovedEvent));
    // 進場動畫播完才讀資料庫、向書源抓資料（ADR 0018）；這之前照傳進來
    // 的書畫。
    unawaited(entrance.then((_) => _init()));
  }

  /// 沿用點進來時的封面。同一個書源的搜尋圖和詳情圖也可能不同。
  /// 已經在書架上、讀者自己選過封面的，照原本的畫。
  CoverRef? _searchCover;
  ({SearchBook owner, CoverRef cover})? _pickedOnCard;
  late final SearchBook? _searchCard;
  late final bool _listLink;

  bool _sameSelection(Book other) =>
      other.origin == _book.origin &&
      other.bookKind == _book.bookKind &&
      isSameBook(
        other.name,
        other.author,
        _book.name,
        _book.author,
        checkAuthor: true,
      );

  /// 這頁畫的封面與給它的書源；null 是預設封面。
  CoverRef? get cover {
    if (UnifiedCovers.enabled.value && _book.isInBookshelf) return null;
    if (_searchCover case final borrowed?) return borrowed;
    return switch (_book.displayCover) {
      (url: final url?, :final origin) when url.isNotEmpty => (
        url: url,
        origin: origin,
      ),
      _ => null,
    };
  }

  /// 從搜尋帶來的圖畫不出來，回到詳情原本的封面。
  void coverFailed(CoverRef cover) {
    if (_disposed || cover != _searchCover) return;
    _searchCover = null;
    notifyListeners();
    if (hasReadyWorld) unawaited(_storeDisplayCover());
  }

  bool get _hasCustomCover => (_book.customCoverUrl ?? '').trim().isNotEmpty;

  StreamSubscription<AppEvent>? _switchSub;
  StreamSubscription<AppEvent>? _moveSub;

  /// 搜尋或發現的結果轉成這頁的書：同 Legado 的 `SearchBook.toBook`，帶著
  /// 搜尋時那一頁（詳情頁就是搜尋結果的網站），詳情不必重抓。作者、來源名
  /// 沒有時照這頁的預設補。
  static Book _bookFromSearch(SearchBook search) => search.toBook()
    ..author = search.author ?? '未知'
    ..originName = search.originName ?? '發現';

  /// 載入中書源換了網址：載入可能已經照舊網址讀過書源，載完再重讀一次。
  bool _reloadSourceAfterInit = false;

  /// 別處（書源編輯、AI 修復、同步、合併重複書源）換了這本書的書源網址：
  /// 資料庫裡的書已經改記新網址，照它重讀書源（[reloadSource]）。這頁正在
  /// 換源時不管，換完就是換過去的書源。書可能和其他頁面共用、那邊先改了
  /// 網址，手上的書源還是舊的也算。
  void _followMove(SourceMovedEvent event) {
    if (sharedLink) return;
    if (_disposed || isRunning(BookDetailAction.changeSource)) return;
    if (_book.origin != event.fromUrl &&
        _currentSource?.bookSourceUrl != event.fromUrl) {
      return;
    }
    // 還沒寫進資料庫的書（搜尋結果）資料庫搬不到，手上的先改。
    _book.origin = event.toUrl;
    if (_worldState == BookDetailWorldState.initializing) {
      _reloadSourceAfterInit = true;
      return;
    }
    unawaited(reloadSource());
  }

  /// 這頁開著時，開 App 或還原備份的清理不動這本書（[BooksInUse]）。
  late final BookInUse _inUse;

  /// 從這裡開的閱讀器換了源：書的網址可能換了，舊的那筆已刪掉；記下新的，
  /// 回到這頁時（[reloadAfterReading]）改顯示它。這頁自己換源時已經換好。
  String? _switchedBookUrl;

  void _followSwitch(BookSwitchedEvent event) {
    if (sharedLink) return;
    if (_book.isLocal) {
      // 閱讀器和這頁共用手上的書，可能先改好了網址。
      final BookSwitchedEvent(fromBookUrl: from, toBookUrl: to) = event;
      if (_book.bookUrl == from || _book.bookUrl == to) {
        unawaited(_followRefile(to));
      }
      return;
    }
    if (isRunning(BookDetailAction.changeSource)) return;
    if (event.fromBookUrl != (_switchedBookUrl ?? _book.bookUrl)) return;
    _switchedBookUrl = event.toBookUrl;
  }

  /// 載入中本地書換到新檔案：載入可能已經照舊位置讀過，載完再換一次。
  bool _refiledDuringInit = false;

  /// 這本本地書換到新檔案、網址是 [url]，還是同一本：手上的書與
  /// 目錄馬上改記新位置，之後開書、改資訊、換封面都照新的，不等回到這頁。
  /// 換掉手上的物件、不就地改：還在下載的封面照的是舊的那份，存好時才認得
  /// 出換過位置。
  Future<void> _followRefile(String url) async {
    if (_disposed) return;
    if (_worldState == BookDetailWorldState.initializing) {
      _refiledDuringInit = true;
      return;
    }
    _book = _book.copyWith(bookUrl: url);
    _allChapters = [
      for (final chapter in _allChapters)
        chapter.copyWith(
          bookUrl: url,
          url: chapter.bookUrl == url
              ? chapter.url
              : LocalBookService.movedChapterUrl(chapter, chapter.bookUrl, url),
        ),
    ];
    try {
      final stored = await _bookDao.getByUrl(url);
      final chapters = await _chapterDao.getByBook(url);
      if (stored != null && _book.bookUrl == url) {
        _book
          ..coverLocalPath = stored.coverLocalPath
          ..customCoverLocalPath = stored.customCoverLocalPath;
        // 載入時書是換檔前讀的、目錄是換檔後照舊網址讀的，手上會是空的。
        if (!_sameChapterList(_allChapters, chapters)) _allChapters = chapters;
      }
    } catch (error, stackTrace) {
      AppLog.e('換檔後重讀書與目錄失敗', error: error, stackTrace: stackTrace);
    }
    if (!_disposed) _applyFilter();
  }

  /// 從閱讀器回到這頁（閱讀器把進度、加入書架與換源都寫進資料庫），或這頁
  /// 匯出本地書時重寫了目錄與進度之後：照資料庫裡的這本書重新顯示。閱讀器沒加入書架就退出時，書與目錄已經刪
  /// 掉，照舊顯示手上的書（不在書架上）。
  Future<void> reloadAfterReading() async {
    if (_disposed || !hasReadyWorld) return;
    final switchedUrl = _switchedBookUrl;
    _switchedBookUrl = null;
    final epoch = _bookEpoch;
    final stored = await _bookDao.getByUrl(switchedUrl ?? _book.bookUrl);
    // 讀的途中這頁自己換了源：照換好的，不拿讀到的舊書蓋回去。
    if (_disposed || epoch != _bookEpoch) return;
    if (stored == null) {
      _book.isInBookshelf = false;
      notifyListeners();
      return;
    }
    final switched =
        stored.bookUrl != _book.bookUrl || stored.origin != _book.origin;
    // 換了書源：上一個書源抓的結果不算了，還在等的也是。
    if (switched) _bookEpoch++;
    final current = _bookEpoch;
    _book = stored;
    if (switched) {
      _searchCover = null;
      _fetchIssue = _FetchIssue.none;
      await _loadSource();
    }
    final chapters = await _chapterDao.getByBook(_book.bookUrl);
    if (_disposed || current != _bookEpoch) return;
    // 章節沒變（只是進度往前）就不換目錄：整份目錄沿用手上的，畫面只換
    // 目前這章的標記。
    if ((chapters.isNotEmpty || switched) &&
        (switched || !_sameChapterList(_allChapters, chapters))) {
      _allChapters = chapters;
    }
    // 和這頁自己換源一樣，存下新書源的封面。
    if (switched) unawaited(_storeDisplayCover());
    _applyFilter();
  }

  Future<void> retryInitialization() => _init();

  Future<void> _init() async {
    if (_disposed) return;
    // 新的一輪載入（重試）：骨架換成照目前手上的書排。第一輪進頁時已經是這個
    // 樣子，不再通知：原本進場一播完就整頁連同骨架重建一次，畫面沒有任何
    // 改變（ADR 0018）。
    if (_worldState != BookDetailWorldState.initializing) {
      if (_skeletonBook != null) _skeletonBook = _book.copyWith();
      _worldState = BookDetailWorldState.initializing;
      notifyListeners();
    }
    try {
      // 兩本共用書單網址時要在同一次交易查與新增，不能各自查到空列後覆寫。
      final existing = _book.isLocal || _listLink
          ? await _bookDao.transaction(_storedOrAdded)
          : await _storedOrAdded();
      if (existing != null) {
        if (_listLink && !_sameSelection(existing)) {
          _sharedShelfBook = existing.isInBookshelf ? existing : null;
          _worldState = BookDetailWorldState.sharedLink;
          return;
        }
        // 資料庫不存搜尋時那一頁：這次帶進來的詳情頁與目錄頁要留著，不然
        // 詳情頁就是搜尋結果的網站會再抓一次，POST 搜尋換成 GET 可能拿到
        // 另一頁（同 Legado 的 `Book.infoHtml`）。資料庫裡那本是別的書源的
        // （換過源）就不帶：那一頁與變數是這次搜尋的書源的。
        if (existing.origin == _book.origin) {
          if ((_book.infoHtml ?? '').isNotEmpty) {
            existing.infoHtml = _book.infoHtml;
          }
          if ((_book.tocHtml ?? '').isNotEmpty) {
            existing.tocHtml = _book.tocHtml;
          }
          if ((existing.variable ?? '').isEmpty) {
            existing.variable = _book.variable;
          }
        }
        _book = existing;
        if (_book.isInBookshelf || _hasCustomCover) _searchCover = null;
      }
      _fetchIssue = _FetchIssue.none;
      await _loadSource();
      // 書架上的書目錄已經存在手機裡，書籍資訊由書架的檢查更新重抓；這裡
      // 不再向書源要，網路差時才不會整頁停在骨架、什麼都不能按。
      final storedChapters = await _chapterDao.getByBook(_book.bookUrl);
      if (_book.isInBookshelf && storedChapters.isNotEmpty) {
        _allChapters = storedChapters;
        _announceCover();
        _applyFilter();
      } else {
        final revision = _currentSource == null
            ? null
            : await _bookDao.revisionOf(_book.bookUrl);
        if (revision != null) await _loadBookInfo(revision);
        if (_pickedOnCard != null) await _inheritChosenCover();
        // 封面一拿到就告訴搜尋頁，不等目錄。
        _announceCover();
        await _loadChapters(revision: revision);
      }
      _worldState = BookDetailWorldState.ready;
      unawaited(_storeDisplayCover());
    } catch (error, stackTrace) {
      final logged = loggableError(error);
      AppLog.e('載入書籍詳情失敗: $logged', error: logged, stackTrace: stackTrace);
      _worldState = BookDetailWorldState.unavailable;
    } finally {
      notifyListeners();
    }
    if (_refiledDuringInit) {
      _refiledDuringInit = false;
      await _followRefile(_inUse.bookUrl);
    }
    if (_reloadSourceAfterInit) {
      _reloadSourceAfterInit = false;
      await reloadSource();
    }
  }

  /// 資料庫裡的這本書；沒有就先存一筆（不在書架上）、傳回 null。本地書可能
  /// 在點進來的途中換到新檔案，手上的還是舊網址：找它現在的那一列。查與新增
  /// 要在同一個交易裡，不把換走的舊位置又加回一筆。
  Future<Book?> _storedOrAdded() async {
    final url = _book.isLocal
        ? await _bookDao.currentUrlOf(_book.bookUrl)
        : _book.bookUrl;
    final stored = await _bookDao.getByUrl(url);
    if (stored == null) {
      _book.isInBookshelf = false;
      _onlyShown = false;
      final added = await _stage(() async {
        await _bookDao.upsert(_book);
        return true;
      });
      _onlyShown = added == null;
    } else if (url != _book.bookUrl) {
      _inUse.bookUrl = url;
    }
    return stored;
  }

  /// 這本書沒存進資料庫，只在畫面上（[_stage]）。
  bool _onlyShown = false;

  /// 還沒加入書架的書存進資料庫只是暫存（離開閱讀器、開 App 時會清掉）：
  /// 手機空間滿了存不進去時照手上的顯示詳情與目錄，傳回 null。書架上的書、
  /// 本地書與其他錯誤照常丟出去；加入書架、下載這些要存檔的動作各自再存
  /// 一次，存不進去時各自說明。書沒存進去時目錄也不存：清掉暫存時照書找，
  /// 只有目錄的會一直留著。
  Future<T?> _stage<T>(Future<T> Function() write) async {
    if (_onlyShown && !_book.isInBookshelf) return null;
    try {
      return await write();
    } catch (error) {
      if (_book.isInBookshelf || _book.isLocal || !isStorageFull(error)) {
        rethrow;
      }
      AppLog.w('沒加入書架的書存不進資料庫，只在畫面上顯示: ${loggableError(error)}');
      return null;
    }
  }

  /// 從書源編輯或除錯頁回來、或別處換了書源網址（[_followMove]）時重讀這本書
  /// 的書源：那邊存的規則、啟用與健康狀態只寫進資料庫，詳情手上的還是舊的；
  /// 不重讀的話，再進一次編輯頁會帶入舊規則，存檔就蓋掉上一次的修改。
  Future<void> reloadSource() async {
    if (_disposed || sharedLink) return;
    // 編輯頁可能改了書源網址：資料庫裡的書已經改記新網址，照它找書源。
    final epoch = _bookEpoch;
    final stored = await _bookDao.getByUrl(_book.bookUrl);
    // 讀的途中換了源：讀到的是舊的那本，換好的書源不拿它蓋。
    if (_disposed || epoch != _bookEpoch) return;
    if (stored != null) {
      // 書本資料夾跟著搬了，存好的封面路徑一起換。
      _book
        ..origin = stored.origin
        ..originName = stored.originName
        ..coverLocalPath = stored.coverLocalPath
        ..customCoverLocalPath = stored.customCoverLocalPath;
    }
    final previousSource = _currentSource?.bookSourceUrl;
    // 只重讀書源，書籍資訊與目錄沒有重抓：抓書源的結果照舊。
    await _loadSource();
    if (_disposed || epoch != _bookEpoch) return;
    final source = _currentSource;
    // 換了網址：顯示新書源的名字，已下載的正文與檔案照新網址算。
    final moved = source != null && source.bookSourceUrl != previousSource;
    if (moved) _book.originName = source.bookSourceName;
    // 書源改了類型，書跟著換類別（ADR 0053）：書架上的書資料庫已經換了，
    // 還沒加入書架的照同一條規則換；開書、閱讀還是收聽都照新的類別。
    final kind = source == null
        ? null
        : BookSourceDao.kindsToFollow([source])[source.bookSourceUrl];
    final kindChanged = kind != null && kind != _book.bookKind;
    if (kindChanged) _book.type = kind.bookType;
    if (moved || kindChanged) {
      await _refreshCacheStatus(notify: false);
      if (_disposed) return;
    }
    notifyListeners();
  }

  /// 讀這本書的書源；讀的途中換了源（[_bookEpoch]）就不拿讀到的舊書源蓋掉
  /// 換好的。
  Future<void> _loadSource() async {
    final epoch = _bookEpoch;
    final source = await _sourceDao.getByUrl(_book.origin);
    if (epoch == _bookEpoch) _currentSource = source;
  }

  Future<void> _loadBookInfo(BookRevision revision) async {
    if (_currentSource == null) return;
    if (!_currentSource!.isReadingEnabledByRuntime) {
      return;
    }
    try {
      final wasInBookshelf = _book.isInBookshelf;
      final coverLocalPath = _book.coverLocalPath;
      final customCoverUrl = _book.customCoverUrl;
      final customCoverLocalPath = _book.customCoverLocalPath;
      final before = _book.copyWith();
      final updatedBook = await _service.getBookInfo(_currentSource!, _book);
      updatedBook.isInBookshelf = wasInBookshelf;
      updatedBook.coverLocalPath = coverLocalPath;
      updatedBook.customCoverUrl = customCoverUrl;
      updatedBook.customCoverLocalPath = customCoverLocalPath;
      _book = updatedBook;
      if (_fetchIssue == _FetchIssue.staleInfo) _fetchIssue = _FetchIssue.none;
      await _stage(
        () => _bookDao.writeIfCurrent(
          revision,
          () => _bookDao.saveFetchedInfo(_book, before: before),
        ),
      );
    } catch (e) {
      final logged = loggableError(e);
      AppLog.e('加載書籍詳情失敗: $logged', error: logged);
      if (_fetchIssue == _FetchIssue.none) _fetchIssue = _FetchIssue.staleInfo;
      // 抓不到詳情：只補上目錄網址的預設值（詳情頁就是目錄頁），其他照舊。
      final before = _book.copyWith();
      if (_book.tocUrl.isEmpty) {
        _book.tocUrl = _book.bookUrl;
      }
      await _stage(
        () => _bookDao.writeIfCurrent(
          revision,
          () => _bookDao.saveFetchedInfo(_book, before: before),
        ),
      );
    }
  }

  /// 讀這本書存著的目錄，沒有就向書源抓。等的途中換了源（[_bookEpoch]）
  /// 就不要這次的結果：換源已經換上新書源的目錄，舊書的網址也刪掉了。
  Future<void> _loadChapters({BookRevision? revision}) async {
    final epoch = _bookEpoch;
    final book = _book;
    final stored = await _chapterDao.getByBook(book.bookUrl);
    if (epoch != _bookEpoch) return;
    _allChapters = stored;

    final source = _currentSource;
    if (_allChapters.isEmpty && source != null) {
      if (!source.isReadingEnabledByRuntime) {
        _applyFilter();
        return;
      }
      try {
        revision ??= await _bookDao.revisionOf(book.bookUrl);
        final fetched = await _service.getChapterList(source, book);
        if (epoch != _bookEpoch) return;
        final chapters = await _stage(
          () => _chapterDao.fillMissingChapters(
            book.bookUrl,
            fetched,
            revision: revision,
          ),
        );
        if (epoch != _bookEpoch) return;
        _allChapters = chapters ?? fetched;
      } catch (e) {
        if (epoch != _bookEpoch) return;
        final needsLogin = LoginCheckException.describes('$e');
        _fetchIssue = needsLogin
            ? _FetchIssue.tocNeedsLogin
            : _FetchIssue.tocFailed;
        final logged = loggableError(e);
        AppLog.e('加載目錄失敗: $logged', error: logged);
      }
    }
    _applyFilter();
  }

  Future<StorageDownloadQueueResult> queueDownloadAll() async {
    return _queueStorageDownload(
      resolveChapters: () => List<BookChapter>.from(_allChapters),
      emptyMessage: '目前沒有可下載的章節',
    );
  }

  Future<StorageDownloadQueueResult> queueDownloadFromCurrent() async {
    return _queueStorageDownload(
      resolveChapters: () {
        final startIndex = book.chapterIndex.clamp(0, _allChapters.length);
        return _allChapters
            .where((chapter) => chapter.index >= startIndex)
            .toList();
      },
      emptyMessage: '目前進度之後沒有可下載的章節',
      fromFirstResolved: true,
    );
  }

  Future<StorageDownloadQueueResult> queueDownloadNext(int count) async {
    if (count <= 0) {
      return StorageDownloadQueueResult.blocked('下載章節數必須大於 0');
    }
    return _queueStorageDownload(
      resolveChapters: () {
        final startIndex = book.chapterIndex.clamp(0, _allChapters.length);
        return _allChapters
            .where((chapter) => chapter.index >= startIndex)
            .take(count)
            .toList();
      },
      emptyMessage: '目前進度之後沒有可下載的章節',
      fromFirstResolved: true,
      toLastResolved: true,
    );
  }

  Future<StorageDownloadQueueResult> queueDownloadRange(
    int startIndex,
    int endIndex,
  ) async {
    return _queueStorageDownload(
      resolveChapters: () {
        if (_allChapters.isEmpty) return <BookChapter>[];
        final start = startIndex.clamp(0, _allChapters.length - 1);
        final end = endIndex.clamp(0, _allChapters.length - 1);
        if (end < start) return <BookChapter>[];
        return _allChapters
            .where((chapter) => chapter.index >= start && chapter.index <= end)
            .toList();
      },
      emptyMessage: '指定範圍沒有可下載的章節',
      fromFirstResolved: true,
      toLastResolved: true,
    );
  }

  /// [fromFirstResolved]／[toLastResolved]：任務的範圍從解析出的第一章開始
  /// ／到最後一章為止；否則從目錄第一章／到開跑時目錄的最後一章。兩端都
  /// 不固定的是整本任務（「下載全部」），進度算整本。
  Future<StorageDownloadQueueResult> _queueStorageDownload({
    required List<BookChapter> Function() resolveChapters,
    required String emptyMessage,
    bool fromFirstResolved = false,
    bool toLastResolved = false,
  }) async {
    if (sharedLink) {
      return StorageDownloadQueueResult.blocked(_sharedLinkMessage);
    }
    var joined = false;
    try {
      final blockedReason = await _prepareStorageDownloadQueue();
      if (blockedReason != null) {
        return StorageDownloadQueueResult.blocked(blockedReason);
      }

      final chapters = resolveChapters();
      if (chapters.isEmpty) {
        return StorageDownloadQueueResult.blocked(emptyMessage);
      }

      final joinsShelf = !_book.isInBookshelf;
      if (joinsShelf) {
        await _joinShelfForDownload();
        joined = true;
      }
      final outcome = await _resolvedDownloadService.addDownloadTask(
        _book,
        fromFirstResolved || toLastResolved ? chapters : _allChapters,
        from: fromFirstResolved ? chapters.first : null,
        to: toLastResolved ? chapters.last : null,
      );
      // 加入書架的書整本下載（ADR 0008，有聲書不在此列，ADR 0055）：排在
      // 使用者選的範圍之後，這個範圍先下載，整本等它這輪結束再補。
      if (joinsShelf) {
        unawaited(
          _resolvedDownloadService.keepShelfBookDownloaded(_book.bookUrl),
        );
      }
      if (outcome == DownloadRequestOutcome.dropped) {
        return StorageDownloadQueueResult.blocked(
          joinsShelf ? '已加入書架，但沒有排進下載，稍後再試一次' : '沒有排進下載，稍後再試一次',
        );
      }
      final unit = _book.bookKind == BookSourceKind.audio ? '集' : '章';
      if (outcome == DownloadRequestOutcome.afterRetry ||
          outcome == DownloadRequestOutcome.afterResume) {
        final retry = outcome == DownloadRequestOutcome.afterRetry;
        return StorageDownloadQueueResult._(
          queuedChapterCount: chapters.length,
          message: retry ? '已保留選取，請到背景下載佇列重試失敗的部分' : '已保留選取，請到背景下載佇列繼續下載',
        );
      }
      if (outcome == DownloadRequestOutcome.afterCurrentRun) {
        return StorageDownloadQueueResult.afterCurrentRun(
          chapters.length,
          joinedShelf: joinsShelf,
          unit: unit,
        );
      }
      // 排進佇列：這些章節都在佇列裡了。
      return StorageDownloadQueueResult.queued(
        chapters.length,
        joinedShelf: joinsShelf,
        unit: unit,
      );
    } catch (error, stack) {
      final message = failureMessage('加入下載佇列', error, stack);
      return StorageDownloadQueueResult.blocked(
        joined ? '已加入書架，$message' : message,
      );
    }
  }

  Future<String?> _prepareStorageDownloadQueue() async {
    if (!supportsBackgroundDownload) {
      return '這本書已經在裝置內，不需要背景下載。';
    }

    if (_currentSource == null) {
      await _loadSource();
    }
    final source = _currentSource;
    if (source == null) {
      return '目前找不到書源，請先換源後再試。';
    }
    if (!source.isReadingEnabledByRuntime) {
      return _sourceUnreadableReason ?? '目前來源無法提供正文，請先換源後再試。';
    }

    if (_allChapters.isEmpty) {
      await _loadChapters();
    }
    if (_allChapters.isEmpty) {
      return sourceIssueMessage ?? '目前沒有可下載的章節。';
    }

    // 只確定這本書在資料庫裡（下載照它排）；已經有的不拿手上這份蓋回去。
    await _bookDao.insertIfMissing(_book);
    await _saveChapterMetadataIfPossible();

    return null;
  }

  /// 要下載的書加入書架：書架以外的書只是打開詳情或閱讀器時的暫存，離開
  /// 閱讀器、開 App 時會清掉（`BookStorageService.discardUnshelvedBooks`）。
  /// 加入後照書架自動下載補齊整本（ADR 0008），由呼叫端在排好使用者選的
  /// 範圍之後觸發（[_queueStorageDownload]）。
  Future<void> _joinShelfForDownload() async {
    final current = _book;
    final joined = current.copyWith(isInBookshelf: true)
      ..fillChapterTitle(_allChapters);
    await _bookDao.saveJoinedShelf(joined);
    current
      ..isInBookshelf = true
      ..syncTime = joined.syncTime
      ..durChapterTitle = joined.durChapterTitle;
    AppEventBus().fire(AppEventBus.upBookshelf);
    notifyListeners();
  }

  void setSearchQuery(String q) {
    _searchQuery = q;
    if (_debounce?.isActive ?? false) _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _applyFilter();
    });
  }

  void clearTocSearch() {
    _searchQuery = '';
    _debounce?.cancel();
    _applyFilter();
  }

  void toggleSort() {
    _isReversed = !_isReversed;
    _applyFilter();
  }

  /// 定位目前這章：清掉搜尋、改回正序，這章所在的卷收著就展開。
  void resetTocViewForCurrentChapter() {
    _searchQuery = '';
    _isReversed = false;
    _debounce?.cancel();
    _applyFilter(revealCurrent: true);
  }

  int displayIndexForChapter(int chapterIndex) {
    return _displayChapters.indexWhere(
      (chapter) => chapter.index == chapterIndex,
    );
  }

  bool _hideUnread = false;

  void setHideUnreadChapterTitles(bool value) {
    if (_hideUnread == value) return;
    _hideUnread = value;
    _applyFilter();
  }

  /// 第 [position] 個（在 [allChapters] 裡）還沒讀到、要遮住時畫的章號；不遮
  /// 是 null。
  String? hiddenTocTitle(int position) => _volumes.hiddenTitle(
    position,
    _hideUnread ? (_book.hasStartedReading ? _shownCurrent : -1) : null,
  );

  /// 目錄第 [row] 列畫出來的章名。
  String tocTitleAt(int row) =>
      hiddenTocTitle(displayPositionAt(row)) ?? _displayChapters[row].title;

  /// 目錄的分卷；位置是在 [allChapters] 裡的第幾個。
  TocVolumes get tocVolumes => _volumes;
  TocVolumes _volumes = TocVolumes(const []);
  Set<int> _collapsedVolumes = {};

  /// [filteredChapters] 第 i 列在 [allChapters] 裡的位置。
  List<int> _displayPositions = const [];
  int displayPositionAt(int row) => _displayPositions[row];

  /// [displayPositionAt] 的反查；沒列出來的是 null。
  int? displayRowOf(int position) {
    final row = _displayPositions.indexOf(position);
    return row < 0 ? null : row;
  }

  /// 目錄的清單換了才會變的序號：過濾、排序、收放卷或換了目錄才加一，
  /// 只有閱讀進度變時不動（目錄的列不重建，只有目前這章的標記自己換）。
  int get tocRevision => _tocRevision;
  int _tocRevision = 0;

  /// 目錄列畫出時每章的章名。閱讀器和這頁共用章節物件，抓正文時會就地換上
  /// 正文頁給的章名：回來時物件一樣、章名變了，照這份比才看得出來。
  List<String> _shownTitles = const [];

  bool _titlesUnchanged() {
    if (_shownTitles.length != _allChapters.length) return false;
    for (var i = 0; i < _allChapters.length; i++) {
      if (_allChapters[i].title != _shownTitles[i]) return false;
    }
    return true;
  }

  /// [_displayChapters] 是照哪一份 [allChapters] 排的；只有位置一樣、目錄
  /// 也還是同一份時才沿用手上的清單。
  List<BookChapter>? _displaySource;
  bool _shownGroups = false;

  /// 目錄照卷收起：只在正序、沒有搜尋時，章節才照卷排在一起。
  bool get groupsVolumes =>
      _volumes.hasVolumes && _searchQuery.isEmpty && !_isReversed;

  bool isVolumeCollapsed(int position) => _collapsedVolumes.contains(position);

  /// 正在展開或收起的卷，動畫中各留前幾章（`RowMotion`）。
  final Map<int, int> _movingVolumes = {};
  final VoidCallback? _cancelVolumeMotion;

  /// 第 [position] 個分卷正在動的話，目錄裡留了它的前幾章；沒在動是 null。
  int? movingRowsOf(int position) => _movingVolumes[position];

  /// 展開或收起；[moving] 是動畫中先留前幾章，播完呼叫 [finishVolume]。
  void toggleVolume(int position, {int? moving}) {
    if (!_collapsedVolumes.remove(position)) _collapsedVolumes.add(position);
    if (moving == null) {
      _movingVolumes.remove(position);
    } else {
      _movingVolumes[position] = moving;
    }
    _applyFilter();
  }

  void finishVolume(int position) {
    if (_movingVolumes.remove(position) != null) _applyFilter();
  }

  int get _currentPosition =>
      _allChapters.indexWhere((chapter) => chapter.index == _book.chapterIndex);

  /// 上次排目錄時目前這章的位置：從閱讀器回來、換源後目前這章換了，就
  /// 展開它的卷；沒換就照使用者收起的，連目前這卷也可以收起。
  int _shownCurrent = -1;

  void _applyFilter({bool revealCurrent = false}) {
    // 換了一份目錄（載入、換源、檢查更新）且分卷的位置不同時，照目前這章
    // 重新決定收起哪些卷；位置一樣（例如只多了新章）就照使用者收起的。
    final current = _currentPosition;
    if (!identical(_volumes.chapters, _allChapters)) {
      final volumes = TocVolumes(_allChapters);
      if (!volumes.sameVolumes(_volumes)) {
        _collapsedVolumes = volumes.initiallyCollapsed(current);
      }
      _volumes = volumes;
    }
    if (revealCurrent || current != _shownCurrent) {
      _collapsedVolumes.remove(_volumes.volumeAt(current));
    }
    // 目錄換了或要捲到目前這章：還在展開、收起的卷直接到位。
    final settled =
        _movingVolumes.isNotEmpty &&
        (revealCurrent ||
            current != _shownCurrent ||
            !groupsVolumes ||
            !identical(_displaySource, _allChapters));
    if (settled) {
      _movingVolumes.clear();
      _cancelVolumeMotion?.call();
    }
    _shownCurrent = current;
    var positions = groupsVolumes
        ? _volumes.rows(_collapsedVolumes, moving: _movingVolumes)
        : _tocSearch.matches(
            _allChapters,
            _searchQuery,
            hiddenTitle: _hideUnread ? hiddenTocTitle : null,
          );
    if (_isReversed) positions = positions.reversed.toList();
    // 位置、目錄或分卷的樣子沒變就沿用手上的清單：閱讀進度之後的通知不會
    // 讓目錄的列重建（ADR 0037）。
    final groups = groupsVolumes;
    if (settled ||
        !identical(_displaySource, _allChapters) ||
        _shownGroups != groups ||
        !listEquals(positions, _displayPositions) ||
        !_titlesUnchanged()) {
      _displaySource = _allChapters;
      _shownGroups = groups;
      _displayPositions = positions;
      _displayChapters = [for (final i in positions) _allChapters[i]];
      _shownTitles = [for (final chapter in _allChapters) chapter.title];
      _tocRevision++;
    }
    notifyListeners();
  }

  Future<BookDetailOperationResult> changeSource(
    SearchBook newSource, {
    SourceToc? toc,
  }) => _runOnce(
    BookDetailAction.changeSource,
    BookDetailOperationResult.failure('正在換源，請稍候'),
    () => _changeSource(newSource, toc),
  );

  Future<BookDetailOperationResult> _changeSource(
    SearchBook newSource,
    SourceToc? toc,
  ) async {
    if (sharedLink) {
      return BookDetailOperationResult.failure(_sharedLinkMessage);
    }
    final oldBook = _book.copyWith();
    try {
      final prepared = await _sourceSwitchService.prepareSwitch(
        oldBook,
        newSource,
        targetChapterIndex: oldBook.chapterIndex,
        targetChapterTitle: oldBook.durChapterTitle,
        toc: toc,
      );
      // 還在等的目錄、快取狀態照的是舊的這本，回來就不算；寫換源要先等舊
      // 書源的下載收尾，這段時間才開始等的也照舊的這本，換好再加一次。
      _bookEpoch++;
      final committed = Completer<void>();
      _switchCommitting = committed.future;
      try {
        await _sourceSwitchService.commitSwitch(
          oldBook,
          prepared,
          bookDao: _bookDao,
          chapterDao: _chapterDao,
        );
      } catch (_) {
        // 沒換成：書還是舊的這本，剛才因為換源放下的目錄要重讀，不然頁面
        // 留著空目錄也沒有錯誤說明。
        _bookEpoch++;
        if (_allChapters.isEmpty) {
          unawaited(
            _loadChapters().catchError((Object e) {
              AppLog.e('換源沒成功後重讀目錄失敗: $e', error: e);
            }),
          );
        }
        rethrow;
      } finally {
        committed.complete();
        if (identical(_switchCommitting, committed.future)) {
          _switchCommitting = null;
        }
      }

      _bookEpoch++;
      _book = prepared.migratedBook;
      _searchCover = null;
      _currentSource = prepared.source;
      _allChapters = prepared.chapters;
      _fetchIssue = _FetchIssue.none;
      try {
        await _refreshCacheStatus(notify: false);
      } catch (e) {
        AppLog.e('換源後更新快取狀態失敗: $e', error: e);
      }
      unawaited(_storeDisplayCover());
      _applyFilter();
      AppEventBus().fire(AppEventBus.upBookshelf);
      return BookDetailOperationResult.success(
        sourceSwitchedNotice(_book.originName, prepared.targetChapter.title),
      );
    } catch (error, stackTrace) {
      if (!isSourceSwitchUnavailable(error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      return BookDetailOperationResult.failure(
        failureMessage('換源', error, stackTrace),
      );
    }
  }

  /// 加入或移出書架進行中（加入時可能要先抓目錄、移出時要刪正文與封面）時
  /// 不接受反向操作，兩者才不會交錯寫入。
  Future<BookDetailOperationResult> setInBookshelf(bool value) => _runOnce(
    BookDetailAction.updateBookshelf,
    BookDetailOperationResult.failure('正在更新書架，請稍候'),
    () => _setInBookshelf(value),
  );

  Future<BookDetailOperationResult> _setInBookshelf(bool value) async {
    if (sharedLink) {
      return BookDetailOperationResult.failure(_sharedLinkMessage);
    }
    if (isInBookshelf == value) {
      return BookDetailOperationResult.success(value ? '已在書架中' : '已移出書架');
    }

    final previous = isInBookshelf;
    _book.isInBookshelf = value;
    notifyListeners();

    if (value) {
      try {
        if (_allChapters.isEmpty) {
          await _loadChapters();
        }
        // 換源正在寫（例如抓目錄的途中換了源）：等它寫完，下面存的是換好
        // 的那本，不把已經刪掉的舊的那本寫回書架。
        if (_switchCommitting case final committing?) await committing;
        // 換好的那本可能是按下之前就照還不在書架上的書準備的：存之前照這次
        // 的要求記上。
        _book.isInBookshelf = true;
        _book.fillChapterTitle(_allChapters);
        // 書與目錄一起存：目錄存不進去時，書也不留在書架上。
        await _bookDao.transaction(() async {
          await _bookDao.saveJoinedShelf(_book);
          await _saveChapterMetadataIfPossible();
        });
      } catch (e) {
        _book.isInBookshelf = previous;
        notifyListeners();
        return BookDetailOperationResult.failure(failureMessage('加入書架', e));
      }
    } else {
      try {
        // 確認框開著時書可能換了網址，照現在的那一本移出。
        await _bookStorageService.removeFromShelf(
          () => _switchedBookUrl ?? _book.bookUrl,
        );
      } catch (e) {
        _book.isInBookshelf = previous;
        notifyListeners();
        return BookDetailOperationResult.failure(failureMessage('移出書架', e));
      }
    }

    AppEventBus().fire(AppEventBus.upBookshelf);
    notifyListeners();
    if (value && supportsBackgroundDownload) {
      // 加入書架的書整本下載（ADR 0008）。
      unawaited(
        _resolvedDownloadService.keepShelfBookDownloaded(_book.bookUrl),
      );
    }
    if (!value) return BookDetailOperationResult.success('已移出書架');
    // 照樣加進書架（同 Legado），但目錄還是空的、而且是抓目錄失敗（含要登入
    // 才抓得到）時，不能只說「已加入書架」。
    final tocMissing = _allChapters.isEmpty && _shownFetchIssue.isToc;
    return BookDetailOperationResult.success(
      tocMissing ? '已加入書架，目錄沒抓到' : '已加入書架',
    );
  }

  /// 編輯資訊打開時的那本書：網址與版本。
  ({String url, Future<BookRevision> opened})? _infoEdit;

  /// 編輯資訊的面板打開：記下現在這本書，儲存時確認還是它。
  void beginInfoEdit() {
    // 沒按儲存就關掉時沒有人等它；要寫的時候才看查到什麼、有沒有錯。
    final opened = _bookDao.revisionOf(_book.bookUrl)..ignore();
    _infoEdit = (url: _book.bookUrl, opened: opened);
  }

  Future<BookDetailOperationResult> updateBookInfo(
    String name,
    String author,
    String intro,
    String coverUrl, {
    String? kind,
    String? originName,
    String? tocUrl,
  }) async {
    if (sharedLink) {
      return BookDetailOperationResult.failure(_sharedLinkMessage);
    }
    final normalizedName = name.trim();
    if (normalizedName.isEmpty) {
      return BookDetailOperationResult.failure('書名不能為空');
    }
    // 換源會用準備時的書名換掉整本，這時存的會不見；面板裡預填的來源名稱與
    // 目錄網址也是舊書源的，換好之後不能寫到換好的那本。本地書換了檔案還是
    // 同一本，不算。
    if (isRunning(BookDetailAction.changeSource)) {
      return BookDetailOperationResult.failure('正在換源，請稍候');
    }
    final edit = _infoEdit;
    if (edit != null && !_book.isLocal && edit.url != _book.bookUrl) {
      return BookDetailOperationResult.failure('這本書已換源，請重新打開編輯資訊');
    }

    final next = Book.fromJson(Map<String, dynamic>.from(_book.toJson()));
    next.name = normalizedName;
    next.author = author.trim();
    // 同 Legado（BookInfoEditActivity）：書源的簡介不動；簡介欄改過才算讀者
    // 自己寫的，改成和書源的一樣就不算，清空就回到書源的。
    final editedIntro = intro.trim();
    if (editedIntro != _book.getShownIntro()) {
      next.customIntro = editedIntro == _book.getShownSourceIntro()
          ? null
          : editedIntro;
    }
    next.kind = kind?.trim();
    // 自訂標籤已不在編輯資訊裡；保留資料庫裡原本填過的值。
    if (originName != null && originName.trim().isNotEmpty) {
      next.originName = originName.trim();
    }
    if (tocUrl != null) {
      next.tocUrl = tocUrl.trim();
    }
    // 改過的封面記在 customCoverUrl：顯示時優先、書源更新不會蓋掉。
    final previousCover = _book.copyWith();
    final editedCover = coverUrl.trim();
    final currentCover = _book.customCoverUrl ?? _book.coverUrl ?? '';
    final changedCover = editedCover != currentCover;
    final coverEdit = changedCover ? ++_coverEdit : _coverEdit;
    try {
      final opened =
          await edit?.opened ??
          (changedCover ? await _bookDao.revisionOf(next.bookUrl) : null);
      if (changedCover) {
        next.customCoverUrl = editedCover.isEmpty ? null : editedCover;
        next.customCoverLocalPath = null;
        if (editedCover.isNotEmpty) {
          final error = await _prepareCover(next);
          if (error != null) return error;
        }
      }
      Future<bool> save() =>
          _bookDao.upsertEditedBookInfo(_book, next, opened: opened);
      final saved = changedCover
          ? await _saveCoverIfCurrent(previousCover, next, coverEdit, save)
          : await save();
      if (saved == null) {
        return BookDetailOperationResult.failure(_coverChanged);
      }
      if (!saved) {
        return const BookDetailOperationResult(
          success: false,
          message: '這本書已移出書架',
          bookRemoved: true,
        );
      }
      final previousName = _book.recordName;
      // 寫的途中換到新檔案（[_followRefile]）：位置照換好的，只換改過的資訊。
      if (_book.isLocal && _book.bookUrl != next.bookUrl) {
        next
          ..bookUrl = _book.bookUrl
          ..coverLocalPath = _book.coverLocalPath;
        if (next.customCoverUrl == _book.customCoverUrl) {
          next.customCoverLocalPath = _book.customCoverLocalPath;
        }
      }
      _book = next;
      if (_hasCustomCover) _searchCover = null;
      if (previousName != next.recordName) {
        // 閱讀統計照書名記，改名要一起搬，不然會分成兩筆。搬失敗不擋存檔：
        // 書的資訊已經存好，統計只是留在舊名字下。
        try {
          if (_readRecordDao case final dao?) {
            await ReadStatsSync.renameBook(
              dao,
              from: previousName,
              to: next.recordName,
            );
          }
        } catch (error) {
          AppLog.e('改書名時搬閱讀統計失敗: $error', error: error);
        }
      }
      if (changedCover) {
        _announceCover(changed: true);
        await BookAssetCleanup(_bookDao).replacedCover(previousCover, next);
      }
      if (!changedCover || editedCover.isEmpty) {
        unawaited(_storeDisplayCover());
      }
      AppEventBus().fire(AppEventBus.upBookshelf);
      notifyListeners();
      return BookDetailOperationResult.success('書籍資訊已儲存');
    } catch (error) {
      return BookDetailOperationResult.failure(failureMessage('儲存書籍資訊', error));
    }
  }

  /// 這本書是否參與下拉與啟動時的書架更新；明確按「檢查更新」時照查。
  Future<BookDetailOperationResult> setCanUpdate(bool value) async {
    if (sharedLink) {
      return BookDetailOperationResult.failure(_sharedLinkMessage);
    }
    try {
      await _bookDao.updateCanUpdate(_book.bookUrl, value);
      _book.canUpdate = value;
      AppEventBus().fire(AppEventBus.upBookshelf);
      notifyListeners();
      return BookDetailOperationResult.success(
        value ? '這本書恢復自動檢查更新' : '這本書不再自動檢查更新',
      );
    } catch (error) {
      return BookDetailOperationResult.failure(failureMessage('設定', error));
    }
  }

  /// [next] 換了檔案、通知還沒送到時改記現在的位置；傳回那一列的版本。兩步
  /// 在同一個交易裡，不會記到刪掉舊位置之後的版本。
  Future<BookRevision> _relocate(Book next) async {
    final at = await _bookDao.currentUrlOf(next.bookUrl);
    if (at != next.bookUrl) {
      next
        ..bookUrl = at
        ..coverLocalPath = (await _bookDao.getByUrl(at))?.coverLocalPath;
    }
    return _bookDao.revisionOf(at);
  }

  /// 第幾次換封面：存封面要等下載，先選的晚到時不蓋掉後選的。
  int _coverEdit = 0;

  static const coverUnavailable = '這張封面無法顯示，請換一張';
  static const _coverChanged = '書籍或封面已變更，請重新選擇';

  /// 換封面與編輯資訊都在寫入那一刻核對。選擇過期回傳 null，書已移出回傳
  /// false。相同網址也可能已換圖，只有本地書換檔搬家時路徑能跟著改。
  Future<bool?> _saveCoverIfCurrent(
    Book previous,
    Book next,
    int edit,
    Future<bool> Function() save,
  ) => _bookDao.transaction(() async {
    final stored = await _bookDao.getByUrl(next.bookUrl);
    if (stored == null) {
      return await _bookDao.currentUrlOf(next.bookUrl) == next.bookUrl
          ? false
          : null;
    }
    if (stored.origin != previous.origin ||
        stored.customCoverUrl != previous.customCoverUrl ||
        (previous.bookUrl == next.bookUrl &&
            stored.customCoverLocalPath != previous.customCoverLocalPath) ||
        await _bookDao.currentUrlOf(_book.bookUrl) != next.bookUrl ||
        _book.origin != next.origin ||
        edit != _coverEdit) {
      return null;
    }
    // 等的時候自動補好的預設封面要保留。
    next.coverLocalPath = stored.coverLocalPath;
    return save();
  });

  /// 先存好新圖，書庫寫入成功後才更新畫面、清掉舊圖。空白是恢復預設。
  Future<BookDetailOperationResult?> _prepareCover(
    Book next, {
    String? origin,
    Uint8List? displayed,
  }) async {
    final url = next.customCoverUrl!;
    try {
      if (origin != null) {
        await _coverStorage.storeCustomCover(next, (
          url: url,
          origin: origin,
        ), displayed: displayed);
      } else {
        await _coverStorage.ensureDisplayCoverStored(next);
      }
    } on FileSystemException catch (error, stack) {
      AppLog.e('儲存封面檔失敗（${error.runtimeType}）', stackTrace: stack);
      return BookDetailOperationResult.failure('封面存不進手機，請稍後再試');
    }
    return (next.customCoverLocalPath ?? '').isEmpty
        ? BookDetailOperationResult.failure(coverUnavailable)
        : null;
  }

  /// 換成 [url] 這張封面，空的是恢復預設。[origin] 是提供圖片的書源。
  Future<BookDetailOperationResult> updateCover(
    String url, {
    String? origin,
    Uint8List? displayed,
  }) async {
    if (sharedLink) {
      return BookDetailOperationResult.failure(_sharedLinkMessage);
    }
    final previous = _book.copyWith();
    final edit = ++_coverEdit;
    final source = url.trim();
    late Book next;
    try {
      while (true) {
        next = _book.copyWith()
          ..customCoverUrl = source
          ..customCoverLocalPath = null;
        final revision = next.isLocal
            ? await _bookDao.transaction(() => _relocate(next))
            : await _bookDao.revisionOf(next.bookUrl);
        final error = source.isEmpty
            ? null
            : await _prepareCover(next, origin: origin, displayed: displayed);
        if (edit != _coverEdit || next.origin != _book.origin) {
          return BookDetailOperationResult.failure(_coverChanged);
        }
        // 本地書換到新檔案，照新位置重存一次。
        if (next.isLocal &&
            await _bookDao.currentUrlOf(next.bookUrl) != next.bookUrl) {
          continue;
        }
        if (error != null) {
          return await _bookDao.revisionOf(next.bookUrl) == revision
              ? error
              : BookDetailOperationResult.failure(_coverChanged);
        }
        final saved = await _saveCoverIfCurrent(
          previous,
          next,
          edit,
          () => _bookDao.saveCover(next, revision: revision),
        );
        if (saved == true) break;
        if (!next.isLocal ||
            await _bookDao.currentUrlOf(next.bookUrl) == next.bookUrl) {
          return BookDetailOperationResult.failure(_coverChanged);
        }
      }
      // 只換封面：等的時候改過的其他資訊（自動檢查更新、書名）照手上的。
      if (edit != _coverEdit ||
          _book.origin != next.origin ||
          (!_book.isLocal && _book.bookUrl != next.bookUrl)) {
        return BookDetailOperationResult.failure(_coverChanged);
      }
      _book
        ..customCoverUrl = next.customCoverUrl
        ..customCoverLocalPath = next.customCoverLocalPath
        ..coverLocalPath = next.coverLocalPath;
      _searchCover = null;
      _announceCover(changed: true);
      await BookAssetCleanup(_bookDao).replacedCover(previous, next);
      if (source.isEmpty) unawaited(_storeDisplayCover());
      AppEventBus().fire(AppEventBus.upBookshelf);
      notifyListeners();
      return BookDetailOperationResult.success('封面已更新');
    } catch (error, stack) {
      AppLog.e('更新封面失敗（${error.runtimeType}）', stackTrace: stack);
      return BookDetailOperationResult.failure(
        '更新封面失敗：${userErrorReason(error)}',
      );
    }
  }

  /// 清掉已下載的正文與插圖，再排書架自動下載重抓（ADR 0008、0050）。
  Future<BookDetailOperationResult> clearStoredContent() => _runOnce(
    BookDetailAction.clearContent,
    BookDetailOperationResult.failure('正在清除，請稍候'),
    _clearContentAndRefresh,
  );

  Future<BookDetailOperationResult> _clearContentAndRefresh() async {
    if (sharedLink) {
      return BookDetailOperationResult.failure(_sharedLinkMessage);
    }
    try {
      await _bookStorageService.clearDownloads(_book.copyWith());
    } catch (e) {
      return BookDetailOperationResult.failure(failureMessage('清除', e));
    }
    await _refreshCacheStatus();
    // 有聲書的音訊由使用者自己下載（ADR 0008、0055），不會自動抓回來。
    if (_isAudio) return BookDetailOperationResult.success('已清除下載的音訊');
    if (_book.isInBookshelf) {
      unawaited(
        _resolvedDownloadService.keepShelfBookDownloaded(_book.bookUrl),
      );
    }
    return BookDetailOperationResult.success('已清除，書架會自動重新下載');
  }

  Future<void> refreshCacheStatus() => _refreshCacheStatus();

  Future<BookDetailUpdateResult> checkForUpdates() async {
    if (sharedLink || _book.isLocal) {
      return BookDetailUpdateResult(
        success: false,
        newChapterCount: 0,
        totalChapterCount: 0,
        message: sharedLink ? _sharedLinkMessage : '本地書不需要檢查線上更新',
      );
    }
    return _runOnce(
      BookDetailAction.checkUpdate,
      const BookDetailUpdateResult(
        success: false,
        newChapterCount: 0,
        totalChapterCount: 0,
        message: '正在檢查更新',
      ),
      _checkForUpdates,
    );
  }

  Future<BookDetailUpdateResult> _checkForUpdates() async {
    try {
      if (_currentSource == null) {
        await _loadSource();
      }
      final source = _currentSource;
      if (source == null || !source.isReadingEnabledByRuntime) {
        throw StateError(_sourceUnreadableReason ?? '找不到可閱讀書源');
      }

      // 和書架的檢查共用：書架正在查這本時接上同一次。寫回由共用的檢查
      // 負責，這裡從資料庫重新讀出來顯示。
      final epoch = _bookEpoch;
      final result = await _updates.check(_book.copyWith());
      // 沒有寫入：頁面照舊，原本的錯誤提示也留著。
      if (result.skipped) {
        return BookDetailUpdateResult(
          success: false,
          newChapterCount: 0,
          totalChapterCount: _allChapters.length,
          message: '書已移出或換了書源，沒有更新',
        );
      }
      final saved = await _bookDao.getByUrl(_book.bookUrl);
      // 查的途中換了源：讀到的可能是舊的那本，不拿它蓋掉換好的書。
      if (saved != null && epoch == _bookEpoch) _book = saved;
      if (result.failed) throw result.error!;
      final chapters = await _chapterDao.getByBook(_book.bookUrl);
      if (!_sameChapterList(_allChapters, chapters)) _allChapters = chapters;
      _fetchIssue = _FetchIssue.none;
      await _refreshCacheStatus(notify: false);
      _applyFilter();
      AppEventBus().fire(AppEventBus.upBookshelf);
      final newCount = result.newChapterCount;
      final total = _allChapters.length;
      return BookDetailUpdateResult(
        success: true,
        newChapterCount: newCount,
        totalChapterCount: total,
        message: newCount > 0 ? '發現 $newCount 個新章節' : '已是最新，總共 $total 章',
      );
    } catch (e) {
      return BookDetailUpdateResult(
        success: false,
        newChapterCount: 0,
        totalChapterCount: _allChapters.length,
        message: failureMessage('檢查更新', e),
      );
    }
  }

  /// 開始 [action]；它已經在進行就回 [busy]，不重複開始。
  Future<T> _runOnce<T>(
    BookDetailAction action,
    T busy,
    Future<T> Function() body,
  ) async {
    if (!_running.add(action)) return busy;
    notifyListeners();
    try {
      return await body();
    } finally {
      _running.remove(action);
      notifyListeners();
    }
  }

  /// 這本書還沒有目錄時存進手上這份；詳情開著時背景檢查更新已經換上新
  /// 目錄的話照新的，舊目錄裡被拿掉的章不加回去。
  Future<void> _saveChapterMetadataIfPossible() =>
      _chapterDao.insertChaptersIfNone(_book.bookUrl, _allChapters);

  bool get _isComic => _book.bookKind == BookSourceKind.comic;
  bool get _isAudio => _book.bookKind == BookSourceKind.audio;

  /// 有聲書已經下載好的那幾集（章節檔在）。
  Future<Set<String>> _downloadedAudioUrls() async {
    final files = await BookChapterFiles.downloaded(_book);
    return {
      for (final chapter in _allChapters)
        if (files[BookChapterFiles.baseNameFor(chapter)] case final file?)
          if (AudioChapterDownload.extensions.contains(
            p.extension(file.path).toLowerCase(),
          ))
            chapter.url,
    };
  }

  Future<void> _refreshCacheStatus({bool notify = true}) async {
    final epoch = _bookEpoch;
    final origin = _book.origin;
    // 只拿每章的大小：整本正文搬到主 isolate 再逐章編碼，幾千章的書會停住
    // 畫面。
    final bytesByUrl =
        await _chapterContentDao?.getStoredContentBytes(
          origin: origin,
          bookUrl: _book.bookUrl,
        ) ??
        const <String, int>{};
    // 查的途中書源換了網址，正文已經改記新網址（[_followMove]）：照新的重算。
    if (epoch == _bookEpoch && origin != _book.origin) {
      return _refreshCacheStatus(notify: notify);
    }
    // 只算目前目錄裡的章節（依網址）；舊目錄留下的正文不算進進度。
    final storedUrls = <String>{
      for (final chapter in _allChapters)
        if (chapterHasContent(chapter) && bytesByUrl.containsKey(chapter.url))
          chapter.url,
    };
    var contentBytes = bytesByUrl.values.fold(0, (sum, bytes) => sum + bytes);

    if (!_book.isLocal) {
      contentBytes += await BookIllustrationStorage.sizeOf(_book);
    }
    int? partialBytes;
    int? mediaChapterCount;
    if (_isComic || _isAudio) {
      final media = _isComic
          ? await downloadedComicChapterUrls(_book, _allChapters)
          : await _downloadedAudioUrls();
      mediaChapterCount = media.length;
      storedUrls.addAll(media);
      final usage = await BookChapterFiles.usageOf(_book);
      contentBytes += usage.bytes;
      partialBytes = usage.partialBytes;
    }
    // 算的途中換了源：算的是舊的那本，換源自己會再算一次。
    if (epoch != _bookEpoch) return;
    _cacheStatus = BookDetailCacheStatus(
      storedChapterCount: storedUrls.length,
      contentBytes: contentBytes,
      partialBytes: partialBytes,
      mediaChapterCount: mediaChapterCount,
      exportableChapterCount: _allChapters.where(chapterIsDownloadable).length,
      exportMissingCount: chaptersMissingContent(
        _allChapters,
        storedUrls,
      ).length,
    );
    if (notify) notifyListeners();
  }

  /// 接著搜換了代表書源，沿用同張卡手選的圖。檔案和資料庫各自核對，
  /// 保留新代表原有的自訂封面與書架選擇。來源之後被清理也不能影響副本。
  Future<void> _inheritChosenCover() async {
    final (:owner, :cover) = _pickedOnCard!;
    _pickedOnCard = null;
    final card = _searchCard!;
    if (_disposed ||
        _book.isInBookshelf ||
        _hasCustomCover ||
        _book.origin != card.origin ||
        _book.bookUrl != card.bookUrl) {
      return;
    }
    final edit = _coverEdit;
    final next = _book.copyWith();
    bool validOwner(Book? book) =>
        book != null &&
        book.origin == owner.origin &&
        book.bookUrl == owner.bookUrl &&
        (book.customCoverUrl ?? '').isNotEmpty &&
        book.customCoverLocalPath != null &&
        book.displayCover == cover &&
        [
          (name: _book.name, author: _book.author),
          // 原來那筆或這張卡的作者可能由別的書源補上，或根本沒有。
          (name: card.name, author: card.author ?? '未知'),
          (name: owner.name, author: owner.author ?? '未知'),
        ].any(
          (known) => isSameBook(
            book.name,
            book.author,
            known.name,
            known.author,
            checkAuthor: true,
          ),
        );
    try {
      final original = await _bookDao.getByUrl(owner.bookUrl);
      if (original == null || !validOwner(original)) return;
      final file = await BookAssetCleanup.ownedCustomCover(original);
      if (file == null) return;
      final revision = await _bookDao.revisionOf(next.bookUrl);
      final copied = await _coverStorage.storeCustomCover(
        next,
        cover,
        displayed: await file.readAsBytes(),
      );
      if (!copied) return;
      next.customCoverUrl = Uri.file(next.customCoverLocalPath!).toString();
      final saved = await _saveCoverIfCurrent(_book, next, edit, () async {
        final stored = await _bookDao.getByUrl(next.bookUrl);
        if (_disposed ||
            stored == null ||
            stored.isInBookshelf ||
            !_sameSelection(stored) ||
            !validOwner(await _bookDao.getByUrl(owner.bookUrl))) {
          return false;
        }
        return _bookDao.saveCover(next, revision: revision);
      });
      if (saved != true) {
        await BookAssetCleanup(_bookDao).replacedCover(next, _book);
        return;
      }
      if (edit == _coverEdit && _book.bookUrl == next.bookUrl) {
        _book
          ..customCoverUrl = next.customCoverUrl
          ..customCoverLocalPath = next.customCoverLocalPath;
      }
    } catch (error, stack) {
      // 圖片在開書期間已失效或無法存檔，仍能使用這本書自己的封面。
      AppLog.e('沿用搜尋選圖失敗（${error.runtimeType}）', stackTrace: stack);
    }
  }

  Future<void> _storeDisplayCover() async {
    if (sharedLink) return;
    try {
      final borrowed = _hasCustomCover ? null : _searchCover;
      final before = _book.copyWith();
      final next = before.copyWith();
      final edit = _coverEdit;
      final revision = await _bookDao.revisionOf(before.bookUrl);
      if (borrowed == null) {
        await _coverStorage.ensureDisplayCoverStored(next);
      } else {
        final path = await _coverStorage.storePickedCover(next, borrowed);
        if (path == null) return;
        next.coverLocalPath = path;
      }
      if (edit != _coverEdit || borrowed != _searchCover) return;
      if (before.isLocal && _book.bookUrl != before.bookUrl) {
        return await _storeDisplayCover();
      }
      // 補圖期間換過書、改了網址或選了別張，不再寫回，也不讓舊圖重新出現。
      bool unchanged(Book book) =>
          book.bookUrl == before.bookUrl &&
          book.origin == before.origin &&
          book.name == before.name &&
          book.author == before.author &&
          book.coverUrl == before.coverUrl &&
          book.customCoverUrl == before.customCoverUrl &&
          book.customCoverLocalPath == before.customCoverLocalPath &&
          book.coverLocalPath == before.coverLocalPath;
      bool stillChosen() =>
          edit == _coverEdit && borrowed == _searchCover && unchanged(_book);
      if (next.coverLocalPath == before.coverLocalPath &&
          next.customCoverLocalPath == before.customCoverLocalPath) {
        // 即使沒有新檔，也照常通知詳情頁封面已處理完，不重寫書庫。
        if (hasReadyWorld && stillChosen()) notifyListeners();
        return;
      }
      final saved = await _bookDao.writeIfCurrent(revision, () async {
        final stored = await _bookDao.getByUrl(before.bookUrl);
        if (stored == null || !unchanged(stored) || !stillChosen()) {
          return false;
        }
        await _bookDao.saveStoredCover(next);
        return true;
      });
      if (saved != true || !stillChosen()) return;
      _book
        ..coverLocalPath = next.coverLocalPath
        ..customCoverLocalPath = next.customCoverLocalPath;
      _announceCover();
      if (hasReadyWorld) notifyListeners();
      await BookAssetCleanup(_bookDao).replacedCover(before, next);
    } catch (error, stack) {
      AppLog.e('儲存顯示封面失敗（${error.runtimeType}）', stackTrace: stack);
    }
  }

  /// 詳情頁常讀到搜尋結果沒有的封面，或已把封面存到手機；告訴搜尋頁，
  /// 回去時同一本書的卡片沿用。[changed] 是讀者剛換過封面：恢復預設後沒有
  /// 封面也要說。
  void _announceCover({bool changed = false}) {
    if (sharedLink) return;
    final card = _searchCard;
    // 從詳情頁換到別的書源後的封面不屬於當初那筆搜尋結果。
    if (card != null &&
        (card.origin != _book.origin || card.bookUrl != _book.bookUrl)) {
      return;
    }
    final own = _book.displayCover;
    final cover = _searchCover ?? (url: own.url ?? '', origin: own.origin);
    if (cover.url.isEmpty && !changed) return;
    AppEventBus().fire(
      AppEventBus.bookCover,
      data: BookCoverEvent(
        searchCard: card,
        bookUrl: _book.bookUrl,
        cover: cover.url,
        origin: cover.origin,
        chosen: _hasCustomCover,
        changed: changed,
      ),
    );
  }

  /// 頁面關掉之後才做完的工作（檢查更新、換源、存封面）不再通知。
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _tocSearch.clear();
    _switchSub?.cancel();
    _moveSub?.cancel();
    _inUse.release();
    super.dispose();
  }
}
