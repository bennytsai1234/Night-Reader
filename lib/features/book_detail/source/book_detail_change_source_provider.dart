import 'dart:async';

import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/utils/string_utils.dart';
import 'package:pool/pool.dart';
import 'package:night_reader/core/constant/source_wait.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/search/search_run.dart'
    show SearchRun, searchProgressText;

class BookDetailChangeSourceProvider extends ChangeNotifier {
  /// [entrance] 是面板的滑入動畫；播完才讀書源、開始搜尋（ADR 0018）。沒有
  /// 面板時不給。
  BookDetailChangeSourceProvider(
    this.book, {
    this._entrance,
    BookSourceService? service,
    BookSourceDao? sourceDao,
    SearchBookDao? searchBookDao,
    this._bookDao,
    this._sourceSearchTimeout = const Duration(seconds: sourceWaitSeconds),
    bool autoStart = true,
  }) : service = service ?? BookSourceService(),
       _sourceDao = sourceDao ?? getIt<BookSourceDao>(),
       searchBookDao = searchBookDao ?? getIt<SearchBookDao>() {
    if (autoStart) {
      // 一建立就算搜尋中：startSearch 要先等資料庫查詢才會標記，這段空檔
      // 不能讓面板閃出沒有來源的樣子。
      isSearching = true;
      final sources = _readSources();
      unawaited(loadGroups(sources));
      unawaited(startSearch(sources));
    }
  }

  final Future<void>? _entrance;

  /// 啟用的書源，等面板滑入播完才讀。
  Future<List<BookSource>> _readSources() async {
    if (_entrance != null) await _entrance;
    return _disposed ? const [] : await _sourceDao.getEnabled();
  }

  static const int _maxConcurrentSearches = 6;

  /// 同時抓幾本的目錄：一本要詳情加目錄（分頁的再並發好幾頁）。
  static const int _maxConcurrentTocs = 3;

  final Book book;
  final BookSourceService service;
  final BookSourceDao _sourceDao;
  final SearchBookDao searchBookDao;
  final BookDao? _bookDao;
  final Duration _sourceSearchTimeout;

  /// 書架上的書的網址，每輪搜尋重讀。
  Set<String> _shelfUrls = const {};

  List<SearchBook> allResults = <SearchBook>[];
  List<SearchBook> filteredResults = <SearchBook>[];

  /// 已啟用書源的分組與各分組的書源數。
  List<String> groups = <String>[];
  Map<String, int> groupCounts = <String, int>{};
  int enabledSourceCount = 0;

  /// 只搜這個分組；null 是不限分組（篩選列的「全部」）。使用者的分組也可能
  /// 叫「全部」，不限分組不能用字串表示。
  String? selectedGroup;
  bool isSearching = false;
  String get status => statusText.value;
  set status(String value) => statusText.value = value;

  /// [status] 單獨聽：幾百個書源多半沒有這本書，每搜完一個只有這行字變，
  /// 不為它重建整個面板。
  final ValueNotifier<String> statusText = ValueNotifier('正在初始化...');

  /// 上次通知之後 [allResults] 變過。
  bool _resultsChanged = false;

  /// 預設不校驗作者（同 Legado `AppConfig.changeSourceCheckAuthor` 預設關）；
  /// 打開後搜到的作者「含」這本書的作者就列。
  bool checkAuthor = false;

  String _filterQuery = '';
  int _activeSearchId = 0;
  bool _disposed = false;
  final Set<CancelToken> _activeSearchTokens = <CancelToken>{};

  /// [enabled] 是剛讀好的書源；沒給就讀一次。
  Future<void> loadGroups([Future<List<BookSource>>? enabled]) async {
    final sources = await (enabled ?? _readSources());
    if (_disposed) return;

    final counts = <String, int>{};
    for (final source in sources) {
      for (final group in splitSourceGroups(
        source.bookSourceGroup ?? '',
      ).toSet()) {
        counts[group] = (counts[group] ?? 0) + 1;
      }
    }

    groupCounts = counts;
    enabledSourceCount = sources.length;
    groups = counts.keys.toList()..sort();
    if (!counts.containsKey(selectedGroup)) selectedGroup = null;
    _notifySafely();
  }

  void applyFilter(String key) {
    _filterQuery = key.trim().toLowerCase();
    _rebuildFilteredResults();
    _notifySafely();
  }

  /// 按過「重新搜尋」：搜尋頁當時留下的那一頁是舊的，目錄只照之後搜到的。
  bool _refreshed = false;

  /// 面板右上角的「重新搜尋」：網站可能更新過，這次面板抓過的目錄也丟掉
  /// 重抓（同 Legado 換源的重新搜尋），清單先清空、抓到目錄的再列。
  Future<void> refreshSearch() {
    _tocs.clear();
    _keptChapters = 0;
    _refreshed = true;
    // 按下當下就清空：上一輪的列不再能點，也不閃出沒有來源的樣子。
    allResults = [];
    _rebuildFilteredResults();
    isSearching = true;
    _notifySafely();
    return startSearch();
  }

  /// 照目前的分組與校驗作者搜一輪；這次面板抓過目錄的書直接列，不重抓。
  /// [enabled] 同 [loadGroups]。
  Future<void> startSearch([Future<List<BookSource>>? enabled]) async {
    _cancelActiveSearch();
    final searchId = ++_activeSearchId;
    try {
      await _search(searchId, enabled ?? _readSources());
    } catch (e) {
      // 任何一步出錯（含讀書源、讀搜尋快取）：收掉搜尋中，寫出原因。
      if (!_isSearchActive(searchId)) return;
      isSearching = false;
      status = failureMessage('搜尋', e);
      _notifySafely();
    }
  }

  Future<void> _search(int searchId, Future<List<BookSource>> enabled) async {
    final enabledSources = _searchable(await enabled);
    if (!_isSearchActive(searchId)) return;
    final shelf = await _readShelf();
    if (!_isSearchActive(searchId)) return;
    _shelfUrls = shelf;

    // 搜尋把繁簡兩種寫法的同一本書併成一張卡，這本書可能是任一種寫法：
    // 兩種書名都要搜，比對時繁簡視為相同。字典還在背景載入時先等它，載入
    // 失敗就只用原文。
    if (!ChineseUtils.isInitialized) {
      try {
        await ChineseUtils.initialize();
      } catch (error) {
        AppLog.w('繁簡字典載入失敗，這次換源只用原文書名: $error');
      }
      if (!_isSearchActive(searchId)) return;
    }
    final names = searchKeyVariants(book.name);

    // 剛搜到的在搜尋頁手上，搜尋快取可能還沒寫好或寫不進去。
    final cached = SearchRun.candidates(
      names,
      await searchBookDao.getByNames(names),
    );
    if (!_isSearchActive(searchId)) return;

    final sourcesByUrl = {
      for (final source in enabledSources) source.bookSourceUrl: source,
    };
    _sourceRespondTimes = {
      for (final source in enabledSources)
        source.bookSourceUrl: source.respondTime,
    };
    final cachedResults = [
      for (final result in [...cached.current, ...cached.saved])
        if (sourcesByUrl.containsKey(result.origin) &&
            _isSameBook(
              result.name,
              result.author,
              checkAuthor: checkAuthor && book.author.trim().isNotEmpty,
            ))
          result,
    ];
    // 目錄抓到了才列（換源要抓目錄，抓不到的換不過去）：這次面板裡已經抓
    // 過的先列，其他的抓到再補。
    _loadingTocs.clear();
    allResults = _sortResults([
      for (final result in cachedResults)
        if (_tocs.containsKey(sourceCandidateKey(result))) result,
    ]);
    _rebuildFilteredResults();

    isSearching = true;
    status = enabledSources.isEmpty
        ? '目前範圍沒有可用書源'
        : _searchingText(0, enabledSources.length);
    _notifySafely();

    if (enabledSources.isEmpty) {
      isSearching = false;
      _notifySafely();
      return;
    }

    var failedSources = 0;
    var completedSources = 0;
    final searchPool = Pool(_maxConcurrentSearches);
    // 抓目錄另外排：搜完就讓出搜尋的位置，抓目錄（一本要詳情加目錄好幾個
    // 請求）不擋住還沒搜的書源，也不會一次對很多個網站抓目錄。
    final tocPool = Pool(_maxConcurrentTocs);
    // 搜完的書源：之後才抓到目錄的快取結果不再加回去，照這次搜到的。
    final searched = <String>{};
    try {
      final cachedTasks = [
        for (final result in cachedResults)
          if (!_tocs.containsKey(sourceCandidateKey(result)) &&
              !(_refreshed && _pageOf(result) != null))
            () async {
              final source = sourcesByUrl[result.origin]!;
              if (!await _loadToc(result, source, searchId, tocPool)) return;
              if (!_isSearchActive(searchId) ||
                  searched.contains(result.origin)) {
                return;
              }
              _addResults([result]);
              _notifySafely();
            }(),
      ];
      Future<List<SearchBook>> searchSource(BookSource source) async {
        final shouldCheckAuthor = checkAuthor && book.author.trim().isNotEmpty;
        final stopwatch = Stopwatch()..start();
        final results = await _searchNames(
          source,
          names,
          changeSourceFilter(
            book.name,
            book.author,
            checkAuthor: shouldCheckAuthor,
          ),
        );
        final elapsed = stopwatch.elapsedMilliseconds;
        return [
          for (final result in results)
            if (_listable(result)) result..respondTime = elapsed,
        ];
      }

      Future<void> listSource(
        BookSource source,
        Future<List<SearchBook>> searching,
      ) async {
        try {
          final matching = await searching;
          if (!_isSearchActive(searchId)) return;
          final loaded = await Future.wait([
            for (final result in matching)
              _loadToc(result, source, searchId, tocPool),
          ]);
          if (!_isSearchActive(searchId)) return;
          searched.add(source.bookSourceUrl);
          // 找到了這本書、詳情或目錄卻都抓不到，也是這個書源失敗，不是沒有。
          if (matching.isNotEmpty && !loaded.contains(true)) failedSources++;
          _replaceSourceResults(source.bookSourceUrl, [
            for (final (i, result) in matching.indexed)
              if (loaded[i]) result,
          ]);
        } catch (_) {
          if (_isSearchActive(searchId)) {
            searched.add(source.bookSourceUrl);
            failedSources++;
            _replaceSourceResults(source.bookSourceUrl, const <SearchBook>[]);
          }
        } finally {
          if (_isSearchActive(searchId)) {
            completedSources++;
            _updateSearchingStatus(completedSources, enabledSources.length);
          }
        }
      }

      // 輪到了才排下一個：啟用的書源有好幾百個，一次全排進去會佔住一格。
      final listing = <Future<void>>[];
      await searchPool.forEach(enabledSources, (source) async {
        if (!_isSearchActive(searchId)) return;
        final searching = searchSource(source);
        listing.add(listSource(source, searching));
        await searching.then<void>((_) {}, onError: (_) {});
      }).drain<void>();
      await Future.wait([...cachedTasks, ...listing]);
      if (!_isSearchActive(searchId)) return;

      isSearching = false;
      if (allResults.isEmpty) {
        status = failedSources == enabledSources.length
            ? '搜尋完成，但所有書源都失敗'
            : failedSources > 0
            ? '未找到備用書源 ($failedSources 個書源失敗)'
            : '未找到備用書源';
      } else if (failedSources > 0) {
        status = '搜尋完成 ($failedSources 個書源失敗)';
      } else {
        status = '搜尋完成 (已自動優選)';
      }
      _notifySafely();
    } finally {
      await searchPool.close();
      await tocPool.close();
    }
  }

  /// 每種書名各搜一次、各自計時，合起來；全部失敗或逾時才算這個書源失敗，
  /// 一種寫法卡住不會丟掉另一種已經找到的結果。
  Future<List<SearchBook>> _searchNames(
    BookSource source,
    List<String> names,
    bool Function(String name, String author) filter,
  ) async {
    (Object, StackTrace)? firstError;
    Future<List<SearchBook>?> searchName(String name) async {
      final cancelToken = CancelToken();
      _activeSearchTokens.add(cancelToken);
      try {
        final choices = HiddenBooks.current;
        // 解析時只能用書名、作者提前停止。讀者有隱藏選擇時，要等拿到
        // 書籍網址與書單身分，才能挑出這一頁第一筆可見的結果。
        final scan = choices.hasChoices;
        final rows = await service
            .searchBooks(
              source,
              name,
              filter: filter,
              shouldBreak: scan ? null : stopAtFirstSearchResult,
              cancelToken: cancelToken,
            )
            .timeout(
              _sourceSearchTimeout,
              onTimeout: () {
                cancelToken.cancel('換源搜尋逾時');
                throw TimeoutException('換源搜尋逾時');
              },
            );
        // 提前結束取的是解析時第一筆，並非書單倒序後的第一筆。
        final ordered = switch (rows.firstOrNull) {
          BookListEntry(reversedList: true) when scan => rows.reversed,
          _ => rows,
        };
        final visible = ordered.where(
          (row) => !choices.hides(row, query: book.name),
        );
        return (scan ? visible.take(1) : visible).toList();
      } catch (error, stackTrace) {
        firstError ??= (error, stackTrace);
        return null;
      } finally {
        _activeSearchTokens.remove(cancelToken);
      }
    }

    final found = await Future.wait([
      for (final name in names) searchName(name),
    ]);
    final succeeded = found.nonNulls;
    if (succeeded.isEmpty) {
      final (error, stackTrace) = firstError!;
      Error.throwWithStackTrace(error, stackTrace);
    }
    return [for (final books in succeeded) ...books];
  }

  bool _isSameBook(String name, String? author, {required bool checkAuthor}) =>
      isChangeSourceMatch(
        name,
        author,
        book.name,
        book.author,
        checkAuthor: checkAuthor,
      );

  Future<BookSource?> findSourceByUrl(String url) => _sourceDao.getByUrl(url);

  void toggleCheckAuthor() {
    checkAuthor = !checkAuthor;
    unawaited(startSearch());
  }

  /// 不列字數和這本書差太多的結果（[_wordCountClose]）；只是篩掉，
  /// 不重新搜尋。
  bool excludeFarWordCount = false;

  void toggleExcludeFarWordCount() {
    excludeFarWordCount = !excludeFarWordCount;
    _rebuildFilteredResults();
    _notifySafely();
  }

  void updateSelectedGroup(String? group) {
    if (selectedGroup == group) return;
    selectedGroup = group;
    unawaited(startSearch());
  }

  @override
  void dispose() {
    _disposed = true;
    _activeSearchId++;
    _cancelActiveSearch();
    statusText.dispose();
    super.dispose();
  }

  bool _isSearchActive(int searchId) =>
      !_disposed && searchId == _activeSearchId;

  /// [enabled] 裡這一輪要搜的：找得到這類書、不是現在的書源、在選的分組裡。
  List<BookSource> _searchable(List<BookSource> enabled) {
    final group = selectedGroup;
    return [
      for (final source in enabled)
        if (source.isSearchableFor(book.bookKind, includeAggregates: true) &&
            source.bookSourceUrl != book.origin &&
            (group == null ||
                splitSourceGroups(source.bookSourceGroup ?? '')
                    .contains(group)))
          source,
    ];
  }

  /// [result] 這個書源的同一本書（照詳情抓完後的網址）已經在書架上：換源
  /// 換不過去（兩本各有自己的進度，[SourceSwitchService.commitSwitch] 擋
  /// 下），清單上標出來。書架照最近一輪還有效的搜尋讀的。
  bool isOnShelf(SearchBook result) {
    final url = _tocs[sourceCandidateKey(result)]?.bookUrl ?? result.bookUrl;
    return url != book.bookUrl && _shelfUrls.contains(url);
  }

  /// 書架上的書的網址；讀不到是空的：只是不標，選了照樣由換源說明原因。
  Future<Set<String>> _readShelf() async {
    try {
      final shelf = await (_bookDao ?? getIt<BookDao>()).getBookshelfKeys();
      return {for (final book in shelf) book.bookUrl};
    } catch (error) {
      AppLog.w('換源清單讀書架失敗，不標已在書架上的書源: $error');
      return const {};
    }
  }

  /// 搜到的 [result] 能不能列：不是現在的書源、書名是同一本。
  bool _listable(SearchBook result) =>
      result.origin != book.origin &&
      _isSameBook(result.name, result.author, checkAuthor: false);

  void _replaceSourceResults(String sourceUrl, List<SearchBook> results) {
    if (results.isEmpty &&
        !allResults.any((result) => result.origin == sourceUrl)) {
      return;
    }
    allResults = [
      for (final result in allResults)
        if (result.origin != sourceUrl) result,
    ];
    _addResults(results);
  }

  void _addResults(List<SearchBook> results) {
    final merged = <SourceCandidateKey, SearchBook>{
      for (final result in allResults) sourceCandidateKey(result): result,
      for (final result in results) sourceCandidateKey(result): result,
    };
    allResults = _sortResults(merged.values.toList());
    _resultsChanged = true;
    _rebuildFilteredResults();
  }

  /// 抓到目錄的結果：章數、詳情抓完後這本書的網址（詳情規則可能改寫，換源
  /// 寫的是這個網址），與留給換源用的詳情、目錄（[SourceToc]）。
  /// 留著的目錄總共超過 [_maxKeptChapters] 章時只記章數（同 Legado
  /// 換源的上限），選它換源時再抓一次。換分組、切換校驗作者時沿用，按
  /// 「重新搜尋」時清掉（[refreshSearch]）。
  final Map<SourceCandidateKey, ({int count, String bookUrl, SourceToc? toc})>
  _tocs = {};
  int _keptChapters = 0;
  static const int _maxKeptChapters = 30000;

  /// 這次搜尋正在抓或抓過的目錄：同一本（快取與這次搜到的）只抓一次，
  /// 抓不到且沒有新頁面可用時不重抓；按「重新搜尋」、換分組、切換校驗作者時清掉。
  final _loadingTocs =
      <SourceCandidateKey, ({Future<bool> ready, String? page})>{};

  /// 搜尋回覆附上的那一頁，目錄可以直接從裡面讀；只有網址時是 null。
  static String? _pageOf(SearchBook result) => [
    result.infoHtml,
    result.tocHtml,
  ].where((page) => page != null && page.isNotEmpty).firstOrNull;

  /// [result] 的目錄有幾章；還沒抓到是 null。
  int? chapterCountOf(SearchBook result) =>
      _tocs[sourceCandidateKey(result)]?.count;

  /// [result] 抓好的詳情與目錄，換源時交給 [SourceSwitchService.prepareSwitch]。
  SourceToc? tocOf(SearchBook result) => _tocs[sourceCandidateKey(result)]?.toc;

  /// 抓 [result] 的詳情與目錄（[pool] 排隊）；抓到了傳回 true。要整份
  /// 目錄：哪一頁抓不到就算這本抓不到，章數才不會少算。
  Future<bool> _loadToc(
    SearchBook result,
    BookSource source,
    int searchId,
    Pool pool,
  ) {
    final key = sourceCandidateKey(result);
    if (_tocs.containsKey(key)) return Future.value(true);
    final page = _pageOf(result);
    final earlier = _loadingTocs[key];
    if (earlier != null && (page == null || page == earlier.page)) {
      return earlier.ready;
    }

    Future<bool> load() async {
      // 先試了只有網址或較舊的那一頁，後到的搜尋回覆附上不同的頁面。前一次
      // 失敗才用新的那頁再解析，已有目錄或同一頁不重抓。
      if (earlier != null && await earlier.ready) return true;
      return pool.withResource(() async {
        if (!_isSearchActive(searchId)) return false;
        final cancelToken = CancelToken();
        _activeSearchTokens.add(cancelToken);
        try {
          final toc =
              await loadSourceToc(
                service,
                source,
                result,
                requireComplete: true,
                cancelToken: cancelToken,
              ).timeout(
                _sourceSearchTimeout * 2,
                onTimeout: () {
                  cancelToken.cancel('換源抓目錄逾時');
                  throw TimeoutException('換源抓目錄逾時');
                },
              );
          if (!_isSearchActive(searchId)) return false;
          final count = toc.chapters.length;
          final keep = _keptChapters + count <= _maxKeptChapters;
          if (keep) _keptChapters += count;
          _tocs[key] = (
            count: count,
            bookUrl: toc.book.bookUrl,
            toc: keep ? toc : null,
          );
          return true;
        } catch (_) {
          return false;
        } finally {
          _activeSearchTokens.remove(cancelToken);
        }
      });
    }

    final ready = load();
    _loadingTocs[key] = (ready: ready, page: page);
    return ready;
  }

  /// 進度寫法同搜尋頁（[searchProgressText]）；這裡不列還在等哪幾個。
  static String _searchingText(int completed, int total) =>
      searchProgressText(completed: completed, total: total, waiting: const []);

  void _updateSearchingStatus(int completedSources, int totalSources) {
    status = _searchingText(completedSources, totalSources);
    if (_resultsChanged) _notifySafely();
  }

  void _cancelActiveSearch() {
    for (final token in _activeSearchTokens.toList()) {
      if (!token.isCancelled) {
        token.cancel('換源搜尋已取消');
      }
    }
    _activeSearchTokens.clear();
  }

  void _rebuildFilteredResults() {
    final candidates = excludeFarWordCount
        ? allResults.where(_wordCountClose)
        : allResults;
    if (_filterQuery.isEmpty) {
      filteredResults = List<SearchBook>.from(candidates);
      return;
    }

    filteredResults = candidates.where((result) {
      return <String>[
        result.originName ?? '',
        result.latestChapterTitle ?? '',
        result.author ?? '',
        result.wordCount ?? '',
        result.kind ?? '',
      ].any((field) => field.toLowerCase().contains(_filterQuery));
    }).toList();
  }

  /// 搜尋回得快的書源在前。這次搜到的照這次的
  /// 回應時間；先列出來的快取結果照書源上次搜尋記下的時間，這次回來就
  /// 換成這次的。都沒量過的照書源順序排在後面。
  List<SearchBook> _sortResults(List<SearchBook> results) {
    int speed(SearchBook result) {
      if (result.respondTime > 0) return result.respondTime;
      final recorded = _sourceRespondTimes[result.origin] ?? 0;
      return recorded > 0 && recorded < _unmeasuredRespondTime
          ? recorded
          : _unmeasuredRespondTime;
    }

    results.sort((a, b) {
      final speedCompare = speed(a).compareTo(speed(b));
      if (speedCompare != 0) return speedCompare;
      final orderCompare = a.originOrder.compareTo(b.originOrder);
      if (orderCompare != 0) return orderCompare;
      return a.name.compareTo(b.name);
    });
    return results;
  }

  /// 書源上記的回應時間（上次搜尋量的）；180000 是預設值，代表沒量過。
  static const int _unmeasuredRespondTime = 180000;
  Map<String, int> _sourceRespondTimes = const <String, int>{};

  /// 字數和這本書差到一半以下或兩倍以上，多半是同名的另一本書或只有
  /// 部分章節；兩邊都讀得出字數才比。
  bool _wordCountClose(SearchBook result) {
    final mine = StringUtils.wordCountValue(book.wordCount, book.kind);
    final theirs = StringUtils.wordCountValue(result.wordCount, result.kind);
    if (mine == null || theirs == null) return true;
    return theirs * 2 >= mine && theirs <= mine * 2;
  }

  void _notifySafely() {
    if (!_disposed) {
      _resultsChanged = false;
      notifyListeners();
    }
  }
}
