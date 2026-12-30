import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';

import 'hidden_books.dart';
import 'models/search_scope.dart';
import 'search_covers.dart';
import 'search_model.dart';

/// [kind] 是這次搜尋的類別，[byKind] 決定首次選書源和顯示結果時是否篩類別。
/// 接著搜一律核對原類別。[scope] 是範圍（[SearchScope] 的字串）。
typedef SearchConditions = ({
  BookSourceKind kind,
  bool byKind,
  String scope,
  bool precision,
});

/// 一個書源搜尋失敗的原因，與當時的書源名稱（書源之後被刪掉也寫得出來）。
typedef SearchFailureNote = ({String name, String message});

/// 剩下的書源不超過這個數時，進度改列出還在等哪幾個；三個名稱大致排得進
/// 一行。
const int namedWaitingLimit = 3;

/// 搜尋進度那一列的字，通知內文也用同一句（ADR 0058、0070）。
String searchProgressText({
  required int completed,
  required int total,
  required List<String> waiting,
}) {
  final remaining = total - completed;
  if (total > 0 && remaining <= namedWaitingLimit && waiting.isNotEmpty) {
    return '還在等：${waiting.join('、')}';
  }
  return total > 0 ? '正在搜尋 $completed/$total' : '正在搜尋';
}

/// 放到背景的搜尋記下每個書源搜完的樣子（[SearchRun.recorder]）。
abstract interface class SearchRecorder {
  /// 這次要搜的書源排好了。
  void sourcesChosen();

  /// [url] 這個書源搜完：搜到 [books]（零本也算），或失敗（[failure]）。
  void sourceDone(
    String url,
    List<SearchBook>? books,
    SearchFailureNote? failure,
  );
}

/// 一次搜尋走到哪一段。互斥；讀者看到的
/// 只有搜尋中（[inProgress]）與否，各段的差別是之後的回報怎麼算。
enum _Phase {
  /// 沒在搜：還沒搜過、搜完、按了結束，或暫停好了。
  idle,

  /// 讀回的暫停中或做完的搜尋，結果還沒合併成卡（[SearchRun.mergeRestored]）。
  restored,

  /// 送出了、頁面還在存搜尋紀錄：[SearchRun.start] 才開始送書源；這段時間按了
  /// 結束、暫停或開始新的一次就不送。
  saving,

  /// 照條件搜（新的一次，或暫停前還沒選好書源的接著搜）：選好的書源記下來。
  searching,

  /// 重試失敗的書源：書源總數（[SearchRun.searchedSourceCount]）照整次搜尋，
  /// 不縮成重試的數量。
  retrying,

  /// 接著搜暫停的搜尋剩下的書源：進度接著前面搜完的數。
  continuing,

  /// 結果捲到底，接著搜下一頁（[SearchRun.loadMore]）：失敗不列進重試，
  /// 書源總數照整次搜尋。
  loadingMore,

  /// 暫停放到背景的搜尋：不再送書源，等背景那件存好結果記成已暫停
  /// （[SearchRun.markPaused]）。畫面上照舊是搜尋中，背景那件寫「正在暫停…」。
  halted;

  bool get inProgress => switch (this) {
    idle || restored => false,
    saving ||
    searching ||
    retrying ||
    continuing ||
    loadingMore ||
    halted => true,
  };
}

/// 進度的訂閱與結果清單分開，書源每次送出或回來不必重建搜尋結果。
class SearchProgressUpdates extends ChangeNotifier {
  void publish() => notifyListeners();
}

/// 一次搜尋的進行與結果：搜尋頁（[SearchProvider]）訂閱它、畫它。放到背景時
/// 這一份交給背景工作，搜尋頁關了照跑，再打開時接回同一份（ADR 0070）。
///
/// 結果與狀態變了通知自己的監聽者；只有進度、等待中的書源與失敗變了時通知
/// [progressUpdates]。
class SearchRun extends ChangeNotifier implements SearchModelCallback {
  SearchRun({this._loader, ReadingFetches? readingFetches})
    : _readingFetches = readingFetches ?? ReadingFetches.instance {
    _model = _newModel();
  }

  /// 讀回的暫停中或做完的搜尋：結果還沒合併成卡，搜尋頁打開、進場播完才
  /// 合（[mergeRestored]）。
  SearchRun.restored({
    this._loader,
    ReadingFetches? readingFetches,
    required this.key,
    required SearchConditions this.conditions,
    required List<String> sourceUrls,
    required Map<String, List<SearchBook>> searched,
    required Map<String, SearchFailureNote> failed,
  }) : _readingFetches = readingFetches ?? ReadingFetches.instance,
       _sourceUrls = sourceUrls,
       _phase = _Phase.restored {
    _model = _newModel();
    _searched.addAll(searched);
    _failedNotes.addAll(failed);
    completed = searched.length + failed.length;
    total = sourceUrls.length;
    this.failed = failed.length;
    searchedSourceCount = total;
  }

  /// 照 [other] 現在的樣子（條件、結果、失敗）另開一份，給接回的背景搜尋
  /// 做完後重試失敗的書源：重試是普通的搜尋，不屬於背景那件。
  SearchRun.copyOf(SearchRun other)
    : _loader = other._loader,
      _readingFetches = other._readingFetches,
      _sourceUrls = other._sourceUrls {
    _model = _newModel();
    key = other.key;
    conditions = other.conditions;
    scopeAsked = other.scopeAsked;
    results = other.results;
    hidden = other.hidden;
    failures.addAll(other.failures);
    _searched.addAll(other._searched);
    _failedNotes.addAll(other._failedNotes);
    _opened.addAll(other._opened);
    _revised.addAll(other._revised);
    completed = other.completed;
    total = other.total;
    failed = other.failed;
    searchedSourceCount = other.searchedSourceCount;
    covers = other.covers;
  }

  final _choices = HiddenBooks.current;
  SearchModel _newModel() {
    _choices.addListener(_visibilityChanged);
    _alive.add(this);
    return SearchModel(callback: this, loader: _loader)
      ..onSourcesChosen = _rememberSources
      ..onScopeNarrowed = _narrowScope
      ..onSourceSearched = _recordSearched
      ..onSourcePage = _recordPage
      ..live = false;
  }

  Iterable<SearchBook> get _raw => _searched.values.expand((books) => books);
  List<SearchBook> hidden = const [];

  SearchBook? cardOf(SearchBook original) => _model.cardOf(original);

  void _visibilityChanged() {
    if (_disposed || isRestoring || _searched.isEmpty) return;
    final cards = _model.regroup(_raw, key, conditions!.precision);
    covers.forgetHidden(_model.hidden);
    onSearchSuccess(cards);
    // 放回來的來源也補進搜尋快取。
    if (_opened.isNotEmpty) unawaited(_storeMissing(_opened));
  }

  SearchBook originalOf(SearchBook card) => searchResultOriginal(card);

  final SearchBookLoader? _loader;
  final ReadingFetches _readingFetches;
  late final SearchModel _model;

  /// 這次搜的關鍵字；還沒搜過是空的。
  String key = '';

  /// 這次搜尋的條件；還沒搜過是 null。
  SearchConditions? conditions;

  List<SearchBook> results = const [];

  /// 這次搜尋每張卡用哪一張封面；重排、下一頁、重試與放到背景都沿用，新的
  /// 一次搜尋重新選。
  SearchCovers covers = SearchCovers();

  _Phase _phase = _Phase.idle;

  /// 搜尋中：送出了、還沒搜完、沒按結束、沒暫停好。
  bool get isSearching => _phase.inProgress;

  /// 已經送出、還沒回來的書源名稱。
  List<String> waitingSources = const [];
  int completed = 0;
  int total = 0;
  int failed = 0;
  final List<SearchFailure> failures = [];

  /// 這次搜尋的書源總數，失敗數到這麼多就是全部失敗；重試失敗書源時不會被
  /// 縮成重試的數量。
  int searchedSourceCount = 0;

  final SearchProgressUpdates _progress = SearchProgressUpdates();
  Listenable get progressUpdates => _progress;

  /// 接著搜暫停的搜尋時，前面已經搜完的書源數與失敗：進度接著數。
  int _doneBefore = 0;
  List<SearchFailure> _failuresBefore = const [];

  /// 這次要搜的書源網址，照送出順序；每個書源搜完的結果與失敗。
  List<String> get sourceUrls => _sourceUrls;
  List<String> _sourceUrls = const [];
  Map<String, List<SearchBook>> get searched => _searched;
  final Map<String, List<SearchBook>> _searched = {};
  Map<String, SearchFailureNote> get failedNotes => _failedNotes;
  final Map<String, SearchFailureNote> _failedNotes = {};

  bool _disposed = false;

  /// 讀回的結果還沒合併成卡。
  bool get isRestoring => _phase == _Phase.restored;

  /// 正在接著搜下一頁：不能放到背景（背景那件只記第 1 頁）。
  bool get isLoadingMore => _phase == _Phase.loadingMore;

  /// 放到背景之後記下每個書源的那一位。
  SearchRecorder? recorder;

  /// 各書源（網址）搜到第幾頁；上一頁搜到新書的書源（[_withMore]）捲到底時
  /// 接著搜下一頁，同 Legado `SearchModel`。
  final Map<String, int> _pages = {};
  final Set<String> _withMore = {};

  /// 各書源（網址）搜到過的書（過濾前，網址或書名加作者）：這一頁有沒有
  /// 新書照它判斷，不照合併後的卡（合併卡展開時別的書源會被填上代表書的
  /// 網址）。
  final Map<String, Set<String>> _seenBySource = {};

  /// 讀者按了結束：捲到底不再自己搜下一頁，新的一次搜尋才重來（同 Legado
  /// `isManualStopSearch`）。
  bool _stoppedByReader = false;

  /// 捲到底時還有下一頁可以搜：有書源上一頁搜到新書，沒按過結束，沒放到
  /// 背景。
  bool get hasMorePages =>
      _withMore.isNotEmpty && !_stoppedByReader && !_background;

  /// 放到背景了：不跟著頁面暫停，送每個書源前先等閱讀時的抓章。
  bool get background => _background;
  bool _background = false;
  set background(bool value) {
    _background = value;
    _model.beforeSource = value ? _readingFetches.idle : null;
    if (value) _model.resume();
  }

  /// 正在跑的這次搜尋，結束（做完、結束、暫停或取消）時完成。
  Future<void>? get running => _attempt?.future;
  Completer<void>? _attempt;

  /// 第幾次 [begin]：[start] 只開始最後一次的。
  int _ticket = 0;

  /// 送出搜尋後、引擎真正開始前（存歷史、讀書源清單）就先進入搜尋中，這段
  /// 空檔才不會閃出空狀態，也擋住重複送出。傳回給 [start] 的號碼。
  int begin(String key, SearchConditions conditions) {
    // 上一次馬上停：存歷史這段空檔裡它回來的結果與範圍不算進這一次。
    _model.cancelSearch();
    this.key = key;
    this.conditions = conditions;
    scopeAsked = null;
    results = const [];
    hidden = const [];
    failures.clear();
    _searched.clear();
    _failedNotes.clear();
    _sourceUrls = const [];
    _doneBefore = 0;
    _failuresBefore = const [];
    _pages.clear();
    _withMore.clear();
    _seenBySource.clear();
    _opened.clear();
    _revised.clear();
    _pending.clear();
    _stoppedByReader = false;
    covers = SearchCovers();
    _phase = _Phase.saving;
    completed = 0;
    total = 0;
    failed = 0;
    waitingSources = const [];
    _startAttempt();
    notifyListeners();
    return ++_ticket;
  }

  void _startAttempt() {
    final previous = _attempt;
    _attempt = Completer<void>();
    if (previous != null && !previous.isCompleted) previous.complete();
  }

  void _endAttempt() {
    final attempt = _attempt;
    if (attempt != null && !attempt.isCompleted) attempt.complete();
  }

  Future<void> _track(Future<void> work) async {
    final attempt = _attempt ??= Completer<void>();
    try {
      await work;
    } finally {
      if (!attempt.isCompleted) attempt.complete();
    }
  }

  /// 照 [begin] 的條件開始搜；[ticket] 不是最後一次 [begin] 的、或這段時間
  /// 按了結束或暫停時不開始。
  Future<void> start(int ticket) {
    if (_disposed || ticket != _ticket || _phase != _Phase.saving) {
      return Future<void>.value();
    }
    _phase = _Phase.searching;
    return _searchByConditions();
  }

  Future<void> _searchByConditions({bool resuming = false}) {
    final conditions = this.conditions!;
    return _track(
      _model.search(
        key: key,
        scope: SearchScope(conditions.scope),
        precisionSearch: conditions.precision,
        kind: resuming || conditions.byKind ? conditions.kind : null,
      ),
    );
  }

  /// 翻頁、重試與繼續都照原清單和類別，重讀最新規則，保留書源管理的順序。
  /// 即使第一次只有一類、畫面不篩聚合源的結果，一般書源仍須符合原類別。
  Future<List<BookSource>> _stillSearchable(Set<String> urls) async {
    if (urls.isEmpty) return const [];
    final kind = conditions!.kind;
    final ticket = _ticket;
    // 是不是這一類要看規則（聚合源），讀回來才篩得準。
    final sources = await getIt<BookSourceDao>().readEnabled(
      wanted: (source) => urls.contains(source.bookSourceUrl),
      stopped: () => _disposed || ticket != _ticket,
    );
    return [
      for (final source in sources)
        if (source.isSearchableFor(kind, includeAggregates: true)) source,
    ];
  }

  /// 「重試」略過已經不能搜的書源，從畫面與之後的存檔一起拿掉它們的失敗。
  Future<List<BookSource>> retryableSources() async {
    final ticket = _ticket;
    final failedUrls = {for (final f in failures) f.source.bookSourceUrl};
    final sources = await _stillSearchable(failedUrls);
    if (_disposed || ticket != _ticket || isSearching) return const [];
    final skipped = failedUrls..removeAll(sources.map((s) => s.bookSourceUrl));
    if (skipped.isNotEmpty) {
      failures.removeWhere((f) => skipped.contains(f.source.bookSourceUrl));
      skipped.forEach(_failedNotes.remove);
      failed = failures.length;
      notifyListeners();
    }
    return sources;
  }

  /// 按了重試、還在讀書源的有幾次。這段時間還不算搜尋中，捲到底的下一頁要讓
  /// 給它（[loadMore]）：下一頁先開始的話，讀好時已經在搜尋，重試就不見了。
  int _preparingRetries = 0;

  Future<void> retryFailed() async {
    if (key.isEmpty || failures.isEmpty || isSearching) return;
    final ticket = _ticket;
    final List<BookSource> sources;
    _preparingRetries++;
    try {
      sources = await retryableSources();
    } finally {
      _preparingRetries--;
    }
    // 讀書源的時候開始了新的一次或另一次重試，這次就不重試。
    if (_disposed || ticket != _ticket || isSearching || sources.isEmpty) {
      return;
    }
    failures.clear();
    _failuresBefore = const [];
    _doneBefore = 0;
    _phase = _Phase.retrying;
    _startAttempt();
    notifyListeners();
    await _track(
      _model.searchSources(
        key: key,
        sources: sources,
        precisionSearch: conditions!.precision,
        initialResults: _model.holdsResults ? null : _raw.toList(),
      ),
    );
  }

  /// 結果捲到底：上一頁搜到新書的書源接著搜下一頁，搜到的書接在結果裡。
  /// 搜尋中、正要重試、沒有下一頁（[hasMorePages]）時不做。
  ///
  /// 送出前照網址讀現在的書源（同重試與接著搜暫停的）：這段時間改過規則的
  /// 照新的，停用、刪掉或換了類別的不再送，已經搜到的書留著。只看上一頁搜
  /// 過的，新加入的書源不從第 2 頁插進來。
  Future<void> loadMore() async {
    if (_disposed || isSearching || _preparingRetries > 0) return;
    if (key.isEmpty || !hasMorePages) return;
    final ticket = _ticket;
    final sources = await _stillSearchable(_withMore);
    // 讀書源的時候開始了新的一次、重試、按了結束或放到背景：這次不搜。
    if (_disposed || ticket != _ticket || isSearching || !hasMorePages) return;
    // 讀的時候按了重試：重試先做。
    if (_preparingRetries > 0) return;
    final pages = {
      for (final source in sources)
        source.bookSourceUrl: (_pages[source.bookSourceUrl] ?? 1) + 1,
    };
    _withMore.retainAll(pages.keys);
    if (sources.isEmpty) {
      notifyListeners();
      return;
    }
    _failuresBefore = List.of(failures);
    _doneBefore = 0;
    _phase = _Phase.loadingMore;
    _startAttempt();
    notifyListeners();
    await _track(
      _model.searchSources(
        key: key,
        sources: sources,
        precisionSearch: conditions!.precision,
        initialResults: _model.holdsResults ? null : _raw.toList(),
        pages: pages,
      ),
    );
  }

  /// 一個書源這一頁搜完：記下搜到第幾頁，沒搜到新書（過濾前）的不再往
  /// 下一頁搜。
  void _recordPage(BookSource source, List<SearchBook> books) {
    final url = source.bookSourceUrl;
    final seen = _seenBySource.putIfAbsent(url, () => {});
    var foundNew = false;
    for (final book in books) {
      if (seen.add(BookListEntry.identity(book))) foundNew = true;
    }
    if (_phase == _Phase.loadingMore) {
      _pages[url] = (_pages[url] ?? 1) + 1;
    } else {
      _pages[url] = 1;
    }
    if (foundNew) {
      _withMore.add(url);
    } else {
      _withMore.remove(url);
    }
  }

  /// 暫停前已選好、還沒搜完的書源。尚未選好就暫停時，繼續時再按原條件選。
  Future<List<BookSource>?> remainingSources() async {
    if (_sourceUrls.isEmpty) return null;
    return _stillSearchable(
      _sourceUrls.toSet()
        ..removeAll(_searched.keys)
        ..removeAll(_failedNotes.keys),
    );
  }

  /// 只搜 [remaining]，保留結果、進度接著數，已經不能搜的書源算搜完。
  Future<void> continueWith(List<BookSource>? remaining) async {
    await mergeRestored();
    // 引擎真正開始前（讀字典、讀同時搜幾個）就算搜尋中，不閃出工具列。
    _phase = remaining == null ? _Phase.searching : _Phase.continuing;
    _startAttempt();
    notifyListeners();
    if (remaining == null) {
      await _searchByConditions(resuming: true);
      return;
    }
    _doneBefore = _sourceUrls.length - remaining.length;
    _failuresBefore = List.of(failures);
    await _track(
      _model.searchSources(
        key: key,
        sources: remaining,
        precisionSearch: conditions!.precision,
        initialResults: _model.holdsResults ? null : _raw.toList(),
      ),
    );
  }

  /// 讀回的結果合成搜尋頁的卡、找回失敗的書源；只做一次。
  Future<void> mergeRestored() async {
    if (_phase != _Phase.restored) return;
    _phase = _Phase.idle;
    final raw = _raw.toList();
    results = _model.regroup(raw, key, conditions!.precision);
    hidden = _model.hidden;
    final dao = getIt<BookSourceDao>();
    for (final MapEntry(key: url, value: note) in _failedNotes.entries) {
      // 書源之後被刪掉的照樣列出原因，只是不能重試。
      final source =
          await dao.getByUrl(url) ??
          BookSource(
            bookSourceUrl: url,
            bookSourceName: note.name,
            enabled: false,
          );
      failures.add(SearchFailure(source: source, message: note.message));
    }
    if (_disposed) return;
    failed = failures.length;
    notifyListeners();
  }

  /// 還沒放掉的搜尋：開著的搜尋頁與放到背景的那一件。
  static final Set<SearchRun> _alive = {};

  /// 換源與換封面先用目前搜尋中的資料，舊紀錄只補沒有找到的來源。
  /// 先核對原始書再複製，保留書單對沒有獨立連結和可疑書的判斷。
  static ({List<SearchBook> current, List<SearchBook> saved}) candidates(
    Iterable<String> names,
    List<SearchBook> saved,
  ) {
    final wanted = names.toSet();
    final seen = <SearchEntryId>{};
    final addresses = <(String, String)>{};
    final current = <SearchBook>[];
    for (final run in _alive.toList().reversed) {
      for (final book in run._raw) {
        if (!wanted.contains(book.name)) continue;
        addresses.add((book.origin, book.bookUrl));
        if (!seen.add(searchEntryId(book)) ||
            run._choices.hides(book, query: run.key)) {
          continue;
        }
        final latest = run._revised[book] ?? book;
        final copy = book is BookListEntry
            ? BookListEntry.restored(
                latest,
                missingLink: book.missingLink,
                suspicious: book.suspicious,
                site: book.site,
              )
            : SearchBook.fromJson(latest.toJson());
        // 有些網站只在送出搜尋表單時給目錄。頁面沿用在記憶體裡，
        // 不重新用網址發請求，也不寫進搜尋暫存。
        copy
          ..infoHtml = latest.infoHtml ?? book.infoHtml
          ..tocHtml = latest.tocHtml ?? book.tocHtml;
        current.add(copy);
      }
    }
    // 舊紀錄沒有「缺連結」的記號。書單網址相同時，舊紀錄不能再蓋過原始書。
    return (
      current: current,
      saved: [
        for (final book in saved)
          if (!addresses.contains((book.origin, book.bookUrl)) &&
              !HiddenBooks.current.hides(book))
            book,
      ],
    );
  }

  /// 點開過的合併卡。同名不同作者或類別的書，只有各自點開才存。
  final Set<SearchCardKey> _opened = {};

  /// 搜尋頁點開 [card]。寫失敗、被別的搜尋頁清掉的，再點一次就補上。
  void rememberOpened(SearchBook card) {
    if (_searched.isEmpty) return;
    // 兩頁點開同一張卡，詳情頁先拿到剛才點開的這一頁。
    _alive
      ..remove(this)
      ..add(this);
    final group = searchCardKey(card);
    _opened
      ..remove(group)
      ..add(group);
    unawaited(_storeMissing({group}));
  }

  /// 同一次搜尋的補存依序做。上一批還沒寫完就又點開或有書源回來，合在
  /// 下一批一起核對，才不會兩批都讀到還沒存的舊資料。
  final Set<SearchCardKey> _pending = {};
  bool _writing = false;

  Future<void> _storeMissing(Iterable<SearchCardKey> opened) async {
    _pending.addAll(opened);
    if (_writing || _pending.isEmpty) return;
    _writing = true;
    try {
      while (!_disposed && _pending.isNotEmpty) {
        final batch = Set.of(_pending);
        _pending.clear();
        await _store(batch);
      }
    } finally {
      _writing = false;
    }
  }

  /// 回應時間只用來選代表書，不存進搜尋快取。
  Map<String, dynamic> _storedFields(SearchBook book) =>
      book.toJson()..remove('respondTime');

  /// 同一筆再出現在下一頁時，合卡和隱藏仍照第一次的判斷。只替已點開的
  /// 來源保留有更新的暫存欄位，再點或補寫時才不會寫回舊資料。
  final _revised = <SearchBook, SearchBook>{};

  bool _rememberChange(SearchBook first, SearchBook next) {
    if (first.origin != next.origin || first.bookUrl != next.bookUrl) {
      return false;
    }
    final group = searchCardKey(first);
    final cards = _opened.where((card) => card.name == group.name);
    if (cards.isEmpty || searchCardKey(next) != group) return false;
    final fields = _storedFields(next);
    if (mapEquals(fields, _storedFields(_revised[first] ?? first))) {
      return false;
    }
    if (!cards.any((card) => _model.cacheSourcesFor(card).contains(first))) {
      return false;
    }
    _revised[first] = SearchBook.fromJson(fields)
      ..infoHtml = next.infoHtml
      ..tocHtml = next.tocHtml;
    return true;
  }

  // 暫存用單本網址認書。整頁的連結只留在能按照書名與作者分書的搜尋中。
  Iterable<SearchBook> _cacheBooks(SearchCardKey card) =>
      _model.cacheSourcesFor(card).map((book) => _revised[book] ?? book);

  /// 快取存不進去（空間滿）不影響搜尋與詳情。
  Future<void> _store(Set<SearchCardKey> opened) async {
    try {
      final ticket = _ticket;
      final names = {
        for (final card in opened)
          for (final book in _cacheBooks(card)) book.name,
      };
      if (names.isEmpty) return;
      final dao = getIt<SearchBookDao>();
      final stored = await dao.getByNames(names);
      if (_disposed || ticket != _ticket) return;
      // 等待時可能有來源被隱藏、補上作者或拆成別張卡，照現在的分組取。
      // 同一網址只能存一筆。較晚點開的卡就算不在這批，也不能被前一張蓋掉。
      final wanted = <String, SearchBook>{};
      for (final card in _opened) {
        if (opened.contains(card)) {
          for (final book in _cacheBooks(card)) {
            if (names.contains(book.name)) wanted[book.bookUrl] = book;
          }
        } else if (wanted.isNotEmpty) {
          for (final book in _cacheBooks(card)) {
            wanted.remove(book.bookUrl);
          }
        }
      }
      for (final old in stored) {
        final book = wanted[old.bookUrl];
        if (book != null &&
            mapEquals(_storedFields(book), _storedFields(old))) {
          wanted.remove(old.bookUrl);
        }
      }
      if (wanted.isNotEmpty) await dao.insertList(wanted.values.toList());
    } catch (error) {
      AppLog.w('SearchRun: 點開的書沒放進搜尋快取：${loggableError(error)}');
    }
  }

  /// 使用者按「結束」：已經收到的結果照常併入，再停下。
  void stop() {
    _model.stopSearch();
    if (isSearching) _stoppedByReader = true;
    _endAttemptIfSaving();
    if (isSearching) _phase = _Phase.idle;
    waitingSources = const [];
    notifyListeners();
  }

  /// 暫停放到背景的搜尋：已經收到的結果照常併入，不再送書源，正在搜的取消
  /// （繼續時重搜它們）。搜完了才按的不動。
  void halt() {
    _model.stopSearch();
    _endAttemptIfSaving();
    if (isSearching) _phase = _Phase.halted;
  }

  /// 還沒開始就結束或暫停：等著它的背景工作不必等存搜尋紀錄。
  void _endAttemptIfSaving() {
    if (_phase == _Phase.saving) _endAttempt();
  }

  /// 暫停好了：不在搜尋中，進度停在那裡。
  void markPaused() {
    if (isSearching) _phase = _Phase.idle;
    waitingSources = const [];
    notifyListeners();
  }

  /// 搜尋頁被整頁蓋住時暫停還沒送出的書源（放到背景的不暫停）。
  void pause() {
    if (!_background) _model.pause();
  }

  void resume() => _model.resume();

  /// 正在看結果的搜尋頁。一個都沒有時不必每批重排（[SearchModel.live]）。
  final Set<Object> _viewers = {};

  void addViewer(Object viewer) {
    if (_disposed || !_viewers.add(viewer)) return;
    _model.live = true;
  }

  void removeViewer(Object viewer) {
    if (_disposed || !_viewers.remove(viewer)) return;
    _model.live = _viewers.isNotEmpty;
  }

  bool get isPaused => _model.isPaused;

  /// 範圍被引擎改掉之前選的那個（[_narrowScope]）；沒改過是 null。
  String? scopeAsked;

  /// 實際搜的範圍記進條件：頁首照它（照 Legado，分組清掉了就寫清掉後的）。
  void _narrowScope(String scope) {
    final c = conditions;
    if (c == null) return;
    scopeAsked ??= c.scope;
    conditions = (
      kind: c.kind,
      byKind: c.byKind,
      scope: scope,
      precision: c.precision,
    );
    notifyListeners();
  }

  void _rememberSources(List<BookSource> sources) {
    if (_phase != _Phase.searching) return;
    _sourceUrls = [for (final source in sources) source.bookSourceUrl];
    recorder?.sourcesChosen();
  }

  void _recordSearched(BookSource source, List<SearchBook> books) {
    final url = source.bookSourceUrl;
    var changed = books;
    if (isLoadingMore) {
      final kept = _searched[url] ?? const <SearchBook>[];
      // 同頁繁簡兩種寫法都回了這本時，照合卡用的第一筆。
      final known = {
        for (final book in kept.reversed) BookListEntry.identity(book): book,
      };
      final seen = <String>{};
      final added = <SearchBook>[];
      changed = [];
      for (final book in books) {
        final id = BookListEntry.identity(book);
        if (!seen.add(id)) continue;
        final first = known[id];
        if (first == null) {
          added.add(book);
        } else if (_opened.isEmpty || !_rememberChange(first, book)) {
          continue;
        }
        changed.add(book);
      }
      if (added.isNotEmpty) _searched[url] = [...kept, ...added];
    } else {
      _searched[url] = books;
    }
    _failedNotes.remove(url);
    if (_opened.isNotEmpty && changed.isNotEmpty) {
      final names = {for (final book in changed) searchCardKey(book).name};
      unawaited(
        _storeMissing(_opened.where((card) => names.contains(card.name))),
      );
    }
    recorder?.sourceDone(url, books, null);
  }

  // ═══════════════════════════════════════════
  // SearchModelCallback
  // ═══════════════════════════════════════════

  @override
  void onSearchStart() {
    // 引擎說開始了：各段在送出時已經定好；還沒在搜的就是照條件搜。
    if (!isSearching) _phase = _Phase.searching;
    failed = _failuresBefore.length;
    completed = _doneBefore;
    total = _doneBefore;
    waitingSources = const [];
    failures
      ..clear()
      ..addAll(_failuresBefore);
    notifyListeners();
  }

  @override
  void onSearchSuccess(List<SearchBook> searchBooks) {
    results = searchBooks;
    hidden = _model.hidden;
    notifyListeners();
  }

  @override
  void onSearchFailure(SearchFailure failure) {
    // 下一頁搜不到只是不再往下搜（同 Legado 只記日誌），第 1 頁的失敗照舊。
    if (_phase == _Phase.loadingMore) {
      _withMore.remove(failure.source.bookSourceUrl);
      return;
    }
    failures.add(failure);
    final url = failure.source.bookSourceUrl;
    final note = (
      name: failure.source.bookSourceName,
      message: failure.message,
    );
    _failedNotes[url] = note;
    _searched.remove(url);
    recorder?.sourceDone(url, null, note);
    _progress.publish();
  }

  @override
  void onSearchFinish({required bool isEmpty}) {
    // 這一輪可能沒有送回點開的書。仍補回上次沒寫成、或被其他搜尋頁清掉的。
    if (_opened.isNotEmpty &&
        (_phase == _Phase.retrying ||
            _phase == _Phase.continuing ||
            isLoadingMore)) {
      unawaited(_storeMissing(_opened));
    }
    _phase = _Phase.idle;
    notifyListeners();
  }

  @override
  void onSearchProgress({
    required List<String> waitingSources,
    required int completed,
    required int total,
    required int failed,
  }) {
    this.waitingSources = waitingSources;
    this.completed = _doneBefore + completed;
    this.total = _doneBefore + total;
    this.failed = _phase == _Phase.loadingMore
        ? failures.length
        : _failuresBefore.length + failed;
    if (_phase != _Phase.retrying && _phase != _Phase.loadingMore) {
      searchedSourceCount = this.total;
    }
    _progress.publish();
  }

  @override
  void dispose() {
    _disposed = true;
    _alive.remove(this);
    _choices.removeListener(_visibilityChanged);
    _model.dispose();
    _endAttempt();
    _progress.dispose();
    super.dispose();
  }
}
