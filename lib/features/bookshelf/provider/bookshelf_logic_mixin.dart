import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';

import 'bookshelf_provider_base.dart';

/// BookshelfProvider 的 UI 狀態與分組邏輯擴展
mixin BookshelfLogicMixin on BookshelfProviderBase {
  /// 沒存的一律回到預設值，不沿用記憶體裡的：同步把另一台改回預設的設定
  /// 套用過來時，畫面也要跟著回到預設。
  void loadUiPreferences() {
    _requestedSort = null;
    final prefs = getIt<SharedPreferences>();
    isGridView =
        prefs.getBool('bookshelf_is_grid') ??
        BookshelfProviderBase.defaultGridView;
    showLastUpdate =
        prefs.getBool('bookshelf_show_last_update') ??
        BookshelfProviderBase.defaultShowLastUpdate;
    UnifiedCovers.enabled.value =
        prefs.getBool(_unifiedCoversKey) ?? UnifiedCovers.defaultEnabled;
    ShelfLook.readMergedList(prefs);
    sortMode = _savedSort(prefs);
    _readShelfSkeleton(prefs.getString(_skeletonKey));
  }

  BookshelfSortMode _savedSort(SharedPreferences prefs) {
    final savedSort = prefs.getInt(PreferKey.bookshelfSort);
    return savedSort != null &&
            savedSort >= 0 &&
            savedSort < BookshelfSortMode.values.length
        ? BookshelfSortMode.values[savedSort]
        : BookshelfProviderBase.defaultSortMode;
  }

  /// 上次書架讀完時的樣子：本數與前面幾本的書名、作者，JSON
  /// `{"count": n, "books": [[書名, 作者], ...]}`。
  static const String _skeletonKey = 'bookshelf_skeleton';

  /// 記下書名的本數：最高的手機加上最小字級，一個畫面也放不到 30 本書卡
  /// （網格每列 3 本約 10 列），再多也畫不到。
  static const int skeletonTitleLimit = 30;

  /// 確定寫進偏好設定的內容；寫入失敗時不更新，下次載入書架再寫一次。
  String? _savedSkeleton;

  void _readShelfSkeleton(String? saved) {
    _savedSkeleton = saved;
    if (saved == null) return;
    try {
      final json = jsonDecode(saved) as Map<String, dynamic>;
      lastBookCount = json['count'] as int;
      lastShelfTitles = [
        for (final entry in json['books'] as List<dynamic>)
          (name: entry[0] as String, author: entry[1] as String),
      ];
    } catch (error) {
      AppLog.w('書架骨架的紀錄讀不懂，這次不畫: $error');
      lastBookCount = null;
      lastShelfTitles = const [];
    }
  }

  /// 記下書架上的本數與前面幾本的書名、作者，下次開 App 的骨架照著畫。
  /// 寫入在背景進行，失敗只記日誌，不算書架載入失敗。
  void rememberShelf(List<Book> books) {
    lastBookCount = books.length;
    lastShelfTitles = [
      for (final book in books.take(skeletonTitleLimit))
        (name: book.name, author: book.author),
    ];
    final encoded = jsonEncode({
      'count': lastBookCount,
      'books': [
        for (final title in lastShelfTitles) [title.name, title.author],
      ],
    });
    if (_savedSkeleton == encoded) return;
    unawaited(_saveShelfSkeleton(encoded));
  }

  Future<void> _saveShelfSkeleton(String encoded) async {
    try {
      if (await getIt<SharedPreferences>().setString(_skeletonKey, encoded)) {
        _savedSkeleton = encoded;
      } else {
        AppLog.w('書架骨架沒有寫進偏好設定');
      }
    } catch (error, stackTrace) {
      AppLog.e('書架骨架寫入失敗: $error', error: error, stackTrace: stackTrace);
    }
  }

  void setGridView(bool value) {
    if (isGridView == value) return;
    isGridView = value;
    SharedPreferences.getInstance().then(
      (p) => p.setBool('bookshelf_is_grid', isGridView),
    );
    notifyListeners();
  }

  static const String _unifiedCoversKey = 'bookshelf_unified_covers';

  /// 統一封面：書架上的書一律畫預設封面（見 [UnifiedCovers]）。
  bool get unifiedCovers => UnifiedCovers.enabled.value;

  void setUnifiedCovers(bool value) {
    if (unifiedCovers == value) return;
    UnifiedCovers.enabled.value = value;
    SharedPreferences.getInstance().then(
      (p) => p.setBool(_unifiedCoversKey, value),
    );
    notifyListeners();
  }

  /// 列表併成一個面（見 [ShelfLook]）。
  void setMergedList(bool value) {
    ShelfLook.mergedList.value = value;
    SharedPreferences.getInstance().then(
      (p) => p.setBool(PreferKey.shelfMergedList, value),
    );
    notifyListeners();
  }

  /// 書架上有哪幾類書。
  Set<BookSourceKind> get shelfKinds => {
    for (final book in books) book.bookKind,
  };

  /// 書架上不只一種書時，篩選的各類才能選。
  bool get canFilterKinds => shelfKinds.length > 1;

  /// 實際在用的篩選：書架上只剩一種書、或選的那類已經沒有書時回到全部。
  BookSourceKind? get activeKindFilter {
    final filter = kindFilter;
    if (filter == null || !canFilterKinds) return null;
    return shelfKinds.contains(filter) ? filter : null;
  }

  /// 目前選的分組編號；null 是全部。只在這次開 App 有效，不存。
  int? groupFilterId;

  /// 實際在用的分組：分組被刪掉時回到全部。
  int? get activeGroupId {
    final id = groupFilterId;
    if (id == null) return null;
    return groups.any((group) => group.groupId == id) ? id : null;
  }

  /// 書架畫出來的書：照分組與類別篩選，兩個一起用。
  List<Book> get shownBooks {
    final group = activeGroupId;
    final kind = activeKindFilter;
    if (group == null && kind == null) return books;
    return [
      for (final book in books)
        if ((group == null || book.hasGroup(group)) &&
            (kind == null || book.bookKind == kind))
          book,
    ];
  }

  void setKindFilter(BookSourceKind? kind) {
    if (kindFilter == kind) return;
    kindFilter = kind;
    notifyListeners();
  }

  void setGroupFilter(int? groupId) {
    if (groupFilterId == groupId) return;
    groupFilterId = groupId;
    notifyListeners();
  }

  /// 讀資料庫裡讀者自己建的分組（不含 Legado 的固定分組，編號是負數）。
  Future<List<BookGroup>> readGroups() async {
    final dao = groupDao;
    if (dao == null) return const [];
    return [
      for (final group in await dao.getAll())
        if (BookGroup.isUserGroupId(group.groupId)) group,
    ];
  }

  /// 兩份分組清單是不是同一份（編號、名稱、順序、識別碼都沒變）。
  static bool sameGroups(List<BookGroup> a, List<BookGroup> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].groupId != b[i].groupId ||
          a[i].groupName != b[i].groupName ||
          a[i].order != b[i].order ||
          a[i].syncId != b[i].syncId) {
        return false;
      }
    }
    return true;
  }

  /// 只計已經寫好的分組。寫入期間開始的舊讀取不能蓋掉畫面上的新歸屬。
  int _groupRevision = 0;

  @protected
  int get groupRevision => _groupRevision;

  void _groupsChanged() {
    _groupRevision++;
    notifyListeners();
  }

  /// 建立分組；分組數用完（沒有空的位元）時回 null。
  Future<BookGroup?> createGroup(String name) async {
    final dao = groupDao;
    if (dao == null) return null;
    final id = await dao.nextGroupId();
    if (id == null) return null;
    final group = BookGroup(
      groupId: id,
      groupName: name,
      order: groups.isEmpty ? 0 : groups.last.order + 1,
      syncId: const Uuid().v4(),
    );
    await dao.upsert(group);
    groups = [...groups, group];
    _groupsChanged();
    return group;
  }

  Future<void> renameGroup(BookGroup group, String name) async {
    final dao = groupDao;
    if (dao == null) return;
    // 只寫名稱：整筆 upsert 會把記憶體裡的舊資料蓋回去，識別碼也跟著被清掉。
    await dao.rename(group.groupId, name);
    for (final item in groups) {
      if (item.groupId == group.groupId) item.groupName = name;
    }
    _groupsChanged();
  }

  /// 刪分組：書不會刪除，只拿掉這個分組的歸屬。
  Future<void> deleteGroup(BookGroup group) async {
    final dao = groupDao;
    if (dao == null) return;
    await dao.deleteGroup(group.groupId);
    groups = [
      for (final item in groups)
        if (item.groupId != group.groupId) item,
    ];
    if (groupFilterId == group.groupId) groupFilterId = null;
    for (final book in books) {
      if (book.hasGroup(group.groupId)) book.removeGroup(group.groupId);
    }
    _groupsChanged();
  }

  /// 分組位元可重用。從拿起到寫入都認當時的同步身分。
  Object groupDragId(BookGroup group) => (group.groupId, group.syncId);

  /// 選單的上移、下移和直接拖動一樣，以鄰居定位。
  Future<void> moveGroup(BookGroup group, int delta) async {
    final id = groupDragId(group);
    final index = groups.indexWhere((item) => groupDragId(item) == id);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= groups.length) return;
    final ids = groups.map(groupDragId).toList();
    ids.insert(target, ids.removeAt(index));
    await reorderGroup(
      ReorderMove(
        id,
        next: ids.elementAtOrNull(target + 1),
        previous: target > 0 ? ids[target - 1] : null,
      ),
    );
  }

  Map<Object, int>? _pendingGroups;

  @protected
  void applyGroupOrder(List<BookGroup> items) {
    final pending = _pendingGroups;
    if (pending == null || items.isEmpty) return;
    for (final item in items) {
      item.order = pending[groupDragId(item)] ?? item.order;
    }
    items.sort((a, b) => a.order.compareTo(b.order));
  }

  Future<void> reorderGroup(ReorderMove move) async {
    final dao = groupDao;
    if (dao == null) return;
    final identified = _identifyMove(
      move,
      groups,
      (g) => g.groupId,
      groupDragId,
    );
    groups = identified.applyTo(groups, groupDragId);
    final pending = _pendingGroups = {
      for (final (index, group) in groups.indexed) groupDragId(group): index,
    };
    applyGroupOrder(groups);
    notifyListeners();
    await _saveInOrder(() async {
      try {
        await dao.transaction(() async {
          final latest = await readGroups();
          final valid = _checkedMove(identified, latest.map(groupDragId));
          if (valid == null) return;
          await dao.updateOrder(valid.applyTo(latest, groupDragId));
        });
      } finally {
        if (identical(_pendingGroups, pending)) {
          _pendingGroups = null;
          await loadBooks();
        }
      }
    });
  }

  /// [groupIds] 裡現在還在的分組合成的位元。選分組的途中同步可能刪掉其中
  /// 一組：那個位元不能寫進書裡，之後拿到同一個位元的新分組會多出這些書。
  Future<int> _existingGroups(Set<int> groupIds) async {
    final existing = [
      for (final group in await groupDao?.getAll() ?? groups) group.groupId,
    ];
    return groupIds
        .where(existing.contains)
        .fold<int>(0, (mask, id) => mask | id);
  }

  /// 把這幾本書的分組歸屬換成 [groupIds] 這幾組（同 Legado：一本書可以同時
  /// 在好幾組，也可以一組都不在）。
  Future<void> setBookGroups(
    Iterable<String> bookUrls,
    Set<int> groupIds,
  ) async {
    final urls = bookUrls.toSet();
    if (urls.isEmpty) return;
    final mask = await bookDao.transaction(() async {
      final mask = await _existingGroups(groupIds);
      await bookDao.setBookGroups(urls, mask);
      return mask;
    });
    for (final book in books) {
      if (urls.contains(book.bookUrl)) book.group = mask;
    }
    _groupsChanged();
  }

  /// 把這幾本書加進 [groupIds] 這幾組，每一本原本待的分組留著（多選的
  /// 「加入分組」，同 Legado）。
  Future<void> addBooksToGroups(
    Iterable<String> bookUrls,
    Set<int> groupIds,
  ) async {
    final urls = bookUrls.toSet();
    if (urls.isEmpty || groupIds.isEmpty) return;
    final mask = await bookDao.transaction(() async {
      final mask = await _existingGroups(groupIds);
      await bookDao.addGroupToBooks(urls, mask);
      return mask;
    });
    for (final book in books) {
      if (urls.contains(book.bookUrl)) book.addGroup(mask);
    }
    _groupsChanged();
  }

  BookshelfSortMode? _requestedSort;
  int _sortRequests = 0;

  /// 排序和這次讀到的書一起換（ADR 0037）。失敗時仍以舊順序顯示，
  /// 重選或下一次重讀都能重試。連選兩次只通知最後那一次。
  Future<void> setSortMode(BookshelfSortMode value) async {
    if (sortMode == value &&
        _requestedSort == null &&
        loadErrorMessage == null) {
      return;
    }
    final request = ++_sortRequests;
    _requestedSort = value;
    await loadBooksQuietly();
    if (request == _sortRequests) notifyListeners();
  }

  @protected
  void applyRequestedSort() {
    final mode = _requestedSort;
    if (mode == null) return;
    _requestedSort = null;
    sortMode = mode;
    // 讀不到時不把未曾顯示的排序記成下次的預設值。
    unawaited(_saveSortMode(mode));
  }

  Future<void> _saveSortMode(BookshelfSortMode mode) async {
    try {
      await getIt<SharedPreferences>().setInt(
        PreferKey.bookshelfSort,
        mode.index,
      );
    } catch (error) {
      AppLog.w('儲存書架排序失敗: $error');
    }
  }

  /// 同址刪掉重加也要放掉舊拖動。畫面交來版本，直接按網址移動時取當下那一本。
  (String, String, int) bookDragId(Book book) =>
      (book.bookUrl, book.origin, book.shelfRevision);

  /// 剛放手、還沒寫進資料庫的順序。寫入途中重讀書架，仍照這次放手的順序畫。
  Map<(String, String, int), int>? _unsavedOrder;

  @protected
  bool get orderPending => _unsavedOrder != null;

  @protected
  void applyUnsavedOrder(List<Book> shelf) {
    final orders = _unsavedOrder;
    if (orders == null) return;
    for (final book in shelf) {
      if (orders[bookDragId(book)] case final order?) book.order = order;
    }
  }

  /// 連續放手或馬上復原，依操作先後各自讀取上次真正存好的結果。
  Future<void> _savingOrder = Future.value();

  Future<void> _saveInOrder(Future<void> Function() write) {
    final task = _savingOrder.then((_) => write());
    // 失敗由呼叫端顯示，後面的移動仍能繼續。
    _savingOrder = task.catchError((Object _) {});
    return task;
  }

  int _moves = 0;
  _SavedMove? _undo;

  /// 寫入期間復原提示仍在等候，待書單交回後才決定能否顯示。
  bool get canRestoreBookOrder => orderPending || _undo != null;

  bool _canRestore(_SavedMove undo, List<Book> latest) {
    if (latest.length != undo.ids.length) return false;
    for (final book in latest) {
      final at = book.order;
      if (at < 0 || at >= undo.ids.length || undo.ids[at] != bookDragId(book)) {
        return false;
      }
    }
    return true;
  }

  /// 書單或序號被改過就收起復原。真正寫回時仍在交易內再確認一次。
  @protected
  bool invalidateStaleUndo(List<Book> latest) {
    final undo = _undo;
    if (undo == null || orderPending || _canRestore(undo, latest)) return false;
    _undo = null;
    return true;
  }

  /// 換源已經寫入，書架可能還要等封面搬好才重讀。即使同址換源，
  /// 只要這本在復原的書單內，就不能再按原先的身分還原順序。
  @protected
  void expireUndoForSwitch(String url) {
    final ids = _undo?.ids ?? _unsavedOrder?.keys;
    if (ids == null || !ids.any((id) => id.$1 == url)) return;
    _undo = null;
    // 連同仍在等寫入、還沒顯示的提示一起失效。
    _moves++;
    notifyListeners();
  }

  /// 只記是哪一次移動，能復原的序號要等交易內讀到當下的清單才知道。
  ShelfArrangement get arrangement => (sortMode: sortMode, moves: _moves);

  /// 先把書卡放到定位。落筆時重新套用這次移動，不把畫面上過時的清單寫回去。
  Future<void> moveBook(ReorderMove move) {
    final mode = sortMode;
    final groupId = activeGroupId;
    final group = groups.where((g) => g.groupId == groupId).firstOrNull;
    final kind = activeKindFilter;
    final identified = _identifyMove(move, books, (b) => b.bookUrl, bookDragId);
    _requestedSort = null;
    final number = ++_moves;
    _undo = null;
    books = identified.applyTo(books, bookDragId);
    final pending = _unsavedOrder = {
      for (final (index, book) in books.indexed) bookDragId(book): index,
    };
    sortMode = BookshelfSortMode.custom;
    applyUnsavedOrder(books);
    notifyListeners();

    return _saveInOrder(() async {
      final prefs = getIt<SharedPreferences>();
      var saved = false;
      try {
        final change = await _storeBookMove(identified, mode, group, kind);
        if (change == null) return;
        if (sortMode == BookshelfSortMode.custom &&
            prefs.getInt(PreferKey.bookshelfSort) !=
                BookshelfSortMode.custom.index) {
          await prefs.setInt(
            PreferKey.bookshelfSort,
            BookshelfSortMode.custom.index,
          );
        }
        saved = true;
        if (number == _moves) _undo = change;
      } finally {
        if (identical(_unsavedOrder, pending)) {
          _unsavedOrder = null;
          if (!saved && sortMode == BookshelfSortMode.custom) {
            sortMode = _savedSort(prefs);
            await loadBooksQuietly();
            notifyListeners();
          } else {
            await loadBooks();
          }
        }
      }
    });
  }

  /// 讀、定位和只寫異動的序號都在這筆短交易裡，交易外才記偏好和重讀畫面。
  Future<_SavedMove?> _storeBookMove(
    ReorderMove move,
    BookshelfSortMode mode,
    BookGroup? group,
    BookSourceKind? kind,
  ) => bookDao.transaction(() async {
    if (group != null &&
        !(await readGroups()).any(
          (g) => g.groupId == group.groupId && g.syncId == group.syncId,
        )) {
      return null;
    }
    final latest = await bookDao.getShelfOrder();
    final visible = latest.where(
      (book) =>
          (group == null || book.hasGroup(group.groupId)) &&
          (kind == null || book.bookKind == kind),
    );
    final valid = _checkedMove(move, visible.map(bookDragId));
    if (valid == null) return null;
    final arranged = valid.applyTo(sortedBooks(latest, mode: mode), bookDragId);
    final changed = <String, int>{}, restore = <String, int>{};
    for (final (index, book) in arranged.indexed) {
      if (book.order == index) continue;
      changed[book.bookUrl] = index;
      restore[book.bookUrl] = book.order;
    }
    await bookDao.updateOrders(changed);
    return (ids: arranged.map(bookDragId).toList(), restore: restore);
  });

  /// 只復原最後一次成功的拖動。清單或序號被別人改過就重讀，不蓋掉那次改動。
  /// 期間另選了排序方式時，只還原自訂序號。
  Future<void> restoreArrangement(ShelfArrangement before) =>
      _saveInOrder(() async {
        final undo = _undo;
        if (before.moves + 1 != _moves || undo == null) return;
        final restored = await bookDao.transaction(() async {
          final latest = await bookDao.getShelfOrder();
          if (!_canRestore(undo, latest)) return false;
          await bookDao.updateOrders(undo.restore);
          return true;
        });
        _undo = null;
        if (restored &&
            before.moves + 1 == _moves &&
            sortMode == BookshelfSortMode.custom) {
          _requestedSort = null;
          sortMode = before.sortMode;
          await getIt<SharedPreferences>().setInt(
            PreferKey.bookshelfSort,
            sortMode.index,
          );
        }
        await loadBooksQuietly();
        notifyListeners();
      });
}

/// 畫面上一次拖動前的排法。可復原的順序只留在書架上，下一次拖動就失效。
typedef ShelfArrangement = ({BookshelfSortMode sortMode, int moves});
typedef _SavedMove = ({
  List<(String, String, int)> ids,
  Map<String, int> restore,
});

/// 直接給網址或分組編號時，在放手這一刻就認出是哪一筆；已經帶著身分的沿用。
ReorderMove _identifyMove<T>(
  ReorderMove move,
  List<T> shown,
  Object Function(T) key,
  Object Function(T) identify,
) {
  if (move.id is Record) return move;
  final ids = {for (final item in shown) key(item): identify(item)};
  return ReorderMove(
    ids[move.id] ?? move.id,
    next: ids[move.next],
    previous: ids[move.previous],
  );
}

/// 標的與至少一個鄰居仍在這份篩選裡才移動，離開篩選的鄰居不拿來定位。
ReorderMove? _checkedMove(ReorderMove move, Iterable<Object> eligible) {
  final ids = eligible.toSet();
  if (!ids.contains(move.id)) return null;
  final next = ids.contains(move.next) ? move.next : null;
  final previous = ids.contains(move.previous) ? move.previous : null;
  if (next == null && previous == null) return null;
  return ReorderMove(move.id, next: next, previous: previous);
}
