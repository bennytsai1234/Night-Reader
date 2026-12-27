import 'dart:async';
import 'dart:io';

import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/storage/import_text_file.dart';
import 'package:night_reader/core/comic/comic_folder_picker.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/models/recommendation/reading_status.dart';
import 'package:night_reader/features/recommendation/reading_status_actions.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/backup/bookshelf_exchange_service.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/bookshelf/bookshelf_import_flow.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/provider/bookshelf_provider_base.dart';
import 'package:night_reader/features/association/association_handler_service.dart';
import 'package:night_reader/features/bookshelf/local_book_update_prompt.dart';
import 'package:night_reader/core/taxonomy/book_status_inference.dart';
import 'package:night_reader/features/bookshelf/shelf_audit_sheet.dart';
import 'package:night_reader/features/bookshelf/widgets/shelf_status_sheet.dart';
import 'package:night_reader/features/bookshelf/widgets/shelf_batch_metadata_sheet.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_group_sheets.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_category_sheet.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_motion.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_skeleton.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';

enum _BookshelfBatchAction { checkUpdate, delete }

/// 一次加入好幾個本地書的結果，寫給讀者看：全成功、部分失敗或全失敗。
/// [failed] 是失敗的檔名（不含副檔名）和原因（`檔名：原因`）。
@visibleForTesting
String localBookImportMessage({
  required int added,
  required List<String> failed,
}) {
  if (failed.isEmpty) return added == 1 ? '匯入成功' : '已加入 $added 本';
  final names = failed.join('、');
  if (added == 0) return '匯入失敗：$names';
  return '已加入 $added 本，${failed.length} 本失敗：$names';
}

/// 頁首兩個選單的非排序項目；排序項目直接用 [BookshelfSortMode]。
/// 左邊「整理」管書架怎麼看、怎麼排，右邊「加入」把書帶進書架。
/// 「整理」的篩選選項：選了哪一類（null 是全部）。
class _KindFilterChoice {
  const _KindFilterChoice(this.kind);
  final BookSourceKind? kind;

  String get label => switch (kind) {
    null => '全部',
    BookSourceKind.novel => '小說',
    BookSourceKind.comic => '漫畫',
    BookSourceKind.audio => '有聲書',
    BookSourceKind.unsupported => '其他',
  };

  static const List<_KindFilterChoice> all = [
    _KindFilterChoice(null),
    _KindFilterChoice(BookSourceKind.novel),
    _KindFilterChoice(BookSourceKind.comic),
    _KindFilterChoice(BookSourceKind.audio),
  ];
}

enum _ShelfMenuAction {
  gridView,
  listView,
  unifiedCovers,
  mergedList,
  sortFilter,
  groups,
  categories,
  shelfAudit,
  select,
  export,
  search,
  addLocal,
  addLocalComic,
  addBookUrl,
  importUrl,
  importFile,
}

/// 「整理」第二層的分組選項；[groupId] 是 null 時是全部。
class _GroupChoice {
  const _GroupChoice(this.groupId);

  final int? groupId;
}

/// 「整理」第二層最後一項：打開分組管理。
enum _GroupMenuAction { manage }

/// 長按書籍的情境選單項目。
enum _BookMenuAction {
  detail,
  readingStatus,
  shelfStatus,
  select,
  addToGroup,
  checkUpdate,
  autoUpdate,
  remove,
}

/// 書架頁首會跟著變的書架狀態：多選時左邊的「全選／全不選」看目前畫面上
/// 有幾本。整理與加入選單的項目在打開時才讀書架，檢查中的流光自己聽
/// [BookshelfProvider.checkingShelf]，都不必隨書架通知重建頁首。
typedef _ShelfHeaderState = ({int shownCount});

/// 書架主體看起來會變的狀態：書卡內容由書卡自己聽（[bookListenable]），
/// 這裡只管畫哪幾本、用哪種版面與排序，以及骨架、錯誤與空書架的說明。
typedef _ShelfBodyState = ({
  List<String> shownUrls,
  bool hasBooks,
  bool isLoading,
  bool isGridView,
  bool mergedList,
  BookshelfSortMode sortMode,
  int? lastBookCount,
  List<ShelfSkeletonTitle> lastShelfTitles,
  String? loadErrorMessage,
  BookSourceKind? kindFilter,
  int classificationRevision,
  String? categoryFilter,
  String? tagFilter,
});

class BookshelfPage extends StatefulWidget {
  const BookshelfPage({super.key});

  @override
  State<BookshelfPage> createState() => _BookshelfPageState();
}

class _BookshelfPageState extends State<BookshelfPage>
    with TickerProviderStateMixin, RouteAware {
  bool _isMultiSelect = false;

  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 用 pageRouteOf 不用 ModalRoute.of：後者會讓書架依賴路由狀態，每次有
    // 頁面推入或移走都整頁重建（ADR 0018）。
    final route = pageRouteOf(context);
    if (route != _route) {
      if (_route != null) appRouteObserver.unsubscribe(this);
      _route = route;
      if (route != null) appRouteObserver.subscribe(this, route);
    }
  }

  /// 別的頁面蓋上書架（書籍詳情、搜尋、閱讀器……）：背景下載完成的重讀
  /// 先記著，不在別人的換頁動畫裡重排被蓋住的書架（ADR 0018、0029）。
  @override
  void didPushNext() => context.read<BookshelfProvider>().setCovered(true);

  /// 書架露出來、返回動畫播完，才補做被蓋住時記下的重讀。
  @override
  void didPopNext() {
    final provider = context.read<BookshelfProvider>();
    unawaited(
      TransitionSettled.uncovered(context).then((_) {
        if (mounted) provider.setCovered(false);
      }),
    );
  }

  final Set<String> _selectedUrls = {};
  _BookshelfBatchAction? _batchAction;

  /// 書移到最前面這類順序改變時書卡平滑換位（換排序方式整頁交叉淡化），新加入的書淡入。
  /// 移出的書淡完時重建一次，清單才真的拿掉它們、其他書卡補位。
  late final BookshelfLayoutMotion _motion = BookshelfLayoutMotion(
    vsync: this,
    onRemovalsFaded: () {
      if (mounted) setState(() {});
    },
  );

  /// 畫面上的書（含淡出中、已不在書架上的書），供淡出期間照舊畫出來。
  Map<String, Book> _shownBooks = const {};

  /// 書架空著時才用到：還沒有書源時主按鈕改成匯入書源。第一次書架空著
  /// 時才開始查；查到之前是 null，骨架留著，不先畫其中一種空書架。
  bool? _hasSources;
  StreamSubscription<bool>? _hasSourcesSub;

  void _watchSources() {
    if (_hasSourcesSub != null) return;
    final stream = getIt.isRegistered<BookSourceDao>()
        ? getIt<BookSourceDao>().watchHasAny()
        : Stream<bool>.value(true);
    _hasSourcesSub = stream.listen(
      (value) {
        if (mounted && value != _hasSources) {
          setState(() => _hasSources = value);
        }
      },
      // 查不到時照有書源畫（原本的空書架）。
      onError: (Object _) {
        if (mounted && _hasSources == null) {
          setState(() => _hasSources = true);
        }
      },
    );
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    unawaited(_hasSourcesSub?.cancel());
    _motion.dispose();
    super.dispose();
  }

  /// 編輯中由底部工具列取代浮動分頁列，主頁同時鎖住左右換頁。
  void _enterEditMode([Book? first]) {
    setState(() {
      _isMultiSelect = true;
      if (first != null) _selectedUrls.add(first.bookUrl);
    });
    FloatingTabBarScope.maybeOf(context)?.value = true;
  }

  void _exitEditMode() {
    setState(() {
      _isMultiSelect = false;
      _selectedUrls.clear();
    });
    FloatingTabBarScope.maybeOf(context)?.value = false;
  }

  void _toggleSelected(Book book) {
    AppHaptics.select();
    setState(() {
      if (!_selectedUrls.remove(book.bookUrl)) {
        _selectedUrls.add(book.bookUrl);
      }
    });
  }

  /// 加進或移出分組（一本或一批）；按了「完成」才寫。批次改完離開編輯模式，
  /// 書可能已經不在目前的分組裡。
  Future<void> _openBookGroups(
    BookshelfProvider provider,
    List<Book> books, {
    bool addOnly = false,
  }) async {
    final applied = await showBookGroupsSheet(
      context,
      provider,
      books,
      addOnly: addOnly,
    );
    if (!applied || !mounted) return;
    if (_isMultiSelect) _exitEditMode();
  }

  Future<void> _openSelectedBookGroups(BookshelfProvider provider) async {
    final books = [
      for (final book in provider.books)
        if (_selectedUrls.contains(book.bookUrl)) book,
    ];
    if (books.isEmpty) return;
    await _openBookGroups(provider, books, addOnly: true);
  }

  Future<void> _batchEditMetadata(BookshelfProvider provider) async {
    final books = [
      for (final book in provider.books)
        if (_selectedUrls.contains(book.bookUrl)) book,
    ];
    if (books.isEmpty) return;
    final updated = await showShelfBatchMetadataSheet(context, provider, books);
    if (!mounted || updated == null) return;
    if (_isMultiSelect) _exitEditMode();
    if (updated <= 0) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: UiText('已更新 $updated 本')));
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.read<BookshelfProvider>();
    return PopScope<void>(
      canPop: !_isMultiSelect,
      onPopInvokedWithResult: (didPop, _) {
        // 批次作業進行中留在編輯模式，結束時才由作業本身退出。
        if (didPop || !_isMultiSelect || _batchAction != null) return;
        _exitEditMode();
      },
      child: Scaffold(
        extendBodyBehindAppBar: true,
        // 只有多選的「全選／全不選」要跟著畫面上有幾本變；選單內容在
        // 打開時才讀書架。
        appBar: PreferredSize(
          preferredSize: _buildHeader(provider).preferredSize,
          child: Selector<BookshelfProvider, _ShelfHeaderState>(
            selector: (_, provider) => (shownCount: provider.shownBooks.length),
            builder: (context, _, _) => _buildHeader(provider),
          ),
        ),
        body: Builder(
          builder: (context) {
            final slot = FloatingTabBar.toolbarSlotOf(context);
            return Stack(
              children: [
                Positioned.fill(
                  // 書架通知只重建看得到的那一塊：書卡內容各自聽自己的
                  // 書（[bookListenable]），這裡只跟著畫哪幾本與版面變。
                  child: Selector<BookshelfProvider, _ShelfBodyState>(
                    selector: (_, provider) => (
                      shownUrls: [
                        for (final book in provider.shownBooks) book.bookUrl,
                      ],
                      hasBooks: provider.books.isNotEmpty,
                      isLoading: provider.isLoading,
                      isGridView: provider.isGridView,
                      mergedList: ShelfLook.mergedList.value,
                      sortMode: provider.sortMode,
                      lastBookCount: provider.lastBookCount,
                      lastShelfTitles: provider.lastShelfTitles,
                      loadErrorMessage: provider.loadErrorMessage,
                      kindFilter: provider.activeKindFilter,
                      classificationRevision: provider.classificationRevision,
                      categoryFilter: provider.activeCategoryFilter,
                      tagFilter: provider.activeTagFilter,
                    ),
                    shouldRebuild: (before, after) =>
                        !listEquals(before.shownUrls, after.shownUrls) ||
                        !listEquals(
                          before.lastShelfTitles,
                          after.lastShelfTitles,
                        ) ||
                        before.hasBooks != after.hasBooks ||
                        before.isLoading != after.isLoading ||
                        before.isGridView != after.isGridView ||
                        before.mergedList != after.mergedList ||
                        before.sortMode != after.sortMode ||
                        before.lastBookCount != after.lastBookCount ||
                        before.loadErrorMessage != after.loadErrorMessage ||
                        before.kindFilter != after.kindFilter ||
                        before.classificationRevision !=
                            after.classificationRevision ||
                        before.categoryFilter != after.categoryFilter ||
                        before.tagFilter != after.tagFilter,
                    builder: (context, _, _) =>
                        _buildContent(context, provider),
                  ),
                ),
                // 編輯工具列佔用分頁列的位置時，漸隱帶改由這裡墊在它後面。
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: FloatingTabBarFade(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    hidden: !_isMultiSelect,
                  ),
                ),
                Positioned(
                  left: slot.left,
                  right: slot.right,
                  bottom: slot.bottom,
                  child: AnimatedSwitcher(
                    duration: AppMotion.menu,
                    switchInCurve: AppMotion.menuCurve,
                    switchOutCurve: Curves.easeInCubic,
                    // 跟分頁列一樣從畫面外滑上來，不淡（ADR 0022）。
                    transitionBuilder: (child, animation) => AnimatedBuilder(
                      animation: animation,
                      child: child,
                      builder: (context, child) => GlassSlide(
                        shown: animation.value,
                        edge: AxisDirection.down,
                        gap: slot.bottom,
                        child: child!,
                      ),
                    ),
                    child: _isMultiSelect
                        ? _buildEditToolbar(provider)
                        : const SizedBox.shrink(),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  GlassNavHeader _buildHeader(BookshelfProvider provider) {
    if (_isMultiSelect) {
      final shown = provider.shownBooks;
      final allSelected =
          shown.isNotEmpty && _selectedUrls.length == shown.length;
      return GlassNavHeader(
        morph: true,
        title: '已選 ${_selectedUrls.length} 本',
        // 同書源管理的多選：左全選、右完成（docs/design/components.md）。
        leading: GlassTextButton(
          label: allSelected ? '全不選' : '全選',
          onPressed: _batchAction != null
              ? null
              : () => setState(() {
                  if (allSelected) {
                    _selectedUrls.clear();
                  } else {
                    _selectedUrls.addAll(shown.map((b) => b.bookUrl));
                  }
                }),
        ),
        actions: [
          GlassTextButton(
            label: '完成',
            emphasized: true,
            onPressed: _batchAction != null ? null : _exitEditMode,
          ),
        ],
      );
    }
    // 進出多選時標題淡換、兩側按鈕的玻璃留著只改大小（GlassMorph）。
    return GlassNavHeader(
      morph: true,
      title: '書架',
      titleSheen: provider.checkingShelf,
      leading: Builder(
        builder: (buttonContext) => GlassMenuButton<Object>(
          icon: Icons.swap_vert_rounded,
          tooltip: '整理書架',
          entriesBuilder: (_) => _arrangeMenuEntries(provider),
          onSelected: (value) => switch (value) {
            _ShelfMenuAction.sortFilter => _openSortFilterMenu(
              buttonContext,
              provider,
            ),
            _ShelfMenuAction.groups => _openGroupsMenu(buttonContext, provider),
            _ShelfMenuAction.categories => showShelfCategorySheet(
              context,
              provider,
            ),
            _ShelfMenuAction.shelfAudit => showShelfAuditSheet(
              context,
              provider,
            ),
            _ => _onShelfMenuSelected(provider, value),
          },
        ),
      ),
      actions: [
        GlassMenuButton<Object>(
          icon: Icons.add_rounded,
          tooltip: '加入書籍',
          entriesBuilder: (_) => _addMenuEntries,
          onSelected: (value) => _onShelfMenuSelected(provider, value),
        ),
      ],
    );
  }

  List<GlassMenuEntry<Object>> _arrangeMenuEntries(BookshelfProvider provider) {
    return [
      GlassMenuItem(
        value: _ShelfMenuAction.gridView,
        label: '網格',
        icon: Icons.grid_view_outlined,
        checked: provider.isGridView,
      ),
      GlassMenuItem(
        value: _ShelfMenuAction.listView,
        label: '列表',
        icon: Icons.view_list_outlined,
        checked: !provider.isGridView,
      ),
      GlassMenuItem(
        value: _ShelfMenuAction.unifiedCovers,
        label: '統一封面',
        icon: Icons.nights_stay_outlined,
        checked: provider.unifiedCovers,
        toggle: true,
      ),
      GlassMenuItem(
        value: _ShelfMenuAction.mergedList,
        label: '列表併成一面',
        icon: Icons.view_agenda_outlined,
        checked: ShelfLook.mergedList.value,
        toggle: true,
        enabled: !provider.isGridView,
      ),
      const GlassMenuDivider(),
      const GlassMenuItem(
        value: _ShelfMenuAction.sortFilter,
        label: '排序與篩選',
        submenu: true,
      ),
      const GlassMenuItem(
        value: _ShelfMenuAction.groups,
        label: '分組',
        submenu: true,
      ),
      GlassMenuItem(
        value: _ShelfMenuAction.categories,
        label: provider.hasClassificationFilter ? '分類（已篩選）' : '分類',
        icon: Icons.account_tree_outlined,
      ),
      const GlassMenuDivider(),
      GlassMenuItem(
        value: _ShelfMenuAction.shelfAudit,
        label: '書架檢查',
        icon: Icons.health_and_safety_outlined,
        enabled: provider.books.isNotEmpty,
      ),
      GlassMenuItem(
        value: _ShelfMenuAction.select,
        label: '選取',
        icon: Icons.check_circle_outline,
        enabled: provider.books.isNotEmpty,
      ),
      const GlassMenuItem(
        value: _ShelfMenuAction.export,
        label: '匯出書架',
        icon: Icons.file_upload_outlined,
      ),
    ];
  }

  /// 「整理」第二層：排序與篩選收在同一個選單，第一層才不會長到半個螢幕
  /// 以上（使用者選的，見 docs/design/screens.md「書架」）。
  List<GlassMenuEntry<Object>> _sortFilterEntries(BookshelfProvider provider) {
    return [
      for (final mode in BookshelfSortMode.values)
        GlassMenuItem(
          value: mode,
          label: mode.label,
          checked: provider.sortMode == mode,
        ),
      // 篩選一直在；書架上沒有的那一類、或書架上只有一種書時灰掉（ADR 0059）。
      const GlassMenuDivider(),
      for (final choice in _KindFilterChoice.all)
        GlassMenuItem(
          value: choice,
          label: choice.label,
          checked: provider.activeKindFilter == choice.kind,
          enabled:
              choice.kind == null ||
              (provider.canFilterKinds &&
                  provider.shelfKinds.contains(choice.kind)),
        ),
    ];
  }

  /// 在「整理」鈕的位置接著開出第二層（同書源管理「更多」）。
  Future<void> _openSortFilterMenu(
    BuildContext buttonContext,
    BookshelfProvider provider,
  ) async {
    final value = await showGlassSubmenu<Object>(
      buttonContext,
      _sortFilterEntries(provider),
    );
    if (value == null || !mounted) return;
    // 選單正在收起；等它收完、畫面靜止一段時間，才換排序與重讀。重的工作
    // （整份清單換成新順序）這時做完，交叉淡化接著在靜止的畫面上開始
    // （ADR 0037 策略一）。
    await Future<void>.delayed(glassMenuExitDuration + AppMotion.stillGap);
    if (!mounted) return;
    await _onShelfMenuSelected(provider, value);
  }

  /// 「整理」第二層：切換書架看哪一組，最後一項打開分組管理。
  Future<void> _openGroupsMenu(
    BuildContext buttonContext,
    BookshelfProvider provider,
  ) async {
    final value = await showGlassSubmenu<Object>(buttonContext, [
      GlassMenuItem(
        value: const _GroupChoice(null),
        label: '全部',
        checked: provider.activeGroupId == null,
      ),
      for (final group in provider.groups)
        GlassMenuItem(
          value: _GroupChoice(group.groupId),
          label: group.groupName,
          translate: false,
          checked: provider.activeGroupId == group.groupId,
        ),
      const GlassMenuDivider(),
      const GlassMenuItem(
        value: _GroupMenuAction.manage,
        label: '管理分組',
        icon: Icons.edit_note_outlined,
      ),
    ]);
    if (!mounted || value == null) return;
    switch (value) {
      case _GroupChoice(:final groupId):
        provider.setGroupFilter(groupId);
      case _GroupMenuAction.manage:
        await showShelfGroupsSheet(context, provider);
    }
  }

  static const List<GlassMenuEntry<Object>> _addMenuEntries = [
    GlassMenuItem(
      value: _ShelfMenuAction.search,
      label: '搜尋書籍',
      icon: Icons.search_rounded,
    ),
    GlassMenuItem(
      value: _ShelfMenuAction.addLocal,
      label: '加入本地書籍',
      icon: Icons.file_open_outlined,
    ),
    GlassMenuItem(
      value: _ShelfMenuAction.addLocalComic,
      label: '加入本地漫畫',
      icon: Icons.photo_library_outlined,
    ),
    GlassMenuDivider(),
    GlassMenuItem(
      value: _ShelfMenuAction.addBookUrl,
      label: '貼上書的網址',
      icon: Icons.add_link_rounded,
    ),
    GlassMenuItem(
      value: _ShelfMenuAction.importUrl,
      label: '從網址匯入書架',
      icon: Icons.link_rounded,
    ),
    GlassMenuItem(
      value: _ShelfMenuAction.importFile,
      label: '從檔案匯入書架',
      icon: Icons.file_download_outlined,
    ),
  ];

  Future<void> _onShelfMenuSelected(
    BookshelfProvider provider,
    Object value,
  ) async {
    switch (value) {
      case BookshelfSortMode mode:
        await provider.setSortMode(mode);
      case _KindFilterChoice choice:
        provider.setKindFilter(choice.kind);
      case _ShelfMenuAction.gridView:
        provider.setGridView(true);
      case _ShelfMenuAction.listView:
        provider.setGridView(false);
      case _ShelfMenuAction.unifiedCovers:
        provider.setUnifiedCovers(!provider.unifiedCovers);
      case _ShelfMenuAction.mergedList:
        provider.setMergedList(!ShelfLook.mergedList.value);
      case _ShelfMenuAction.sortFilter:
      case _ShelfMenuAction.groups:
      case _ShelfMenuAction.categories:
      case _ShelfMenuAction.shelfAudit:
        break;
      case _ShelfMenuAction.select:
        _enterEditMode();
      case _ShelfMenuAction.search:
        _openSearch();
      case _ShelfMenuAction.addLocal:
        await _pickLocalBook(provider);
      case _ShelfMenuAction.addLocalComic:
        await _pickLocalComic(provider);
      case _ShelfMenuAction.importFile:
        await _handleBookshelfImport(context);
      case _ShelfMenuAction.addBookUrl:
        await _showAddBookUrlDialog(context);
      case _ShelfMenuAction.importUrl:
        await _showImportBookshelfUrlDialog(context, provider);
      case _ShelfMenuAction.export:
        await _handleBookshelfExport(context, provider);
    }
  }

  /// 初次載入時顯示與目前檢視同形、本數與上次相同的骨架（開 App 時隨進場
  /// 出現，見 [LaunchEntrance]）；書到了、書名的繁簡轉換字典也好了，再等
  /// 畫面上的封面解碼好，書卡連同封面一次換場。
  Widget _buildContent(BuildContext context, BookshelfProvider provider) {
    final insets = MediaQuery.paddingOf(context);
    final empty = provider.books.isEmpty;
    if (empty && !provider.isLoading) _watchSources();
    return SkeletonSwitcher(
      // 第一次是空書架時，查到有沒有書源之前骨架留著：不先畫「搜尋書籍」
      // 再一幀換成「匯入書源」，骨架直接換場成對的那一種。
      // 第一次換場前字典還沒好時骨架也留著：書名不會換場後才從原文變成
      // 轉換後的字。
      loading:
          empty &&
              (provider.isLoading || _hasSources == null && !_contentShown) ||
          !_contentShown && !ChineseDisplay.readyOf(context),
      waitForCovers: CoverWait.onDevice,
      entrance: LaunchEntrance.maybeOf(context),
      // 書架直接畫在頁面底色上：換場只遮骨架一層（ADR 0029）。
      backdrop: Theme.of(context).scaffoldBackgroundColor,
      skeleton: BookshelfSkeleton(
        grid: provider.isGridView,
        bookCount: provider.lastBookCount,
        titles: provider.lastShelfTitles,
        padding: ReadableWidth.cardInsetOf(context).copyWith(
          top: insets.top,
          bottom: insets.bottom + _bottomGap(provider.isGridView),
        ),
      ),
      builder: (_) => _buildLoadedContent(provider, insets),
    );
  }

  /// 捲到底時最後一本到底部的距離，和卡與卡之間的組間距一樣（ADR 0075）；
  /// 分開的列表書卡每張自己帶下方 [AppSpacing.sm]，最後一張不再多算。
  static double _bottomGap(bool grid) => grid || ShelfLook.mergedList.value
      ? AppGrouped.sectionGap
      : AppGrouped.sectionGap - AppSpacing.sm;

  /// 書架內容已經換場出來過；之後書架變空（移出最後一本）不再退回骨架。
  bool _contentShown = false;

  Widget _buildLoadedContent(BookshelfProvider provider, EdgeInsets insets) {
    _contentShown = true;
    final grid = provider.isGridView;
    final animate = !MediaQuery.disableAnimationsOf(context);
    // 移出的書淡出期間仍在清單裡（已不在書架上，取上次畫的那一本）。
    final shelfBooks = provider.shownBooks;
    final shownUrls = _motion.update(
      [for (final book in shelfBooks) book.bookUrl],
      grid: grid,
      sort: provider.sortMode,
      animate: animate,
    );
    final known = {
      ..._shownBooks,
      for (final book in shelfBooks) book.bookUrl: book,
    };
    final books = [for (final url in shownUrls) ?known[url]];
    _shownBooks = {for (final book in books) book.bookUrl: book};
    ShelfLook.setShelfOrder([for (final book in books) book.bookUrl]);
    // 載入失敗時已有的書照常顯示；只有什麼都沒有時才換成錯誤頁。
    if (books.isEmpty && provider.loadErrorMessage != null) {
      return Padding(
        padding: EdgeInsets.only(top: insets.top, bottom: insets.bottom),
        child: AppStateView(
          icon: Icons.error_outline,
          title: '書架載入失敗',
          description: provider.loadErrorMessage,
          tone: AppStateTone.error,
          primaryAction: AppStateAction(
            label: '重試',
            icon: Icons.refresh,
            onPressed: provider.loadBooks,
          ),
        ),
      );
    }
    // 書架上有書，只是目前選的分組或類別裡沒有：不畫成「書架還是空的」。
    if (books.isEmpty && provider.books.isNotEmpty) {
      final onlyGroup =
          provider.activeKindFilter == null &&
          !provider.hasClassificationFilter;
      return Padding(
        padding: EdgeInsets.only(top: insets.top, bottom: insets.bottom),
        child: AppStateView(
          icon: Icons.filter_alt_off,
          title: onlyGroup ? '這個分組沒有書' : '沒有符合篩選的書',
          primaryAction: AppStateAction(
            label: '顯示全部',
            icon: Icons.clear,
            onPressed: () {
              provider.setGroupFilter(null);
              provider.setKindFilter(null);
              provider.clearClassificationFilters();
            },
          ),
        ),
      );
    }
    if (books.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: insets.top, bottom: insets.bottom),
        // 還不知道有沒有書源時先空著（移出最後一本書之後），知道了再淡入
        // 對的那一種；之後書源有無改變時兩種交叉淡換。
        child: AnimatedSwitcher(
          duration: animate ? AppMotion.fade : Duration.zero,
          switchInCurve: AppMotion.fadeCurve,
          switchOutCurve: AppMotion.fadeCurve,
          child: switch (_hasSources) {
            null => const SizedBox.expand(key: ValueKey('unknown')),
            true => AppStateView(
              key: const ValueKey('has-sources'),
              icon: Icons.auto_stories_outlined,
              title: '書架還是空的',
              primaryAction: AppStateAction(
                label: '搜尋書籍',
                icon: Icons.search,
                onPressed: _openSearch,
              ),
            ),
            false => AppStateView(
              key: const ValueKey('no-sources'),
              icon: Icons.auto_stories_outlined,
              title: '書架還是空的',
              primaryAction: AppStateAction(
                label: '匯入書源',
                icon: Icons.download_rounded,
                onPressed: _openSourceManager,
              ),
              secondaryAction: AppStateAction(
                label: '加入本地書籍',
                icon: Icons.file_open_outlined,
                onPressed: () => unawaited(_pickLocalBook(provider)),
              ),
            ),
          },
        ),
      );
    }
    // 編輯工具列佔用分頁列的位置，清單底部讓出的高度不變。
    final bottom = insets.bottom + _bottomGap(grid);
    // 新清單先在畫面上建好、靜止 AppMotion.stillGap，再照原本的時長交叉
    // 淡化：建整份清單的重工作落在畫面不動的那幾幀，動畫中不再重建
    // （ADR 0037 策略一）。
    final crossFade = AppMotion.fade + AppMotion.stillGap;
    final hold = AppMotion.stillGap.inMicroseconds / crossFade.inMicroseconds;
    // 下拉在背景檢查更新：不轉圈，檢查期間不會重複觸發；結果只在書卡角標
    // 上顯示 5 秒。
    return RefreshIndicator.noSpinner(
      onRefresh: () => provider.refreshBookshelf(userInitiated: true),
      // 網格與列表互換、換排序方式時整頁交叉淡化。兩種檢視的封面大小、
      // 位置與捲動位置都不同；換排序時大半書卡的新位置在畫面外，逐本滑動
      // 對不上畫面外的書（只看得到畫面上的那幾本會突然消失）。整頁淡化
      // 較穩，也和 App 其他淡入淡出一致。
      child: AnimatedSwitcher(
        duration: animate ? crossFade : Duration.zero,
        // 前面那段靜止時新清單已經建好、透明度還是 0；兩邊都等這段過了
        // 才淡，看得見的淡化時長仍是 AppMotion.fade。
        switchInCurve: Interval(hold, 1, curve: AppMotion.fadeCurve),
        switchOutCurve: Interval(0, 1 - hold, curve: AppMotion.fadeCurve),
        // 淡出中的舊版面不該再接點擊或被讀屏念到。每一份都包同一層、用
        // 自己的 key：換成淡出中的那一份時只改開關，整份清單不因為換了
        // 外層或換了位置而重建（建新清單的那一幀不順便重畫舊的）。淡化
        // 途中新清單還沒完全露出來，也不接點擊，免得點到看不太到的新位置。
        layoutBuilder: (current, previous) {
          final transitioning = previous.isNotEmpty;
          Widget layer(
            Widget child, {
            required bool previous,
            required bool blocked,
          }) => IgnorePointer(
            key: child.key,
            ignoring: blocked,
            child: ExcludeSemantics(excluding: previous, child: child),
          );
          return Stack(
            fit: StackFit.expand,
            children: [
              for (final child in previous)
                layer(child, previous: true, blocked: true),
              if (current != null)
                layer(current, previous: false, blocked: transitioning),
            ],
          );
        },
        // 版面是內容，只交叉淡化、不縮放（ADR 0022）。
        transitionBuilder: (child, animation) =>
            FadeTransition(opacity: animation, child: child),
        child: KeyedSubtree(
          key: ValueKey((grid, provider.sortMode)),
          // 清單本身另外排一塊：一幀建一塊時（[CoverReveal.paced]），外層與
          // 清單（捲動、每一格的位置）分在不同幀建，之後才一張張建書卡。
          child: CoverRevealSlot(
            placeholderBuilder: (context) =>
                ColoredBox(color: Skeleton.colorOf(context)),
            child: grid
                ? _buildGridView(provider, books, insets.top, bottom)
                : _buildListView(provider, books, insets.top, bottom),
          ),
        ),
      ),
    );
  }

  Widget _buildEditToolbar(BookshelfProvider provider) {
    // 批次檢查的進度只重建工具列，不通知整頁與清單（ADR 0037 策略二）。
    return Selector<BookshelfProvider, int>(
      key: const ValueKey('bookshelf-edit-toolbar'),
      selector: (_, provider) => provider.updatingCount,
      builder: (context, _, _) {
        final enabled = _selectedUrls.isNotEmpty && _batchAction == null;
        return BookshelfEditToolbar(
          progressLabel: _batchAction == null
              ? null
              : _batchProgressTitle(provider),
          actions: [
            BookshelfToolbarAction(
              label: '檢查更新',
              icon: Icons.update,
              onPressed: enabled
                  ? () => _batchCheckUpdate(context, provider)
                  : null,
            ),
            BookshelfToolbarAction(
              label: '分組',
              icon: Icons.folder_outlined,
              onPressed: enabled
                  ? () => _openSelectedBookGroups(provider)
                  : null,
            ),
            BookshelfToolbarAction(
              label: '分類與狀態',
              icon: Icons.category_outlined,
              onPressed: enabled ? () => _batchEditMetadata(provider) : null,
            ),
            BookshelfToolbarAction(
              label: '刪除',
              icon: Icons.delete_outline,
              destructive: true,
              onPressed: enabled
                  ? () => _showDeleteConfirm(context, provider)
                  : null,
            ),
          ],
        );
      },
    );
  }

  Future<void> _importLocalBooks(
    BuildContext context,
    BookshelfProvider provider,
    List<String> paths, {
    List<String> rejected = const [],
  }) async {
    final messenger = ScaffoldMessenger.of(context);
    if (paths.isEmpty) {
      // 選到的檔都被副檔名篩掉：什麼都沒匯入，還是要告訴讀者少了哪幾本。
      messenger.showSnackBar(
        SnackBar(
          content: UiText(localBookImportMessage(added: 0, failed: rejected)),
        ),
      );
      return;
    }
    final progress = ValueNotifier<({String label, double? value})>((
      label: '正在匯入…',
      value: null,
    ));
    final dialog = showClosableAppAlert<void>(
      context: context,
      barrierDismissible: false,
      builder: (context, _) => PopScope(
        canPop: false,
        child: AppAlert<void>(
          title: '加入本地書',
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (context, value, _) =>
                SyncProgressView(value: value.value, label: value.label),
          ),
          actions: const [],
        ),
      ),
    );
    String message = '匯入失敗';
    try {
      final result = await provider.importLocalBookPaths(
        paths,
        askUpdate: (existing) => askLocalBookUpdate(context, existing),
        onProgress: (done, total) => progress.value = (
          label: '第 $done／$total 本',
          value: total <= 0 ? null : done / total,
        ),
      );
      message = localBookImportMessage(
        added: result.added,
        failed: [...rejected, ...result.failed],
      );
    } catch (e) {
      message = failureMessage('匯入', e);
    } finally {
      dialog.close();
      await dialog.closed;
      progress.dispose();
    }
    messenger.showSnackBar(SnackBar(content: UiText(message)));
  }

  /// 貼一本書的詳情頁網址：夜讀用對得上這個網站的書源抓詳情，找到後打開
  /// 書籍詳情，加不加入由讀者在詳情頁決定（同外部連結，ADR 0086、0090）。
  Future<void> _showAddBookUrlDialog(BuildContext context) async {
    final url = await showStatefulAppAlert<String>(
      context: context,
      fieldTexts: const [''],
      builder: (dialogContext, _, fields) {
        void submit() => Navigator.of(dialogContext).pop(fields.single.text);
        return AppAlert<bool>(
          title: '貼上書的網址',
          content: TextField(
            controller: fields.single,
            autofocus: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'https://'),
            onSubmitted: (_) => submit(),
          ),
          actions: const [
            AppAlertAction(label: '取消', value: false),
            AppAlertAction(label: '加入', value: true, isDefault: true),
          ],
          onAction: (confirmed) =>
              confirmed ? submit() : Navigator.of(dialogContext).pop(),
        );
      },
    );
    final link = url?.trim() ?? '';
    if (link.isEmpty || !context.mounted) return;
    await AssociationHandlerService().addBookFromPaste(context, link);
  }

  Future<void> _showImportBookshelfUrlDialog(
    BuildContext context,
    BookshelfProvider provider,
  ) async {
    // 確認時把網址作為結果帶回；輸入框控制器由提示框擁有。
    final url = await showStatefulAppAlert<String>(
      context: context,
      fieldTexts: const [''],
      builder: (dialogContext, _, fields) {
        void submit() => Navigator.of(dialogContext).pop(fields.single.text);
        return AppAlert<bool>(
          title: '從網址匯入書架',
          content: TextField(
            controller: fields.single,
            autofocus: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'https://'),
            onSubmitted: (_) => submit(),
          ),
          actions: const [
            AppAlertAction(label: '取消', value: false),
            AppAlertAction(label: '匯入', value: true, isDefault: true),
          ],
          onAction: (confirmed) =>
              confirmed ? submit() : Navigator.of(dialogContext).pop(),
        );
      },
    );
    final trimmed = url?.trim() ?? '';
    if (trimmed.isEmpty || !context.mounted) return;
    try {
      final file = await BookshelfExchangeService.parse(
        await BookshelfExchangeService().fetchText(trimmed),
      );
      if (!context.mounted) return;
      final message = await importBookshelfFile(context, file);
      await provider.loadBooks();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(failureMessage('書架網址匯入', e))));
    }
  }

  Future<void> _handleBookshelfImport(BuildContext context) async {
    final path = await AppFileSelectionService.instance
        .pickBookshelfImportPath();
    if (path == null || !context.mounted) return;
    try {
      final file = await BookshelfExchangeService.parse(
        await readImportTextFile(path),
      );
      if (!context.mounted) return;
      final message = await importBookshelfFile(context, file);
      if (!context.mounted) return;
      unawaited(context.read<BookshelfProvider>().loadBooks());
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(failureMessage('匯入', e))));
    }
  }

  Future<void> _handleBookshelfExport(
    BuildContext context,
    BookshelfProvider provider,
  ) async {
    try {
      await BookshelfExchangeService().shareBookshelf(books: provider.books);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('書架已匯出')));
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(failureMessage('匯出', e))));
    }
  }

  Future<void> _batchCheckUpdate(
    BuildContext context,
    BookshelfProvider provider,
  ) async {
    try {
      final results = await _runBatchAction(
        _BookshelfBatchAction.checkUpdate,
        provider.batchCheckUpdate,
      );
      if (results == null) return;
      final updated = results.where((result) => result.hasUpdate).length;
      final chapters = results.fold<int>(
        0,
        (sum, result) => sum + result.newChapterCount,
      );
      final failed = results.where((result) => result.failed).length;
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: UiText('檢查完成：$updated 本有更新、$chapters 個新章節、$failed 本失敗'),
        ),
      );
      _exitEditMode();
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(failureMessage('批次檢查更新', e))));
    }
  }

  Future<T?> _runBatchAction<T>(
    _BookshelfBatchAction action,
    Future<T> Function(Set<String> urls) operation,
  ) async {
    if (_batchAction != null || _selectedUrls.isEmpty) return null;
    final selectedUrls = Set<String>.from(_selectedUrls);
    setState(() => _batchAction = action);
    try {
      return await operation(selectedUrls);
    } finally {
      if (mounted) {
        setState(() => _batchAction = null);
      }
    }
  }

  String _batchProgressTitle(BookshelfProvider provider) {
    return switch (_batchAction) {
      _BookshelfBatchAction.checkUpdate =>
        provider.updatingCount > 0
            ? '正在檢查更新（剩 ${provider.updatingCount} 本）'
            : '正在整理更新結果…',
      _BookshelfBatchAction.delete => '正在刪除…',
      null => '已選擇 ${_selectedUrls.length} 本',
    };
  }

  Widget _buildListView(
    BookshelfProvider provider,
    List<Book> books,
    double topInset,
    double bottomInset,
  ) {
    final padding = ReadableWidth.cardInsetOf(context)
        .copyWith(top: topInset, bottom: bottomInset);
    // 自訂排序時長按拖曳換位置，不開情境選單；其餘操作走「選取」。多選時
    // 仍是同一個清單、只關掉拖曳：換成另一種清單會丟掉捲動位置，書卡也會
    // 重建，勾選圈直接冒出來而不是滑進來。
    if (provider.sortMode == BookshelfSortMode.custom) {
      return ReorderableListView.builder(
        padding: padding,
        itemCount: books.length,
        // 拖曳的起點自己包（見下面），多選時關掉；預設的會依開關換外層
        // 元件，書卡跟著重建。
        buildDefaultDragHandles: false,
        onReorderStart: (_) => AppHaptics.lift(),
        onReorderEnd: (_) => AppHaptics.snap(),
        onReorderItem: (oldIndex, newIndex) {
          // 清單裡可能還有淡出中的書（已不在書架上）：照書換算成書架上的
          // 位置。
          // 照「拖到哪一本前面」換算成整個書架的位置：篩選中只畫了一部分的
          // 書，淡出中的書也不在書架上。
          final shown = [...books];
          final moved = shown.removeAt(oldIndex);
          final from = provider.books.indexWhere(
            (book) => book.bookUrl == moved.bookUrl,
          );
          if (from < 0) return;
          final rest = [...provider.books]..removeAt(from);
          int indexInRest(Book book) =>
              rest.indexWhere((other) => other.bookUrl == book.bookUrl);
          final next = shown
              .skip(newIndex)
              .where((book) => indexInRest(book) >= 0)
              .firstOrNull;
          final previous = shown
              .take(newIndex)
              .where((book) => indexInRest(book) >= 0)
              .lastOrNull;
          final to = next != null
              ? indexInRest(next)
              : previous == null
              ? 0
              : indexInRest(previous) + 1;
          // reorderBooks 在第一個 await 之前就換好清單順序；清單本身已經把
          // 書卡放到定位，採用新順序，不再播換位動畫。
          unawaited(provider.reorderBooks(from, to));
          _motion.accept([
            for (final book in provider.shownBooks) book.bookUrl,
          ]);
        },
        // 預設的拖曳外觀會在卡片外距外畫出方形陰影，改成只微微放大。
        proxyDecorator: (child, _, animation) => ScaleTransition(
          scale: Tween<double>(begin: 1, end: 1.03).animate(
            CurvedAnimation(parent: animation, curve: AppMotion.menuCurve),
          ),
          child: Material(type: MaterialType.transparency, child: child),
        ),
        itemBuilder: (context, index) => ReorderableDelayedDragStartListener(
          key: ValueKey(books[index].bookUrl),
          index: index,
          enabled: !_isMultiSelect,
          child: _buildListCard(
            provider,
            books[index],
            reorderable: true,
            index: index,
            count: books.length,
          ),
        ),
      );
    }
    return ListView.builder(
      padding: padding,
      itemCount: books.length,
      // 每張書卡外面的 BookshelfMotionItem 已經自成一個繪製層，清單不再
      // 多包一層：少一層要合成，開 App 建清單那一格也少建一些。
      addRepaintBoundaries: false,
      itemBuilder: (context, index) => _buildListCard(
        provider,
        books[index],
        index: index,
        count: books.length,
      ),
    );
  }

  Widget _buildListCard(
    BookshelfProvider provider,
    Book shown, {
    bool reorderable = false,
    required int index,
    required int count,
  }) {
    final selecting = _isMultiSelect;
    final merged = ShelfLook.mergedList.value;
    // 書卡不設左滑動作（使用者 2026-10-23 決定，DESIGN.md「否決過的方向」）：
    // 檢查更新、移出書架從長按選單走。
    final card = Padding(
      padding: EdgeInsets.only(bottom: merged ? 0 : AppSpacing.sm),
      // 書架重讀時只有這本書看得到的內容變了才重建這張書卡；點開、長按
      // 在按下時才讀書架上現在的那本（閱讀位置這些看不到的欄位可能已經
      // 換過）。
      child: ValueListenableBuilder<Book>(
        valueListenable: provider.bookListenable(shown),
        builder: (context, book, _) => _UpdateBadgeOf(
          badges: provider.updateBadges,
          bookUrl: book.bookUrl,
          builder: (badge) => BookshelfListCard(
            book: book,
            classification: provider.classificationOf(book),
            taxonomy: provider.taxonomy,
            radius: merged
                ? BookshelfListCard.mergedRadius(index: index, count: count)
                : null,
            updateBadge: selecting ? null : badge,
            selecting: selecting,
            selected: _selectedUrls.contains(book.bookUrl),
            onTap: () => selecting
                ? _toggleSelected(book)
                : _openBook(provider.current(book)),
            onLongPress: selecting || reorderable
                ? null
                : (rect) => _showBookMenu(
                    provider,
                    provider.current(book),
                    rect,
                    grid: false,
                  ),
          ),
        ),
      ),
    );
    // 換位動畫的那一層也包在這一塊裡：書卡在骨架底下準備時不會移動，一幀
    // 建一塊時（[CoverReveal.paced]）建清單那一格每一列只建佔位，跟書卡一起
    // 輪到時才建。
    return CoverRevealSlot(
      placeholderBuilder: (context) => SizedBox(
        width: double.infinity,
        height:
            BookshelfListCard.cardHeightFor(MediaQuery.textScalerOf(context)) +
            (merged ? 0 : AppSpacing.sm),
        child: ColoredBox(color: Skeleton.colorOf(context)),
      ),
      child: BookshelfMotionItem(
        id: shown.bookUrl,
        motion: _motion,
        child: card,
      ),
    );
  }

  Widget _buildGridView(
    BookshelfProvider provider,
    List<Book> books,
    double topInset,
    double bottomInset,
  ) {
    // 平板上和其他分頁一樣收在內容欄裡，左右和分頁列切齊。
    final side = ReadableWidth.cardInsetOf(context);
    final width = MediaQuery.sizeOf(context).width - side.horizontal;
    final columns = BookshelfGridTile.columnsFor(width);
    final cellWidth = BookshelfGridTile.cellWidthFor(width, columns);
    return GridView.builder(
      padding: side.copyWith(top: topInset, bottom: bottomInset),
      // 每格外面的 BookshelfMotionItem 已經自成一個繪製層，不再多包一層；
      // 格狀書卡沒有要捲出畫面也留著的狀態（按壓回饋是 PressScale，不是
      // InkWell），不包保留狀態的那一層。開 App 建清單那一格少建一些。
      addRepaintBoundaries: false,
      addAutomaticKeepAlives: false,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        // 列高依格寬與系統字級算出，兩行書名放大時也放得下。
        mainAxisExtent: BookshelfGridTile.heightFor(
          cellWidth,
          MediaQuery.textScalerOf(context),
        ),
        crossAxisSpacing: BookshelfGridTile.columnGap,
        mainAxisSpacing: AppSpacing.md,
      ),
      itemCount: books.length,
      itemBuilder: (context, index) {
        final shown = books[index];
        // 換位動畫的那一層也包在這一塊裡：書卡在骨架底下準備時不會移動，
        // 一幀建一塊時（[CoverReveal.paced]）建清單那一格每一格只建佔位，
        // 跟書卡一起輪到時才建。
        return CoverRevealSlot(
          placeholderBuilder: (context) =>
              ColoredBox(color: Skeleton.colorOf(context)),
          child: BookshelfMotionItem(
            id: shown.bookUrl,
            motion: _motion,
            // 書架重讀時只有這本書看得到的內容變了才重建這張書卡；點開、
            // 長按在按下時才讀書架上現在的那本（閱讀位置這些看不到的欄位
            // 可能已經換過）。
            child: ValueListenableBuilder<Book>(
              valueListenable: provider.bookListenable(shown),
              builder: (context, book, _) => _UpdateBadgeOf(
                badges: provider.updateBadges,
                bookUrl: book.bookUrl,
                builder: (badge) => BookshelfGridTile(
                  book: book,
                  classification: provider.classificationOf(book),
                  taxonomy: provider.taxonomy,
                  updateBadge: badge,
                  selecting: _isMultiSelect,
                  selected: _selectedUrls.contains(book.bookUrl),
                  onTap: () => _isMultiSelect
                      ? _toggleSelected(book)
                      : _openBook(provider.current(book)),
                  onLongPress: _isMultiSelect
                      ? null
                      : (rect) => _showBookMenu(
                          provider,
                          provider.current(book),
                          rect,
                          grid: true,
                        ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Telegram 長按預覽：書籍浮起，旁邊列出這本書可用的動作。
  Future<void> _showBookMenu(
    BookshelfProvider provider,
    Book book,
    Rect sourceRect, {
    required bool grid,
  }) async {
    final busy = _batchAction != null;
    final preview = grid
        ? BookCoverWidget(
            bookName: context.zh(book.name),
            bookUrl: book.bookUrl,
            kind: book.bookKind,
            author: book.author,
            coverUrl: UnifiedCovers.coverOf(book),
            fallbackCoverUrl: UnifiedCovers.fallbackCoverOf(book),
            origin: book.origin,
            width: sourceRect.width,
            height: sourceRect.height,
            borderRadius: AppRadius.cardXs,
          )
        : BookshelfListCard(book: book);
    final action = await showContextPreviewMenu<_BookMenuAction>(
      context: context,
      sourceRect: sourceRect,
      preview: preview,
      previewRadius: grid ? AppRadius.cardXs : AppGrouped.cardRadius,
      entries: [
        const GlassMenuItem(
          value: _BookMenuAction.detail,
          label: '書籍詳情',
          icon: Icons.info_outline,
        ),
        const GlassMenuItem(
          value: _BookMenuAction.readingStatus,
          label: '閱讀狀態',
          icon: Icons.checklist_rounded,
        ),
        const GlassMenuItem(
          value: _BookMenuAction.shelfStatus,
          label: '連載狀態',
          icon: Icons.auto_stories_outlined,
        ),
        const GlassMenuItem(
          value: _BookMenuAction.select,
          label: '選取',
          icon: Icons.check_circle_outline,
        ),
        const GlassMenuItem(
          value: _BookMenuAction.addToGroup,
          label: '加入分組',
          icon: Icons.folder_outlined,
        ),
        // 本地書沒有更新可查，兩項灰著留在原位（ADR 0059）。
        const GlassMenuDivider(),
        GlassMenuItem(
          value: _BookMenuAction.checkUpdate,
          label: '檢查更新',
          icon: Icons.update,
          enabled: !book.isLocal && !busy,
        ),
        GlassMenuItem(
          value: _BookMenuAction.autoUpdate,
          label: '自動檢查更新',
          icon: Icons.autorenew_rounded,
          checked: !book.isLocal && book.canUpdate,
          toggle: true,
          enabled: !book.isLocal,
        ),
        const GlassMenuDivider(),
        const GlassMenuItem(
          value: _BookMenuAction.remove,
          label: '移出書架',
          icon: Icons.delete_outline,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _BookMenuAction.detail:
        _openDetail(book);
      case _BookMenuAction.readingStatus:
        final picked = await showReadingStatusSheet(
          context,
          recordName: book.recordName,
          bookUrl: book.bookUrl,
          bookName: book.name,
        );
        if (picked != null && mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: UiText('已標記為 ${picked.label}')));
        }
      case _BookMenuAction.shelfStatus:
        final picked = await showShelfStatusPicker(
          context,
          initial: BookStatusInference.statusOf(
            book,
            tags: provider.classificationOf(book)?.tags ?? const [],
            taxonomy: provider.taxonomy,
          ),
        );
        if (picked != null && mounted) {
          final saved = await provider.setShelfStatus(book, picked);
          if (!mounted) return;
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(
              SnackBar(
                content: UiText(saved ? '已設定為 ${picked.label}' : '設定狀態失敗'),
              ),
            );
        }
      case _BookMenuAction.select:
        _enterEditMode(book);
      case _BookMenuAction.addToGroup:
        await _openBookGroups(provider, [book]);
      case _BookMenuAction.checkUpdate:
        await _checkUpdateOne(provider, book);
      case _BookMenuAction.autoUpdate:
        await _toggleAutoUpdate(provider, book);
      case _BookMenuAction.remove:
        await _confirmRemoveOne(provider, book);
    }
  }

  /// 正在單獨檢查更新的書；同一本進行中時忽略重複觸發。
  final Set<String> _singleBookBusy = <String>{};

  Future<void> _checkUpdateOne(BookshelfProvider provider, Book book) async {
    if (_batchAction != null || !_singleBookBusy.add(book.bookUrl)) return;
    final messenger = ScaffoldMessenger.of(context);
    final name = context.zh(book.name);
    // 書源慢時要好幾秒才有結果，先告訴使用者已經開始。同一條提示在結果
    // 回來時換字（淡換，AppMotion.fade），不收起再開一條：兩條各自的
    // 出場、入場在 Material 的 50ms 淡入淡出裡是最後一大步，看起來是閃
    // 一下。檢查很久時提示先自己收起，結果回來再開一條新的。
    final status = ValueNotifier<String>('正在檢查《$name》…');
    final toast = messenger.showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 30),
        content: ValueListenableBuilder<String>(
          valueListenable: status,
          builder: (_, text, _) => AnimatedSwitcher(
            duration: AppMotion.fade,
            switchInCurve: AppMotion.fadeCurve,
            switchOutCurve: AppMotion.fadeCurve,
            child: KeyedSubtree(key: ValueKey(text), child: UiText(text)),
          ),
        ),
      ),
    );
    var closed = false;
    Timer? hideTimer;
    unawaited(
      toast.closed.whenComplete(() {
        closed = true;
        hideTimer?.cancel();
        status.dispose();
      }),
    );
    void finish(String message) {
      if (closed) {
        messenger.showSnackBar(SnackBar(content: UiText(message)));
        return;
      }
      status.value = message;
      // 結果看 4 秒就收（`docs/design/components.md`「提示」）。提示若先
      // 被別條換掉或自己收起，收掉的是別條，所以關掉時取消這個計時器。
      hideTimer = Timer(const Duration(seconds: 4), () {
        if (!closed && messenger.mounted) messenger.hideCurrentSnackBar();
      });
    }

    try {
      // 單本檢查不佔多選工具列的進度（那是批次才有），也不通知整頁；
      // 目錄寫回資料庫後重讀，讓書卡換上新的章節數與進度線。
      final result = await provider.checkBookUpdate(book);
      await provider.loadBooks();
      finish(
        result.failed
            ? '《$name》檢查更新失敗'
            : result.hasUpdate
            ? '《$name》有 ${result.newChapterCount} 個新章節'
            : '《$name》沒有新章節',
      );
    } catch (e) {
      finish(failureMessage('檢查更新', e));
    } finally {
      _singleBookBusy.remove(book.bookUrl);
    }
  }

  Future<void> _toggleAutoUpdate(BookshelfProvider provider, Book book) async {
    final messenger = ScaffoldMessenger.of(context);
    final name = context.zh(book.name);
    final enable = !book.canUpdate;
    try {
      await provider.setBookCanUpdate(book, enable);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: UiText(enable ? '《$name》恢復自動檢查更新' : '《$name》不再自動檢查更新'),
          ),
        );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: UiText(failureMessage('設定', e))),
      );
    }
  }

  Future<void> _confirmRemoveOne(BookshelfProvider provider, Book book) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '把《${book.name}》移出書架？',
      // 本地書在夜讀資料夾裡的那份原檔也會刪掉（BookStorageService）。
      message: book.isLocal ? '夜讀裡的這份原檔與封面一起刪除。' : '下載的正文與封面一起刪除。',
      confirmLabel: '移出',
      destructive: true,
      irreversible: book.isLocal,
    );
    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await provider.deleteBook(book.bookUrl);
      if (!mounted) return;
      setState(() => _selectedUrls.remove(book.bookUrl));
      messenger.showSnackBar(const SnackBar(content: UiText('已移出書架')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: UiText(failureMessage('移出書架', e))),
      );
    }
  }

  void _openDetail(Book book) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => BookDetailPage(book: book)),
    );
  }

  Future<void> _pickLocalBook(BookshelfProvider provider) async {
    final selection = await AppFileSelectionService.instance
        .pickLocalBookPaths();
    if (!mounted) return;
    if (selection.paths.isEmpty && selection.rejected.isEmpty) return;
    await _importLocalBooks(
      context,
      provider,
      selection.paths,
      rejected: selection.rejected,
    );
  }

  /// 加入本地漫畫（ADR 0052）：選一個作品資料夾，複製進 App、每話整理成
  /// 一個 CBZ。進度框點外面、按返回都關不掉，寫著複製或整理到第幾個。
  Future<void> _pickLocalComic(BookshelfProvider provider) async {
    final messenger = ScaffoldMessenger.of(context);
    final temp = await AppStoragePaths.temporaryDir();
    final staging = p.join(
      temp.path,
      'comic_import',
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    if (!mounted) return;
    final progress = ValueNotifier<({String label, double? value})>((
      label: '選好資料夾後開始複製…',
      value: null,
    ));
    final dialog = showClosableAppAlert<void>(
      context: context,
      barrierDismissible: false,
      builder: (context, _) => PopScope(
        canPop: false,
        child: AppAlert<void>(
          title: '加入本地漫畫',
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (context, value, _) =>
                SyncProgressView(value: value.value, label: value.label),
          ),
          actions: const [],
        ),
      ),
    );
    String message;
    try {
      final folder = await ComicFolderPicker.pick(
        dest: staging,
        onProgress: (done, total) =>
            progress.value = (label: '複製中 $done／$total', value: done / total),
      );
      if (folder == null) {
        message = '';
      } else {
        final book = await provider.importLocalComic(
          folder,
          onProgress: (done, total) => progress.value = (
            label: '整理第 $done／$total 話',
            value: done / total,
          ),
        );
        message = book == null ? '這個資料夾裡沒有漫畫' : '已加入《${book.name}》';
      }
    } catch (error) {
      message = failureMessage('加入本地漫畫', error);
    } finally {
      dialog.close();
      await dialog.closed;
      progress.dispose();
      final dir = Directory(staging);
      if (await dir.exists()) await dir.delete(recursive: true);
    }
    if (message.isNotEmpty) {
      messenger.showSnackBar(SnackBar(content: UiText(message)));
    }
  }

  /// 書源管理在還沒有書源時，頁面中央就是匯入按鈕。
  void _openSourceManager() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SourceManagerPage()),
    );
  }

  void _openSearch() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SearchPage()),
    );
  }

  Future<void> _openBook(Book book) async {
    // 閱讀器只改了這本書的進度，不會通知書架；回來時要重排（最近閱讀）並更新
    // 進度線。記成「露出來要重讀」，和閱讀期間下載完成的重讀併成一次，返回
    // 動畫播完才做（didPopNext，ADR 0018）。
    context.read<BookshelfProvider>().reloadWhenUncovered();
    await Navigator.push(
      context,
      BookOpenRoute(book: book, openTarget: ReaderOpenTarget.resume(book)),
    );
  }

  Future<void> _showDeleteConfirm(
    BuildContext context,
    BookshelfProvider p,
  ) async {
    final selectedUrls = Set<String>.from(_selectedUrls);
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除 ${selectedUrls.length} 本書？',
      // 本地書在夜讀資料夾裡的那份原檔也會刪掉（BookStorageService）。
      message: p.books.any((b) => selectedUrls.contains(b.bookUrl) && b.isLocal)
          ? '下載的正文、封面與本地書在夜讀裡的原檔一起刪除。'
          : '下載的正文與封面一起刪除。',
      confirmLabel: '刪除',
      destructive: true,
      irreversible: true,
    );
    if (!confirmed || !mounted) return;
    final messenger = ScaffoldMessenger.of(this.context);
    try {
      // 走批次作業：工具列顯示進度、期間停用，不能再按刪除或下載。
      await _runBatchAction(_BookshelfBatchAction.delete, p.deleteBooks);
      if (!mounted) return;
      _exitEditMode();
      messenger.showSnackBar(
        SnackBar(content: UiText('已刪除 ${selectedUrls.length} 本書')),
      );
    } catch (e) {
      if (!mounted) return;
      // 中途失敗時，已刪掉的書不再留在選取裡。
      final remaining = p.books.map((book) => book.bookUrl).toSet();
      setState(() => _selectedUrls.retainAll(remaining));
      messenger.showSnackBar(
        SnackBar(content: UiText(failureMessage('刪除', e))),
      );
    }
  }
}

/// 只在這本書的角標變了才重建書卡：書架檢查結束、角標出現與消失時，其他
/// 書卡與整個書架都不動（ADR 0018）。
class _UpdateBadgeOf extends StatefulWidget {
  const _UpdateBadgeOf({
    required this.badges,
    required this.bookUrl,
    required this.builder,
  });

  final ValueListenable<Map<String, BookUpdateCheckResult>> badges;
  final String bookUrl;
  final Widget Function(BookUpdateCheckResult? badge) builder;

  @override
  State<_UpdateBadgeOf> createState() => _UpdateBadgeOfState();
}

class _UpdateBadgeOfState extends State<_UpdateBadgeOf> {
  BookUpdateCheckResult? _badge;

  @override
  void initState() {
    super.initState();
    _badge = widget.badges.value[widget.bookUrl];
    widget.badges.addListener(_onBadges);
  }

  @override
  void didUpdateWidget(_UpdateBadgeOf oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.badges, widget.badges)) {
      oldWidget.badges.removeListener(_onBadges);
      widget.badges.addListener(_onBadges);
    }
    _badge = widget.badges.value[widget.bookUrl];
  }

  @override
  void dispose() {
    widget.badges.removeListener(_onBadges);
    super.dispose();
  }

  void _onBadges() {
    final badge = widget.badges.value[widget.bookUrl];
    if (identical(badge, _badge)) return;
    setState(() => _badge = badge);
  }

  @override
  Widget build(BuildContext context) => widget.builder(_badge);
}
