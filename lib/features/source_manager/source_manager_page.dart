import 'dart:async';

import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/work_phase.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/storage/import_text_file.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/platform/app_file_selection_service.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/still_work.dart';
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
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';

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
  bool allSelected,
  bool hasVisibleSources,
  bool busy,
  bool expectsSources,
});

/// 校驗狀態列要跟著變的值。
typedef _CheckBarShape = ({
  bool starting,
  WorkPhase? phase,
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

/// 骨架底下的資料到了，先分幾幀把列的高度量好，再換上內容：整個畫面的列一次
/// 量完再建，那一幀會超時（同 [GroupedListView] 的進場）。骨架照上次記下的列
/// 畫過時高度都記著，當場就換。
class _MeasuredFirst extends StatefulWidget {
  const _MeasuredFirst({
    required this.loading,
    required this.measure,
    required this.builder,
  });

  final bool loading;

  /// 量列的高度；[GroupedItemShape.isFull] 時停下，下一幀接著量。
  final void Function(BuildContext context) measure;
  final Widget Function(BuildContext context, bool loading) builder;

  @override
  State<_MeasuredFirst> createState() => _MeasuredFirstState();
}

class _MeasuredFirstState extends State<_MeasuredFirst> {
  /// 一幀最多量幾段字；量不到 [_few] 段的那一幀接著換上內容。
  static const int _perFrame = 16;
  static const int _few = 4;

  /// 最多等幾幀。一個畫面的字比記得住的多時（極高的螢幕），前面量過的會被
  /// 擠掉，怎麼量都量不完；到了就直接換上內容。
  static const int _maxFrames = 16;
  int _frames = 0;

  /// 載入中的那一份；量的時候照樣留著，骨架不照剛到的資料變樣子
  /// （同 [SkeletonSwitcher]）。沒有的話不必等。
  Widget? _loading;

  bool _measured(BuildContext context) {
    if (_frames++ == _maxFrames) return true;
    final (value: _, :complete, :measured) = GroupedItemShape.measureSome(
      _perFrame,
      () => widget.measure(context),
    );
    if (complete && measured <= _few) return true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (widget.loading) {
      _frames = 0;
      return _loading = widget.builder(context, true);
    }
    if (_loading case final loading? when !_measured(context)) return loading;
    _loading = null;
    return widget.builder(context, false);
  }
}

/// 匯入中：清單的列元件不跟著頁面重建，能不能按各自讀這裡。
class _ImportingScope extends InheritedWidget {
  const _ImportingScope({required this.importing, required super.child});

  final bool importing;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ImportingScope>()!.importing;

  @override
  bool updateShouldNotify(_ImportingScope oldWidget) =>
      importing != oldWidget.importing;
}

/// 書源列現在用的那一筆：重讀清單後換成新讀到的（[_adoptSources]），列元件
/// 不換，按下去改的也是新的那一筆。
class _SourceCell {
  _SourceCell(this.source);

  BookSource source;

  /// 上次建好的列與它當時在清單裡的樣子（標頭、圓角、分隔線）。
  (Object, Widget)? row;
}

class _SourceManagerPageContentState extends State<_SourceManagerPageContent>
    with TickerProviderStateMixin {
  final _searchController = TextEditingController();
  bool _isImporting = false;

  /// Telegram 式編輯模式：左側勾選圈。底部批次工具列有書源時一直在，
  /// 沒選書源時按鈕灰著。有選取時也視為編輯模式，避免選取狀態沒有出口。
  final ValueNotifier<bool> _editMode = ValueNotifier(false);

  /// 讀清單時併掉了重複書源（ADR 0062）：從底部提示。
  ValueNotifier<int>? _merged;

  SourceManagerProvider? _provider;

  /// 校驗狀態列只有一段，用一個固定的鍵認它。
  static const _checkBar = 'checkBar';
  late final _checkBarMotion = RowMotion<String>(vsync: this);

  /// 還沒校驗過、也沒有校驗在跑時狀態列不佔位置；開始校驗時拉開，之後
  /// 一直在。
  late bool _checkBarShown = _hasCheck;

  bool get _hasCheck {
    final p = _provider!;
    return sourceCheckStarting ||
        p.sourceCheckPhase != null ||
        p.pausedCheck.isPaused ||
        p.hasLastCheckReport;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_provider != null) return;
    final provider = _provider = context.read<SourceManagerProvider>()
      ..addListener(_followCheck);
    // 校驗服務一秒通知幾次、[SourceManagerProvider] 再合併，按下去快一秒才
    // 知道；佔住背景工作的位置則馬上通知，狀態列一按就拉開。
    BackgroundWork.instance.addListener(_followCheck);
    _merged = provider.duplicatesMerged..addListener(_sayMerged);
  }

  bool _checkFollowed = false;

  /// 換手的途中（佔住位置到開始、停下到暫停好）會連著通知幾次，前後的樣子
  /// 一次看完再決定要不要動。
  void _followCheck() {
    if (_checkFollowed) return;
    _checkFollowed = true;
    scheduleMicrotask(_moveCheckBar);
  }

  void _moveCheckBar() {
    _checkFollowed = false;
    if (!mounted || _checkBarShown == _hasCheck) return;
    setState(() => _checkBarShown = !_checkBarShown);
    _checkBarMotion.run(
      context,
      _checkBar,
      opening: _checkBarShown,
      whole: () => true,
      onDone: () => setState(() {}),
    );
  }

  void _sayMerged() {
    if (!mounted) return;
    final count = context.read<SourceManagerProvider>().lastMergedDuplicates;
    AppNotice.of(context).show('已合併 $count 個同網站重複的書源');
  }

  @override
  void dispose() {
    StillWork.instance.remove(_warmHosts);
    _provider?.removeListener(_followCheck);
    BackgroundWork.instance.removeListener(_followCheck);
    _merged?.removeListener(_sayMerged);
    _checkBarMotion.dispose();
    _searchController.dispose();
    _editMode.dispose();
    super.dispose();
  }

  /// 清單出來後趁畫面靜止先拆好網址的主機，一格拆一批，一頁做一次。
  bool _hostsWarmed = false;

  void _warmHosts() {
    if (context.read<SourceManagerProvider>().warmHosts()) {
      StillWork.instance.add(_warmHosts);
    }
  }

  bool _isEditing(SourceManagerProvider p) =>
      _editMode.value || p.selectedSourceCount > 0;

  void _enterEditMode(SourceManagerProvider p, {String? selectUrl}) {
    _editMode.value = true;
    if (selectUrl != null && !p.selectedUrls.contains(selectUrl)) {
      AppHaptics.select();
      p.toggleSelect(selectUrl);
    }
  }

  void _exitEditMode(SourceManagerProvider p) {
    _editMode.value = false;
    p.clearSelection();
  }

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    // 整頁只聽外殼要跟著變的值：開關一筆書源時外殼不動，只有那一列自己
    // 重建（ADR 0037 策略二）。
    // 進出編輯模式只換外殼，清單不跟著重建：列裡會變的幾塊自己讀
    // [SourceEditingScope]。
    return ValueListenableBuilder<bool>(
      valueListenable: _editMode,
      child: _buildMainContent(context),
      builder: (context, editMode, main) =>
          Selector<SourceManagerProvider, _PageShell>(
            child: main,
            selector: (_, p) => (
              hasSelection: p.selectedSourceCount > 0,
              totalCount: p.totalSourceCount,
              loading: p.isLoading,
            ),
            shouldRebuild: (before, after) =>
                before.hasSelection != after.hasSelection ||
                before.totalCount != after.totalCount ||
                before.loading != after.loading,
            builder: (context, shell, main) {
              // 書源全部刪光時順便結束編輯模式，之後匯入才不會直接回到選取狀態。
              if (editMode && shell.totalCount == 0 && !shell.loading) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _editMode.value = false;
                });
              }
              final editing =
                  (editMode || shell.hasSelection) && shell.totalCount > 0;
              return PopScope<void>(
                canPop: !editing,
                onPopInvokedWithResult: (didPop, _) {
                  if (!didPop) {
                    _exitEditMode(context.read<SourceManagerProvider>());
                  }
                },
                child: _buildScaffold(context, nav, main!, editing: editing),
              );
            },
          ),
    );
  }

  /// 狀態列拉開途中只有頁首與內容讓出的高度逐格變，清單與工具列不重建。
  Widget _buildScaffold(
    BuildContext context,
    NavigatorState nav,
    Widget main, {
    required bool editing,
  }) {
    final body = _ImportingScope(
      importing: _isImporting,
      child: SourceEditingScope(editing: editing, child: main),
    );
    final toolbar = _buildSelectActionBar(context);
    final checkBar = _checkBarMotion.turnOf(_checkBar, open: _checkBarShown);
    return AnimatedBuilder(
      animation: checkBar,
      builder: (context, _) => Scaffold(
        extendBodyBehindAppBar: true,
        extendBody: true,
        appBar: PreferredSize(
          preferredSize: _headerSize(checkBar.value),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              _buildHeader(
                context,
                nav,
                editing: editing,
                checkBar: checkBar.value,
              ),
              // 匯入的進度條貼著頁首淡出的下緣，同搜尋頁：不佔高度，清單不動。
              if (_isImporting)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(
                    minHeight: 2,
                    backgroundColor: Colors.transparent,
                    semanticsLabel: context.ui('正在處理書源匯入'),
                  ),
                ),
            ],
          ),
        ),
        body: body,
        bottomNavigationBar: toolbar,
      ),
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
            actionName: '啟用書源',
          ),
          onDisable: () => _runAction(
            () => provider.batchSetEnabled(false),
            actionName: '停用書源',
          ),
          onAddGroup: () =>
              _showSelectionGroupDialog(context, provider, remove: false),
          onRemoveGroup: () =>
              _showSelectionGroupDialog(context, provider, remove: true),
          onEnableExplore: () => _runAction(
            () => provider.batchSetEnabledExplore(true),
            actionName: '啟用發現',
          ),
          onDisableExplore: () => _runAction(
            () => provider.batchSetEnabledExplore(false),
            actionName: '停用發現',
          ),
          onSelectInterval: () {
            final before = provider.selectedSourceCount;
            provider.checkSelectedInterval();
            if (provider.selectedSourceCount != before) AppHaptics.select();
          },
          onMoveToTop: () =>
              _runAction(provider.moveSelectedToTop, actionName: '移動書源'),
          onMoveToBottom: () =>
              _runAction(provider.moveSelectedToBottom, actionName: '移動書源'),
          onExport: () => _runAction(() async {
            final notices = AppNotice.of(context);
            final copiedToClipboard = await provider.exportSelected();
            if (!mounted) return;
            notices.show(copiedToClipboard ? '已複製書源' : '書源過多，已改用分享方式匯出');
          }, actionName: '匯出書源'),
          onShare: () =>
              _runAction(provider.shareSelectedSources, actionName: '分享書源'),
          onCheckSource: () {
            SourceManagerDialogs.showCheckConfigDialog(context, provider);
          },
          onAiRepair: () => _runAction(
            () => _aiRepair(provider, provider.selectedUrls.toList()),
            actionName: 'AI 修復',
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

  /// 頁首高度：一行搜尋框，加上校驗狀態列拉開的那一截。
  Size _headerSize(double checkBar) => GlassNavHeader(
    bottomHeight: SourceCheckStatusBar.heightOf(context),
    bottomReveal: checkBar,
  ).preferredSize;

  Widget _buildHeader(
    BuildContext context,
    NavigatorState nav, {
    required bool editing,
    required double checkBar,
  }) {
    return Selector<SourceManagerProvider, _HeaderShape>(
      selector: (_, p) {
        final sources = p.sources;
        return (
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
          before.allSelected != after.allSelected ||
          before.hasVisibleSources != after.hasVisibleSources ||
          before.busy != after.busy ||
          before.expectsSources != after.expectsSources,
      builder: (context, shape, _) {
        final provider = context.read<SourceManagerProvider>();
        return _buildHeaderBar(
          context,
          nav,
          provider,
          shape,
          editing: editing,
          checkBar: checkBar,
        );
      },
    );
  }

  /// 上次建好的搜尋框：進出多選、勾選時頁首換兩側的按鈕，搜尋框沒變就
  /// 給同一個元件，不跟著重新排字。
  (bool, Widget)? _search;

  Widget _searchField(SourceManagerProvider provider, {required bool enabled}) {
    final last = _search;
    if (last != null && last.$1 == enabled) return last.$2;
    final field = SearchField(
      controller: _searchController,
      hintText: '搜尋書源名稱、網址',
      enabled: enabled,
      onChanged: provider.setSearchQuery,
    );
    _search = (enabled, field);
    return field;
  }

  Widget _buildHeaderBar(
    BuildContext context,
    NavigatorState nav,
    SourceManagerProvider provider,
    _HeaderShape shape, {
    required bool editing,
    required double checkBar,
  }) {
    final mutationEnabled = !_isImporting && !shape.busy;
    final bottom = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
      child: _buildCheckStatusBar(context, provider),
    );
    final bottomHeight = SourceCheckStatusBar.heightOf(context);

    // 搜尋框一直在，沒有書源時灰掉（ADR 0059）；多選時也在，可以換關鍵字接著勾。
    final search = _searchField(provider, enabled: shape.expectsSources);

    if (editing) {
      final busy = shape.busy || _isImporting;
      return GlassNavHeader.selecting(
        context,
        search: search,
        allSelected: shape.allSelected,
        onSelectAll: shape.hasVisibleSources && !busy
            ? () {
                AppHaptics.select();
                provider.selectAll();
              }
            : null,
        onDone: () => _exitEditMode(provider),
        bottom: bottom,
        bottomHeight: bottomHeight,
        bottomReveal: checkBar,
      );
    }

    // 進出多選時搜尋框不動、兩側按鈕的玻璃留著只改大小（GlassMorph）。
    return GlassNavHeader(
      morph: true,
      search: search,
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
              title: abnormalRepairTitle,
            ),
            actionName: abnormalRepairTitle,
          ),
          onAiRepairSettings: () async {
            await nav.push(
              MaterialPageRoute<void>(
                builder: (_) => const AiRepairSettingsPage(),
              ),
            );
            // 在對話助手裡可能開關過書源。
            if (mounted) await provider.loadSources(showLoading: false);
          },
          onDeleteByTags: () =>
              SourceManagerDialogs.confirmDeleteByTags(context, provider),
          importEnabled: !_isImporting,
          mutationEnabled: mutationEnabled,
        ),
      ],
      bottom: bottom,
      bottomHeight: bottomHeight,
      bottomReveal: checkBar,
    );
  }

  /// 校驗狀態列只聽自己顯示的進度與摘要，校驗跑著時不重建整頁。
  Widget _buildCheckStatusBar(
    BuildContext context,
    SourceManagerProvider provider,
  ) {
    // 開始、暫停與結束照背景工作的通知馬上換字，進度照 provider 合併過的。
    return ListenableBuilder(
      listenable: BackgroundWork.instance,
      builder: (context, _) => Selector<SourceManagerProvider, _CheckBarShape>(
        selector: (_, p) => (
          starting: sourceCheckStarting,
          phase: p.sourceCheckPhase,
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
          onTap: shape.phase != null || shape.paused || shape.hasReport
              ? () {
                  // 有異常就先篩出異常書源；已經篩著、校驗中（含還沒停好）或
                  // 全部可用時打開校驗詳情，狀態列的箭頭才不會點了沒反應。
                  final abnormal = SourceManagerProvider.groupFilter(
                    abnormalSourceGroupTag,
                  );
                  if (shape.phase == null &&
                      !shape.paused &&
                      shape.affectedCount > 0 &&
                      provider.filterGroup != abnormal) {
                    provider.setFilterGroup(abnormal);
                  } else {
                    SourceManagerDialogs.showCheckLog(context, provider);
                  }
                }
              : null,
        ),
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
    // 只有還沒有任何資料時才畫骨架；之後的重新載入保留清單與捲動位置。
    // 只畫上次記下的那幾列；沒有紀錄、上次沒有書源時不畫列，空著等內容。
    return _MeasuredFirst(
      loading: shape.loading && shape.totalCount == 0,
      measure: (context) => _measureRows(context, p, shape),
      builder: (context, loading) => SkeletonSwitcher(
        loading: loading,
        waitForCovers: CoverWait.brief,
        backdrop: AppChrome.of(context).groupedBackground,
        skeleton: shape.expectsSources
            ? _insetBy(
                (padding) => SourceListSkeleton(
                  padding:
                      EdgeInsets.only(
                        top: padding.top,
                        bottom: padding.bottom + AppGrouped.sectionGap,
                      ) +
                      ReadableWidth.insetOf(context),
                  count: shape.lastSourceCount,
                  rows: shape.lastRows,
                  progressOf: p.checkService.progressOf,
                ),
              )
            : const SizedBox.shrink(),
        builder: (context) => ListSwap(
          view: p.listView,
          builder: (context, controller) =>
              _buildLoadedContent(context, p, shape, controller),
        ),
      ),
    );
  }

  /// 剛換上清單時會排到的那幾列，高度先量好記著（列還沒輪到建時照它佔位）。
  void _measureRows(
    BuildContext context,
    SourceManagerProvider p,
    _ListShape shape,
  ) {
    var room =
        MediaQuery.sizeOf(context).height +
        RenderAbstractViewport.defaultCacheExtent;
    for (final source in shape.sources) {
      if (room <= 0 || GroupedItemShape.isFull) return;
      room -= SourceListSkeleton.rowHeightFor(
        context,
        source,
        progress: p.checkService.progressOf(source.bookSourceUrl),
      );
    }
  }

  /// 頁首高度會動（校驗狀態列拉開），讓出的高度各自聽：清單的列不跟著重建。
  static Widget _insetBy(Widget Function(EdgeInsets padding) build) =>
      Builder(builder: (context) => build(MediaQuery.paddingOf(context)));

  Widget _buildLoadedContent(
    BuildContext context,
    SourceManagerProvider p,
    _ListShape shape,
    ScrollController controller,
  ) {
    final chrome = AppChrome.of(context);
    Widget stateView(Widget child) => _insetBy(
      (padding) => Padding(
        padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
        child: child,
      ),
    );

    if (shape.loadError != null && shape.totalCount == 0) {
      return stateView(
        AppStateView(
          icon: Icons.error_outline_rounded,
          title: '書源載入失敗',
          description: shape.loadError,
          tone: AppStateTone.error,
          actions: [
            AppStateAction(
              label: '重試',
              icon: Icons.refresh_rounded,
              onPressed: p.loadSources,
            ),
          ],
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
            actions: [
              AppStateAction(
                label: '從網址匯入',
                icon: Icons.link_rounded,
                onPressed: _isImporting
                    ? null
                    : () => _showImportDialog(context, true),
              ),
              AppStateAction(
                label: '從檔案匯入',
                icon: Icons.file_open_outlined,
                onPressed: _isImporting ? null : () => _importFromFile(context),
              ),
            ],
          ),
        );
      }
      return stateView(
        AppStateView(
          icon: Icons.search_off,
          title: '找不到符合條件的書源',
          actions: [
            AppStateAction(
              label: '清除搜尋與篩選',
              icon: Icons.clear_rounded,
              onPressed: () {
                _searchController.clear();
                p.setSearchQuery('');
                p.setFilterGroup('全部');
              },
            ),
          ],
        ),
      );
    }
    if (!_hostsWarmed) {
      _hostsWarmed = true;
      StillWork.instance.add(_warmHosts);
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
    final ids = [for (final source in list) source.bookSourceUrl];
    _adoptSources(list, ids);
    Widget itemAt(int i) {
      final source = list[i];
      final isLastInGroup = i == list.length - 1 || startsHostGroup(i + 1);
      final showHostHeader = !canReorder && startsHostGroup(i);
      final firstInGroup = i == 0 || startsHostGroup(i);
      final cell = _cells.putIfAbsent(
        source.bookSourceUrl,
        () => _SourceCell(source),
      );
      // 位置上的樣子沒變就給同一個元件，那一列不跟著清單重建。
      final place = (
        showHostHeader ? hostLabels[i] : null,
        i == 0,
        firstInGroup,
        isLastInGroup,
      );
      if (cell.row case (final was, final row) when was == place) return row;
      final row = CoverRevealSlot(
        key: ValueKey(source.bookSourceUrl),
        placeholderBuilder: (context) => ListSwapSlot.placeholder(
          context,
          (context) => SizedBox(
            height:
                SourceListSkeleton.rowHeightFor(
                  context,
                  cell.source,
                  progress: p.checkService.progressOf(source.bookSourceUrl),
                ) +
                (showHostHeader
                    ? SourceItemTile.hostHeaderHeight(
                        context,
                        hostLabels[i],
                        first: i == 0,
                      )
                    : 0),
          ),
        ),
        child: Selector<SourceManagerProvider, _SourceRowShape>(
          selector: (_, provider) => _sourceRowShape(provider, cell.source),
          builder: (context, _, _) {
            final source = cell.source;
            final content = SourceRowContent(
              source: source,
              checkService: p.checkService,
              selection: (builder) => Selector<SourceManagerProvider, bool>(
                selector: (_, provider) =>
                    provider.isSourceSelected(source.bookSourceUrl),
                builder: (_, selected, _) => builder(selected),
              ),
              showSeparator: !isLastInGroup,
              exploreDot: _buildExploreDot(cell),
              tags: _buildTags(cell),
              trailing: _buildTrailing(p, cell),
            );
            final tile = _buildItem(
              p,
              cell,
              index: i,
              content: content,
              showHostHeader: showHostHeader,
              hostLabel: groupByHost ? hostLabels[i] : '',
              firstInGroup: firstInGroup,
              showSeparator: !isLastInGroup,
            );
            // 批次作業、校驗與這一列正在改時整列不能按；用 AbsorbPointer
            // 擋在手勢前面，換了只重建這一層，列本身不動（ADR 0037 策略二）。
            return Selector<SourceManagerProvider, bool>(
              selector: (context, provider) =>
                  _ImportingScope.of(context) ||
                  provider.isSourceLocked(source.bookSourceUrl),
              builder: (context, locked, child) =>
                  AbsorbPointer(absorbing: locked, child: child),
              child: tile,
            );
          },
        ),
      );
      cell.row = (place, row);
      return row;
    }

    final rows = DragReorderSliverList.builder(
      itemCount: list.length,
      findChildIndexCallback: DragReorder.indexFinder(ids),
      itemBuilder: (ctx, i) => itemAt(i),
    );
    return ColoredBox(
      color: chrome.groupedBackground,
      child: SwipeActionsGroup(
        child: _EditingBuilder(
          builder: (context, editing, child) => DragReorder(
            ids: ids,
            // 只有手動排序能拖；編輯模式改用列尾的把手，長按照舊不接。
            enabled: canReorder,
            holdToDrag: !editing,
            look: const DragReorderLook.slices(),
            // 篩選、搜尋與其他排序時整份換掉，不滑。
            slidesChanges: canReorder,
            onReorder: (move) =>
                _runAction(() => p.reorderSource(move), actionName: '調整書源排序'),
            child: child!,
          ),
          child: CustomScrollView(
            controller: controller,
            slivers: [
              _insetBy(
                (padding) =>
                    SliverPadding(padding: EdgeInsets.only(top: padding.top)),
              ),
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
                    _insetBy(
                      (padding) => SliverPadding(
                        padding: EdgeInsets.only(
                          bottom: padding.bottom + AppGrouped.sectionGap,
                        ),
                        sliver: rows,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 建過的列；重讀清單、匯入、批次作業時列元件都是同一個，只有真的變了的
  /// 那幾列重建。
  final Map<String, _SourceCell> _cells = {};

  /// 清單換了一份：建過的列換成新讀到的書源，不在清單裡的不留。
  void _adoptSources(List<BookSource> list, List<String> ids) {
    if (_cells.isEmpty) return;
    for (final source in list) {
      _cells[source.bookSourceUrl]?.source = source;
    }
    final present = ids.toSet();
    _cells.removeWhere((url, _) => !present.contains(url));
  }

  /// 這一列會跟著變的純值。[BookSource] 是就地修改的（[toggleEnabled] 直接
  /// 改 `enabled`），選物件本身看不到變化；記錄裡的欄位只決定要不要重建，
  /// [SourceRowContent] 照同一筆書源建。開關的值、批次作業的鎖與「發現」
  /// 開關另外用窄的 Selector 聽，不列在這裡（ADR 0037 策略二）。
  _SourceRowShape _sourceRowShape(SourceManagerProvider p, BookSource source) =>
      (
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
  Widget _buildTrailing(SourceManagerProvider p, _SourceCell cell) {
    final url = cell.source.bookSourceUrl;
    return Selector<
      SourceManagerProvider,
      ({bool editing, bool enabled, bool locked, bool canDrag})
    >(
      selector: (context, provider) {
        final editing = SourceEditingScope.of(context);
        final locked =
            _ImportingScope.of(context) || provider.isSourceLocked(url);
        return (
          editing: editing,
          enabled: cell.source.enabled,
          locked: locked,
          canDrag: editing && provider.canReorder && !locked,
        );
      },
      builder: (context, shape, _) => SourceRowTrailing(
        editing: shape.editing,
        child: shape.editing
            ? (shape.canDrag ? _buildDragHandle(context, cell.source) : null)
            : SourceEnabledSwitch(
                sourceName: cell.source.bookSourceName,
                value: shape.enabled,
                onChanged: shape.locked
                    ? null
                    : (_) => _runAction(
                        () => p.toggleEnabled(cell.source),
                        actionName: '更新書源狀態',
                      ),
              ),
      ),
    );
  }

  /// 編輯模式的排序把手：拖曳調整順序，讀屏念「拖曳調整 <書源> 順序」。
  Widget _buildDragHandle(BuildContext context, BookSource source) {
    return DragReorderHandle(
      child: Semantics(
        label:
            '${context.ui('拖曳調整')} '
            '${source.bookSourceName} '
            '${context.ui('順序')}',
        child: SizedBox.square(
          dimension: AppGlass.buttonSize,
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
  Widget _buildExploreDot(_SourceCell cell) {
    if (!cell.source.hasExploreUrl) return const SizedBox.shrink();
    return Selector<SourceManagerProvider, bool>(
      selector: (_, _) => cell.source.enabledExplore,
      builder: (context, enabled, _) => SourceExploreDot(enabled: enabled),
    );
  }

  /// 功能標籤那一排只聽這一筆的發現開關：「發／停發」換了只重建標籤。
  Widget _buildTags(_SourceCell cell) {
    return Selector<SourceManagerProvider, bool>(
      selector: (_, _) => cell.source.enabledExplore,
      builder: (context, enabledExplore, _) => SourceFunctionTags(
        tags: sourceFunctionTags(cell.source, enabledExplore: enabledExplore),
      ),
    );
  }

  Widget _buildItem(
    SourceManagerProvider p,
    _SourceCell cell, {
    required int index,
    required Widget content,
    required bool showHostHeader,
    required String hostLabel,
    required bool firstInGroup,
    required bool showSeparator,
  }) {
    final url = cell.source.bookSourceUrl;
    // 鎖住時 AbsorbPointer 已經擋掉手指；讀屏的自訂動作不經手勢，這裡再擋一次。
    bool locked() => _isImporting || p.isSourceLocked(url);
    Widget previewContent(BuildContext context) => SourceRowContent(
      source: cell.source,
      checkService: p.checkService,
      showSeparator: false,
      exploreDot: cell.source.hasExploreUrl
          ? SourceExploreDot(enabled: cell.source.enabledExplore)
          : const SizedBox.shrink(),
      tags: SourceFunctionTags(tags: sourceFunctionTags(cell.source)),
      // 預覽不接收觸控，開關保持一般外觀而非停用的淡色。
      trailing: SourceRowTrailing(
        editing: false,
        child: SourceEnabledSwitch(
          sourceName: cell.source.bookSourceName,
          value: cell.source.enabled,
          onChanged: (_) => _runAction(
            () => p.toggleEnabled(cell.source),
            actionName: '更新書源狀態',
          ),
        ),
      ),
    );
    final tile = SourceItemTile(
      key: ValueKey(url),
      source: cell.source,
      index: index,
      showHostHeader: showHostHeader,
      hostLabel: hostLabel,
      firstInGroup: firstInGroup,
      showSeparator: showSeparator,
      content: content,
      previewBuilder: previewContent,
      onTap: () async {
        if (locked()) return;
        if (_isEditing(p)) {
          AppHaptics.select();
          p.toggleSelect(url);
          return;
        }
        await _openEditor(p, url);
      },
      onLongPress: (rect, preview) {
        if (locked()) return;
        _showSourceMenu(p, cell.source, rect, preview);
      },
      onEdit: () {
        if (locked()) return;
        _openEditor(p, url);
      },
      onMoveToTop: () {
        if (locked()) return;
        _runAction(() => p.moveToTop(url), actionName: '移動書源');
      },
      onDelete: () {
        if (locked()) return;
        _confirmDeleteSource(p, cell.source);
      },
    );
    return DragReorderItem(
      id: url,
      onHold: (rect) {
        if (locked()) return;
        _showSourceMenu(
          p,
          cell.source,
          rect,
          Builder(
            builder: (context) => Material(
              color: AppChrome.of(context).groupedSurface,
              child: previewContent(context),
            ),
          ),
          alreadyLifted: true,
        );
      },
      child: tile,
    );
  }

  /// 長按書源：列浮起預覽，旁邊列出單一書源的動作。
  Future<void> _showSourceMenu(
    SourceManagerProvider p,
    BookSource s,
    Rect sourceRect,
    Widget preview, {
    bool alreadyLifted = false,
  }) async {
    final nav = Navigator.of(context);
    final action = await showContextPreviewMenu<String>(
      context: context,
      sourceRect: sourceRect,
      alreadyLifted: alreadyLifted,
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
          // 登入完校驗一次，看標記就知道有沒有登入成功。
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
          actionName: 'AI 修復',
        );
      case 'ai_restore':
        await _confirmAiRestore(p, s);
      case 'explore':
        await _runAction(() => p.toggleEnabledExplore(s), actionName: '更新發現狀態');
      case 'top':
        await _runAction(
          () => p.moveToTop(s.bookSourceUrl),
          actionName: '移動書源',
        );
      case 'bottom':
        await _runAction(
          () => p.moveToBottom(s.bookSourceUrl),
          actionName: '移動書源',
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

  /// 整批修復 [urls] 這些書源。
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
      message: 'AI 修好之後改的規則也會一起換掉。',
      confirmLabel: '還原',
      irreversible: true,
    );
    if (!confirmed || !mounted) return;
    await _runAction(() async {
      await restoreAiRepair(s.bookSourceUrl);
      await p.loadSources();
    }, actionName: '還原書源');
  }

  Future<void> _confirmDeleteSource(
    SourceManagerProvider p,
    BookSource s,
  ) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除「${s.bookSourceName}」？',
      confirmLabel: '刪除',
      irreversible: true,
    );
    if (!confirmed || !mounted) return;
    final notices = AppNotice.of(context);
    await _runAction(() async {
      await p.deleteSource(s);
      // 確認框開著時清單被別的工作占住（例如開始校驗）就不會刪，不能說刪了。
      final kept = p.allSources.any(
        (source) => source.bookSourceUrl == s.bookSourceUrl,
      );
      if (mounted && !kept) notices.show('已刪除書源');
    }, actionName: '刪除書源');
  }

  Future<void> _confirmDeleteSelected(
    BuildContext context,
    SourceManagerProvider p,
  ) async {
    final count = p.selectedUrls.length;
    if (count == 0) return;
    final notices = AppNotice.of(context);
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除 $count 個書源？',
      confirmLabel: '刪除',
      irreversible: true,
    );
    if (!confirmed) return;
    final urls = Set<String>.of(p.selectedUrls);
    if (urls.isEmpty) return;
    try {
      await p.deleteSelected();
      // 確認框開著時清單被別的工作占住（例如開始校驗）就不會刪，不能說刪了。
      final kept = p.allSources.any(
        (source) => urls.contains(source.bookSourceUrl),
      );
      if (mounted && !kept) notices.show('已刪除 ${urls.length} 個書源');
    } catch (error) {
      if (!mounted) return;
      notices.show(failureMessage('刪除書源', error));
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
                  AppNotice.of(pageContext)
                      .show(failureMessage('$action分組', error));
                }
              }
            }

            return AppBottomSheet(
              title: '$action分組',
              dirty: ctrl.text.isNotEmpty,
              trailing: GlassTextButton(
                label: action,
                emphasized: true,
                onPressed: ctrl.isFilled ? submit : null,
              ),
              children: [
                GroupedSection(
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
    final notices = AppNotice.of(context);
    try {
      await importSourcesWithPreview(
        context,
        jsonStr,
        importer: p.importSources,
      );
    } catch (e) {
      if (context.mounted) {
        notices.show(failureMessage('匯入', e));
      }
    }
  }

  Future<void> _showImportDialog(BuildContext context, bool isUrl) async {
    final input = await showAppPrompt(
      context: context,
      title: isUrl ? '網路匯入' : '文本匯入',
      submitLabel: '匯入',
      hintText: isUrl ? 'https://' : null,
      autofocus: false,
      maxLines: 5,
    );
    if (input == null || !context.mounted) return;
    final p = context.read<SourceManagerProvider>();
    await _runImportFlow(() async {
      final jsonText = isUrl ? await p.fetchImportTextFromUrl(input) : input;
      if (context.mounted) await _importWithPreview(context, jsonText);
    }, actionName: isUrl ? '網路匯入' : '文本匯入');
  }

  Future<void> _importFromFile(BuildContext context) async {
    await _runImportFlow(() async {
      final path = await AppFileSelectionService.instance
          .pickBookSourceImportPath();
      if (path == null) return;
      final content = await readImportTextFile(path);
      if (context.mounted) await _importWithPreview(context, content);
    }, actionName: '讀取匯入檔案');
  }

  Future<void> _importFromClipboard(BuildContext context) async {
    await _runImportFlow(() async {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (!context.mounted) return;
      if (text == null || text.trim().isEmpty) {
        AppNotice.of(context).show('剪貼簿沒有可匯入的內容');
        return;
      }
      await _importWithPreview(context, text);
    }, actionName: '讀取剪貼簿');
  }

  Future<void> _runImportFlow(
    Future<void> Function() operation, {
    required String actionName,
  }) async {
    if (_isImporting) return;
    setState(() => _isImporting = true);
    try {
      await operation();
    } catch (error, stackTrace) {
      final message = failureMessage(actionName, error, stackTrace);
      if (mounted) {
        AppNotice.of(context).show(message);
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
    required String actionName,
  }) async {
    try {
      await operation();
    } catch (error, stackTrace) {
      final message = failureMessage(actionName, error, stackTrace);
      if (!mounted) return;
      AppNotice.of(context).show(message);
    }
  }
}

/// 進出編輯模式時只重建 [builder] 那一層，[child] 不動。
class _EditingBuilder extends StatelessWidget {
  const _EditingBuilder({required this.builder, required this.child});

  final Widget Function(BuildContext context, bool editing, Widget? child)
  builder;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      builder(context, SourceEditingScope.of(context), child);
}
