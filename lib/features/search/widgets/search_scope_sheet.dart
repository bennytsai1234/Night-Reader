import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_switcher.dart';

import '../models/search_scope.dart';
import 'closing_sheet.dart';

import 'package:night_reader/shared/widgets/lists/kept_rows.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';

import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';

/// SearchScopeSheet - 搜尋範圍選擇底部彈窗
/// (對標 Legado SearchScopeDialog)
///
/// 功能：
/// - 分組模式（打勾列多選）
/// - 書源模式（打勾列單選）
/// - 書源模式支援搜尋篩選
/// - 「全部書源」快捷按鈕
class SearchScopeSheet extends StatefulWidget {
  final SearchScope currentScope;
  final List<String> groups;
  final ValueChanged<SearchScope> onScopeChanged;

  const SearchScopeSheet({
    super.key,
    required this.currentScope,
    required this.groups,
    required this.onScopeChanged,
  });

  static void show(
    BuildContext context, {
    required SearchScope currentScope,
    required List<String> groups,
    required ValueChanged<SearchScope> onScopeChanged,
  }) {
    AppBottomSheet.showCustom(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SearchScopeSheet(
        currentScope: currentScope,
        groups: groups,
        onScopeChanged: onScopeChanged,
      ),
    );
  }

  @override
  State<SearchScopeSheet> createState() => _SearchScopeSheetState();
}

/// 範圍面板的兩種選法。
enum _ScopeMode { groups, source }

class _SearchScopeSheetState extends State<SearchScopeSheet> {
  late _ScopeMode _mode;
  late final Set<String> _initialGroups = widget.currentScope.isSource
      ? <String>{}
      : widget.currentScope.displayNames.toSet();
  late final Set<String> _selectedGroups = {..._initialGroups};
  String? _initialSourceUrl;
  BookSource? _selectedSource;
  List<BookSource> _allSources = [];
  List<BookSource> _filteredSources = [];
  final TextEditingController _searchController = TextEditingController();
  // 鍵盤升起後若整段改為可捲動，沿用原本的搜尋欄與焦點。
  final _contentKey = GlobalKey();
  bool _sourcesLoading = true;
  Object? _sourcesLoadError;

  /// 滑入途中讀到書源、勾一列都會重建面板；內容沒變的列不跟著重建。
  KeptRows _groupRows = KeptRows();
  KeptRows _sourceRows = KeptRows();

  /// 沒選的那一頁先在底下建好，切過去只換畫面。面板靜止這麼久才建，不和
  /// 滑入、選項滑動擠在同一格。
  static const Duration _restBeforeSpare = Duration(milliseconds: 400);
  Timer? _spareTimer;
  bool _spareReady = false;

  void _scheduleSpare() {
    _spareTimer?.cancel();
    _spareTimer = Timer(_restBeforeSpare, () {
      if (!_sourcesLoading) setState(() => _spareReady = true);
    });
  }

  void _setMode(_ScopeMode mode) {
    if (mode == _mode) return;
    // 離開的那一頁拿掉，再切回來從頂端開始，靜止後重新備好。
    setState(() {
      switch (_mode) {
        case _ScopeMode.groups:
          _groupRows = KeptRows();
        case _ScopeMode.source:
          _sourceRows = KeptRows();
      }
      _mode = mode;
      _spareReady = false;
    });
    _scheduleSpare();
  }

  @override
  void initState() {
    super.initState();
    _mode = widget.currentScope.isSource
        ? _ScopeMode.source
        : _ScopeMode.groups;
    _scheduleSpare();
    _loadSources();
  }

  Future<void> _loadSources() async {
    if (mounted) {
      setState(() {
        _sourcesLoading = true;
        _sourcesLoadError = null;
      });
    }
    try {
      final dao = getIt<BookSourceDao>();
      // 這裡只用到名稱、網址與能不能搜，不必把每個書源的規則整份讀出來。
      final sources = (await dao.getAllPart())
          .where((source) => source.isSearchEnabledByRuntime)
          .toList();
      if (!mounted) return;
      _allSources = sources;
      // 讀到前搜尋框已經可以打字：照打好的字篩。
      _filteredSources = _matching(_searchController.text);

      if (widget.currentScope.isSource) {
        final scopeStr = widget.currentScope.toString();
        final url = scopeStr.substring(scopeStr.indexOf('::') + 2);
        _selectedSource = _allSources
            .where((s) => s.bookSourceUrl == url)
            .firstOrNull;
        _initialSourceUrl = _selectedSource?.bookSourceUrl;
      }
    } catch (error) {
      if (!mounted) return;
      _sourcesLoadError = error;
      _allSources = [];
      _filteredSources = [];
    } finally {
      if (mounted) {
        _sourceRows = KeptRows();
        setState(() => _sourcesLoading = false);
        _scheduleSpare();
      }
    }
  }

  List<BookSource> _matching(String query) {
    if (query.isEmpty) return List.from(_allSources);
    final lower = query.toLowerCase();
    return _allSources.where((s) {
      return s.bookSourceName.toLowerCase().contains(lower) ||
          s.bookSourceUrl.toLowerCase().contains(lower);
    }).toList();
  }

  void _filterSources(String query) {
    setState(() => _filteredSources = _matching(query));
  }

  @override
  void dispose() {
    _spareTimer?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      title: '搜尋範圍',
      maxHeightFactor: 0.75,
      dirty:
          !setEquals(_selectedGroups, _initialGroups) ||
          _selectedSource?.bookSourceUrl != _initialSourceUrl,
      leading: GlassTextButton(
        label: '全部書源',
        onPressed: () {
          _apply(SearchScope());
        },
      ),
      trailing: GlassTextButton(
        label: '確定',
        emphasized: true,
        onPressed: _onConfirm,
      ),
      scrollableContent: LayoutBuilder(
        builder: (context, constraints) {
          final content = Column(
            key: _contentKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(
                  left: AppGrouped.margin,
                  right: AppGrouped.margin,
                  bottom: AppGlass.headerGap,
                ),
                // 上緣貼著面板內容的頂端，往上補不了：往下補到 44。
                child: HitSlop(
                  inflate: const EdgeInsets.only(
                    bottom: AppGlass.buttonSize - GlassSegmented.trackHeight,
                  ),
                  child: GlassSegmented<_ScopeMode>(
                    segments: const [
                      GlassSegment(_ScopeMode.groups, '分組'),
                      GlassSegment(_ScopeMode.source, '書源'),
                    ],
                    selected: _mode,
                    onChanged: _setMode,
                  ),
                ),
              ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    for (final mode in _ScopeMode.values)
                      if (mode == _mode || _spareReady) _buildTab(mode),
                  ],
                ),
              ),
            ],
          );
          final tabs =
              GlassSegmented.trackHeightOf(context) + AppGlass.headerGap;
          final search = SearchField.heightOf(context) + AppGlass.headerGap;
          final minHeight =
              tabs +
              (_mode == _ScopeMode.source ? search : 0) +
              AppGrouped.rowTallMinHeight +
              AppGrouped.sectionGap;
          if (constraints.maxHeight >= minHeight) return content;
          return SingleChildScrollView(
            primary: false,
            child: SizedBox(height: minHeight, child: content),
          );
        },
      ),
      children: const [],
    );
  }

  Widget _buildTab(_ScopeMode mode) {
    final shown = mode == _mode;
    return Offstage(
      key: ValueKey(mode),
      offstage: !shown,
      child: TickerMode(
        enabled: shown,
        child: ExcludeFocus(
          excluding: !shown,
          child: switch (mode) {
            _ScopeMode.groups => _buildGroupTab(),
            _ScopeMode.source => _buildSourceTab(),
          },
        ),
      ),
    );
  }

  Widget _emptyHint(String text) {
    return Center(
      child: UiText(
        text,
        style: AppTextStyles.bodyBase.copyWith(
          color: AppChrome.of(context).sectionText,
        ),
      ),
    );
  }

  static const _listPadding = EdgeInsets.only(bottom: AppGrouped.sectionGap);

  /// 一頁的清單：面板滑入前、或還藏著先備好時（[mode] 不是選中的那一頁），列分
  /// 幾格建。
  Widget _pacedList(
    _ScopeMode mode,
    Widget Function(Widget Function(Widget row) paced) builder,
  ) => PacedRows(
    unseen: (context) => mode != _mode || isBeforeFirstShown(context),
    first: 3,
    builder: (context, pace) => LayoutBuilder(
      builder: (context, constraints) => builder(
        (row) => pace.row(
          context,
          row,
          constraints.maxWidth - AppGrouped.margin * 2,
        ),
      ),
    ),
  );

  Widget _buildGroupTab() {
    if (widget.groups.isEmpty) {
      return _emptyHint('沒有分組');
    }

    final count = widget.groups.length;
    return _pacedList(
      _ScopeMode.groups,
      (paced) => ListView.builder(
        padding: _listPadding,
        itemCount: count,
        itemBuilder: (context, index) {
          final group = widget.groups[index];
          final isSelected = _selectedGroups.contains(group);
          return _groupRows.of(
            group,
            (index, count, isSelected),
            () => GroupedSliceItem(
              index: index,
              count: count,
              child: paced(
                _GroupChoiceRow(
                  group: group,
                  selected: isSelected,
                  onTap: () => setState(() {
                    if (!_selectedGroups.remove(group)) {
                      _selectedGroups.add(group);
                    }
                  }),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSourceTab() {
    if (_sourcesLoadError != null && !_sourcesLoading) {
      return AppStateView(
        icon: Icons.error_outline_rounded,
        title: '書源載入失敗',
        tone: AppStateTone.error,
        actions: [
          AppStateAction(
            label: '重試',
            icon: Icons.refresh_rounded,
            onPressed: _loadSources,
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(
            left: AppGrouped.margin,
            right: AppGrouped.margin,
            bottom: AppGlass.headerGap,
          ),
          child: SearchField(
            controller: _searchController,
            hintText: '搜尋書源',
            textInputAction: TextInputAction.done,
            onChanged: _filterSources,
          ),
        ),
        // 讀書源時畫清單的骨架，讀到照骨架換場換成書源。
        Expanded(
          child: SkeletonSwitcher(
            loading: _sourcesLoading,
            backdrop: AppChrome.of(context).groupedBackground,
            skeleton: const _SourceListSkeleton(),
            builder: (context) => _buildSourceList(),
          ),
        ),
      ],
    );
  }

  Widget _buildSourceList() {
    final count = _filteredSources.length;
    if (count == 0) {
      return _emptyHint(_allSources.isEmpty ? '目前沒有可搜尋的書源' : '找不到符合條件的書源');
    }
    return _pacedList(
      _ScopeMode.source,
      (paced) => ListView.builder(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: _listPadding,
        itemCount: count,
        itemBuilder: (context, index) {
          final source = _filteredSources[index];
          final selected =
              _selectedSource?.bookSourceUrl == source.bookSourceUrl;
          return _sourceRows.of(
            source.bookSourceUrl,
            (index, count, selected),
            () => GroupedSliceItem(
              index: index,
              count: count,
              child: paced(
                GroupedCheckRow(
                  translate: false,
                  title: source.bookSourceName,
                  subtitle: source.bookSourceUrl,
                  selected: selected,
                  onTap: () => setState(() => _selectedSource = source),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _onConfirm() {
    final SearchScope newScope;
    if (_mode == _ScopeMode.groups) {
      newScope = _selectedGroups.isEmpty
          ? SearchScope()
          : SearchScope.fromGroups(_selectedGroups.toList());
    } else {
      newScope = _selectedSource != null
          ? SearchScope.fromSource(_selectedSource!)
          : SearchScope();
    }
    _apply(newScope);
  }

  void _apply(SearchScope scope) {
    final changed = widget.onScopeChanged;
    closeSheetThen(context, (_) => changed(scope));
  }
}

/// 「分組」分頁的一列。可複選：打勾表示納入，不套用互斥語意的
/// [GroupedCheckRow]。
class _GroupChoiceRow extends StatelessWidget implements PaceableRow {
  const _GroupChoiceRow({
    required this.group,
    required this.selected,
    required this.onTap,
  });

  final String group;
  final bool selected;
  final VoidCallback onTap;

  GroupedRow _row(BuildContext context) => GroupedRow(
    translateTitle: false,
    title: group,
    showChevron: false,
    onTap: onTap,
    trailing: SizedBox(
      width: 22,
      child: selected
          ? Icon(
              Icons.check_rounded,
              size: 22,
              color: Theme.of(context).colorScheme.primary,
            )
          : null,
    ),
  );

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => _row(context).skeletonShape(context, width: width);

  @override
  Widget build(BuildContext context) =>
      Semantics(checked: selected, child: _row(context));
}

/// 「書源」分頁讀書源時的骨架：和換上的清單同一張卡片、同樣的列（名稱與
/// 網址兩行），畫滿可見的高度。還不知道書源，名稱與網址用輪流的長度。
class _SourceListSkeleton extends StatelessWidget {
  const _SourceListSkeleton();

  static const List<String> _names = ['書源名稱', '書源名稱長一點', '書源名', '書源名稱稍長'];
  static const List<String> _urls = [
    'https://www.example.com',
    'https://m.example.org/book',
    'https://example.net',
    'https://www.example.com/search',
  ];

  /// 一定畫得滿面板的列數；超出可見高度的列不算也不畫。
  static const int _rows = 24;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    return LayoutBuilder(
      builder: (context, constraints) => GroupedListSkeleton(
        shapes: [
          GroupedItemShape.of(
            GroupedSection(
              topGap: 0,
              children: [
                for (var i = 0; i < _rows; i++)
                  GroupedCheckRow(
                    translate: false,
                    title: _names[i % _names.length],
                    subtitle: _urls[i % _urls.length],
                    selected: false,
                    onTap: null,
                  ),
              ],
            ),
            context: context,
            width: constraints.maxWidth,
            until: constraints.maxHeight,
          ),
        ],
        top: 0,
        cardFill: chrome.groupedSurface,
      ),
    );
  }
}
