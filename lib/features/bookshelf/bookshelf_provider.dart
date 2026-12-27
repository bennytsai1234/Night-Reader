import 'dart:async';

import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/network/network_availability.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/shared/shelf_look.dart';

import 'provider/bookshelf_provider_base.dart';
import 'provider/bookshelf_logic_mixin.dart';
import 'provider/bookshelf_update_mixin.dart';
import 'provider/bookshelf_import_mixin.dart';

export 'provider/bookshelf_provider_base.dart'
    show BookshelfSortMode, BookshelfSortModeLabel;

export 'package:night_reader/core/download/book_update_service.dart'
    show BookUpdateCheckResult;

class BookshelfProvider extends BookshelfProviderBase
    with BookshelfLogicMixin, BookshelfUpdateMixin, BookshelfImportMixin {
  BookshelfProvider({
    BookStorageService? bookStorageService,
    super.keepBookDownloaded,
    super.startTimer,
    super.metadataService,
  }) : _bookStorageService = bookStorageService ?? BookStorageService() {
    loadUiPreferences();
    firstLoad = loadBooks();
    _bookshelfSub = AppEventBus()
        .onName(AppEventBus.upBookshelf)
        .listen((_) => _reloadSoon());
    _switchedSub = AppEventBus()
        .onName(AppEventBus.bookSwitched)
        .listen(_bookSwitched);
    SettingsSync.applied.addListener(_settingsSynced);
  }

  void _bookSwitched(AppEvent event) {
    if (event.data case final BookSwitchedEvent switched) {
      ShelfLook.bookSwitched(switched);
    }
  }

  void _reloadSoon() {
    if (_covered) {
      _reloadWhenUncovered = true;
      return;
    }
    unawaited(loadBooks());
  }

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
    unawaited(loadBooks());
  }

  /// 接下來要蓋上書架的頁面會改到書（例如閱讀器改進度）：露出來時重讀一次，
  /// 和蓋著時收到的下載完成合併，不各讀一次。
  void reloadWhenUncovered() => _reloadWhenUncovered = true;

  int _loadsInFlight = 0;
  Completer<void>? _allLoaded;

  @override
  Future<void> get loaded => _loadsInFlight == 0
      ? Future<void>.value()
      : (_allLoaded ??= Completer<void>()).future;

  @override
  Future<void> loadBooks() => _runLoad(notify: true);

  @override
  Future<void> loadBooksQuietly() => _runLoad(notify: false);

  Future<void> _runLoad({required bool notify}) async {
    _loadsInFlight++;
    try {
      await _load(notify: notify);
    } finally {
      _loadsInFlight--;
      if (_loadsInFlight == 0) {
        _allLoaded?.complete();
        _allLoaded = null;
      }
    }
  }

  Future<void> _load({required bool notify}) async {
    // 書架上已經有書時，載入中不換回骨架，開始時通知只會讓整頁白白重建
    // 一次（書架檢查、下載完成都會重讀）；空書架或上次失敗時才要畫骨架。
    final showsLoading = books.isEmpty || loadErrorMessage != null;
    isLoading = true;
    loadErrorMessage = null;
    if (notify && showsLoading) notifyListeners();
    // 讀回來的書和原本同樣幾本、同樣順序、同樣類別時，書架本身沒變：不通知整頁，
    // 只有畫面上看得到的內容變了的那幾張書卡各自更新（[bookListenable]，
    // ADR 0029）。書架檢查、下載完成都會重讀，多半只改了其中幾本。
    var listChanged = true;
    try {
      final previous = books;
      final previousGroups = groups;
      books = await bookDao.getInBookshelf();
      _sortBooks();
      groups = await readGroups();
      // 分組被另一台還原、或匯入 Legado 備份後不見了：篩選回到全部。
      if (groupFilterId != null &&
          !groups.any((group) => group.groupId == groupFilterId)) {
        groupFilterId = null;
      }
      rememberShelf(books);
      listChanged =
          showsLoading ||
          !_sameOrder(previous, books) ||
          !BookshelfLogicMixin.sameGroups(previousGroups, groups);
    } catch (error, stackTrace) {
      AppLog.e('載入書架失敗: $error', error: error, stackTrace: stackTrace);
      loadErrorMessage = '書架載入失敗，請重試';
    } finally {
      isLoading = false;
      publishBooks();
      if (notify && listChanged) notifyListeners();
      _metadataTask = _afterShelfLoad(notify: notify);
    }
  }

  Future<void>? _metadataTask;
  bool _enriching = false;
  bool _enrichmentPending = false;
  bool _backfillCompleted = false;

  static const String _metadataBackfillKey = 'shelf.metadataBackfillVersion';
  static const int _metadataBackfillVersion = 3;

  /// 分類表/分類讀取不阻塞首屏；讀完有變再通知畫面，然後才啟動背景補全。
  Future<void> _afterShelfLoad({required bool notify}) async {
    try {
      final changed = await reloadClassificationMetadata();
      if (changed && notify && !isDisposed) notifyListeners();
    } catch (error) {
      AppLog.w('載入書架分類失敗：$error');
    }
    if (!isDisposed && getIt.isRegistered<BookClassificationDao>()) {
      _scheduleBackgroundEnrichment();
    }
  }

  /// 等這次書架載入後的分類表/分類讀完（測試與需要分類結果的呼叫端用）。
  Future<void> get metadataReady => _metadataTask ?? Future<void>.value();

  void _scheduleBackgroundEnrichment() {
    if (isDisposed || books.isEmpty) return;
    if (_enriching) {
      _enrichmentPending = true;
      return;
    }
    _enriching = true;
    final snapshot = List<Book>.of(books);
    unawaited(_runBackgroundEnrichment(snapshot));
  }

  Future<void> _runBackgroundEnrichment(List<Book> snapshot) async {
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } catch (_) {
      prefs = null;
    }
    final needsBackfill =
        !_backfillCompleted &&
        (prefs?.getInt(_metadataBackfillKey) ?? 0) < _metadataBackfillVersion;
    try {
      final result = await metadataService.enrichShelfBooks(
        snapshot,
        limit: snapshot.length,
        ignoreRecentCache: needsBackfill,
        networkAllowed: () async {
          if (!(prefs?.getBool(PreferKey.loadCoverOnlyWifi) ?? false)) {
            return true;
          }
          return NetworkAvailability.isUnmetered();
        },
        onProgress: (done, total) {
          if (!isDisposed) {
            metadataProgress.value = (done: done, total: total);
          }
        },
      );
      if (needsBackfill) {
        _backfillCompleted = true;
        try {
          await prefs?.setInt(_metadataBackfillKey, _metadataBackfillVersion);
        } catch (_) {}
      }
      if (!isDisposed) metadataProgress.value = null;
      if (!result.changed || isDisposed) return;
      await loadBooks();
    } catch (error) {
      if (!isDisposed) metadataProgress.value = null;
      AppLog.w('背景補全書架元資料失敗：$error');
    } finally {
      _enriching = false;
      if (_enrichmentPending && !isDisposed) {
        _enrichmentPending = false;
        _scheduleBackgroundEnrichment();
      }
    }
  }

  /// 同樣幾本、同樣順序、每本還是同一類：類別決定篩選畫哪幾本與哪幾類能選
  /// （[shownBooks]、[canFilterKinds]），書源改了類型時書跟著換（ADR 0053），
  /// 只更新書卡會留在原本那一類的清單裡。分組也一起比：只改了書的分組時，
  /// 分組篩選到的書會變（ADR 0092）。
  static bool _sameOrder(List<Book> a, List<Book> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].bookUrl != b[i].bookUrl) return false;
      if (a[i].bookKind != b[i].bookKind) return false;
      if (a[i].group != b[i].group) return false;
    }
    return true;
  }

  void _sortBooks() {
    switch (sortMode) {
      case BookshelfSortMode.custom:
        books.sort((a, b) => a.order.compareTo(b.order));
        break;
      case BookshelfSortMode.recentRead:
        books.sort((a, b) => b.durChapterTime.compareTo(a.durChapterTime));
        break;
      case BookshelfSortMode.addedTime:
        books.sort((a, b) => _addedTimeOf(b).compareTo(_addedTimeOf(a)));
        break;
      case BookshelfSortMode.updateTime:
        books.sort((a, b) => _updateTimeOf(b).compareTo(_updateTimeOf(a)));
        break;
      case BookshelfSortMode.bookName:
        books.sort((a, b) => a.name.compareTo(b.name));
        break;
      case BookshelfSortMode.author:
        books.sort((a, b) {
          final author = a.author.compareTo(b.author);
          return author != 0 ? author : a.name.compareTo(b.name);
        });
        break;
    }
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
  /// 書架；中途失敗時已刪掉的照樣反映在書架上，再把錯誤往外丟。
  Future<void> deleteBooks(Set<String> urls) async {
    try {
      for (final url in urls) {
        final book = await bookDao.getByUrl(url);
        if (book == null) continue;
        await _bookStorageService.discardBook(book);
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
