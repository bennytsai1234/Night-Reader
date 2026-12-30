import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/services.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/sync/replace_rule_sync.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_editor_sheet.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_select_bar.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_run.dart';
import 'package:night_reader/features/replace_rule/replace_rule_exchange.dart';
import 'package:night_reader/shared/share_json_file.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/list_swap.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:night_reader/shared/widgets/lists/trailing_swap.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

class ReaderReplaceRulePage extends StatefulWidget {
  const ReaderReplaceRulePage({super.key});

  @override
  State<ReaderReplaceRulePage> createState() => _ReaderReplaceRulePageState();
}

class _ReaderReplaceRulePageState extends State<ReaderReplaceRulePage> {
  final ReplaceRuleDao _replaceDao = getIt<ReplaceRuleDao>();
  final TextEditingController _searchController = TextEditingController();
  bool _loading = true;
  Object? _loadError;
  List<ReplaceRule> _rules = const <ReplaceRule>[];
  String _searchQuery = '';

  /// 多選：進入時先把長按的那一條選起來；清單重讀後把已經不在的編號清掉。
  /// 頁首、工具列與每一列各自聽它，勾選與進出多選都不重建整頁。
  final _RuleSelection _selection = _RuleSelection();

  Set<int> get _selectedIds => _selection.ids;

  /// 每條規則的那一列。改了一條只有它自己重建，整份清單不動。
  Map<int, _RuleRow> _rows = {};

  /// 置頂、置底換了看得到的順序時加一：先排好再換上（[ListSwap]）。
  int _arrangement = 0;

  @override
  void initState() {
    super.initState();
    _loadRules();
    ReplaceRuleSync.applied.addListener(_rulesSynced);
  }

  @override
  void dispose() {
    ReplaceRuleSync.applied.removeListener(_rulesSynced);
    unawaited(_adsChanges?.cancel());
    _searchController.dispose();
    _selection.dispose();
    super.dispose();
  }

  bool _syncReloadPending = false;

  /// 同步套用了另一台的規則：安靜地重讀清單。被別的頁面蓋著時等露出來才
  /// 讀，不疊在換頁動畫上（ADR 0018）。
  Future<void> _rulesSynced() async {
    if (_syncReloadPending) return;
    _syncReloadPending = true;
    await TransitionSettled.uncovered(context);
    _syncReloadPending = false;
    if (!mounted) return;
    await _refreshRules();
  }

  StreamSubscription<void>? _adsChanges;

  /// 開啟「AI 找廣告」。它在別的頁面存規則，提示上的「復原」又可能在回來之後
  /// 才按，所以從這時起跟著規則表重讀，做法同同步（[_rulesSynced]）。
  void _findAds() {
    _adsChanges ??= _replaceDao.watchChanges().listen((_) => _rulesSynced());
    unawaited(openAiShelfAds(navigator: Navigator.of(context)));
  }

  /// 改了規則（新增、編輯、刪除、切換啟用、置頂置底、多選、同步）之後
  /// 重讀：清單留在畫面上，讀到了直接換內容，不回到載入中。
  ///
  /// [moved]：置頂、置底之後，看得到的順序變了就整份先排好再換上。
  Future<void> _refreshRules({bool moved = false}) async {
    try {
      final rules = await _replaceDao.getAll();
      if (!mounted) return;
      final before = [for (final rule in _visibleRules) rule.id];
      final wasEmpty = _rules.isEmpty;
      _adopt(rules);
      final after = [for (final rule in _visibleRules) rule.id];
      final rearranged = !listEquals(before, after);
      // 看得到的還是同樣幾條、同樣順序：改到的那幾列自己重建。搜尋不到時前後
      // 都是空的，整份規則有沒有東西也要看：「還沒有」和「找不到」不一樣。
      if (_loadError != null || rearranged || wasEmpty != rules.isEmpty) {
        setState(() {
          _loadError = null;
          if (moved && rearranged) _arrangement++;
        });
      }
      final ids = {for (final rule in rules) rule.id};
      _selection.update(() {
        _selectedIds.removeWhere((id) => !ids.contains(id));
        if (rules.isEmpty) _selection.editing = false;
      });
    } catch (error) {
      AppLog.e('重讀替換規則失敗', error: error);
    }
  }

  /// 換上 [rules]；每一列換成新的內容，樣子沒變的不重建。
  void _adopt(List<ReplaceRule> rules) {
    _rules = rules;
    final old = _rows;
    _rows = {
      for (final rule in rules)
        rule.id: (old.remove(rule.id)?..cell.rule = rule) ?? _newRow(rule),
    };
  }

  /// 第一次讀與失敗後按「重試」：讀到之前畫骨架。
  Future<void> _loadRules() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final rules = await _replaceDao.getAll();
      if (!mounted) return;
      setState(() {
        _adopt(rules);
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = error;
      });
    }
  }

  /// 搜尋框比對規則名稱與分組；分組篩選不做（R16、R17）。
  List<ReplaceRule> get _visibleRules {
    final query = _searchQuery.toLowerCase();
    if (query.isEmpty) return _rules;
    return [
      for (final rule in _rules)
        if (rule.name.toLowerCase().contains(query) ||
            (rule.group ?? '').toLowerCase().contains(query))
          rule,
    ];
  }

  void _setSearchQuery(String value) {
    final query = value.trim();
    if (_searchQuery == query) return;
    setState(() => _searchQuery = query);
  }

  void _clearSearch() {
    _searchController.clear();
    _setSearchQuery('');
  }

  void _enterEditMode(ReplaceRule rule) {
    AppHaptics.select();
    _selection.update(() {
      _selection.editing = true;
      _selectedIds.add(rule.id);
    });
  }

  void _exitEditMode() {
    _selection.update(() {
      _selection.editing = false;
      _selectedIds.clear();
    });
  }

  void _toggleSelected(ReplaceRule rule) {
    AppHaptics.select();
    _selection.update(() {
      if (!_selectedIds.remove(rule.id)) _selectedIds.add(rule.id);
    });
  }

  /// 目前清單上（有搜尋時只看符合的）全選；都選好了就取消這些，被搜尋藏起來
  /// 的勾選不動（同書源管理）。
  void _toggleSelectAll() {
    final visible = _visibleRules;
    if (visible.isEmpty) return;
    AppHaptics.select();
    final allSelected = visible.every((rule) => _selectedIds.contains(rule.id));
    _selection.update(() {
      if (allSelected) {
        _selectedIds.removeAll(visible.map((rule) => rule.id));
      } else {
        _selectedIds.addAll(visible.map((rule) => rule.id));
      }
    });
  }

  Future<void> _openEditor({ReplaceRule? rule}) async {
    await ReaderReplaceRuleEditorSheet.show(
      context,
      rule: rule,
      onSave: (next) async {
        if (next.id == 0) {
          await _replaceDao.append(next);
        } else {
          await _replaceDao.upsert(next);
        }
      },
    );
    if (mounted) await _refreshRules();
  }

  Future<void> _deleteRule(ReplaceRule rule) async {
    try {
      await _replaceDao.deleteById(rule.id);
      await _refreshRules();
      if (!mounted) return;
      AppNotice.of(context).show('已刪除規則');
    } catch (error) {
      if (!mounted) return;
      AppNotice.of(context).show(failureMessage('刪除規則', error));
    }
  }

  /// 寫入後重讀清單；沒寫成時說「[action]失敗」。
  Future<void> _writeAndRefresh(
    String action,
    Future<void> Function() write, {
    bool moved = false,
  }) async {
    try {
      await write();
      await _refreshRules(moved: moved);
    } catch (error) {
      if (!mounted) return;
      AppNotice.of(context).show(failureMessage(action, error));
    }
  }

  Future<void> _toggleEnabled(ReplaceRule rule, bool enabled) =>
      _writeAndRefresh(
        '更新規則狀態',
        () => _replaceDao.updateEnabled(rule.id, enabled),
      );

  Future<void> _moveRule(ReplaceRule rule, {required bool toTop}) =>
      _writeAndRefresh(
        '移動規則',
        () => toTop
            ? _replaceDao.moveToTop(rule.id)
            : _replaceDao.moveToBottom(rule.id),
        moved: true,
      );

  /// 拖動一條規則：以整份規則存順序，搜尋中沒列出來的留在原位。先換好清單
  /// 再寫，寫完重讀；沒寫成時重讀會換回原本的順序。
  Future<void> _reorder(ReorderMove move) async {
    final arranged = move.applyTo(_rules, (rule) => rule.id);
    setState(() => _rules = arranged);
    try {
      await _replaceDao.updateOrders([for (final rule in arranged) rule.id]);
    } catch (error) {
      if (mounted) {
        AppNotice.of(context).show(failureMessage('移動規則', error));
      }
    }
    if (mounted) await _refreshRules();
  }

  Future<void> _setSelectedEnabled(bool enabled) async {
    final ids = _selectedIds.toList(growable: false);
    if (ids.isEmpty) return;
    await _writeAndRefresh(
      enabled ? '啟用規則' : '停用規則',
      () => _replaceDao.updateEnabledByIds(ids, enabled),
    );
  }

  /// 選中的規則，照套用的順序。
  List<ReplaceRule> get _selectedRules => [
    for (final rule in _rules)
      if (_selectedIds.contains(rule.id)) rule,
  ];

  /// 匯出選中：複製成 JSON（Legado 讀得懂，`encodeReplaceRules`）；太大放不進
  /// 剪貼簿時改用分享（同書源管理的「匯出選中」）。
  Future<void> _exportSelected() async {
    final rules = _selectedRules;
    if (rules.isEmpty) return;
    final notices = AppNotice.of(context);
    final json = encodeReplaceRules(rules);
    try {
      // Android Binder IPC 上限約 1 MB；超過時改走檔案分享。
      if (utf8.encode(json).length > 512 * 1024) {
        await _shareJson(json, rules);
        if (!mounted) return;
        notices.show('規則過多，已改用分享方式匯出');
        return;
      }
      await Clipboard.setData(ClipboardData(text: json));
      if (!mounted) return;
      notices.show('已複製替換規則');
    } catch (error) {
      if (!mounted) return;
      notices.show(failureMessage('匯出規則', error));
    }
  }

  /// 分享選中：存成 JSON 檔、用系統分享傳出去。
  Future<void> _shareSelected() async {
    final rules = _selectedRules;
    if (rules.isEmpty) return;
    final notices = AppNotice.of(context);
    try {
      await _shareJson(encodeReplaceRules(rules), rules);
    } catch (error) {
      if (!mounted) return;
      notices.show(failureMessage('分享規則', error));
    }
  }

  Future<void> _shareJson(String json, List<ReplaceRule> rules) =>
      shareJsonFile(
        json,
        fileName: rules.length == 1
            ? rules.single.name
            : 'export_${rules.length}_replace_rules',
        fallbackName: 'replaceRule',
        what: '替換規則',
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _selection,
    child: Builder(builder: _buildBody),
    builder: (context, body) {
      final editing = _selection.editing;
      return PopScope<void>(
        canPop: !editing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exitEditMode();
        },
        child: Scaffold(
          extendBodyBehindAppBar: true,
          appBar: _buildHeader(editing: editing),
          body: body,
        ),
      );
    },
  );

  /// 規則清單與多選工具列疊在一起：工具列浮在清單下緣，進出場只滑動、
  /// 不淡（ADR 0022，同書架的多選工具列）。
  Widget _buildBody(BuildContext context) {
    final inset = ReadableWidth.cardInsetOf(context);
    return Stack(
      children: [
        Positioned.fill(child: _buildRuleContent()),
        Positioned(
          left: inset.left,
          right: inset.right,
          bottom:
              MediaQuery.paddingOf(context).bottom + AppGlass.tabBarBottomGap,
          child: _buildSelectBar(context),
        ),
      ],
    );
  }

  /// 多選的工具列：進場照選單 200ms easeOutCubic、離場同長度 easeInCubic
  /// （同書架的多選工具列）；系統關閉動畫時直接出現、直接消失。
  Widget _buildSelectBar(BuildContext context) {
    final gap = MediaQuery.paddingOf(context).bottom + AppGlass.tabBarBottomGap;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : AppMotion.menu;
    return _SelectionBuilder(
      selection: _selection,
      of: (selection) {
        final visible = _visibleRules;
        return (
          editing: selection.editing,
          selected: selection.ids.length,
          visibleSelected: visible
              .where((rule) => selection.ids.contains(rule.id))
              .length,
          visible: visible.length,
        );
      },
      builder: (context, shown, _) => AnimatedSwitcher(
        duration: duration,
        switchInCurve: AppMotion.menuCurve,
        switchOutCurve: AppMotion.exitCurve,
        transitionBuilder: GlassSlide.fromBottom(gap),
        child: shown.editing
            ? ReaderReplaceRuleSelectBar(
                key: const ValueKey('replace-rule-select-bar'),
                selected: shown.selected,
                visibleSelected: shown.visibleSelected,
                visible: shown.visible,
                onEnable: () => _setSelectedEnabled(true),
                onDisable: () => _setSelectedEnabled(false),
                onExport: _exportSelected,
                onShare: _shareSelected,
                onDelete: _confirmDeleteSelected,
              )
            : const SizedBox.shrink(
                key: ValueKey('replace-rule-select-bar-hidden'),
              ),
      ),
    );
  }

  /// 上次建好的搜尋框：進出多選、勾選時頁首換兩側的按鈕，搜尋框沒變就
  /// 給同一個元件，不跟著重新排字。
  (bool, Widget)? _search;

  Widget _searchField({required bool enabled}) {
    final last = _search;
    if (last != null && last.$1 == enabled) return last.$2;
    final field = SearchField(
      controller: _searchController,
      hintText: '搜尋規則名稱、分組',
      enabled: enabled,
      onChanged: _setSearchQuery,
    );
    _search = (enabled, field);
    return field;
  }

  GlassNavHeader _buildHeader({required bool editing}) {
    // 搜尋框一直在（ADR 0059）：沒有規則時灰掉，讀取失敗也不給搜；多選時也在，
    // 可以換關鍵字接著勾。
    final search = _searchField(
      enabled: !_loading && _loadError == null && _rules.isNotEmpty,
    );
    if (editing) {
      final visible = _visibleRules;
      final allSelected =
          visible.isNotEmpty &&
          visible.every((rule) => _selectedIds.contains(rule.id));
      return GlassNavHeader.selecting(
        context,
        search: search,
        allSelected: allSelected,
        onSelectAll: visible.isEmpty ? null : _toggleSelectAll,
        onDone: _exitEditMode,
      );
    }
    // 進出多選時搜尋框不動、兩側按鈕的玻璃留著只改大小（GlassMorph）。
    return GlassNavHeader(
      morph: true,
      search: search,
      actions: [
        GlassMenuButton<VoidCallback>(
          entriesBuilder: (_) => [
            GlassMenuItem(
              value: _openEditor,
              label: '新增規則',
              icon: Icons.add_rounded,
              enabled: !_loading && _loadError == null,
            ),
            GlassMenuItem(
              value: _findAds,
              label: aiShelfAdsTitle,
              icon: Icons.auto_awesome_outlined,
            ),
          ],
          onSelected: (action) => action(),
        ),
      ],
    );
  }

  /// 搜尋、置頂與置底時新的清單先在底下排好再換上（[ListSwap]）；[visible]
  /// 定在這裡，換上之前畫面上那一份照舊是原本的規則。
  Widget _buildRuleContent() {
    final visible = _visibleRules;
    return ListSwap(
      view: _searchQuery,
      order: _arrangement,
      builder: (context, controller) =>
          _buildRuleList(context, visible, controller),
    );
  }

  Widget _buildRuleList(
    BuildContext context,
    List<ReplaceRule> visible,
    ScrollController controller,
  ) {
    final padding = MediaQuery.paddingOf(context);
    final noResults = !_loading && _rules.isNotEmpty && visible.isEmpty;
    return Padding(
      padding: EdgeInsets.only(
        top: _loadError != null || (!_loading && (_rules.isEmpty || noResults))
            ? padding.top
            : 0,
      ),
      child: _loadError != null
          ? AppStateView(
              icon: Icons.error_outline_rounded,
              title: '替換規則載入失敗',
              description: '無法讀取現有規則，請稍後再試。',
              tone: AppStateTone.error,
              actions: [
                AppStateAction(
                  label: '重試',
                  icon: Icons.refresh_rounded,
                  onPressed: _loadRules,
                ),
              ],
            )
          : !_loading && _rules.isEmpty
          ? AppStateView(
              icon: Icons.rule_rounded,
              title: '還沒有替換規則',
              actions: [
                AppStateAction(
                  label: '新增規則',
                  icon: Icons.add_rounded,
                  onPressed: _openEditor,
                ),
              ],
            )
          : noResults
          ? AppStateView(
              icon: Icons.search_off,
              title: '找不到符合條件的規則',
              actions: [
                AppStateAction(
                  label: '清除搜尋',
                  icon: Icons.clear_rounded,
                  onPressed: _clearSearch,
                ),
              ],
            )
          // 推入時還不知道有哪些規則：載入中留白，讀到了直接換場成內容
          // （[GroupedListView.ready]）。
          : _SelectionBuilder(
              selection: _selection,
              of: (selection) => selection.editing,
              builder: (context, editing, _) {
                // 分隔線從文字起點開始；多選時讓出前面的勾選圈。
                final separatorIndent = editing
                    ? AppGrouped.rowPadding + _RuleRow.checkSlotWidth
                    : AppGrouped.rowPadding;
                return SwipeActionsGroup(
                  child: DragReorder(
                    ids: [for (final rule in visible) rule.id],
                    holdToDrag: !editing,
                    onReorder: _reorder,
                    look: DragReorderLook.slices(
                      separatorIndent: separatorIndent,
                    ),
                    // 搜尋時整份換掉，不滑。
                    slidesChanges: _searchQuery.isEmpty,
                    child: GroupedListView(
                      controller: controller,
                      ready: !_loading,
                      loadingLabel: '正在載入替換規則',
                      // 多選時工具列浮在清單下緣，最後一條要留在它上面；和
                      // 平常一樣再加上組間距。
                      bottomPadding: editing
                          ? AppGlass.tabBarBottomGap +
                                ReaderReplaceRuleSelectBar.height +
                                AppGrouped.sectionGap
                          : AppGrouped.sectionGap,
                      children: [
                        if (!_loading)
                          GroupedSection(
                            sliced: true,
                            separatorIndent: separatorIndent,
                            children: [
                              for (final rule in visible)
                                if (_rows[rule.id] case final row?)
                                  _slices[row] ??= _newSlice(row),
                            ],
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }

  /// 每一列外面拖曳那一層；和列一樣一直是同一個，清單重建時不跟著重建。
  final Expando<Widget> _slices = Expando();

  Widget _newSlice(_RuleRow row) => DragReorderItem(
    key: ValueKey(row.cell.rule.id),
    id: row.cell.rule.id,
    onHold: (rect) => _showRuleMenu(row.cell.rule, rect, alreadyLifted: true),
    child: row,
  );

  /// 一條規則的那一列；之後改到的內容由 [_RuleCell] 帶進去，元件不換。
  _RuleRow _newRow(ReplaceRule rule) {
    final cell = _RuleCell(rule);
    return _RuleRow(
      cell: cell,
      selection: _selection,
      onTap: () => _selection.editing
          ? _toggleSelected(cell.rule)
          : _openEditor(rule: cell.rule),
      onMenu: (rect) => _showRuleMenu(cell.rule, rect),
      onToggle: (value) => _toggleEnabled(cell.rule, value),
      onDelete: () => _confirmDelete(cell.rule),
    );
  }

  /// 長按規則：列浮起預覽，旁邊列出這條規則的動作。
  Future<void> _showRuleMenu(
    ReplaceRule rule,
    Rect sourceRect, {
    bool alreadyLifted = false,
  }) async {
    final previewCell = _RuleCell(rule);
    final previewSelection = _RuleSelection();
    final action = await showContextPreviewMenu<String>(
      context: context,
      sourceRect: sourceRect,
      alreadyLifted: alreadyLifted,
      // 預覽不接收觸控，開關保持一般外觀而非停用的淡色。
      preview: _RuleRow(
        cell: previewCell,
        selection: previewSelection,
        onTap: () {},
        onMenu: (_) {},
        onToggle: (_) {},
        onDelete: () {},
      ),
      // 編輯（點一下那一列）與啟用、停用（列尾的開關）列上就有；這裡放
      // 置頂、置底、選取與刪除，同書源的長按選單。
      entries: const [
        GlassMenuItem(
          value: 'top',
          label: '置頂',
          icon: Icons.vertical_align_top_rounded,
        ),
        GlassMenuItem(
          value: 'bottom',
          label: '置底',
          icon: Icons.vertical_align_bottom_rounded,
        ),
        GlassMenuItem(
          value: 'select',
          label: '選取',
          icon: Icons.check_circle_outline_rounded,
        ),
        GlassMenuDivider(),
        GlassMenuItem(
          value: 'delete',
          label: '刪除規則',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );
    if (action == null || !mounted) return;
    switch (action) {
      case 'top':
        await _moveRule(rule, toTop: true);
      case 'bottom':
        await _moveRule(rule, toTop: false);
      case 'select':
        _enterEditMode(rule);
      case 'delete':
        await _confirmDelete(rule);
    }
  }

  Future<void> _confirmDelete(ReplaceRule rule) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除規則「${rule.name.isEmpty ? rule.pattern : rule.name}」？',
      confirmLabel: '刪除',
      irreversible: true,
    );
    if (confirmed) {
      await _deleteRule(rule);
    }
  }

  Future<void> _confirmDeleteSelected() async {
    final count = _selectedIds.length;
    if (count == 0) return;
    final notices = AppNotice.of(context);
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除 $count 個規則？',
      confirmLabel: '刪除',
      irreversible: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await _replaceDao.deleteManyByIds(_selectedIds.toList(growable: false));
      if (!mounted) return;
      // 和書源管理的多選一樣留在選取，按「完成」才離開；全刪光時清單會
      // 自己結束多選。
      _selection.update(_selectedIds.clear);
      await _refreshRules();
      if (!mounted) return;
      notices.show('已刪除 $count 個規則');
    } catch (error) {
      if (!mounted) return;
      notices.show(failureMessage('刪除規則', error));
    }
  }
}

/// 多選的狀態：在不在多選、選了哪幾條。
class _RuleSelection extends ChangeNotifier {
  bool editing = false;
  final Set<int> ids = {};

  void update(VoidCallback change) {
    change();
    notifyListeners();
  }
}

/// 照 [of] 取多選狀態的一部分，那一部分變了才重建。
class _SelectionBuilder<T> extends StatefulWidget {
  const _SelectionBuilder({
    required this.selection,
    required this.of,
    required this.builder,
    this.child,
  });

  final _RuleSelection selection;
  final T Function(_RuleSelection selection) of;
  final ValueWidgetBuilder<T> builder;
  final Widget? child;

  @override
  State<_SelectionBuilder<T>> createState() => _SelectionBuilderState<T>();
}

class _SelectionBuilderState<T> extends State<_SelectionBuilder<T>> {
  late T _value = widget.of(widget.selection);

  @override
  void initState() {
    super.initState();
    widget.selection.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(_SelectionBuilder<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selection != widget.selection) {
      oldWidget.selection.removeListener(_onChanged);
      widget.selection.addListener(_onChanged);
    }
    _value = widget.of(widget.selection);
  }

  @override
  void dispose() {
    widget.selection.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    final value = widget.of(widget.selection);
    if (value != _value) setState(() => _value = value);
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value, widget.child);
}

/// 一條規則現在的內容；看得到的部分變了才通知。
class _RuleCell extends ChangeNotifier {
  _RuleCell(this._rule);

  ReplaceRule _rule;
  ReplaceRule get rule => _rule;
  set rule(ReplaceRule value) {
    final changed = _look(value) != _look(_rule);
    _rule = value;
    if (changed) notifyListeners();
  }

  static Object _look(ReplaceRule rule) => (
    rule.name,
    rule.pattern,
    rule.replacement,
    rule.isEnabled,
    rule.isRegex,
    rule.scopeContent,
    rule.scopeTitle,
  );
}

/// 一條替換規則：名稱、規則內容與標籤，右側是啟用開關；多選時左側是
/// 勾選圈、列尾的開關收起來。規則改了、進出多選或勾選時，只重建跟著變的
/// 那幾塊。
class _RuleRow extends StatelessWidget implements GroupedSkeletonItem {
  const _RuleRow({
    required this.cell,
    required this.selection,
    required this.onTap,
    required this.onMenu,
    required this.onToggle,
    required this.onDelete,
  });

  final _RuleCell cell;
  final _RuleSelection selection;
  final VoidCallback onTap;

  /// 長按；參數是這一列在螢幕上的範圍。
  final ValueChanged<Rect> onMenu;
  final ValueChanged<bool> onToggle;
  final VoidCallback onDelete;

  /// 多選左側勾選圈佔用的寬度（圈 22 + 間距），和書源列一樣。
  static const double checkSlotWidth = 22 + AppGrouped.iconGap;

  static const EdgeInsets _padding = EdgeInsets.symmetric(
    horizontal: AppGrouped.rowPadding,
    vertical: AppSpacing.md,
  );
  static const double _patternGap = 2;
  static const double _chipGap = AppSpacing.xs;
  static const EdgeInsets _chipPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.xs,
    vertical: 2,
  );
  static final TextStyle _nameStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
  );
  static final TextStyle _patternStyle = AppTextStyles.bodySm.copyWith(
    height: 1.3,
    fontFamily: 'monospace',
  );
  static final TextStyle _chipStyle = AppTextStyles.labelXs.copyWith(
    height: 1.15,
  );

  ReplaceRule get rule => cell.rule;
  String get _name => rule.name.isEmpty ? '未命名規則' : rule.name;
  String get _pattern => '${rule.pattern} → ${rule.replacement}';
  List<String> get _chips => [
    rule.isEnabled ? '已啟用' : '已停用',
    rule.isRegex ? '正則' : '純文字',
    if (rule.scopeContent) '正文',
    if (rule.scopeTitle) '標題',
  ];

  /// 名稱與規則內容照字排，標籤照字的寬度一個個排、放不下就換行（每個
  /// 標籤整塊畫），開關一塊；左邊一欄與開關垂直置中。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final inner = width - _padding.horizontal;
    final textWidth = inner - AppSpacing.md - GroupedSwitch.trackWidth;
    final name = GroupedItemShape.text(
      context,
      _name,
      style: _nameStyle,
      width: textWidth,
      maxLines: 1,
    );
    final pattern = GroupedItemShape.text(
      context,
      _pattern,
      style: _patternStyle,
      width: textWidth,
      maxLines: 2,
    );
    final chipsTop = name.height + _patternGap + pattern.height + _chipGap;
    final chips = <SkeletonShape>[];
    var x = 0.0;
    var y = chipsTop;
    var runHeight = 0.0;
    for (final label in _chips) {
      final text = GroupedItemShape.textSize(
        context,
        label,
        style: _chipStyle,
        maxWidth: textWidth - _chipPadding.horizontal,
      );
      final size = Size(
        text.width + _chipPadding.horizontal,
        text.height + _chipPadding.vertical,
      );
      if (x > 0 && x + size.width > textWidth) {
        x = 0;
        y += runHeight + _chipGap;
        runHeight = 0;
      }
      chips.add(SkeletonShape(Offset(x, y) & size, radius: AppRadius.cardXs));
      x += size.width + _chipGap;
      runHeight = math.max(runHeight, size.height);
    }
    final column = y + runHeight;
    final row = math.max(column, GroupedSwitch.trackHeight);
    final columnTop = (row - column) / 2;
    return GroupedItemShape(
      row,
      marks: [
        ...name.marksAt(Offset(0, columnTop)),
        ...pattern.marksAt(Offset(0, columnTop + name.height + _patternGap)),
        for (final chip in chips)
          SkeletonShape(
            chip.rect.shift(Offset(0, columnTop)),
            radius: chip.radius,
          ),
        SkeletonShape(
          Rect.fromLTWH(
            inner - GroupedSwitch.trackWidth,
            (row - GroupedSwitch.trackHeight) / 2,
            GroupedSwitch.trackWidth,
            GroupedSwitch.trackHeight,
          ),
          radius: AppRadius.pillShape,
        ),
      ],
    ).padded(_padding);
  }

  bool _selectedIn(_RuleSelection selection) => selection.ids.contains(rule.id);

  @override
  Widget build(BuildContext context) => ListSwapSlot(
    placeholderBuilder: (context) => LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height: GroupedItemShape.sizesOnly(
          () => skeletonShape(context, width: constraints.maxWidth).height,
        ),
      ),
    ),
    // 進出多選只換長按與滑動，列本身不跟著重建。
    child: _SelectionBuilder(
      selection: selection,
      of: (selection) => selection.editing,
      builder: (context, editing, row) => SwipeActions(
        enabled: !editing,
        trailing: [
          SwipeAction(
            label: '刪除',
            icon: Icons.delete_outline_rounded,
            color: AppTint.rust.color,
            destructive: true,
            onPressed: onDelete,
          ),
        ],
        child: row!,
      ),
      child: Material(
        color: AppChrome.of(context).groupedSurface,
        child: _SelectionBuilder(
          selection: selection,
          of: (selection) => selection.editing,
          builder: (rowContext, editing, content) => PressInk(
            onTap: onTap,
            onLongPress: editing
                ? null
                : () => onMenu(globalRectOf(rowContext)),
            child: content!,
          ),
          child: _SelectionBuilder(
            selection: selection,
            of: (selection) =>
                (editing: selection.editing, selected: _selectedIn(selection)),
            builder: (context, state, content) => Semantics(
              selected: state.editing ? state.selected : null,
              child: ColoredBox(
                color: state.selected && state.editing
                    ? Theme.of(context).colorScheme.primary
                          .withValues(alpha: 0.06)
                    : Colors.transparent,
                child: content,
              ),
            ),
            child: Padding(
              padding: _padding,
              child: TrailingSwap.rowEnd(
                child: Row(
                  children: [
                    _SelectionBuilder(
                      selection: selection,
                      of: (selection) => selection.editing,
                      // 多選的勾選圈從左側滑入，收合時由外層裁切（同書源列）。
                      builder: (context, editing, circle) => ClipRect(
                        child: AnimatedSize(
                          duration: AppMotion.spring,
                          curve: AppMotion.springCurve,
                          alignment: Alignment.centerLeft,
                          child: SizedBox(
                            width: editing ? checkSlotWidth : 0,
                            child: OverflowBox(
                              fit: OverflowBoxFit.deferToChild,
                              alignment: Alignment.centerLeft,
                              minWidth: checkSlotWidth,
                              maxWidth: checkSlotWidth,
                              child: circle,
                            ),
                          ),
                        ),
                      ),
                      child: _SelectionBuilder(
                        selection: selection,
                        of: _selectedIn,
                        builder: (context, selected, _) =>
                            SelectionCircle(selected: selected),
                      ),
                    ),
                    Expanded(
                      child: ListenableBuilder(
                        listenable: cell,
                        builder: (context, _) => _buildTexts(context),
                      ),
                    ),
                    _SelectionBuilder(
                      selection: selection,
                      of: (selection) => selection.editing,
                      builder: (context, editing, enabledSwitch) =>
                          TrailingSwap(
                            child: editing
                                ? const SizedBox.shrink()
                                : enabledSwitch!,
                          ),
                      child: Padding(
                        key: const ValueKey('enabled'),
                        padding: const EdgeInsets.only(left: AppSpacing.md),
                        child: ListenableBuilder(
                          listenable: cell,
                          builder: (context, _) => GroupedSwitch(
                            value: rule.isEnabled,
                            onChanged: onToggle,
                            semanticLabel: '${context.ui('啟用')} ${rule.name}',
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _buildTexts(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        DragOverflowText(
          child: UiText(
            rule.name.isEmpty ? context.ui(_name) : _name,
            translate: false,
            maxLines: 1,
            style: _nameStyle.copyWith(color: scheme.onSurface),
          ),
        ),
        const SizedBox(height: _patternGap),
        DragOverflowText(
          child: UiText(
            _pattern,
            translate: false,
            maxLines: 2,
            style: _patternStyle.copyWith(color: chrome.sectionText),
          ),
        ),
        const SizedBox(height: _chipGap),
        Wrap(
          spacing: _chipGap,
          runSpacing: _chipGap,
          children: [
            for (final label in _chips)
              Container(
                padding: _chipPadding,
                decoration: BoxDecoration(
                  color: chrome.sectionText.withValues(alpha: 0.1),
                  borderRadius: AppRadius.cardXs,
                ),
                child: UiText(
                  label,
                  style: _chipStyle.copyWith(color: chrome.sectionText),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
