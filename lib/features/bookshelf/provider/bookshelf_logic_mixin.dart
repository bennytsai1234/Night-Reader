import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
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
    categoryFilterId = prefs.getString(PreferKey.shelfCategoryFilter);
    tagFilterId = prefs.getString(PreferKey.shelfTagFilter);
    if (categoryFilterId != null && tagFilterId != null) tagFilterId = null;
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
      AppLog.w('書架骨架的紀錄讀不懂，這次鋪滿畫面: $error');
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

  /// 書架上不只一種書時，篩選的各類才能選（`docs/design/screens.md`「書架」）。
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

  /// 目前選的分類樹節點；null 是全部。與使用者分組並存。
  String? categoryFilterId;

  /// 目前選的標籤 id；null 是全部。
  String? tagFilterId;

  String? get activeCategoryFilter {
    final id = categoryFilterId;
    if (id == null) return null;
    return taxonomy.categoryById(id)?.path;
  }

  String? get activeTagFilter {
    final id = tagFilterId;
    if (id == null) return null;
    return taxonomy.tagById(id)?.name;
  }

  bool get hasClassificationFilter =>
      activeCategoryFilter != null || activeTagFilter != null;

  /// 書架畫出來的書：照分組、類別（書源類型）、分類樹與標籤一起篩選。
  List<Book> get shownBooks {
    final group = activeGroupId;
    final kind = activeKindFilter;
    final category = activeCategoryFilter;
    final tag = activeTagFilter;
    if (group == null && kind == null && category == null && tag == null) {
      return books;
    }
    final categoryIds = category == null
        ? null
        : taxonomy.categoryAndDescendantIds(category).toSet();
    return [
      for (final book in books)
        if ((group == null || book.hasGroup(group)) &&
            (kind == null || book.bookKind == kind) &&
            _matchesClassification(book, categoryIds, tag))
          book,
    ];
  }

  bool _matchesClassification(
    Book book,
    Set<String>? categoryIds,
    String? tag,
  ) {
    if (categoryIds == null && tag == null) return true;
    final classification = classifications[book.bookKey];
    if (classification == null) return false;
    if (categoryIds != null) {
      final categoryId = classification.categoryId;
      if (categoryId == null || !categoryIds.contains(categoryId)) return false;
    }
    if (tag != null && !classification.tags.contains(tag)) return false;
    return true;
  }

  void setCategoryFilter(String? categoryId) {
    final next = categoryId == null
        ? null
        : (taxonomy.categoryById(categoryId)?.path ?? categoryId);
    if (categoryFilterId == next) return;
    categoryFilterId = next;
    if (next != null) tagFilterId = null;
    _saveClassificationFilterPrefs();
    notifyListeners();
  }

  void setTagFilter(String? tagId) {
    final next = tagId == null
        ? null
        : (taxonomy.tagById(tagId)?.name ?? tagId);
    if (tagFilterId == next) return;
    tagFilterId = next;
    if (next != null) categoryFilterId = null;
    _saveClassificationFilterPrefs();
    notifyListeners();
  }

  void clearClassificationFilters() {
    if (categoryFilterId == null && tagFilterId == null) return;
    categoryFilterId = null;
    tagFilterId = null;
    _saveClassificationFilterPrefs();
    notifyListeners();
  }

  void _saveClassificationFilterPrefs() {
    final prefs = getIt<SharedPreferences>();
    final categoryId = categoryFilterId;
    final tag = tagFilterId;
    if (categoryId == null) {
      unawaited(prefs.remove(PreferKey.shelfCategoryFilter));
    } else {
      unawaited(prefs.setString(PreferKey.shelfCategoryFilter, categoryId));
    }
    if (tag == null) {
      unawaited(prefs.remove(PreferKey.shelfTagFilter));
    } else {
      unawaited(prefs.setString(PreferKey.shelfTagFilter, tag));
    }
  }

  /// 重讀分類表與每本書的分類；有變動時回到 true（呼叫端據此通知畫面）。
  Future<bool> reloadClassificationMetadata() async {
    final nextTaxonomy = await metadataService.taxonomy();
    final nextClassifications = await metadataService.loadClassifications();
    final changed =
        nextTaxonomy.version != taxonomy.version ||
        !_sameClassifications(classifications, nextClassifications);
    taxonomy = nextTaxonomy;
    classifications = nextClassifications;
    final hadCategory = categoryFilterId;
    final hadTag = tagFilterId;
    if (categoryFilterId != null &&
        taxonomy.categoryById(categoryFilterId) == null) {
      categoryFilterId = null;
    }
    if (tagFilterId != null && taxonomy.tagById(tagFilterId) == null) {
      tagFilterId = null;
    }
    if (categoryFilterId != hadCategory || tagFilterId != hadTag) {
      _saveClassificationFilterPrefs();
    }
    if (changed) classificationRevision++;
    return changed;
  }

  static bool _sameClassifications(
    Map<String, BookClassification> a,
    Map<String, BookClassification> b,
  ) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      final other = b[entry.key];
      if (other == null) return false;
      final left = entry.value;
      if (left.categoryId != other.categoryId ||
          left.source != other.source ||
          left.confidence != other.confidence ||
          left.locked != other.locked ||
          left.taxonomyVersion != other.taxonomyVersion ||
          left.tags.length != other.tags.length) {
        return false;
      }
      for (var i = 0; i < left.tags.length; i++) {
        if (left.tags[i] != other.tags[i]) return false;
      }
    }
    return true;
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
    final dao = groupDao;
    if (dao == null) return;
    final index = groups.indexWhere((item) => item.groupId == group.groupId);
    final target = index + delta;
    if (index < 0 || target < 0 || target >= groups.length) return;
    final reordered = [...groups];
    reordered.insert(target, reordered.removeAt(index));
    await dao.updateOrder(reordered);
    // 記憶體裡的順序也跟著換，不然下次整頁重畫還照舊的 order 排。
    for (var i = 0; i < reordered.length; i++) {
      reordered[i].order = i;
    }
    groups = reordered;
    notifyListeners();
  }

  /// 把這幾本書的分組歸屬換成 [groupIds] 這幾組（同 Legado：一本書可以同時
  /// 在好幾組，也可以一組都不在）。
  Future<void> setBookGroups(
    Iterable<String> bookUrls,
    Set<int> groupIds,
  ) async {
    final urls = bookUrls.toSet();
    if (urls.isEmpty) return;
    final mask = groupIds.fold<int>(0, (mask, id) => mask | id);
    await bookDao.setBookGroups(urls, mask);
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
    final mask = groupIds.fold<int>(0, (mask, id) => mask | id);
    await bookDao.addGroupToBooks(urls, mask);
    for (final book in books) {
      if (urls.contains(book.bookUrl)) book.addGroup(mask);
    }
    notifyListeners();
  }

  /// 手動設定連載狀態並鎖定，之後自動補全與 AI 不再覆蓋。
  Future<bool> setShelfStatus(Book book, ShelfStatus status) async {
    final ok = await metadataService.setShelfStatus(book, status);
    if (!ok) return false;
    await loadBooks();
    return true;
  }

  /// 多選批次改分類與／或狀態：兩者都是使用者手動設定，寫入時鎖定，
  /// 之後背景補全、PC 上傳與 AI 不覆蓋；改分類時保留原本的標籤。
  /// 一次查詢更新狀態、一次批次寫入分類，不逐本重讀書架。
  Future<int> batchEditShelfMetadata(
    Iterable<String> urls, {
    ShelfStatus? status,
    bool updateCategory = false,
    String? categoryId,
  }) async {
    final urlSet = urls.toSet();
    final selected = [
      for (final book in books)
        if (urlSet.contains(book.bookUrl)) book,
    ];
    if (selected.isEmpty) return 0;
    var updated = 0;
    if (status != null) {
      final updatedUrls = await metadataService.setShelfStatusForBooks(
        selected,
        status,
      );
      if (updatedUrls.isNotEmpty) {
        for (var i = 0; i < books.length; i++) {
          final book = books[i];
          if (!updatedUrls.contains(book.bookUrl)) continue;
          books[i] = book.copyWith(
            shelfStatus: status.wireValue,
            shelfStatusLocked: true,
          );
        }
        updated = updatedUrls.length;
      }
    }
    if (updateCategory) {
      final saved = await metadataService.setCategoryForBooks(
        selected,
        categoryId,
      );
      if (saved.isNotEmpty) {
        classifications = {...classifications, ...saved};
        classificationRevision++;
        if (saved.length > updated) updated = saved.length;
      }
    }
    if (updated > 0) {
      publishBooks();
      notifyListeners();
    }
    return updated;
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

  Future<void> reorderBooks(int oldIndex, int newIndex) async {
    if (sortMode != BookshelfSortMode.custom) return;
    if (oldIndex < 0 ||
        oldIndex >= books.length ||
        newIndex < 0 ||
        newIndex > books.length) {
      return;
    }
    final item = books.removeAt(oldIndex);
    books.insert(newIndex, item);
    // 照放下那一刻的清單算好順序、只寫順序：背景檢查更新剛寫進去的章節不被
    // 記憶體裡的舊資料蓋掉，寫的途中書架重讀也不會換掉這份清單。
    final ordered = List<Book>.of(books);
    for (var i = 0; i < ordered.length; i++) {
      ordered[i].order = i;
    }
    await bookDao.updateOrders([for (final book in ordered) book.bookUrl]);
    notifyListeners();
    // 放下之前已經開始的書架重讀會帶回舊的順序、換掉畫面上的清單：寫好之後
    // 再讀一次，畫面照存下的順序。
    await loadBooks();
  }
}
