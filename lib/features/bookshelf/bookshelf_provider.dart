import 'dart:async';

import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/shared/shelf_look.dart';

import 'provider/bookshelf_provider_base.dart';
import 'provider/bookshelf_logic_mixin.dart';
import 'provider/bookshelf_update_mixin.dart';
import 'provider/bookshelf_import_mixin.dart';

export 'provider/bookshelf_provider_base.dart'
    show BookshelfSortMode, BookshelfSortModeLabel;

export 'provider/bookshelf_logic_mixin.dart' show ShelfArrangement;

export 'package:night_reader/core/download/book_update_service.dart'
    show BookUpdateCheckResult;

class BookshelfProvider extends BookshelfProviderBase
    with BookshelfLogicMixin, BookshelfUpdateMixin, BookshelfImportMixin {
  BookshelfProvider({
    BookStorageService? bookStorageService,
    super.keepBookDownloaded,
    super.startTimer,
  }) : _bookStorageService = bookStorageService ?? BookStorageService() {
    loadUiPreferences();
    firstLoad = loadBooks();
    _bookshelfSub = AppEventBus()
        .onName(AppEventBus.upBookshelf)
        .listen((event) => _reloadSoon(event.data));
    _switchedSub = AppEventBus()
        .onName(AppEventBus.bookSwitched)
        .listen(_bookSwitched);
    SettingsSync.applied.addListener(_settingsSynced);
  }

  void _bookSwitched(AppEvent event) {
    if (event.data case final BookSwitchedEvent switched) {
      ShelfLook.bookSwitched(switched);
      final BookSwitchedEvent(fromBookUrl: from, toBookUrl: to) = switched;
      expireUndoForSwitch(from);
      if (from == to) return;
      _movedTo
        ..remove(to)
        ..[from] = to;
    }
  }

  /// 換了網址的書：舊網址 → 新網址。確認移出的視窗開著時書可能換到新檔案或
  /// 換了源，頁面手上還是舊網址，移出時照這份找到它（[_currentUrlOf]）。
  /// 舊網址又有書上了書架時拿掉那一筆，不會移到換走的那一本。
  final Map<String, String> _movedTo = {};

  String _currentUrlOf(String url) {
    var current = url;
    for (String? next = url; next != null; next = _movedTo[current]) {
      current = next;
    }
    return current;
  }

  /// 背景事件可能在等資料時才被別頁蓋住，交回結果、改讀整份前也要再看。
  bool _deferBackground() {
    if (!_covered) return false;
    _reloadWhenUncovered = true;
    return true;
  }

  void _reloadSoon([Object? changed]) {
    if (_deferBackground()) return;
    final request = _foreground;
    if (request != null && request.ticket != _fullLoads) {
      // 已有新讀取接手前景操作。其他下載合併到它交回後，避免接連的通知
      // 一直讓檢查更新或排序等不到結果。
      request.refreshAgain = true;
      return;
    }
    if (changed is String && _loadsInFlight == 0 && loadErrorMessage == null) {
      unawaited(_track(() => _reloadBook(changed)));
    } else {
      unawaited(_runLoad(notify: true, background: true));
    }
  }

  /// 單本、整份都只交回最新的結果。單本讀不到或可能移位才改讀整份。
  Future<void> _reloadBook(String url) async {
    final started = _fullLoads;
    final revision = groupRevision;
    Book? stored;
    try {
      stored = await bookDao.getByUrl(url);
    } catch (error) {
      if (started != _fullLoads) return;
      AppLog.w('書架重讀一本書失敗，改成整份重讀: $error');
    }
    if (started != _fullLoads || _deferBackground()) return;
    final at = books.indexWhere((book) => book.bookUrl == url);
    if (revision != groupRevision ||
        orderPending ||
        at < 0 ||
        at >= _positions.length ||
        stored == null ||
        !stored.isInBookshelf ||
        _positions[at] != _positionOf(stored)) {
      return _runLoad(notify: true, background: true);
    }
    _movedTo.remove(url);
    books = List.of(books)..[at] = stored;
    rememberShelf(books);
    publishBooks();
  }

  /// 讀者可能直接改到書卡拿著的書，記下上次排好時的值。整讀從最近閱讀
  /// 起排，同序號也受它影響，只有所有排序及篩選依據都沒變才能原位替換。
  List<Record> _positions = const [];

  Record _positionOf(Book book) => (
    book.bookUrl,
    book.origin,
    book.shelfRevision,
    book.bookKind,
    book.group,
    book.durChapterTime,
    sortMode,
    switch (sortMode) {
      BookshelfSortMode.custom => book.order,
      BookshelfSortMode.recentRead => null,
      BookshelfSortMode.addedTime => _addedTimeOf(book),
      BookshelfSortMode.updateTime => _updateTimeOf(book),
      BookshelfSortMode.bookName => book.name,
      BookshelfSortMode.author => (book.author, book.name),
    },
  );

  /// 同步套用了另一台的書架設定（網格或列表、排序、統一封面、列表併成一面）。
  void _settingsSynced() {
    loadUiPreferences();
    notifyListeners();
    _reloadSoon();
  }

  final BookStorageService _bookStorageService;
  StreamSubscription<AppEvent>? _bookshelfSub;
  StreamSubscription<AppEvent>? _switchedSub;

  /// 建立時的第一次讀取做完（讀不到也算）。開 App 的進場等它才開始長骨架
  /// （`LaunchEntrance.prepared`）；不等 [loaded]：之後的重讀（例如背景下載
  /// 完成）一直接著來時，[loaded] 可能一直不完成。
  late final Future<void> firstLoad;

  /// 書架被別的頁面蓋著（[setCovered]）：背景下載完成要重讀時先記著，露出
  /// 來才讀。蓋著的書架仍在元件樹裡，重讀會整頁重建、書卡移位，正好疊在
  /// 上面那頁的換頁動畫上。
  bool _covered = false;
  bool _reloadWhenUncovered = false;

  void setCovered(bool covered) {
    _covered = covered;
    if (covered || !_reloadWhenUncovered) return;
    _reloadWhenUncovered = false;
    _reloadSoon();
  }

  /// 接下來要蓋上書架的頁面會改到書（例如閱讀器改進度）：露出來時重讀一次，
  /// 和蓋著時收到的下載完成合併，不各讀一次。
  void reloadWhenUncovered() => _reloadWhenUncovered = true;

  int _loadsInFlight = 0;

  /// 整份重讀開始過幾次。
  int _fullLoads = 0;
  Completer<void>? _allLoaded;

  @override
  Future<void> get loaded => _loadsInFlight == 0
      ? Future<void>.value()
      : (_allLoaded ??= Completer<void>()).future;

  @override
  Future<void> loadBooks() => _runLoad(notify: true);

  @override
  Future<void> loadBooksQuietly() => _runLoad(notify: false);

  /// 前景等的是最新的一份清單或錯誤，不等已被取代的查詢或後續下載。
  /// 排序時連同通知的責任一起交給接手的讀取，仍由排序的一方一次通知。
  _ShelfRequest? _foreground;

  Future<void> _runLoad({required bool notify, bool background = false}) {
    final ticket = ++_fullLoads;
    if (!background) _foreground ??= _ShelfRequest(ticket);
    final request = _foreground;
    if (request == null) {
      return _track(() => _load(ticket, notify: true, background: true));
    }
    if (!notify) request.quiet = true;
    unawaited(
      _track(() async {
        try {
          await _load(ticket, notify: !request.quiet, background: false);
        } finally {
          if (ticket == _fullLoads) {
            _foreground = null;
            request.ready.complete();
            if (request.refreshAgain) _reloadSoon();
          }
        }
      }),
    );
    return request.ready.future;
  }

  /// [load] 做完之前都算還在讀（[loaded]）。
  Future<void> _track(Future<void> Function() load) async {
    _loadsInFlight++;
    try {
      await load();
    } finally {
      _loadsInFlight--;
      if (_loadsInFlight == 0) {
        _allLoaded?.complete();
        _allLoaded = null;
      }
    }
  }

  Future<void> _load(
    int ticket, {
    required bool notify,
    required bool background,
  }) async {
    bool discard() {
      if (ticket != _fullLoads) return true;
      if (!background || !_deferBackground()) return false;
      isLoading = false;
      return true;
    }

    // 書架上已經有書時，載入中不換回骨架，開始時通知只會讓整頁白白重建
    // 一次。保留讀取失敗的狀態到成功交回，避免補讀先清掉前景操作的錯誤。
    final hadError = loadErrorMessage != null;
    final showsLoading = books.isEmpty;
    isLoading = true;
    if (notify && showsLoading) notifyListeners();
    // 讀回來的書和原本同樣幾本、同樣順序、同樣類別時，書架本身沒變：不通知整頁，
    // 只有畫面上看得到的內容變了的那幾張書卡各自更新（[bookListenable]，
    // ADR 0029）。書架檢查、下載完成都會重讀，多半只改了其中幾本。
    var listChanged = true;
    try {
      // 書與分組一起交回。途中若有更新的一次重讀，連錯誤、骨架與通知都交給它。
      List<Book> shelf;
      List<BookGroup> nextGroups;
      int revision;
      do {
        revision = groupRevision;
        shelf = await bookDao.getInBookshelf();
        if (discard()) return;
        // 兩份都讀完前若有分組存好，一起補讀，保留同時改到的其他書。
        nextGroups = groupDao == null
            ? const <BookGroup>[]
            : await readGroups();
        if (discard()) return;
      } while (revision != groupRevision);
      final previous = books;
      final previousGroups = groups;
      applyUnsavedOrder(shelf);
      applyRequestedSort();
      books = sortedBooks(shelf);
      applyGroupOrder(nextGroups);
      groups = nextGroups;
      _positions = books.map(_positionOf).toList(growable: false);
      for (final book in books) {
        _movedTo.remove(book.bookUrl);
      }
      // 分組被另一台還原、或匯入 Legado 備份後不見了：篩選回到全部。
      if (groupFilterId != null &&
          !groups.any((group) => group.groupId == groupFilterId)) {
        groupFilterId = null;
      }
      rememberShelf(books);
      loadErrorMessage = null;
      final undoExpired = invalidateStaleUndo(books);
      listChanged =
          undoExpired ||
          hadError ||
          showsLoading ||
          !_sameOrder(previous, books) ||
          !BookshelfLogicMixin.sameGroups(previousGroups, groups);
    } catch (error, stackTrace) {
      if (discard()) return;
      AppLog.e('載入書架失敗: $error', error: error, stackTrace: stackTrace);
      loadErrorMessage = '書架載入失敗，請重試';
    }
    isLoading = false;
    publishBooks();
    if (notify && listChanged) notifyListeners();
  }

  /// 同樣幾本、同樣順序、每本還是同一類：類別決定篩選畫哪幾本與哪幾類能選
  /// （[shownBooks]、[canFilterKinds]），書源改了類型時書跟著換（ADR 0053），
  /// 只更新書卡會留在原本那一類的清單裡。分組也一起比：只改了書的分組時，
  /// 分組篩選到的書會變（ADR 0092）。
  static bool _sameOrder(List<Book> a, List<Book> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].origin != b[i].origin ||
          a[i].shelfRevision != b[i].shelfRevision ||
          a[i].bookUrl != b[i].bookUrl) {
        return false;
      }
      if (a[i].bookKind != b[i].bookKind) return false;
      if (a[i].group != b[i].group) return false;
    }
    return true;
  }

  @override
  List<Book> sortedBooks(List<Book> shelf, {BookshelfSortMode? mode}) {
    int compare(Book a, Book b) => switch (mode ?? sortMode) {
      BookshelfSortMode.custom => a.order.compareTo(b.order),
      BookshelfSortMode.recentRead => b.durChapterTime.compareTo(
        a.durChapterTime,
      ),
      BookshelfSortMode.addedTime => _addedTimeOf(b).compareTo(_addedTimeOf(a)),
      BookshelfSortMode.updateTime => _updateTimeOf(
        b,
      ).compareTo(_updateTimeOf(a)),
      BookshelfSortMode.bookName => a.name.compareTo(b.name),
      BookshelfSortMode.author => switch (a.author.compareTo(b.author)) {
        0 => a.name.compareTo(b.name),
        final author => author,
      },
    };
    return List.of(shelf)..sort(compare);
  }

  int _addedTimeOf(Book book) {
    if (book.syncTime > 0) return book.syncTime;
    if (book.durChapterTime > 0) return book.durChapterTime;
    return book.latestChapterTime;
  }

  int _updateTimeOf(Book book) {
    if (book.latestChapterTime > 0) return book.latestChapterTime;
    return book.lastCheckTime;
  }

  Future<void> deleteBook(String url) => deleteBooks({url});

  /// 刪除多本書（正文、目錄、封面、下載任務一起清掉），最後只重新載入一次
  /// 書架；中途失敗時已刪掉的照樣反映在書架上，再把錯誤往外丟。[urls] 是
  /// 確認時的網址，之後換了網址的照新的刪。
  Future<void> deleteBooks(Set<String> urls) async {
    try {
      for (final url in urls) {
        await _bookStorageService.removeFromShelf(() => _currentUrlOf(url));
      }
    } finally {
      await loadBooks();
    }
  }

  @override
  void dispose() {
    _bookshelfSub?.cancel();
    _switchedSub?.cancel();
    SettingsSync.applied.removeListener(_settingsSynced);
    super.dispose();
  }
}

class _ShelfRequest {
  _ShelfRequest(this.ticket);

  final int ticket;
  final ready = Completer<void>();
  bool quiet = false;
  bool refreshAgain = false;
}
