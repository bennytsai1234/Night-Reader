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
    final savedSort = prefs.getInt(PreferKey.bookshelfSort);
    sortMode =
        savedSort != null &&
            savedSort >= 0 &&
            savedSort < BookshelfSortMode.values.length
        ? BookshelfSortMode.values[savedSort]
        : BookshelfProviderBase.defaultSortMode;
    _readShelfSkeleton(prefs.getString(_skeletonKey));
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
    notifyListeners();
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
    notifyListeners();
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
    notifyListeners();
  }

  /// 分組往上或往下移一格（[delta] 是 -1 或 1）。
  Future<void> moveGroup(BookGroup group, int delta) async {
    final index = groups.indexWhere((item) => item.groupId == group.groupId);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= groups.length) return;
    final reordered = [...groups];
    reordered.insert(target, reordered.removeAt(index));
    await _arrangeGroups(reordered);
  }

  /// 拖動一個分組，把整份順序寫回去。第一個 await 之前就換好 [groups]。
  Future<void> reorderGroup(ReorderMove move) =>
      _arrangeGroups(move.applyTo(groups, (group) => group.groupId));

  Future<void> _arrangeGroups(List<BookGroup> arranged) async {
    final dao = groupDao;
    if (dao == null) return;
    // 記憶體裡的順序也跟著換，不然下次整頁重畫還照舊的 order 排。
    for (final (index, group) in arranged.indexed) {
      group.order = index;
    }
    groups = arranged;
    notifyListeners();
    try {
      await dao.updateOrder(arranged);
    } finally {
      // 寫好之前已經開始的書架重讀會帶回舊的順序；沒寫成也照資料庫的排。
      await loadBooks();
    }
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
    notifyListeners();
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
    notifyListeners();
  }

  Future<void> setSortMode(BookshelfSortMode value) async {
    if (sortMode == value) return;
    sortMode = value;
    // 先記住選擇，再在畫面靜止的這幾幀把新順序讀好；讀完才通知一次，
    // 交叉淡化開始時清單已經是新的，淡化途中不再重建清單（ADR 0037
    // 策略一）。頁面照排序方式決定能不能拖曳，順序沒變時也要通知。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(PreferKey.bookshelfSort, value.index);
    await loadBooksQuietly();
    notifyListeners();
  }

  /// 剛排好、還沒寫進資料庫的順序。這時重讀書架，讀回來的書還帶著舊的順
  /// 序，照這份排（[applyUnsavedOrder]），畫面不會跳回去。
  Map<String, int>? _unsavedOrder;

  @protected
  void applyUnsavedOrder(List<Book> shelf) {
    final orders = _unsavedOrder;
    if (orders == null) return;
    for (final book in shelf) {
      if (orders[book.bookUrl] case final order?) book.order = order;
    }
  }

  /// 書架現在怎麼排：排序方式，以及每本書存著的自訂順序。拖動前記下來，要
  /// 復原時交給 [restoreArrangement]。
  ShelfArrangement get arrangement => (
    sortMode: sortMode,
    orders: {for (final book in books) book.bookUrl: book.order},
  );

  /// 拖動一本書：以畫面上整個書架的順序為底存成自訂順序，不是自訂排序的
  /// 一併改成自訂。畫面上只有一部分的書（分組、篩選）時，其他書留在原位。
  /// 第一個 await 之前就換好 [books]。
  Future<void> moveBook(ReorderMove move) => _arrange((
    sortMode: BookshelfSortMode.custom,
    orders: {
      for (final (index, book)
          in move.applyTo(books, (book) => book.bookUrl).indexed)
        book.bookUrl: index,
    },
  ));

  /// 復原到 [before] 的排法。拖動之後又選了別的排序方式時，只還原存著的自
  /// 訂順序。
  Future<void> restoreArrangement(ShelfArrangement before) => _arrange((
    sortMode: sortMode == BookshelfSortMode.custom ? before.sortMode : sortMode,
    orders: before.orders,
  ));

  Future<void> _arrange(ShelfArrangement next) async {
    final previous = arrangement;
    final orders = _unsavedOrder = next.orders;
    sortMode = next.sortMode;
    applyUnsavedOrder(books);
    books = sortedBooks(books);
    notifyListeners();
    // 只寫順序這一欄：背景檢查更新剛寫進去的章節不被記憶體裡的舊資料蓋掉。
    try {
      if (next.sortMode != previous.sortMode) {
        final prefs = getIt<SharedPreferences>();
        await prefs.setInt(PreferKey.bookshelfSort, next.sortMode.index);
      }
      await bookDao.updateOrders(orders);
    } catch (_) {
      // 沒存成：回到原本的排法，重讀資料庫裡的順序。
      if (identical(_unsavedOrder, orders)) {
        _unsavedOrder = null;
        sortMode = previous.sortMode;
        await getIt<SharedPreferences>().setInt(
          PreferKey.bookshelfSort,
          previous.sortMode.index,
        );
        await loadBooksQuietly();
        notifyListeners();
      }
      rethrow;
    }
    // 寫好之前已經開始的重讀會帶回舊的順序：再讀一次才不用替它補。
    await loadBooks();
    if (identical(_unsavedOrder, orders)) _unsavedOrder = null;
  }
}

/// 書架的排法，見 [BookshelfLogicMixin.arrangement]。
typedef ShelfArrangement = ({
  BookshelfSortMode sortMode,
  Map<String, int> orders,
});
