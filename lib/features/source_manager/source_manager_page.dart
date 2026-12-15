import 'dart:async';

import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/storage/import_text_file.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:provider/provider.dart';

import 'package:night_reader/core/ai_repair/ai_repair_apply.dart';

import 'ai_repair/ai_create_source_page.dart';
import 'ai_repair/ai_repair_page.dart';
import 'ai_repair/ai_repair_settings_page.dart';
import 'ai_repair/repair_runs.dart';
import 'ai_repair/source_repair_page.dart';
import 'source_manager_provider.dart';
import 'source_editor_page.dart';
import 'source_group_manage_page.dart';

import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';

import 'widgets/import_preview_sheet.dart';
import 'widgets/source_item_tile.dart';
import '../source_login/source_login_page.dart';
import 'widgets/source_list_skeleton.dart';
import 'widgets/select_action_bar.dart';
import 'widgets/source_check_status_bar.dart';
import 'widgets/source_manager_menus.dart';
import 'widgets/source_manager_dialogs.dart';

import 'package:night_reader/core/chinese/ui_language.dart';

class SourceManagerPage extends StatefulWidget {
  const SourceManagerPage({super.key});

  /// 開著的書源管理頁；點校驗的通知時，已經在最上面就不再推一頁。
  static final Set<ModalRoute<Object?>> _routes = {};

  static bool get isShowing => _routes.any((route) => route.isCurrent);

  @override
  State<SourceManagerPage> createState() => _SourceManagerPageState();
}

class _SourceManagerPageState extends State<SourceManagerPage> {
  /// 進場動畫播完時完成；書源等它才讀（ADR 0018）。
  Future<void>? _entrance;
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entrance ??= TransitionSettled.entered(context);
    if (_route == null) {
      _route = ModalRoute.of(context);
      if (_route case final route?) SourceManagerPage._routes.add(route);
    }
  }

  @override
  void dispose() {
    SourceManagerPage._routes.remove(_route);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => SourceManagerProvider(
        entrance: _entrance!,
        uncovered: () => TransitionSettled.uncovered(context),
      ),
      child: const _SourceManagerPageContent(),
    );
  }
}

class _SourceManagerPageContent extends StatefulWidget {
  const _SourceManagerPageContent();

  @override
  State<_SourceManagerPageContent> createState() =>
      _SourceManagerPageContentState();
}

/// 頁面外殼要跟著變的值：有沒有選取、總數與載入中。整頁只聽這幾個，
/// 開關一筆書源時外殼不動。
typedef _PageShell = ({bool hasSelection, int totalCount, bool loading});

/// 頁首要跟著變的值。
typedef _HeaderShape = ({
  int selectedCount,
  bool allSelected,
  bool hasVisibleSources,
  bool busy,
  bool expectsSources,
});

/// 校驗狀態列要跟著變的值。
typedef _CheckBarShape = ({
  bool checking,
  bool paused,
  bool hasReport,
  int affectedCount,
  int currentCount,
  int totalCount,
  String statusMessage,
  bool canResume,
});

/// 底部工具列要跟著變的值。
typedef _ToolbarShape = ({
  int selectedCount,
  int sourceCount,
  int visibleSelectedCount,
  bool busy,
});

/// 清單主體要跟著變的值：清單身分、載入中與會換版面的篩選、排序。
typedef _ListShape = ({
  List<BookSource> sources,
  bool loading,
  bool expectsSources,
  bool editing,
  bool groupByDomain,
  bool manualOrder,
  int totalCount,
  int? lastSourceCount,
  List<SourceRowLook> lastRows,
  String? loadError,
});

/// 一列書源的內容要跟著變的純值；開關的值、鎖與「發現」開關另外用窄的
/// Selector 聽。
typedef _SourceRowShape = ({
  bool selected,
  String name,
  String url,
  String? group,
  String? comment,
  SourceHealthCategory category,
  bool hasSearchUrl,
  bool hasExploreUrl,
  bool hasBookInfoRule,
  bool hasTocRule,
  bool hasContentRule,
});

class _SourceManagerPageContentState extends State<_SourceManagerPageContent> {
  final _searchController = TextEditingController();
  bool _isImporting = false;

  /// Telegram 式編輯模式：左側勾選圈。底部批次工具列有書源時一直在，
  /// 沒選書源時按鈕灰著。有選取時也視為編輯模式，避免選取狀態沒有出口。
  bool _editMode = false;

  /// 讀清單時併掉了重複書源（ADR 0062）：從底部提示。
  ValueNotifier<int>? _merged;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _merged ??= context.read<SourceManagerProvider>().duplicatesMerged
      ..addListener(_sayMerged);
  }

  void _sayMerged() {
    if (!mounted) return;
    final count = context.read<SourceManagerProvider>().lastMergedDuplicates;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: UiText('已合併 $count 個同網站重複的書源')));
  }

  @override
  void dispose() {
    _merged?.removeListener(_sayMerged);
    _searchController.dispose();
    super.dispose();
  }

  bool _isEditing(SourceManagerProvider p) =>
      _editMode || p.selectedSourceCount > 0;

  void _enterEditMode(SourceManagerProvider p, {String? selectUrl}) {
    setState(() => _editMode = true);
    if (selectUrl != null && !p.selectedUrls.contains(selectUrl)) {
      AppHaptics.select();
      p.toggleSelect(selectUrl);
    }
  }

  void _exitEditMode(SourceManagerProvider p) {
    setState(() => _editMode = false);
    p.clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    // 整頁只聽外殼要跟著變的值：開關一筆書源時外殼不動，只有那一列自己
    // 重建（ADR 0037 策略二）。
    return Selector<SourceManagerProvider, _PageShell>(
      selector: (_, p) => (
        hasSelection: p.selectedSourceCount > 0,
        totalCount: p.totalSourceCount,
        loading: p.isLoading,
      ),
      shouldRebuild: (before, after) =>
          before.hasSelection != after.hasSelection ||
          before.totalCount != after.totalCount ||
          before.loading != after.loading,
      builder: (context, shell, _) {
        // 書源全部刪光時順便結束編輯模式，之後匯入才不會直接回到選取狀態。
        if (shell.totalCount == 0 && !shell.loading) {
          _editMode = false;
        }
        final editing =
            (_editMode || shell.hasSelection) && shell.totalCount > 0;
        return PopScope<void>(
          canPop: !editing,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              _exitEditMode(context.read<SourceManagerProvider>());
            }
          },
          child: Scaffold(
            extendBodyBehindAppBar: true,
            extendBody: true,
            appBar: PreferredSize(
              preferredSize: _headerPreferredSize,
              child: _buildHeader(context, nav, editing: editing),
            ),
            body: _buildMainContent(context),
            bottomNavigationBar: _buildSelectActionBar(context),
          ),
        );
      },
    );
  }

  Widget _buildSelectActionBar(BuildContext context) {
    return Selector<SourceManagerProvider, _ToolbarShape>(
      selector: (_, p) {
        final sources = p.sources;
        return (
          selectedCount: p.selectedSourceCount,
          sourceCount: sources.length,
          visibleSelectedCount: sources
              .where((source) => p.isSourceSelected(source.bookSourceUrl))
              .length,
          busy: p.isMutationBusy,
        );
      },
      shouldRebuild: (before, after) =>
          before.selectedCount != after.selectedCount ||
          before.sourceCount != after.sourceCount ||
          before.visibleSelectedCount != after.visibleSelectedCount ||
          before.busy != after.busy,
      builder: (context, shape, _) {
        final provider = context.read<SourceManagerProvider>();
        return SelectActionBar(
          provider: provider,
          externallyBusy: _isImporting,
          onEnable: () => _runAction(
            () => provider.batchSetEnabled(true),
            errorPrefix: '啟用書源失敗',
          ),
          onDisable: () => _runAction(
            () => provider.batchSetEnabled(false),
            errorPrefix: '停用書源失敗',
          ),
          onAddGroup: () =>
              _showSelectionGroupDialog(context, provider, remove: false),
          onRemoveGroup: () =>
              _showSelectionGroupDialog(context, provider, remove: true),
          onEnableExplore: () => _runAction(
            () => provider.batchSetEnabledExplore(true),
            errorPrefix: '啟用發現失敗',
          ),
          onDisableExplore: () => _runAction(
            () => provider.batchSetEnabledExplore(false),
            errorPrefix: '停用發現失敗',
          ),
          onSelectInterval: () {
            final before = provider.selectedSourceCount;
            provider.checkSelectedInterval();
            if (provider.selectedSourceCount != before) AppHaptics.select();
          },
          onMoveToTop: () =>
              _runAction(provider.moveSelectedToTop, errorPrefix: '移動書源失敗'),
          onMoveToBottom: () =>
              _runAction(provider.moveSelectedToBottom, errorPrefix: '移動書源失敗'),
          onExport: () => _runAction(() async {
            final messenger = ScaffoldMessenger.of(context);
            final copiedToClipboard = await provider.exportSelected();
            if (!mounted) return;
            messenger.showSnackBar(
              SnackBar(
                content: UiText(
                  copiedToClipboard ? '已複製至剪貼簿' : '書源過多，已改用分享方式匯出',
                ),
              ),
            );
          }, errorPrefix: '匯出書源失敗'),
          onShare: () =>
              _runAction(provider.shareSelectedSources, errorPrefix: '分享書源失敗'),
          onCheckSource: () {
            SourceManagerDialogs.showCheckConfigDialog(context, provider);
          },
          onAiRepair: () => _runAction(
            () => _aiRepair(provider, provider.selectedUrls.toList()),
            errorPrefix: 'AI 修復失敗',
          ),
          onClearCheckMarks: () => SourceManagerDialogs.clearCheckMarks(
            context,
            provider,
            urls: provider.selectedUrls,
          ),
          onDelete: () {
            _confirmDeleteSelected(context, provider);
          },
        );
      },
    );
  }

  /// 頁首高度：標題列、搜尋框與校驗狀態列（匯入時多一條進度條），和
  /// [GlassNavHeader] 的 `preferredSize` 同一套算法。
  Size get _headerPreferredSize {
    final bottomHeight =
        SearchField.height +
        AppGlass.headerGap +
        SourceCheckStatusBar.height +
        (_isImporting ? 2.0 : 0.0);
    return Size.fromHeight(
      AppGlass.headerToolbarHeight +
          AppGlass.headerGap +
          bottomHeight +
          AppGlass.headerFadeHeight -
          AppGlass.statusBarSlack,
    );
  }

  Widget _buildHeader(
    BuildContext context,
    NavigatorState nav, {
    required bool editing,
  }) {
    return Selector<SourceManagerProvider, _HeaderShape>(
      selector: (_, p) {
        final sources = p.sources;
        return (
          selectedCount: p.selectedSourceCount,
          allSelected:
              sources.isNotEmpty &&
              sources.every(
                (source) => p.isSourceSelected(source.bookSourceUrl),
              ),
          hasVisibleSources: sources.isNotEmpty,
          busy: p.isMutationBusy,
          expectsSources: p.expectsSources,
        );
      },
      shouldRebuild: (before, after) =>
          before.selectedCount != after.selectedCount ||
          before.allSelected != after.allSelected ||
          before.hasVisibleSources != after.hasVisibleSources ||
          before.busy != after.busy ||
          before.expectsSources != after.expectsSources,
      builder: (context, shape, _) {
        final provider = context.read<SourceManagerProvider>();
        return _buildHeaderBar(context, nav, provider, shape, editing: editing);
      },
    );
  }

  Widget _buildHeaderBar(
    BuildContext context,
    NavigatorState nav,
    SourceManagerProvider provider,
    _HeaderShape shape, {
    required bool editing,
  }) {
    final mutationEnabled = !_isImporting && !shape.busy;
    // 搜尋框與校驗狀態列一直在（ADR 0059）：沒有書源時搜尋框灰掉，
    // 還沒校驗過時狀態列寫「還沒校驗過」、不能點。
    final bottomChildren = <Widget>[
      // 頁首附加列照上下一樣：圓鈕、搜尋框、校驗狀態列之間都隔
      // [AppGlass.headerGap]，狀態列下面接頁首的淡出。
      Padding(
        padding: const EdgeInsets.fromLTRB(
          AppGrouped.margin,
          0,
          AppGrouped.margin,
          AppGlass.headerGap,
        ),
        child: SearchField(
          controller: _searchController,
          hintText: '搜尋書源名稱、網址',
          glass: true,
          enabled: shape.expectsSources,
          onChanged: provider.setSearchQuery,
        ),
      ),
      // 狀態列 40 高，「暫停」「結束」緊鄰：可點的高度上下補到 44，左右不動；
      // 上面接圓角的搜尋框、下面接頁首的淡出，空白接得住。
      HitSlop.toMinSize(
        const Size(0, AppGlass.buttonSize),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: _buildCheckStatusBar(context, provider),
        ),
      ),
      if (_isImporting)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: ClipRRect(
            borderRadius: AppRadius.pillShape,
            child: LinearProgressIndicator(
              minHeight: 2,
              semanticsLabel: context.ui('正在處理書源匯入'),
            ),
          ),
        ),
    ];
    final double bottomHeight =
        SearchField.height +
        AppGlass.headerGap +
        SourceCheckStatusBar.height +
        (_isImporting ? 2.0 : 0.0);
    final bottom = bottomChildren.isEmpty
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: bottomChildren,
          );

    if (editing) {
      final busy = shape.busy || _isImporting;
      final count = shape.selectedCount;
      return GlassNavHeader(
        morph: true,
        title: count == 0 ? '選取書源' : '已選 $count 項',
        leading: GlassTextButton(
          label: shape.allSelected ? '全不選' : '全選',
          onPressed: shape.hasVisibleSources && !busy
              ? () {
                  AppHaptics.select();
                  provider.selectAll();
                }
              : null,
        ),
        actions: [
          GlassTextButton(
            label: '完成',
            emphasized: true,
            onPressed: () => _exitEditMode(provider),
          ),
        ],
        bottom: bottom,
        bottomHeight: bottomHeight,
        // 最下面的校驗狀態列 40 高，下緣補到 44。
        bottomHitSlop: _statusBarHitSlop,
      );
    }

    // 進出多選時標題淡換、兩側按鈕的玻璃留著只改大小（GlassMorph）。
    return GlassNavHeader(
      morph: true,
      title: '書源管理',
      actions: [
        SourceManagerMenus.buildMoreMenu(
          context,
          provider,
          onImportUrl: () => _showImportDialog(context, true),
          onImportFile: () => _importFromFile(context),
          onImportClipboard: () => _importFromClipboard(context),
          onManageGroups: () => _openGroupManagePage(nav, provider),
          onNewSource: () => _openNewEditor(provider),
          onAiCreateSource: () => unawaited(openAiCreateSource(context)),
          onCheckAllSources: () => SourceManagerDialogs.showCheckConfigDialog(
            context,
            provider,
            checkAll: true,
          ),
          onClearCheckMarks: () =>
              SourceManagerDialogs.clearCheckMarks(context, provider),
          onRepairAbnormal: () => _runAction(
            () => _repairBatch(
              provider,
              provider.abnormalSourceUrls,
              title: '修復異常書源',
            ),
            errorPrefix: '修復異常書源失敗',
          ),
          onAiRepairSettings: () => nav.push(
            MaterialPageRoute<void>(
              builder: (_) => const AiRepairSettingsPage(),
            ),
          ),
          onDeleteByTags: () =>
              SourceManagerDialogs.confirmDeleteByTags(context, provider),
          importEnabled: !_isImporting,
          mutationEnabled: mutationEnabled,
        ),
      ],
      bottom: bottom,
      bottomHeight: bottomHeight,
      // 最下面的校驗狀態列 40 高，下緣補到 44。
      bottomHitSlop: _statusBarHitSlop,
    );
  }

  static const EdgeInsets _statusBarHitSlop = EdgeInsets.only(
    bottom: (AppGlass.buttonSize - SourceCheckStatusBar.height) / 2,
  );

  /// 校驗狀態列只聽自己顯示的進度與摘要，校驗跑著時不重建整頁。
  Widget _buildCheckStatusBar(
    BuildContext context,
    SourceManagerProvider provider,
  ) {
    return Selector<SourceManagerProvider, _CheckBarShape>(
      selector: (_, p) => (
        checking: p.checkService.isChecking,
        paused: p.pausedCheck.isPaused,
        hasReport: p.hasLastCheckReport,
        affectedCount: p.lastCheckReport.affectedCount,
        currentCount: p.checkService.currentCount,
        totalCount: p.checkService.totalCount,
        statusMessage: p.checkService.statusMsg,
        canResume: p.canResumeSourceCheck,
      ),
      builder: (context, shape, _) => SourceCheckStatusBar(
        provider: provider,
        onTap: shape.checking || shape.paused || shape.hasReport
            ? () {
                // 有異常就篩出異常書源；校驗中或全部可用時打開校驗日誌，
                // 狀態列的箭頭才不會點了沒反應。
                if (!shape.checking &&
                    !shape.paused &&
                    shape.affectedCount > 0) {
                  provider.setFilterGroup(
                    SourceManagerProvider.groupFilter(abnormalSourceGroupTag),
                  );
                } else {
                  SourceManagerDialogs.showCheckLog(context, provider);
                }
              }
            : null,
      ),
    );
  }

  Future<void> _openGroupManagePage(
    NavigatorState nav,
    SourceManagerProvider provider,
  ) {
    return nav.push(
      MaterialPageRoute(
        builder: (_) => ChangeNotifierProvider<SourceManagerProvider>.value(
          value: provider,
          child: const SourceGroupManagePage(),
        ),
      ),
    );
  }

  Widget _buildMainContent(BuildContext context) {
    return Selector<SourceManagerProvider, _ListShape>(
      selector: (_, p) => (
        sources: p.sources,
        loading: p.isLoading,
        expectsSources: p.expectsSources,
        editing: _isEditing(p),
        groupByDomain: p.groupByDomain,
        manualOrder: p.showsManualOrder,
        totalCount: p.totalSourceCount,
        lastSourceCount: p.lastSourceCount,
        lastRows: p.lastRows,
        loadError: p.loadErrorMessage,
      ),
      // 清單只在換了另一份清單或版面跟著變時重建；書源本身就地修改，
      // 不靠整張清單重建更新（ADR 0037 策略二）。
      shouldRebuild: (before, after) =>
          !identical(before.sources, after.sources) ||
          before.loading != after.loading ||
          before.expectsSources != after.expectsSources ||
          before.editing != after.editing ||
          before.groupByDomain != after.groupByDomain ||
          before.manualOrder != after.manualOrder ||
          before.totalCount != after.totalCount ||
          before.lastSourceCount != after.lastSourceCount ||
          !identical(before.lastRows, after.lastRows) ||
          before.loadError != after.loadError,
      builder: (context, shape, _) {
        final provider = context.read<SourceManagerProvider>();
        return _buildSkeletonSwitcher(context, provider, shape);
      },
    );
  }

  Widget _buildSkeletonSwitcher(
    BuildContext context,
    SourceManagerProvider p,
    _ListShape shape,
  ) {
    final padding = MediaQuery.paddingOf(context);
    // 只有還沒有任何資料時才畫骨架；之後的重新載入保留清單與捲動位置。
    // 列數照上次讀完時的書源數；上次沒有書源時不畫列，空著等空頁淡入。
    return SkeletonSwitcher(
      loading: shape.loading && shape.totalCount == 0,
      waitForCovers: CoverWait.brief,
      backdrop: AppChrome.of(context).groupedBackground,
      skeleton: shape.expectsSources
          ? SourceListSkeleton(
              padding:
                  EdgeInsets.only(
                    top: padding.top,
                    bottom: padding.bottom + AppGrouped.sectionGap,
                  ) +
                  ReadableWidth.insetOf(context),
              count: shape.lastSourceCount,
              rows: shape.totalCount == 0
                  ? shape.lastRows
                  : [
                      for (final source in shape.sources.take(
                        SourceManagerProvider.lastRowsLimit,
                      ))
                        SourceRowLook.of(source),
                    ],
              progressOf: p.checkService.progressOf,
            )
          : const SizedBox.shrink(),
      builder: (context) => _buildLoadedContent(context, p, shape),
    );
  }

  Widget _buildLoadedContent(
    BuildContext context,
    SourceManagerProvider p,
    _ListShape shape,
  ) {
    final padding = MediaQuery.paddingOf(context);
    final chrome = AppChrome.of(context);
    Widget stateView(Widget child) => Padding(
      padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
      child: child,
    );

    if (shape.loadError != null && shape.totalCount == 0) {
      return stateView(
        AppStateView(
          icon: Icons.error_outline,
          title: '書源載入失敗',
          description: shape.loadError,
          tone: AppStateTone.error,
          primaryAction: AppStateAction(
            label: '重試',
            icon: Icons.refresh,
            onPressed: p.loadSources,
          ),
        ),
      );
    }
    final list = shape.sources;
    if (list.isEmpty) {
      if (shape.totalCount == 0) {
        return stateView(
          AppStateView(
            icon: Icons.source_outlined,
            title: '尚未加入書源',
            primaryAction: AppStateAction(
              label: '從網址匯入',
              icon: Icons.link,
              onPressed: _isImporting
                  ? null
                  : () => _showImportDialog(context, true),
            ),
            secondaryAction: AppStateAction(
              label: '從檔案匯入',
              icon: Icons.file_open_outlined,
              onPressed: _isImporting ? null : () => _importFromFile(context),
            ),
          ),
        );
      }
      return stateView(
        AppStateView(
          icon: Icons.search_off,
          title: '找不到符合條件的書源',
          primaryAction: AppStateAction(
            label: '清除搜尋與篩選',
            icon: Icons.clear,
            onPressed: () {
              _searchController.clear();
              p.setSearchQuery('');
              p.setFilterGroup('全部');
            },
          ),
        ),
      );
    }
    final groupByHost = shape.groupByDomain;
    final hostLabels = groupByHost
        ? list
              .map((source) => p.getSourceHost(source.bookSourceUrl))
              .toList(growable: false)
        : const <String>[];
    bool startsHostGroup(int i) =>
        groupByHost && (i == 0 || hostLabels[i - 1] != hostLabels[i]);

    final canReorder = shape.manualOrder;
    final editing = shape.editing;
    Widget itemAt(int i) {
      final source = list[i];
      final isLastInGroup = i == list.length - 1 || startsHostGroup(i + 1);
      return CoverRevealSlot(
        key: ValueKey(source.bookSourceUrl),
        placeholderBuilder: (context) => SizedBox(
          height:
              SourceListSkeleton.rowHeightFor(
                context,
                source,
                progress: p.checkService.progressOf(source.bookSourceUrl),
              ) +
              (!canReorder && startsHostGroup(i)
                  ? SourceItemTile.hostHeaderHeight(
                      context,
                      hostLabels[i],
                      first: i == 0,
                    )
                  : 0),
        ),
        child: Selector<SourceManagerProvider, _SourceRowShape>(
          selector: (_, provider) => _sourceRowShape(provider, source),
          builder: (context, row, _) {
            final content = SourceRowContent(
              source: source,
              checkService: p.checkService,
              isSelected: row.selected,
              editing: editing,
              showSeparator: !isLastInGroup,
              exploreDot: _buildExploreDot(source),
              tags: _buildTags(source),
              trailing: _buildTrailing(p, source, editing: editing, index: i),
            );
            final tile = _buildItem(
              p,
              source,
              index: i,
              editing: editing,
              content: content,
              showHostHeader: !canReorder && startsHostGroup(i),
              hostLabel: groupByHost ? hostLabels[i] : '',
              firstInGroup: i == 0 || startsHostGroup(i),
              showSeparator: !isLastInGroup,
            );
            // 批次作業、校驗與這一列正在改時整列不能按；用 AbsorbPointer
            // 擋在手勢前面，換了只重建這一層，列本身不動（ADR 0037 策略二）。
            return Selector<SourceManagerProvider, bool>(
              selector: (_, provider) =>
                  _isImporting || provider.isSourceLocked(source.bookSourceUrl),
              builder: (context, locked, child) =>
                  AbsorbPointer(absorbing: locked, child: child),
              child: tile,
            );
          },
        ),
      );
    }

    return ColoredBox(
      color: chrome.groupedBackground,
      child: SwipeActionsGroup(
        child: CustomScrollView(
          slivers: [
            SliverPadding(padding: EdgeInsets.only(top: padding.top)),
            SliverPadding(
              padding: ReadableWidth.insetOf(context),
              sliver: SliverMainAxisGroup(
                slivers: [
                  if (shape.loadError != null && shape.totalCount > 0)
                    SliverToBoxAdapter(
                      child: GroupedSection(
                        topGap: AppSpacing.sm,
                        children: [
                          GroupedRow(
                            title: shape.loadError!,
                            destructive: true,
                            showChevron: false,
                            trailing: UiText(
                              '重試',
                              style: AppTextStyles.bodyBase.copyWith(
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                            onTap: p.loadSources,
                          ),
                        ],
                      ),
                    ),
                  SliverPadding(
                    padding: EdgeInsets.only(
                      bottom: padding.bottom + AppGrouped.sectionGap,
                    ),
                    sliver: canReorder
                        ? SliverReorderableList(
                            itemCount: list.length,
                            onReorderStart: (_) => AppHaptics.lift(),
                            onReorderEnd: (_) => AppHaptics.snap(),
                            onReorderItem: (oldIndex, newIndex) => _runAction(
                              () => p.reorderSource(oldIndex, newIndex),
                              errorPrefix: '調整書源排序失敗',
                            ),
                            proxyDecorator: (child, _, _) => DecoratedBox(
                              decoration: BoxDecoration(
                                boxShadow: [
                                  BoxShadow(
                                    color: AppChrome.liftShadowOf(context),
                                    blurRadius: 16,
                                    offset: const Offset(0, 4),
                                  ),
                                ],
                              ),
                              // 拖曳中的列在 Overlay 裡，沿用這一頁的書源狀態。
                              child: ChangeNotifierProvider.value(
                                value: p,
                                child: child,
                              ),
                            ),
                            itemBuilder: (ctx, i) => itemAt(i),
                          )
                        : SliverList.builder(
                            itemCount: list.length,
                            itemBuilder: (ctx, i) => itemAt(i),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 這一列會跟著變的純值。[BookSource] 是就地修改的（[toggleEnabled] 直接
  /// 改 `enabled`），選物件本身看不到變化；記錄裡的欄位只決定要不要重建，
  /// [SourceRowContent] 照同一筆書源建。開關的值、批次作業的鎖與「發現」
  /// 開關另外用窄的 Selector 聽，不列在這裡（ADR 0037 策略二）。
  _SourceRowShape _sourceRowShape(SourceManagerProvider p, BookSource source) =>
      (
        selected: p.isSourceSelected(source.bookSourceUrl),
        name: source.bookSourceName,
        url: source.bookSourceUrl,
        group: source.bookSourceGroup,
        comment: source.bookSourceComment,
        category: source.runtimeHealth.category,
        hasSearchUrl: source.hasSearchUrl,
        hasExploreUrl: source.hasExploreUrl,
        hasBookInfoRule: source.hasBookInfoRule,
        hasTocRule: source.hasTocRule,
        hasContentRule: source.hasContentRule,
      );

  /// 列尾只聽這一塊會跟著變的值：開關的值、這一列鎖不鎖得住、編輯模式
  /// 現在有沒有排序把手；批次作業、校驗與改一筆都只重建列尾（ADR 0037
  /// 策略二）。
  Widget _buildTrailing(
    SourceManagerProvider p,
    BookSource source, {
    required bool editing,
    required int index,
  }) {
    final url = source.bookSourceUrl;
    return Selector<
      SourceManagerProvider,
      ({bool enabled, bool locked, bool canDrag})
    >(
      selector: (_, provider) {
        final locked = _isImporting || provider.isSourceLocked(url);
        return (
          enabled: source.enabled,
          locked: locked,
          canDrag: editing && provider.canReorder && !locked,
        );
      },
      builder: (context, shape, _) => SourceRowTrailing(
        editing: editing,
        child: editing
            ? (shape.canDrag ? _buildDragHandle(context, source, index) : null)
            : SourceEnabledSwitch(
                sourceName: source.bookSourceName,
                value: shape.enabled,
                onChanged: shape.locked
                    ? null
                    : (_) => _runAction(
                        () => p.toggleEnabled(source),
                        errorPrefix: '更新書源狀態失敗',
                      ),
              ),
      ),
    );
  }

  /// 編輯模式的排序把手：拖曳調整順序，讀屏念「拖曳調整 <書源> 順序」。
  Widget _buildDragHandle(BuildContext context, BookSource source, int index) {
    return ReorderableDragStartListener(
      index: index,
      child: Semantics(
        label:
            '${context.ui('拖曳調整')} '
            '${source.bookSourceName} '
            '${context.ui('順序')}',
        child: SizedBox.square(
          dimension: AppGrouped.rowMinHeight,
          child: Icon(
            Icons.drag_handle_rounded,
            size: 22,
            color: AppChrome.of(context).sectionText,
          ),
        ),
      ),
    );
  }

  /// 名稱後面的「發現」圓點只聽這一筆的發現開關，換了只重建圓點（ADR 0037
  /// 策略二）；沒有發現規則時是空的。
  Widget _buildExploreDot(BookSource source) {
    if (!source.hasExploreUrl) return const SizedBox.shrink();
    return Selector<SourceManagerProvider, bool>(
      selector: (_, _) => source.enabledExplore,
      builder: (context, enabled, _) => SourceExploreDot(enabled: enabled),
    );
  }

  /// 功能標籤那一排只聽這一筆的發現開關：「發／停發」換了只重建標籤。
  Widget _buildTags(BookSource source) {
    return Selector<SourceManagerProvider, bool>(
      selector: (_, _) => source.enabledExplore,
      builder: (context, enabledExplore, _) => SourceFunctionTags(
        tags: sourceFunctionTags(source, enabledExplore: enabledExplore),
      ),
    );
  }

  Widget _buildItem(
    SourceManagerProvider p,
    BookSource s, {
    required int index,
    required bool editing,
    required Widget content,
    required bool showHostHeader,
    required String hostLabel,
    required bool firstInGroup,
    required bool showSeparator,
  }) {
    // 鎖住時 AbsorbPointer 已經擋掉手指；讀屏的自訂動作不經手勢，這裡再擋一次。
    bool locked() => _isImporting || p.isSourceLocked(s.bookSourceUrl);
    return SourceItemTile(
      key: ValueKey(s.bookSourceUrl),
      source: s,
      index: index,
      editing: editing,
      showHostHeader: showHostHeader,
      hostLabel: hostLabel,
      firstInGroup: firstInGroup,
      showSeparator: showSeparator,
      content: content,
      previewBuilder: (context) => SourceRowContent(
        source: s,
        checkService: p.checkService,
        isSelected: false,
        editing: false,
        showSeparator: false,
        exploreDot: s.hasExploreUrl
            ? SourceExploreDot(enabled: s.enabledExplore)
            : const SizedBox.shrink(),
        tags: SourceFunctionTags(tags: sourceFunctionTags(s)),
        // 預覽不接收觸控，開關保持一般外觀而非停用的淡色。
        trailing: SourceRowTrailing(
          editing: false,
          child: SourceEnabledSwitch(
            sourceName: s.bookSourceName,
            value: s.enabled,
            onChanged: (_) =>
                _runAction(() => p.toggleEnabled(s), errorPrefix: '更新書源狀態失敗'),
          ),
        ),
      ),
      onTap: () async {
        if (locked()) return;
        if (_isEditing(p)) {
          AppHaptics.select();
          p.toggleSelect(s.bookSourceUrl);
          return;
        }
        await _openEditor(p, s.bookSourceUrl);
      },
      onLongPress: (rect, preview) {
        if (locked()) return;
        _showSourceMenu(p, s, rect, preview);
      },
      onEdit: () {
        if (locked()) return;
        _openEditor(p, s.bookSourceUrl);
      },
      onMoveToTop: () {
        if (locked()) return;
        _runAction(() => p.moveToTop(s.bookSourceUrl), errorPrefix: '移動書源失敗');
      },
      onDelete: () {
        if (locked()) return;
        _confirmDeleteSource(p, s);
      },
    );
  }

  /// 長按書源：列浮起預覽，旁邊列出單一書源的動作。
  Future<void> _showSourceMenu(
    SourceManagerProvider p,
    BookSource s,
    Rect sourceRect,
    Widget preview,
  ) async {
    final nav = Navigator.of(context);
    final action = await showContextPreviewMenu<String>(
      context: context,
      sourceRect: sourceRect,
      preview: preview,
      previewRadius: AppRadius.cardLg,
      entries: [
        const GlassMenuItem(
          value: 'search',
          label: '在此書源中搜尋',
          icon: Icons.search_rounded,
        ),
        // 編輯不放這裡：點一下那一列、往右滑都會打開。這個書源用不到的
        // 項目灰著留在原位（ADR 0059）。
        GlassMenuItem(
          value: 'login',
          label: '登入',
          icon: Icons.login_rounded,
          enabled: s.hasLogin,
        ),
        const GlassMenuItem(
          value: 'debug',
          label: '除錯書源',
          icon: Icons.bug_report_outlined,
        ),
        GlassMenuItem(
          value: 'ai_repair',
          label: 'AI 修復',
          icon: Icons.auto_fix_high_outlined,
          enabled: canAiRepair(
            s.bookSourceUrl,
            checking: p.checkService.isChecking,
          ),
        ),
        GlassMenuItem(
          value: 'ai_restore',
          label: '還原 AI 修改前',
          icon: Icons.restore_rounded,
          enabled: p.hasAiRepairBackup(s.bookSourceUrl),
        ),
        GlassMenuItem(
          value: 'explore',
          label: s.hasExploreUrl && s.enabledExplore ? '停用發現' : '啟用發現',
          icon: s.hasExploreUrl && s.enabledExplore
              ? Icons.explore_off_outlined
              : Icons.travel_explore,
          enabled: s.hasExploreUrl,
        ),
        const GlassMenuDivider(),
        const GlassMenuItem(
          value: 'top',
          label: '置頂',
          icon: Icons.vertical_align_top_rounded,
        ),
        const GlassMenuItem(
          value: 'bottom',
          label: '置底',
          icon: Icons.vertical_align_bottom_rounded,
        ),
        const GlassMenuItem(
          value: 'select',
          label: '選取',
          icon: Icons.check_circle_outline_rounded,
        ),
        const GlassMenuDivider(),
        const GlassMenuItem(
          value: 'delete',
          label: '刪除書源',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'search':
        final full = await p.getFullSource(s.bookSourceUrl);
        if (full != null && mounted) {
          nav.push(
            MaterialPageRoute(builder: (_) => SearchPage(initialSource: full)),
          );
        }
      case 'login':
        final full = await p.getFullSource(s.bookSourceUrl);
        if (full != null && mounted) {
          // 登入完校驗一次，看標記就知道有沒有登入成功（docs/design/screens.md「書源登入」）。
          await openSourceLogin(
            context,
            full,
            onLoggedIn: () {
              if (mounted) unawaited(p.checkSource(full.bookSourceUrl));
            },
          );
        }
      case 'debug':
        final full = await p.getFullSource(s.bookSourceUrl);
        if (full != null && mounted) {
          unawaited(SourceManagerDialogs.showDebugInput(context, full));
        }
      case 'ai_repair':
        await _runAction(
          () => _aiRepair(p, [s.bookSourceUrl]),
          errorPrefix: 'AI 修復失敗',
        );
      case 'ai_restore':
        await _confirmAiRestore(p, s);
      case 'explore':
        await _runAction(
          () => p.toggleEnabledExplore(s),
          errorPrefix: '更新發現狀態失敗',
        );
      case 'top':
        await _runAction(
          () => p.moveToTop(s.bookSourceUrl),
          errorPrefix: '移動書源失敗',
        );
      case 'bottom':
        await _runAction(
          () => p.moveToBottom(s.bookSourceUrl),
          errorPrefix: '移動書源失敗',
        );
      case 'select':
        _enterEditMode(p, selectUrl: s.bookSourceUrl);
      case 'delete':
        await _confirmDeleteSource(p, s);
    }
  }

  /// AI 修復 [urls] 這幾個書源：一個用單一書源的修復頁，幾個用整批修復
  /// （ADR 0054）。修復頁關了照修；修完時清單由 provider 重讀，這裡在頁面
  /// 關掉時再讀一次（例如按了還原）。
  Future<void> _aiRepair(SourceManagerProvider p, List<String> urls) async {
    if (urls.length > 1) {
      return _repairBatch(p, urls, title: 'AI 修復 ${urls.length} 個書源');
    }
    final source = urls.isEmpty ? null : await p.getFullSource(urls.single);
    if (source == null || !mounted) return;
    await openAiRepair(context, source);
    if (mounted) await p.loadSources(showLoading: false);
  }

  /// 整批修復 [urls] 這些書源（docs/design/screens.md「修復異常書源」）。
  Future<void> _repairBatch(
    SourceManagerProvider p,
    List<String> urls, {
    required String title,
  }) async {
    final sources = [for (final url in urls) ?await p.getFullSource(url)];
    if (!mounted) return;
    await openSourceRepair(context, sources, title: title);
    if (mounted) await p.loadSources(showLoading: false);
  }

  Future<void> _confirmAiRestore(SourceManagerProvider p, BookSource s) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '把「${s.bookSourceName}」換回 AI 修改前？',
      message: 'AI 修好之後的改動也會一起換掉。',
      confirmLabel: '還原',
      destructive: true,
      irreversible: true,
    );
    if (!confirmed || !mounted) return;
    await _runAction(() async {
      await restoreAiRepair(s.bookSourceUrl);
      await p.loadSources();
    }, errorPrefix: '還原書源失敗');
  }

  Future<void> _confirmDeleteSource(
    SourceManagerProvider p,
    BookSource s,
  ) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除「${s.bookSourceName}」？',
      confirmLabel: '刪除',
      destructive: true,
      irreversible: true,
    );
    if (!confirmed || !mounted) return;
    await _runAction(() => p.deleteSource(s), errorPrefix: '刪除書源失敗');
  }

  Future<void> _confirmDeleteSelected(
    BuildContext context,
    SourceManagerProvider p,
  ) async {
    final count = p.selectedUrls.length;
    if (count == 0) return;
    final messenger = ScaffoldMessenger.of(context);
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除 $count 個書源？',
      confirmLabel: '刪除',
      destructive: true,
      irreversible: true,
    );
    if (!confirmed) return;
    try {
      await p.deleteSelected();
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: UiText('已刪除 $count 個書源')));
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: UiText(failureMessage('刪除書源', error))),
      );
    }
  }

  /// 多選的書源加入或移出一個分組：底部面板上面是分組名稱的輸入列，下面
  /// 列出現有的分組，點了填進輸入列；頁首右邊「加入」「移出」。
  Future<void> _showSelectionGroupDialog(
    BuildContext context,
    SourceManagerProvider p, {
    required bool remove,
  }) async {
    final pageContext = context;
    final action = remove ? '移出' : '加入';
    String? inputError;
    await AppBottomSheet.showCustom<void>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) => TextControllersScope(
        initialTexts: const [''],
        builder: (sheetContext, fields) => StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final ctrl = fields.single;
            Future<void> submit() async {
              final text = ctrl.text.trim();
              if (text.isEmpty) {
                setSheetState(() => inputError = '輸入或選一個分組');
                return;
              }
              final error = sourceGroupNameError(text);
              if (error != null) {
                setSheetState(() => inputError = error);
                return;
              }
              final selected = p.selectedUrls;
              Navigator.pop(sheetContext);
              try {
                if (remove) {
                  await p.selectionRemoveFromGroups(selected, text);
                } else {
                  await p.selectionAddToGroups(selected, text);
                }
              } catch (error) {
                if (pageContext.mounted) {
                  ScaffoldMessenger.of(pageContext).showSnackBar(
                    SnackBar(
                      content: UiText(failureMessage('$action分組', error)),
                    ),
                  );
                }
              }
            }

            return AppBottomSheet(
              title: '$action分組',
              trailing: GlassTextButton(
                label: action,
                emphasized: true,
                onPressed: submit,
              ),
              children: [
                GroupedSection(
                  margin: EdgeInsets.zero,
                  topGap: AppSpacing.md,
                  children: [
                    GroupedTextFieldRow(
                      controller: ctrl,
                      hintText: '分組名稱',
                      errorText: inputError,
                      // 每次輸入都重建，下面清單的勾才跟著輸入列的內容。
                      onChanged: (_) => setSheetState(() => inputError = null),
                    ),
                  ],
                ),
                if (p.userGroups.isNotEmpty)
                  GroupedSection(
                    margin: EdgeInsets.zero,
                    children: [
                      for (final g in p.userGroups)
                        GroupedCheckRow(
                          title: g,
                          translate: false,
                          selected: ctrl.text.trim() == g,
                          onTap: () => setSheetState(() {
                            ctrl.value = TextEditingValue(
                              text: g,
                              selection: TextSelection.collapsed(
                                offset: g.length,
                              ),
                            );
                            inputError = null;
                          }),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _importWithPreview(BuildContext context, String jsonStr) async {
    final p = context.read<SourceManagerProvider>();
    final messenger = ScaffoldMessenger.of(context);
    try {
      await importSourcesWithPreview(
        context,
        jsonStr,
        importer: p.importSources,
      );
    } catch (e) {
      if (context.mounted) {
        messenger.showSnackBar(
          SnackBar(content: UiText(failureMessage('匯入', e))),
        );
      }
    }
  }

  Future<void> _showImportDialog(BuildContext context, bool isUrl) async {
    final pageContext = context;
    String? inputError;
    await showStatefulAppAlert<void>(
      context: context,
      fieldTexts: const [''],
      builder: (dialogContext, setDialogState, fields) => AppAlert<bool>(
        title: isUrl ? '網路匯入' : '文本匯入',
        onAction: (confirmed) async {
          if (!confirmed) {
            Navigator.pop(dialogContext);
            return;
          }
          final p = pageContext.read<SourceManagerProvider>();
          final input = fields.single.text.trim();
          if (input.isEmpty) {
            setDialogState(() => inputError = isUrl ? '請輸入匯入網址' : '請貼上書源 JSON');
            return;
          }
          Navigator.pop(dialogContext);
          await _runImportFlow(() async {
            if (isUrl) {
              final jsonText = await p.fetchImportTextFromUrl(input);
              if (!pageContext.mounted) return;
              await _importWithPreview(pageContext, jsonText);
            } else if (pageContext.mounted) {
              await _importWithPreview(pageContext, input);
            }
          }, errorPrefix: isUrl ? '網路匯入失敗' : '文本匯入失敗');
        },
        content: AlertTextField(
          controller: fields.single,
          hintText: isUrl ? 'https://' : null,
          errorText: inputError,
          maxLines: 5,
          onChanged: (_) {
            if (inputError != null) {
              setDialogState(() => inputError = null);
            }
          },
        ),
        actions: const [
          AppAlertAction(label: '取消', value: false),
          AppAlertAction(label: '匯入', value: true, isDefault: true),
        ],
      ),
    );
  }

  Future<void> _importFromFile(BuildContext context) async {
    await _runImportFlow(() async {
      final path = await AppFileSelectionService.instance
          .pickBookSourceImportPath();
      if (path == null) return;
      final content = await readImportTextFile(path);
      if (context.mounted) await _importWithPreview(context, content);
    }, errorPrefix: '讀取匯入檔案失敗');
  }

  Future<void> _importFromClipboard(BuildContext context) async {
    await _runImportFlow(() async {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (!context.mounted) return;
      if (text == null || text.trim().isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: UiText('剪貼簿沒有可匯入的內容')));
        return;
      }
      await _importWithPreview(context, text);
    }, errorPrefix: '讀取剪貼簿失敗');
  }

  Future<void> _runImportFlow(
    Future<void> Function() operation, {
    required String errorPrefix,
  }) async {
    if (_isImporting) return;
    setState(() => _isImporting = true);
    try {
      await operation();
    } catch (error, stackTrace) {
      AppLog.e('$errorPrefix: $error', error: error, stackTrace: stackTrace);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: UiText('$errorPrefix：${userErrorReason(error)}')),
        );
      }
    } finally {
      if (mounted) setState(() => _isImporting = false);
    }
  }

  Future<void> _openEditor(SourceManagerProvider p, String sourceUrl) async {
    final full = await p.beginEditing(sourceUrl);
    if (full == null) return;
    // 登入、搜尋前先存好、留在編輯頁的那一次也算改了資料庫；返回時的
    // 結果要用另一個變數接，不能蓋掉 onSaved 記下的。
    var saved = false;
    var changed = false;
    // 編輯時改了網址的話，存下的是新網址：合併優先留下的照它。
    var savedUrl = sourceUrl;
    try {
      if (mounted) {
        final result = await Navigator.of(context).push<bool>(
          MaterialPageRoute(
            builder: (_) => SourceEditorPage(
              source: full,
              onSaved: (url) {
                saved = true;
                savedUrl = url;
              },
            ),
          ),
        );
        changed = result == true || saved;
      }
    } finally {
      await p.endEditing(sourceUrl, changed: changed, savedUrl: savedUrl);
    }
  }

  Future<void> _openNewEditor(SourceManagerProvider provider) async {
    var saved = false;
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => SourceEditorPage(onSaved: (_) => saved = true),
      ),
    );
    if ((changed == true || saved) && mounted) await provider.loadSources();
  }

  Future<void> _runAction(
    Future<void> Function() operation, {
    required String errorPrefix,
  }) async {
    try {
      await operation();
    } catch (error, stackTrace) {
      AppLog.e('$errorPrefix: $error', error: error, stackTrace: stackTrace);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: UiText('$errorPrefix：${userErrorReason(error)}')),
      );
    }
  }
}
