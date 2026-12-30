import 'dart:async';
import 'dart:io';

import 'package:night_reader/core/background_work/background_work.dart';

import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/core/storage/import_text_file.dart';
import 'package:night_reader/core/comic/comic_folder_picker.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:path/path.dart' as p;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/widgets/painted_ahead.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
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
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_group_sheets.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_menu_shortcuts.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_motion.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_skeleton.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/widgets/book/remove_from_shelf.dart';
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
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';

enum _BookshelfBatchAction { checkUpdate, delete }

/// 一次加入好幾個本地書的結果，寫給讀者看：全成功、部分失敗或全失敗，書架上
/// 本來就有的另外說「已在書架」。
/// [failed] 是失敗的檔名（不含副檔名）和原因（`檔名：原因`），[existing]
/// 是本來就在書架上的書名。
@visibleForTesting
String localBookImportMessage({
  required int added,
  required List<String> failed,
  List<String> existing = const [],
}) {
  final already = existing.isEmpty
      ? null
      : '${existing.map((name) => '《$name》').join('、')}已在書架';
  if (failed.isEmpty) {
    if (already == null) return added == 1 ? '已加入書架' : '已加入 $added 本';
    return added == 0 ? already : '已加入 $added 本，$already';
  }
  final names = failed.join('、');
  final lead = added == 0
      ? '匯入失敗：$names'
      : '已加入 $added 本，${failed.length} 本失敗：$names';
  return already == null ? lead : '$lead；$already';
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
  select,
  export,
  search,
  addLocal,
  addLocalComic,
  addBookUrl,
  importUrl,
  importFile,
}

/// [groupId] 是 null 時顯示全部分組。
class _GroupChoice {
  const _GroupChoice(this.groupId);

  final int? groupId;
}

/// 「整理」第二層最後一項：打開分組管理。
enum _GroupMenuAction { manage }

/// 長按書籍的情境選單項目。
enum _BookMenuAction {
  detail,
  select,
  addToGroup,
  checkUpdate,
  autoUpdate,
  remove,
}

/// 書架頁首會跟著變的書架狀態：多選時左邊的「全選／全不選」看目前畫面上
/// 有幾本。整理與加入選單的項目在打開時才讀書架，不必隨書架通知重建頁首。
typedef _ShelfHeaderState = ({int shownCount});

/// 一張書卡除了書的內容以外，畫面取決於哪些；都沒變就沿用上次那一個。
/// 書移出又加回來時 [book] 會換成新的一個，那時要重建才聽得到之後的變化。
typedef _ShelfCardLook = ({
  Object id,
  ValueListenable<Book> book,
  bool grid,
  BorderRadius? radius,
  bool selecting,
  bool selected,
});

/// 書架主體看起來會變的狀態：書卡內容由書卡自己聽（[bookListenable]），
/// 這裡只管畫哪幾本、用哪種版面與排序，以及骨架、錯誤與空書架的說明。
typedef _ShelfBodyState = ({
  List<Object> shownIds,
  bool hasBooks,
  bool isLoading,
  bool isGridView,
  bool mergedList,
  BookshelfSortMode sortMode,
  int? lastBookCount,
  List<ShelfSkeletonTitle> lastShelfTitles,
  String? loadErrorMessage,
  BookSourceKind? kindFilter,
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

  /// 這次檢查更新按了「結束」，等正在查的那本查完。
  bool _endingCheck = false;
  bool _exportingShelf = false;

  /// 拖動而改成自訂排序之前的排序方式；null 是沒有拖動過，或之後又換過。
  /// 清單照它當作沒換排序（[_shownSort]）：書已經放在定位，不整頁交叉淡
  /// 化、捲動位置也留著；復原時那幾本滑回去。
  BookshelfSortMode? _draggedFrom;

  Object _shownSort(BookshelfProvider provider) {
    if (provider.sortMode != BookshelfSortMode.custom) _draggedFrom = null;
    return _draggedFrom ?? provider.sortMode;
  }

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

  /// 畫好的書卡（以 bookUrl 辨識）與當時的樣子，見 [_keptCard]。
  final Map<String, (_ShelfCardLook, Widget)> _cards = {};

  /// 清單重建時（換分組、移出的書淡完、勾選別本），樣子沒變的書卡沿用上次
  /// 那一個，只建新露出來的與真的變了的（ADR 0029、0037）。書的內容不算在
  /// [look] 裡：書卡自己聽 [BookshelfProvider.bookListenable]。
  Widget _keptCard(Book shown, _ShelfCardLook look, Widget Function() build) {
    if (_cards[shown.bookUrl] case (final kept, final card) when kept == look) {
      return card;
    }
    final card = build();
    _cards[shown.bookUrl] = (look, card);
    return card;
  }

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
    _dismissSortNotice();
    _dismissSortFailure?.call();
    appRouteObserver.unsubscribe(this);
    unawaited(_hasSourcesSub?.cancel());
    _motion.dispose();
    super.dispose();
  }

  /// 進編輯模式那一格整頁的書卡都要換成選取的樣子；底部工具列那一格還在
  /// 畫面外，下一格開始滑進來時才建。
  final _toolbarLater = RowBatch(first: 0, perFrame: 1);

  /// 編輯中由底部工具列取代浮動分頁列，主頁同時鎖住左右換頁。
  void _enterEditMode([Book? first]) {
    unawaited(_toolbarLater.begin());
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
                      // 同網址換書時也要放掉舊拖動，重新綁定新書卡。
                      shownIds: provider.shownBooks
                          .map(provider.bookDragId)
                          .toList(),
                      hasBooks: provider.books.isNotEmpty,
                      isLoading: provider.isLoading,
                      isGridView: provider.isGridView,
                      mergedList: ShelfLook.mergedList.value,
                      sortMode: provider.sortMode,
                      lastBookCount: provider.lastBookCount,
                      lastShelfTitles: provider.lastShelfTitles,
                      loadErrorMessage: provider.loadErrorMessage,
                      kindFilter: provider.activeKindFilter,
                    ),
                    shouldRebuild: (before, after) =>
                        !listEquals(before.shownIds, after.shownIds) ||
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
                        before.kindFilter != after.kindFilter,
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
                    switchOutCurve: AppMotion.exitCurve,
                    // 跟分頁列一樣從畫面外滑上來，不淡（ADR 0022）。
                    transitionBuilder: GlassSlide.fromBottom(slot.bottom),
                    child: _isMultiSelect
                        ? LaterRow(
                            key: const ValueKey('bookshelf-edit-toolbar'),
                            batch: _toolbarLater,
                            height: BookshelfEditToolbar.height,
                            child: _buildEditToolbar(provider),
                          )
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
        title: _selectedUrls.isEmpty ? '選取書籍' : '已選 ${_selectedUrls.length} 本',
        // 同書源管理的多選：左全選、右完成。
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
      GlassMenuItem(
        value: _ShelfMenuAction.sortFilter,
        label: '排序與篩選',
        submenu: true,
        shortcuts: BookshelfMenuShortcuts(
          choices: [
            for (final mode in const [
              BookshelfSortMode.recentRead,
              BookshelfSortMode.updateTime,
              BookshelfSortMode.bookName,
            ])
              _sortItem(provider, mode),
          ],
        ),
      ),
      GlassMenuItem(
        value: _ShelfMenuAction.groups,
        label: '分組',
        submenu: true,
        shortcuts: provider.groups.isEmpty
            ? null
            : BookshelfMenuShortcuts(
                choices: _groupItems(provider),
                pinFirst: true,
              ),
      ),
      const GlassMenuDivider(),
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

  GlassMenuItem<BookshelfSortMode> _sortItem(
    BookshelfProvider provider,
    BookshelfSortMode mode,
  ) => GlassMenuItem(
    value: mode,
    label: mode.label,
    checked: provider.sortMode == mode,
  );

  /// 第二層保留完整排序和類別篩選。
  List<GlassMenuEntry<Object>> _sortFilterEntries(BookshelfProvider provider) {
    return [
      for (final mode in BookshelfSortMode.values) _sortItem(provider, mode),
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
    await _onShelfMenuSelected(provider, value);
  }

  List<GlassMenuItem<_GroupChoice>> _groupItems(BookshelfProvider provider) {
    final active = provider.activeGroupId;
    return [
      GlassMenuItem(
        value: const _GroupChoice(null),
        label: '全部',
        checked: active == null,
      ),
      for (final group in provider.groups)
        GlassMenuItem(
          value: _GroupChoice(group.groupId),
          label: group.groupName,
          translate: false,
          checked: active == group.groupId,
        ),
    ];
  }

  Future<void> _openGroupsMenu(
    BuildContext buttonContext,
    BookshelfProvider provider,
  ) async {
    final value = await showGlassSubmenu<Object>(buttonContext, [
      ..._groupItems(provider),
      const GlassMenuDivider(),
      const GlassMenuItem(
        value: _GroupMenuAction.manage,
        label: '管理分組',
        icon: Icons.edit_note_outlined,
      ),
    ]);
    if (!mounted || value == null) return;
    await _onShelfMenuSelected(provider, value);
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
    // 捷徑與完整清單都等選單收完再換排序或類別，讓書架靜止後才重排（ADR 0037）。
    if (value is BookshelfSortMode || value is _KindFilterChoice) {
      await Future<void>.delayed(AppMotion.viewSwitchWait);
    }
    if (!mounted) return;
    switch (value) {
      case _GroupChoice(:final groupId):
        provider.setGroupFilter(groupId);
      case _GroupMenuAction.manage:
        await showShelfGroupsSheet(context, provider);
      case BookshelfSortMode mode:
        await _selectSort(provider, mode);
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
    final sort = _shownSort(provider);
    // 移出的書淡出期間仍在清單裡（已不在書架上，取上次畫的那一本）。
    final shelfBooks = provider.shownBooks;
    final shownUrls = _motion.update(
      [for (final book in shelfBooks) book.bookUrl],
      grid: grid,
      sort: sort,
      animate: animate,
    );
    final known = {
      ..._shownBooks,
      for (final book in shelfBooks) book.bookUrl: book,
    };
    final books = [for (final url in shownUrls) ?known[url]];
    _shownBooks = {for (final book in books) book.bookUrl: book};
    _cards.removeWhere((url, _) => !_shownBooks.containsKey(url));
    ShelfLook.setShelfOrder([for (final book in books) book.bookUrl]);
    // 載入失敗時已有的書照常顯示；只有什麼都沒有時才換成錯誤頁。
    if (books.isEmpty && provider.loadErrorMessage != null) {
      return Padding(
        padding: EdgeInsets.only(top: insets.top, bottom: insets.bottom),
        child: AppStateView(
          icon: Icons.error_outline_rounded,
          title: '書架載入失敗',
          description: provider.loadErrorMessage,
          tone: AppStateTone.error,
          actions: [
            AppStateAction(
              label: '重試',
              icon: Icons.refresh_rounded,
              onPressed: provider.loadBooks,
            ),
          ],
        ),
      );
    }
    // 書架上有書，只是目前選的分組或類別裡沒有：不畫成「書架還是空的」。
    if (books.isEmpty && provider.books.isNotEmpty) {
      final onlyGroup = provider.activeKindFilter == null;
      return Padding(
        padding: EdgeInsets.only(top: insets.top, bottom: insets.bottom),
        child: AppStateView(
          icon: Icons.filter_alt_off,
          title: onlyGroup ? '這個分組沒有書' : '沒有符合篩選的書',
          actions: [
            AppStateAction(
              label: '顯示全部',
              icon: Icons.clear_rounded,
              onPressed: () {
                provider.setGroupFilter(null);
                provider.setKindFilter(null);
              },
            ),
          ],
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
              actions: [
                AppStateAction(
                  label: '搜尋書籍',
                  icon: Icons.search_rounded,
                  onPressed: _openSearch,
                ),
              ],
            ),
            false => AppStateView(
              key: const ValueKey('no-sources'),
              icon: Icons.auto_stories_outlined,
              title: '書架還是空的',
              actions: [
                AppStateAction(
                  label: '匯入書源',
                  icon: Icons.download_rounded,
                  onPressed: _openSourceManager,
                ),
                AppStateAction(
                  label: '加入本地書籍',
                  icon: Icons.file_open_outlined,
                  onPressed: () => unawaited(_pickLocalBook(provider)),
                ),
              ],
            ),
          },
        ),
      );
    }
    // 編輯工具列佔用分頁列的位置，清單底部讓出的高度不變。
    final bottom = insets.bottom + _bottomGap(grid);
    // 下拉在背景檢查更新：不轉圈，檢查期間不會重複觸發。
    return RefreshIndicator.noSpinner(
      onRefresh: () => _pullToRefresh(provider),
      // 網格與列表互換、換排序方式時整頁交叉淡化。兩種檢視的封面大小、
      // 位置與捲動位置都不同；換排序時大半書卡的新位置在畫面外，逐本滑動
      // 對不上畫面外的書（只看得到畫面上的那幾本會突然消失）。整頁淡化
      // 較穩，也和 App 其他淡入淡出一致。
      child: AnimatedSwitcher(
        // 新清單先在畫面上建好、靜止一段，再照原本的時長交叉淡化：建整份
        // 清單的重工作落在畫面不動的那幾幀，動畫中不再重建（ADR 0037
        // 策略一）。前面那段靜止時新清單還看不出來，建好幾張書卡就先畫幾張
        // （[PaintedAhead]），字形不全擠在開始看得到的那一格做；兩邊都等這段
        // 過了才淡（`AppMotion.viewSwitchFade`）。
        duration: animate ? AppMotion.viewSwitchFade : Duration.zero,
        switchInCurve: PaintedAhead(AppMotion.viewSwitchInCurve),
        switchOutCurve: AppMotion.viewSwitchOutCurve,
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
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          // 手機忙、每格隔得久時，書卡照格數還沒補完就看得見了。
          child: RowsReadyWhenSeen(
            fade: animation,
            rows: _motion.newCards,
            child: InertUntilSeen(fade: animation, child: child),
          ),
        ),
        child: KeyedSubtree(
          key: ValueKey((grid, sort)),
          // 清單本身另外排一塊：一幀建一塊時（[CoverReveal.paced]），外層與
          // 清單（捲動、每一格的位置）分在不同幀建，之後才一張張建書卡。
          child: ShelfOrderScope(
            // 淡出中的那一份留著換掉之前的順序。
            order: ShelfLook.order,
            child: CoverRevealSlot(
              placeholder: const SizedBox.expand(),
              child: grid
                  // 自己一層：淡出中的那一份不跟著整頁重建，途中轉向或放大
                  // 字級時由它自己重算格高，書卡才放得下。
                  ? Builder(
                      builder: (context) => _buildGridView(
                        context,
                        provider,
                        books,
                        insets.top,
                        bottom,
                      ),
                    )
                  : _buildListView(provider, books, insets.top, bottom),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditToolbar(BookshelfProvider provider) {
    // 批次檢查的進度只重建工具列，不通知整頁與清單（ADR 0037 策略二）。
    return Selector<BookshelfProvider, int>(
      selector: (_, provider) => provider.updatingCount,
      builder: (context, _, _) {
        final enabled = _selectedUrls.isNotEmpty && _batchAction == null;
        return BookshelfEditToolbar(
          progressLabel: _batchAction == null
              ? null
              : _batchProgressTitle(provider),
          // 要上網查的都查完（或都是本地書）時沒有可結束的，不顯示。
          showEnd:
              _batchAction == _BookshelfBatchAction.checkUpdate &&
              provider.updatingCount > 0,
          onEnd: _endingCheck
              ? null
              : () => setState(() => _endingCheck = true),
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
              label: '移出書架',
              icon: Icons.delete_outline,
              destructive: true,
              onPressed: enabled
                  ? () => _confirmRemoveSelected(context, provider)
                  : null,
            ),
          ],
        );
      },
    );
  }

  /// 匯入時的進度框：點外面、按返回都關不掉。
  static (ValueNotifier<({String label, double? value})>, AppAlertHandle<void>)
  _showImportProgress(
    BuildContext context, {
    required String title,
    required String label,
  }) {
    final progress = ValueNotifier<({String label, double? value})>((
      label: label,
      value: null,
    ));
    final dialog = showClosableAppAlert<void>(
      context: context,
      barrierDismissible: false,
      builder: (context, _) => PopScope(
        canPop: false,
        child: AppAlert<void>(
          title: title,
          content: ValueListenableBuilder(
            valueListenable: progress,
            builder: (context, value, _) =>
                SyncProgressView(value: value.value, label: value.label),
          ),
          actions: const [],
        ),
      ),
    );
    return (progress, dialog);
  }

  Future<void> _importLocalBooks(
    BuildContext context,
    BookshelfProvider provider,
    List<String> paths, {
    List<String> rejected = const [],
  }) async {
    final notices = AppNotice.of(context);
    if (paths.isEmpty) {
      // 選到的檔都被副檔名篩掉：什麼都沒匯入，還是要告訴讀者少了哪幾本。
      notices.show(localBookImportMessage(added: 0, failed: rejected));
      return;
    }
    final (progress, dialog) = _showImportProgress(
      context,
      title: '加入本地書',
      label: '正在匯入…',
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
        existing: result.existing,
      );
    } catch (e) {
      message = failureMessage('匯入', e);
    } finally {
      dialog.close();
      await dialog.closed;
      progress.dispose();
    }
    notices.show(message);
  }

  /// 問一個網址的提示框。傳回填的網址；取消或點框外是 null。
  Future<String?> _askUrl(
    BuildContext context, {
    required String title,
    required String submitLabel,
  }) => showAppPrompt(
    context: context,
    title: title,
    submitLabel: submitLabel,
    hintText: 'https://',
    keyboardType: TextInputType.url,
  );

  /// 貼一本書的詳情頁網址：夜讀用對得上這個網站的書源抓詳情，找到後打開
  /// 書籍詳情，加不加入由讀者在詳情頁決定（同外部連結，ADR 0086、0090）。
  Future<void> _showAddBookUrlDialog(BuildContext context) async {
    final url = await _askUrl(context, title: '貼上書的網址', submitLabel: '加入');
    if (url == null || !context.mounted) return;
    await AssociationHandlerService().addBookFromPaste(context, url);
  }

  Future<void> _showImportBookshelfUrlDialog(
    BuildContext context,
    BookshelfProvider provider,
  ) async {
    final url = await _askUrl(context, title: '從網址匯入書架', submitLabel: '匯入');
    if (url == null || !context.mounted) return;
    try {
      final file = await BookshelfExchangeService.parse(
        await BookshelfExchangeService().fetchText(url),
      );
      if (!context.mounted) return;
      final message = await importBookshelfFile(context, file);
      await provider.loadBooks();
      if (!context.mounted) return;
      AppNotice.of(context).show(message);
    } catch (e) {
      if (!context.mounted) return;
      AppNotice.of(context).show(failureMessage('書架網址匯入', e));
    }
  }

  Future<void> _handleBookshelfImport(BuildContext context) async {
    try {
      final path = await AppFileSelectionService.instance
          .pickBookshelfImportPath();
      if (path == null || !context.mounted) return;
      final file = await BookshelfExchangeService.parse(
        await readImportTextFile(path),
      );
      if (!context.mounted) return;
      final message = await importBookshelfFile(context, file);
      if (!context.mounted) return;
      unawaited(context.read<BookshelfProvider>().loadBooks());
      AppNotice.of(context).show(message);
    } catch (e) {
      if (!context.mounted) return;
      AppNotice.of(context).show(failureMessage('匯入', e));
    }
  }

  Future<void> _handleBookshelfExport(
    BuildContext context,
    BookshelfProvider provider,
  ) async {
    if (_exportingShelf) return;
    _exportingShelf = true;
    try {
      await BookshelfExchangeService().shareBookshelf(books: provider.books);
      if (!context.mounted) return;
      AppNotice.of(context).show('已匯出書架');
    } on ResourceLimitException catch (error) {
      if (!context.mounted) return;
      await showAppAlert<void>(
        context: context,
        title: '無法匯出書架',
        message: '${error.message}\n換機請用「備份與同步」。備份含登入資料，請勿分享給他人。',
        actions: const [AppAlertAction(label: '關閉', value: null)],
      );
    } catch (e) {
      if (!context.mounted) return;
      AppNotice.of(context).show(failureMessage('匯出', e));
    } finally {
      _exportingShelf = false;
    }
  }

  Future<void> _batchCheckUpdate(
    BuildContext context,
    BookshelfProvider provider,
  ) async {
    try {
      final result = await _runBatchAction(
        _BookshelfBatchAction.checkUpdate,
        (urls) => provider.batchCheckUpdate(urls, ending: () => _endingCheck),
      );
      if (result == null) return;
      final (:results, :ended) = result;
      final updated = results.where((result) => result.hasUpdate).length;
      final chapters = results.fold<int>(
        0,
        (sum, result) => sum + result.newChapterCount,
      );
      final failed = results.where((result) => result.failed).length;
      if (!context.mounted) return;
      AppNotice.of(context).show(
        ended
            ? '已結束：查了 ${results.length} 本、$updated 本有更新、$failed 本失敗'
            : '$updated 本有更新、$chapters 個新章節、$failed 本失敗',
      );
      _exitEditMode();
    } catch (e) {
      if (!context.mounted) return;
      AppNotice.of(context).show(failureMessage('批次檢查更新', e));
    }
  }

  Future<T?> _runBatchAction<T>(
    _BookshelfBatchAction action,
    Future<T> Function(Set<String> urls) operation, {
    Set<String>? confirmedUrls,
  }) async {
    if (_batchAction != null || _selectedUrls.isEmpty) return null;
    final selectedUrls = confirmedUrls ?? Set<String>.from(_selectedUrls);
    setState(() {
      _batchAction = action;
      _endingCheck = false;
    });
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
        provider.updatingCount == 0
            ? '正在整理更新結果…'
            : _endingCheck
            ? backgroundWorkEnding
            : '正在檢查更新（剩 ${provider.updatingCount} 本）',
      _BookshelfBatchAction.delete => '正在移出…',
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
    final merged = ShelfLook.mergedList.value;
    return _dragToReorder(
      provider,
      books,
      look: merged
          ? const DragReorderLook.slices(inset: EdgeInsets.zero)
          : const DragReorderLook.card(
              inset: EdgeInsets.only(bottom: AppSpacing.sm),
            ),
      builder: (keys) => ListView.builder(
        padding: padding,
        itemCount: books.length,
        // 每張書卡外面的 BookshelfMotionItem 已經自成一個繪製層，清單不再
        // 多包一層：少一層要合成，開 App 建清單那一格也少建一些。
        addRepaintBoundaries: false,
        findChildIndexCallback: DragReorder.indexFinder(keys),
        itemBuilder: (context, index) => _buildListCard(
          provider,
          books[index],
          index: index,
          count: books.length,
        ),
      ),
    );
  }

  /// 長按拿起一本書，拖到新位置放下；沒移動就放開開情境選單。哪一種排序都
  /// 能拖，不是自訂的放下後改成自訂。多選時不能拖。
  Widget _dragToReorder(
    BookshelfProvider provider,
    List<Book> books, {
    required DragReorderLook look,
    DragReorderGrid? grid,
    required Widget Function(List<String> keys) builder,
  }) {
    return DragReorder(
      ids: books.map(provider.bookDragId).toList(),
      holdToDrag: !_isMultiSelect,
      look: look,
      grid: grid,
      onReorder: (move) => _moveBook(provider, move),
      child: builder([for (final book in books) book.bookUrl]),
    );
  }

  NoticeHandle? _sortNotice;
  VoidCallback? _stopWatchingSort;

  void _dismissSortNotice() {
    _stopWatchingSort?.call();
    _stopWatchingSort = null;
    _sortNotice?.close();
    _sortNotice = null;
  }

  int _sortSelections = 0;
  VoidCallback? _dismissSortFailure;

  Future<void> _selectSort(
    BookshelfProvider provider,
    BookshelfSortMode mode,
  ) async {
    final selection = ++_sortSelections;
    _dismissSortFailure?.call();
    await provider.setSortMode(mode);
    if (!mounted ||
        selection != _sortSelections ||
        provider.books.isEmpty ||
        provider.loadErrorMessage == null) {
      return;
    }
    // 接手失敗之後可能還在補讀。成功就只撤回這一則，包括排隊中的提示。
    final stop = _watchShelf(
      provider,
      expired: () => provider.loadErrorMessage == null,
      dismiss: () => _dismissSortFailure?.call(),
    );
    if (stop == null) return;
    final notice = AppNotice.of(context).show('排序更新失敗，請再選一次');
    _dismissSortFailure = () {
      _dismissSortFailure = null;
      stop();
      notice.close();
    };
  }

  /// 從放手就開始聽，避免存好時已經離開。暫時打開選單仍能復原。
  void _watchSortChange(BookshelfProvider provider) {
    final arrangement = provider.arrangement;
    _stopWatchingSort = _watchShelf(
      provider,
      expired: () =>
          !provider.canRestoreBookOrder || provider.arrangement != arrangement,
      dismiss: _dismissSortNotice,
    );
  }

  /// 整頁蓋住書架時動畫停下，切到別的分頁時主頁會排除書架焦點。
  VoidCallback? _watchShelf(
    BookshelfProvider provider, {
    required bool Function() expired,
    required VoidCallback dismiss,
  }) {
    final page = TickerMode.getValuesNotifier(context);
    final tab = Focus.maybeOf(context, createDependency: false);
    bool visible() =>
        page.value.enabled && tab?.descendantsAreFocusable != false;
    if (!visible()) return null;
    final changes = Listenable.merge([page, tab, provider]);
    void check() {
      if (!visible() || expired()) {
        dismiss();
      }
    }

    changes.addListener(check);
    return () => changes.removeListener(check);
  }

  Future<void> _moveBook(BookshelfProvider provider, ReorderMove move) async {
    // 放到新位置時上一次的復原就失效，不等這次寫完才收。
    _dismissSortNotice();
    final notices = AppNotice.of(context);
    final before = provider.arrangement;
    final becomesCustom = before.sortMode != BookshelfSortMode.custom;
    if (becomesCustom) _draggedFrom = before.sortMode;
    // moveBook 在第一個 await 之前就換好清單順序；書卡已經放在定位，採用新
    // 順序，不再播換位動畫。
    final moved = provider.moveBook(move);
    if (becomesCustom) _watchSortChange(provider);
    _motion.accept([for (final book in provider.shownBooks) book.bookUrl]);
    try {
      await moved;
      if (!mounted ||
          !becomesCustom ||
          _stopWatchingSort == null ||
          !provider.canRestoreBookOrder ||
          provider.sortMode != BookshelfSortMode.custom ||
          provider.arrangement.moves != before.moves + 1) {
        return;
      }
      _sortNotice = notices.show(
        '已改成自訂排序',
        action: (
          label: '復原',
          onPressed: () => unawaited(_restoreShelf(provider, before)),
        ),
      );
    } catch (e) {
      notices.show(failureMessage('調整順序', e));
    }
  }

  Future<void> _restoreShelf(
    BookshelfProvider provider,
    ShelfArrangement before,
  ) async {
    if (!mounted || _sortNotice == null) return;
    _dismissSortNotice();
    final notices = AppNotice.of(context);
    try {
      await provider.restoreArrangement(before);
    } catch (e) {
      notices.show(failureMessage('復原', e));
    }
  }

  Widget _buildListCard(
    BookshelfProvider provider,
    Book shown, {
    required int index,
    required int count,
  }) {
    final merged = ShelfLook.mergedList.value;
    final radius = merged
        ? BookshelfListCard.mergedRadius(index: index, count: count)
        : null;
    final look = (
      id: provider.bookDragId(shown),
      book: provider.bookListenable(shown),
      grid: false,
      radius: radius,
      selecting: _isMultiSelect,
      selected: _selectedUrls.contains(shown.bookUrl),
    );
    return _keptCard(shown, look, () => _drawListCard(provider, shown, look));
  }

  Widget _drawListCard(
    BookshelfProvider provider,
    Book shown,
    _ShelfCardLook look,
  ) {
    final merged = look.radius != null;
    // 書卡不設左滑動作：
    // 檢查更新、移出書架從長按選單走。
    final card = Padding(
      padding: EdgeInsets.only(bottom: merged ? 0 : BookshelfListCard.gap),
      // 書架重讀時只有這本書看得到的內容變了才重建這張書卡；點開、長按
      // 在按下時才讀書架上現在的那本（閱讀位置這些看不到的欄位可能已經
      // 換過）。
      child: ValueListenableBuilder<Book>(
        valueListenable: look.book,
        builder: (context, book, _) => _UpdateBadgeOf(
          badges: provider.updateBadges,
          bookUrl: book.bookUrl,
          builder: (badge) => BookshelfListCard(
            book: book,
            radius: look.radius,
            updateBadge: look.selecting ? null : badge,
            selecting: look.selecting,
            selected: look.selected,
            onTap: () => look.selecting
                ? _toggleSelected(book)
                : _openBook(provider.current(book)),
            onLongPress: look.selecting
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
    final height =
        BookshelfListCard.height + (merged ? 0 : BookshelfListCard.gap);
    return LaterRow(
      // 同網址換書源時留著這張書卡，舊封面才畫得到新的好為止；拖動認的是
      // [DragReorderItem.id]。
      key: ValueKey(shown.bookUrl),
      batch: _motion.newCards,
      height: height,
      child: CoverRevealSlot(
        placeholder: SizedBox(height: height),
        child: ThemeWhenShown(
          child: _draggableBook(provider, shown, card, grid: false),
        ),
      ),
    );
  }

  Widget _draggableBook(
    BookshelfProvider provider,
    Book shown,
    Widget card, {
    required bool grid,
  }) => DragReorderItem(
    id: provider.bookDragId(shown),
    onHold: (rect) => _showBookMenu(
      provider,
      provider.current(shown),
      rect,
      grid: grid,
      alreadyLifted: true,
    ),
    lifted: card,
    child: BookshelfMotionItem(id: shown.bookUrl, motion: _motion, child: card),
  );

  Widget _buildGridView(
    BuildContext context,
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
    // 列高依格寬與系統字級算出，兩行書名放大時也放得下。
    final cellHeight = BookshelfGridTile.heightFor(
      cellWidth,
      MediaQuery.textScalerOf(context),
    );
    return _dragToReorder(
      provider,
      books,
      grid: DragReorderGrid(
        columns: columns,
        stride: Offset(
          cellWidth + BookshelfGridTile.columnGap,
          cellHeight + BookshelfGridTile.rowGap,
        ),
      ),
      // 浮起的陰影與長按選單照封面，不含進度線與書名。
      look: DragReorderLook.card(
        inset: EdgeInsets.only(
          bottom: cellHeight - cellWidth / BookshelfGridTile.coverAspectRatio,
        ),
        radius: AppRadius.cardXs,
      ),
      builder: (keys) => GridView.builder(
        padding: side.copyWith(top: topInset, bottom: bottomInset),
        // 每格外面的 BookshelfMotionItem 已經自成一個繪製層，不再多包一層；
        // 格狀書卡沒有要捲出畫面也留著的狀態（按壓回饋是 PressScale，不是
        // InkWell），不包保留狀態的那一層。開 App 建清單那一格少建一些。
        addRepaintBoundaries: false,
        addAutomaticKeepAlives: false,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent: cellHeight,
          crossAxisSpacing: BookshelfGridTile.columnGap,
          mainAxisSpacing: BookshelfGridTile.rowGap,
        ),
        itemCount: books.length,
        findChildIndexCallback: DragReorder.indexFinder(keys),
        itemBuilder: (context, index) => _buildGridCard(provider, books[index]),
      ),
    );
  }

  Widget _buildGridCard(BookshelfProvider provider, Book shown) {
    final look = (
      id: provider.bookDragId(shown),
      book: provider.bookListenable(shown),
      grid: true,
      radius: null,
      selecting: _isMultiSelect,
      selected: _selectedUrls.contains(shown.bookUrl),
    );
    return _keptCard(shown, look, () => _drawGridCard(provider, shown, look));
  }

  Widget _drawGridCard(
    BookshelfProvider provider,
    Book shown,
    _ShelfCardLook look,
  ) {
    // 書架重讀時只有這本書看得到的內容變了才重建這張書卡；點開、長按在按下
    // 時才讀書架上現在的那本（閱讀位置這些看不到的欄位可能已經換過）。
    final card = ValueListenableBuilder<Book>(
      valueListenable: look.book,
      builder: (context, book, _) => _UpdateBadgeOf(
        badges: provider.updateBadges,
        bookUrl: book.bookUrl,
        builder: (badge) => BookshelfGridTile(
          book: book,
          updateBadge: badge,
          selecting: look.selecting,
          selected: look.selected,
          onTap: () => look.selecting
              ? _toggleSelected(book)
              : _openBook(provider.current(book)),
          onLongPress: look.selecting
              ? null
              : (rect) => _showBookMenu(
                  provider,
                  provider.current(book),
                  rect,
                  grid: true,
                ),
        ),
      ),
    );
    // 換位動畫的那一層也包在這一塊裡：書卡在骨架底下準備時不會移動，一幀
    // 建一塊時（[CoverReveal.paced]）建清單那一格每一格只建佔位，跟書卡一
    // 起輪到時才建。
    return LaterRow(
      key: ValueKey(shown.bookUrl),
      batch: _motion.newCards,
      // 格子的大小由清單給。
      height: 0,
      child: CoverRevealSlot(
        child: ThemeWhenShown(
          child: _draggableBook(provider, shown, card, grid: true),
        ),
      ),
    );
  }

  /// Telegram 長按預覽：書籍浮起，旁邊列出這本書可用的動作。
  Future<void> _showBookMenu(
    BookshelfProvider provider,
    Book book,
    Rect sourceRect, {
    required bool grid,
    bool alreadyLifted = false,
  }) async {
    // 這本正在移出，或整批在處理時，跟它搶的項目先灰掉。
    final removing =
        _batchAction != null || _removingBooks.contains(book.bookUrl);
    final checking = _checkingBooks.contains(book.bookUrl);
    final cover = UnifiedCovers.coverOf(book);
    final preview = grid
        ? BookCoverWidget(
            bookName: context.zh(book.name),
            bookUrl: book.bookUrl,
            kind: book.bookKind,
            author: book.author,
            coverUrl: cover.url,
            origin: cover.origin,
            width: sourceRect.width,
            height: sourceRect.height,
            borderRadius: AppRadius.cardXs,
          )
        : BookshelfListCard(book: book);
    final action = await showContextPreviewMenu<_BookMenuAction>(
      context: context,
      sourceRect: sourceRect,
      alreadyLifted: alreadyLifted,
      preview: preview,
      previewRadius: grid ? AppRadius.cardXs : AppGrouped.cardRadius,
      entries: [
        const GlassMenuItem(
          value: _BookMenuAction.detail,
          label: '書籍詳情',
          icon: Icons.info_outline,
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
          enabled: !book.isLocal && !removing && !checking,
        ),
        GlassMenuItem(
          value: _BookMenuAction.autoUpdate,
          label: '自動檢查更新',
          icon: Icons.autorenew_rounded,
          checked: !book.isLocal && book.canUpdate,
          toggle: true,
          enabled: !book.isLocal && !removing,
        ),
        const GlassMenuDivider(),
        GlassMenuItem(
          value: _BookMenuAction.remove,
          label: '移出書架',
          icon: Icons.delete_outline,
          destructive: true,
          enabled: !removing,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _BookMenuAction.detail:
        _openDetail(book);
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

  /// 手動下拉：底部提示寫正在檢查，查完在同一條打勾收起；哪本有新章節、哪本
  /// 失敗看書卡角標。提示被收掉（往下滑、點別處）後，查完與失敗都不再跳出來。
  Future<void> _pullToRefresh(BookshelfProvider provider) async {
    final progress = AppNotice.of(context).progress('正在檢查更新…');
    Object? failure;
    try {
      failure = await provider.refreshBookshelf(userInitiated: true);
    } catch (error) {
      failure = error;
    }
    if (failure == null) return progress.done('更新完成');
    if (!progress.visible) return progress.close();
    progress.finish(failureMessage('檢查更新', failure));
  }

  /// 正在單獨檢查更新的書、正在單獨移出的書：選單上那一項灰著，做完才能
  /// 再按。
  final Set<String> _checkingBooks = <String>{};
  final Set<String> _removingBooks = <String>{};

  Future<void> _checkUpdateOne(BookshelfProvider provider, Book book) async {
    if (_batchAction != null || !_checkingBooks.add(book.bookUrl)) return;
    final notices = AppNotice.of(context);
    final name = context.zh(book.name);
    final progress = notices.progress('正在檢查《$name》…');
    try {
      // 單本檢查不佔多選工具列的進度（那是批次才有），也不通知整頁；
      // 目錄寫回資料庫後重讀，讓書卡換上新的章節數與進度線。
      final result = await provider.checkBookUpdate(book);
      await provider.loadBooks();
      progress.finish(
        result.failed
            ? failureMessage('《$name》檢查更新', result.error!)
            : result.skipped
            ? '《$name》已移出或換了書源，沒有更新'
            : result.hasUpdate
            ? '《$name》有 ${result.newChapterCount} 個新章節'
            : '《$name》沒有新章節',
      );
    } catch (e) {
      progress.finish(failureMessage('檢查更新', e));
    } finally {
      _checkingBooks.remove(book.bookUrl);
    }
  }

  Future<void> _toggleAutoUpdate(BookshelfProvider provider, Book book) async {
    final notices = AppNotice.of(context);
    final name = context.zh(book.name);
    final enable = !book.canUpdate;
    try {
      await provider.setBookCanUpdate(book, enable);
      notices.show(enable ? '《$name》恢復自動檢查更新' : '《$name》不再自動檢查更新');
    } catch (e) {
      notices.show(failureMessage('設定', e));
    }
  }

  Future<void> _confirmRemoveOne(BookshelfProvider provider, Book book) async {
    final confirmed = await confirmRemoveFromShelf(context, [book]);
    if (!confirmed || !mounted) return;
    final notices = AppNotice.of(context);
    final name = context.zh(book.name);
    if (!_removingBooks.add(book.bookUrl)) return;
    try {
      await provider.deleteBook(book.bookUrl);
      if (!mounted) return;
      setState(() => _selectedUrls.remove(book.bookUrl));
      notices.show('《$name》已移出書架');
    } catch (e) {
      notices.show(failureMessage('移出書架', e));
    } finally {
      _removingBooks.remove(book.bookUrl);
    }
  }

  void _openDetail(Book book) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => BookDetailPage(book: book)),
    );
  }

  Future<void> _pickLocalBook(BookshelfProvider provider) async {
    final ({List<String> paths, List<String> rejected}) selection;
    try {
      selection = await AppFileSelectionService.instance.pickLocalBookPaths();
    } catch (e) {
      if (mounted) AppNotice.of(context).show(failureMessage('匯入', e));
      return;
    }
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
    final notices = AppNotice.of(context);
    final temp = await AppStoragePaths.temporaryDir();
    final staging = p.join(
      temp.path,
      'comic_import',
      '${DateTime.now().millisecondsSinceEpoch}',
    );
    if (!mounted) return;
    final (progress, dialog) = _showImportProgress(
      context,
      title: '加入本地漫畫',
      label: '選好資料夾後開始複製…',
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
      notices.show(message);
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

  Future<void> _confirmRemoveSelected(
    BuildContext context,
    BookshelfProvider p,
  ) async {
    final books = [
      for (final book in p.books)
        if (_selectedUrls.contains(book.bookUrl)) book,
    ];
    final selectedUrls = {for (final book in books) book.bookUrl};
    // 同步可能已把部分勾選的書移出。確認數量、頁首與實際移出用同一份名單。
    if (selectedUrls.length != _selectedUrls.length) {
      setState(() => _selectedUrls.retainAll(selectedUrls));
    }
    if (selectedUrls.isEmpty) return;
    final confirmed = await confirmRemoveFromShelf(context, books);
    if (!confirmed || !mounted || !setEquals(_selectedUrls, selectedUrls)) {
      return;
    }
    final notices = AppNotice.of(this.context);
    try {
      // 走批次作業：工具列顯示進度、期間停用，不能再按刪除或下載。
      await _runBatchAction(
        _BookshelfBatchAction.delete,
        p.deleteBooks,
        confirmedUrls: selectedUrls,
      );
      if (!mounted) return;
      _exitEditMode();
      notices.show('已從書架移出 ${selectedUrls.length} 本書');
    } catch (e) {
      if (!mounted) return;
      // 中途失敗時，已刪掉的書不再留在選取裡。
      final remaining = p.books.map((book) => book.bookUrl).toSet();
      setState(() => _selectedUrls.retainAll(remaining));
      notices.show(failureMessage('移出書架', e));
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
