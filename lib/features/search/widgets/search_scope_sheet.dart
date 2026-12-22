import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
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

  @override
  void initState() {
    super.initState();
    _mode = widget.currentScope.isSource
        ? _ScopeMode.source
        : _ScopeMode.groups;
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
      final sources =
          (await dao.getAll())
              .where((source) => source.isSearchEnabledByRuntime)
              .toList()
            ..sort((a, b) => a.customOrder.compareTo(b.customOrder));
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
      if (mounted) setState(() => _sourcesLoading = false);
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
          widget.onScopeChanged(SearchScope());
          Navigator.pop(context);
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
                    onChanged: (mode) => setState(() => _mode = mode),
                  ),
                ),
              ),
              Expanded(
                child: KeyedSubtree(
                  key: ValueKey(_mode),
                  child: _mode == _ScopeMode.groups
                      ? _buildGroupTab()
                      : _buildSourceTab(),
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

  Widget _buildGroupTab() {
    if (widget.groups.isEmpty) {
      return _emptyHint('沒有分組');
    }

    final primary = Theme.of(context).colorScheme.primary;
    final count = widget.groups.length;
    return ListView.builder(
      padding: _listPadding,
      itemCount: count,
      itemBuilder: (context, index) {
        final group = widget.groups[index];
        final isSelected = _selectedGroups.contains(group);
        // 分組可複選：打勾表示納入，不套用互斥語意的 GroupedCheckRow。
        return GroupedSliceItem(
          index: index,
          count: count,
          child: Semantics(
            checked: isSelected,
            child: GroupedRow(
              translateTitle: false,
              title: group,
              showChevron: false,
              onTap: () {
                setState(() {
                  if (isSelected) {
                    _selectedGroups.remove(group);
                  } else {
                    _selectedGroups.add(group);
                  }
                });
              },
              trailing: SizedBox(
                width: 22,
                child: isSelected
                    ? Icon(Icons.check_rounded, size: 22, color: primary)
                    : null,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSourceTab() {
    if (_sourcesLoadError != null && !_sourcesLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            UiText(
              '書源載入失敗',
              style: AppTextStyles.bodyBase.copyWith(
                color: AppChrome.of(context).sectionText,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            PlainTextAction(label: '重試', onPressed: _loadSources),
          ],
        ),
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
    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: _listPadding,
      itemCount: count,
      itemBuilder: (context, index) {
        final source = _filteredSources[index];
        return GroupedSliceItem(
          index: index,
          count: count,
          child: GroupedCheckRow(
            translate: false,
            title: source.bookSourceName,
            subtitle: source.bookSourceUrl,
            selected: _selectedSource?.bookSourceUrl == source.bookSourceUrl,
            onTap: () => setState(() => _selectedSource = source),
          ),
        );
      },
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
    widget.onScopeChanged(newScope);
    Navigator.pop(context);
  }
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
