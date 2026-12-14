import 'dart:collection';
import 'dart:math' as math;

import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:provider/provider.dart';

import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/book/book_kind_mark.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';

import 'explore_provider.dart';
import 'explore_show_page.dart';

import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'widgets/explore_skeletons.dart';
import 'widgets/explore_source_groups_sheet.dart';
import 'widgets/lazy_legado_explore_kind_flow.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

class ExplorePage extends StatelessWidget {
  const ExplorePage({super.key});

  @override
  Widget build(BuildContext context) {
    return const _ExplorePageContent();
  }
}

class _ExplorePageContent extends StatefulWidget {
  const _ExplorePageContent();

  @override
  State<_ExplorePageContent> createState() => _ExplorePageContentState();
}

enum _SourceAction { edit, top, login, search, refresh, delete }

typedef _ExploreKindWidthKey = ({
  String label,
  TextScaler textScaler,
  TextStyle inheritedStyle,
  Locale? locale,
  TextDirection direction,
  bool boldText,
  double? lineHeightScale,
  double? letterSpacing,
  double? wordSpacing,
});

typedef _ExplorePageSelection = ({
  bool isLoadingSources,
  String? sourceLoadError,
  int? skeletonSourceCount,
  List<BookSource> sources,
  List<String> groups,
  Map<String, int> groupCounts,
  Map<BookSourceKind, int> kindCounts,
  BookSourceKind kind,
  int totalSourceCount,
  int allGroupCount,
  bool canManageGroups,
  String searchQuery,
  String? selectedGroup,
});

typedef _ExploreSourceSelection = ({
  bool isExpanded,
  bool isLoadingKinds,
  List<ExploreKind> kinds,
});

bool _explorePageSelectionChanged(
  _ExplorePageSelection previous,
  _ExplorePageSelection next,
) =>
    previous.isLoadingSources != next.isLoadingSources ||
    previous.sourceLoadError != next.sourceLoadError ||
    previous.skeletonSourceCount != next.skeletonSourceCount ||
    !identical(previous.sources, next.sources) ||
    !identical(previous.groups, next.groups) ||
    !identical(previous.groupCounts, next.groupCounts) ||
    !identical(previous.kindCounts, next.kindCounts) ||
    previous.kind != next.kind ||
    previous.totalSourceCount != next.totalSourceCount ||
    previous.allGroupCount != next.allGroupCount ||
    previous.canManageGroups != next.canManageGroups ||
    previous.searchQuery != next.searchQuery ||
    previous.selectedGroup != next.selectedGroup;

bool _exploreSourceSelectionChanged(
  _ExploreSourceSelection previous,
  _ExploreSourceSelection next,
) =>
    previous.isExpanded != next.isExpanded ||
    previous.isLoadingKinds != next.isLoadingKinds ||
    !identical(previous.kinds, next.kinds);

class _ExploreExpansionMotion {
  _ExploreExpansionMotion({
    required this.sourceUrl,
    required TickerProvider vsync,
  }) : controller = AnimationController(
         vsync: vsync,
         duration: AppMotion.menu,
       ) {
    progress = CurvedAnimation(
      parent: controller,
      curve: AppMotion.scrollCurve,
    );
  }

  final String sourceUrl;
  bool interrupted = false;
  final AnimationController controller;
  late final CurvedAnimation progress;

  void dispose() {
    progress.dispose();
    controller.dispose();
  }
}

/// 清單跟著展開進度捲一次。手指接手時 Flutter 會直接結束這次捲動。
class _PinSource extends ScrollActivity {
  _PinSource(_SourcePosition super.position, this.progress, this.target)
    : start = position.pixels {
    progress.addListener(_move);
  }

  final Animation<double> progress;
  final double start;
  final double target;

  double offset(ScrollMetrics metrics) =>
      (start + (target - start) * progress.value)
          .clamp(metrics.minScrollExtent, metrics.maxScrollExtent)
          .toDouble();

  void _move() {
    delegate.setPixels(offset(delegate as ScrollMetrics));
  }

  @override
  bool get isScrolling => true;

  @override
  bool get shouldIgnorePointer => false;

  @override
  double get velocity => 0;

  @override
  void dispose() {
    progress.removeListener(_move);
    super.dispose();
  }
}

class _SourcePosition extends ScrollPositionWithSingleContext {
  _SourcePosition({
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  void follow(Animation<double> progress, double target) {
    beginActivity(_PinSource(this, progress, target));
  }

  void stopFollowing(Animation<double> progress) {
    final pin = activity;
    if (pin is _PinSource && identical(pin.progress, progress)) goIdle();
  }

  // 最後一列展開時可捲範圍會變長。排版時直接按新範圍決定位置，
  // 同一張畫面就能到位，不必等畫完再發起另一段捲動。
  @override
  bool correctForNewDimensions(
    ScrollMetrics oldPosition,
    ScrollMetrics newPosition,
  ) {
    final pin = activity;
    if (pin is! _PinSource) {
      return super.correctForNewDimensions(oldPosition, newPosition);
    }
    final next = pin.offset(newPosition);
    if (pixels == next) return true;
    correctPixels(next);
    return false;
  }
}

class _SourceScrollController extends ScrollController {
  @override
  _SourcePosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _SourcePosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );

  @override
  _SourcePosition get position => super.position as _SourcePosition;
}

class _ExplorePageContentState extends State<_ExplorePageContent>
    with TickerProviderStateMixin {
  final _scrollController = _SourceScrollController();
  final _searchController = TextEditingController();

  /// 沒有發現書源時用到：連一個書源都沒有時改成帶去匯入。
  late final Stream<bool> _hasSources = getIt.isRegistered<BookSourceDao>()
      ? getIt<BookSourceDao>().watchHasAny()
      : Stream<bool>.value(true);
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _kindsKeys = <String, GlobalKey>{};
  final LinkedHashMap<_ExploreKindWidthKey, double> _kindWidthCache =
      LinkedHashMap<_ExploreKindWidthKey, double>();

  /// 各書源分類排好的列；再展開同一個書源時直接用。
  final ExploreKindLayouts _kindLayouts = ExploreKindLayouts();

  /// 目前唯一可以帶動書源列置頂的展開意圖。快速連點會讓舊意圖失效。
  _ExploreExpansionMotion? _activeMotion;
  final Set<_ExploreExpansionMotion> _retiringMotions = {};

  /// 直接展開下一個書源時，上方被收合的書源；它這一幀立即收合，不播動畫。
  String? _snapCollapseUrl;

  /// Scaffold 給的內容內距；發現頁再補固定搜尋列的高度與間距。
  EdgeInsets _bodyPadding = EdgeInsets.zero;

  /// 監聽的 provider 與上次列的類別：類別一換（從類型鈕，或書源變動跟著
  /// 換）就回到清單頂端。在 provider 通知時、重建之前捲，新清單第一幀就在
  /// 頂端。
  ExploreProvider? _provider;
  BookSourceKind? _shownKind;
  String? _shownSearchQuery;
  String? _shownGroup;
  int _seenGroupOrderSaveFailureCount = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<ExploreProvider>();
    if (identical(provider, _provider)) return;
    _provider?.removeListener(_scrollToTopOnKindChange);
    _provider?.removeListener(_restartRevealOnReload);
    _provider = provider
      ..addListener(_scrollToTopOnKindChange)
      ..addListener(_restartRevealOnReload);
    _shownKind = provider.kind;
    _shownSearchQuery = provider.searchQuery;
    _shownGroup = provider.selectedGroup;
    _seenGroupOrderSaveFailureCount = provider.groupOrderSaveFailureCount;
  }

  /// 展開中或展開後的書源重新讀分類（重新整理分類、書源的發現網址改了）：
  /// 換一段新的展開，新的一份分類的第一屏建好、量好才從頭播，不在播到
  /// 一半時才建。
  void _restartRevealOnReload() {
    final motion = _activeMotion;
    final provider = _provider!;
    if (motion == null || !provider.isLoadingKinds) return;
    final index = provider.expandedIndex;
    if (index < 0 ||
        index >= provider.sources.length ||
        provider.sources[index].bookSourceUrl != motion.sourceUrl) {
      return;
    }
    // 第一次點開、還在等分類：這一段還沒開始播。
    if (motion.controller.value == 0 && !motion.controller.isAnimating) return;
    _beginExpansionMotion(motion.sourceUrl);
  }

  void _scrollToTopOnKindChange() {
    final kind = _provider!.kind;
    final kindChanged = kind != _shownKind;
    final filtersChanged =
        _provider!.searchQuery != _shownSearchQuery ||
        _provider!.selectedGroup != _shownGroup;
    final orderSaveFailed =
        _provider!.groupOrderSaveFailureCount > _seenGroupOrderSaveFailureCount;
    if (!kindChanged && !filtersChanged && !orderSaveFailed) return;
    _shownKind = kind;
    _shownSearchQuery = _provider!.searchQuery;
    _shownGroup = _provider!.selectedGroup;
    if (kindChanged) {
      _cancelExpansionMotion();
      _searchController.clear();
    }
    // 類型或篩選結果改變時從新清單頂端開始看。
    if ((kindChanged || filtersChanged) && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (orderSaveFailed) {
      _seenGroupOrderSaveFailureCount = _provider!.groupOrderSaveFailureCount;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: UiText('分組順序沒有儲存')));
      });
    }
  }

  @override
  void dispose() {
    _provider?.removeListener(_scrollToTopOnKindChange);
    _provider?.removeListener(_restartRevealOnReload);
    _activeMotion?.dispose();
    for (final motion in _retiringMotions) {
      motion.dispose();
    }
    _retiringMotions.clear();
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Selector<ExploreProvider, _ExplorePageSelection>(
      selector: (_, provider) => (
        isLoadingSources: provider.isLoadingSources,
        sourceLoadError: provider.sourceLoadError,
        skeletonSourceCount: provider.skeletonSourceCount,
        sources: provider.sources,
        groups: provider.groups,
        groupCounts: provider.groupCounts,
        kindCounts: provider.kindCounts,
        kind: provider.kind,
        totalSourceCount: provider.totalSourceCount,
        allGroupCount: provider.allGroupCount,
        canManageGroups: provider.canManageGroups,
        searchQuery: provider.searchQuery,
        selectedGroup: provider.selectedGroup,
      ),
      shouldRebuild: _explorePageSelectionChanged,
      builder: (context, selection, _) {
        final provider = context.read<ExploreProvider>();
        // 內距要從 Scaffold 內取得：延伸到頁首下方時 top 才包含頁首高度。
        final body = Builder(
          builder: (bodyContext) {
            _bodyPadding = MediaQuery.paddingOf(bodyContext);
            return SkeletonSwitcher(
              loading: provider.isLoadingSources,
              skeleton: ExploreSourceListSkeleton(
                padding: _listPadding,
                count: provider.skeletonSourceCount,
                names: [
                  for (final source in provider.sources) source.bookSourceName,
                ],
              ),
              builder: (_) => _buildSourceList(provider),
            );
          },
        );

        return Scaffold(
          extendBodyBehindAppBar: true,
          backgroundColor: AppChrome.of(context).groupedBackground,
          appBar: _buildHeader(provider),
          body: body,
        );
      },
    );
  }

  /// 頁首和書架一樣是「圓鈕＋置中標題」，搜尋框固定在附加列。
  GlassNavHeader _buildHeader(ExploreProvider provider) {
    final hasGroupSources =
        provider.sourceLoadError == null && provider.totalSourceCount > 0;
    final kinds = provider.sourceLoadError == null
        ? provider.kinds
        : const <BookSourceKind>[];
    return GlassNavHeader(
      morph: true,
      title: provider.selectedGroup == null ? '發現' : null,
      titleWidget: provider.selectedGroup == null
          ? null
          : KeyedSubtree(
              key: ValueKey('發現・${provider.selectedGroup}'),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: context.ui('發現')),
                    TextSpan(text: '・${provider.selectedGroup}'),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyles.titleSm.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
      backgroundColor: AppChrome.of(context).groupedBackground,
      leading: GlassIconButton(
        icon: Icons.filter_list_rounded,
        tooltip: '分組',
        onPressed: hasGroupSources && provider.canManageGroups
            ? () => showExploreSourceGroupsSheet(
                context,
                provider,
                searchController: _searchController,
              )
            : null,
      ),
      actions: [
        GlassMenuButton<BookSourceKind>(
          icon: BookKindMark.switchIconOf(provider.kind),
          tooltip: '書源類型',
          // 三類都沒有發現書源（或讀取失敗）時整顆停用（ADR 0059）。
          enabled: kinds.isNotEmpty,
          entriesBuilder: (_) => [
            for (final kind in ExploreProvider.switchableKinds)
              GlassMenuItem(
                value: kind,
                label: '${kind.sourceLabel}　${provider.kindCounts[kind] ?? 0}',
                icon: BookKindMark.switchIconOf(kind),
                checked: kind == provider.kind,
                enabled: kinds.contains(kind),
              ),
          ],
          onSelected: provider.setKind,
        ),
      ],
      bottom: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
        child: SearchField(
          controller: _searchController,
          hintText: '搜尋書源名稱或分組',
          onChanged: provider.setSearchQuery,
        ),
      ),
      bottomHeight: SearchField.height,
    );
  }

  /// 狀態頁讓出頁首與底部浮動分頁列。
  Widget _padState(Widget child) {
    final padding = _bodyPadding;
    return Padding(
      padding: EdgeInsets.only(top: _contentTopPadding, bottom: padding.bottom),
      child: child,
    );
  }

  /// 固定 SearchField 多出的那列與列間距，讓清單和空狀態從頁首淡出下方開始。
  double get _contentTopPadding =>
      _bodyPadding.top + AppGlass.headerGap + SearchField.height;

  /// 書源清單讓出頁首與底部浮動分頁列。
  EdgeInsets get _listPadding =>
      EdgeInsets.only(
        // 和書架、我的一樣從頁首下方同一條線開始。
        top: _contentTopPadding,
        bottom: _bodyPadding.bottom + AppGrouped.sectionGap,
      ) +
      ReadableWidth.insetOf(context);

  Widget _buildSourceList(ExploreProvider provider) {
    if (provider.sourceLoadError != null) {
      return _padState(
        AppStateView(
          icon: Icons.error_outline,
          title: '發現書源載入失敗',
          description: provider.sourceLoadError!,
          tone: AppStateTone.error,
          primaryAction: AppStateAction(
            label: '重試',
            icon: Icons.refresh,
            onPressed: provider.refresh,
          ),
        ),
      );
    }

    if (provider.isEmpty &&
        provider.searchQuery.isEmpty &&
        provider.selectedGroup == null) {
      return _padState(
        StreamBuilder<bool>(
          stream: _hasSources,
          // 還不知道有沒有書源時兩種空頁都不畫，知道了才淡入對的那一種；
          // 之後匯入或刪光書源也是交叉淡換。
          builder: (context, snapshot) => _FadeSwitch(
            child: switch (snapshot.data) {
              null => const SizedBox.expand(key: ValueKey('unknown')),
              true => KeyedSubtree(
                key: const ValueKey('noExplore'),
                child: _buildNoExploreSources(provider),
              ),
              false => AppStateView(
                key: const ValueKey('noSources'),
                icon: Icons.travel_explore_outlined,
                title: '還沒有書源',
                primaryAction: AppStateAction(
                  label: '匯入書源',
                  icon: Icons.download_rounded,
                  onPressed: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const SourceManagerPage(),
                    ),
                  ),
                ),
              ),
            },
          ),
        ),
      );
    }
    return _buildFilteredSourceList(provider);
  }

  /// 有書源、但沒有一個支援發現。
  Widget _buildNoExploreSources(ExploreProvider provider) {
    return AppStateView(
      icon: Icons.travel_explore_outlined,
      title: '沒有支援發現的書源',
      primaryAction: AppStateAction(
        label: '管理書源',
        icon: Icons.source_outlined,
        onPressed: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const SourceManagerPage()),
        ),
      ),
      secondaryAction: AppStateAction(
        label: '重新整理',
        icon: Icons.refresh,
        onPressed: provider.refresh,
      ),
    );
  }

  Widget _buildFilteredSourceList(ExploreProvider provider) {
    if (provider.isEmpty) {
      return _padState(
        AppStateView(
          icon: Icons.search_off,
          title: '找不到符合條件的書源',
          primaryAction: AppStateAction(
            label: provider.searchQuery.isNotEmpty ? '清除搜尋' : '清除分組',
            icon: Icons.clear,
            onPressed: provider.searchQuery.isNotEmpty
                ? () => provider.setSearchQuery('')
                : () => provider.setGroupFilter(null),
          ),
          secondaryAction: AppStateAction(
            label: '重新整理',
            icon: Icons.refresh,
            onPressed: provider.refresh,
          ),
        ),
      );
    }

    final count = provider.sources.length;
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView.builder(
        controller: _scrollController,
        padding: _listPadding,
        itemCount: count,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = provider.sources.indexWhere(
            (source) => source.bookSourceUrl == key.value,
          );
          return index < 0 ? null : index;
        },
        itemBuilder: (context, index) {
          final source = provider.sources[index];
          return GroupedSliceItem(
            key: ValueKey(source.bookSourceUrl),
            index: index,
            count: count,
            child: Selector<ExploreProvider, _ExploreSourceSelection>(
              selector: (_, provider) {
                final isExpanded = provider.expandedIndex == index;
                return (
                  isExpanded: isExpanded,
                  isLoadingKinds: isExpanded && provider.isLoadingKinds,
                  kinds: isExpanded
                      ? provider.expandedKinds
                      : const <ExploreKind>[],
                );
              },
              shouldRebuild: _exploreSourceSelectionChanged,
              builder: (context, selection, _) => _buildSourceItem(
                provider,
                source,
                index,
                isExpanded: selection.isExpanded,
                isLoadingKinds: selection.isLoadingKinds,
                kinds: selection.kinds,
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildSourceItem(
    ExploreProvider provider,
    BookSource source,
    int index, {
    required bool isExpanded,
    required bool isLoadingKinds,
    required List<ExploreKind> kinds,
  }) {
    final hasMotion =
        isExpanded &&
        _activeMotion?.sourceUrl == source.bookSourceUrl &&
        !isLoadingKinds;
    final motion = hasMotion ? _activeMotion : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Builder(
          builder: (rowContext) => Semantics(
            // 讀屏才知道分類已展開或收合。
            expanded: isExpanded,
            child: InkWell(
              key: _itemKeys.putIfAbsent(source.bookSourceUrl, GlobalKey.new),
              onTap: () {
                if (!isExpanded) {
                  _collapseExpandedAbove(provider, index);
                  _beginExpansionMotion(source.bookSourceUrl);
                } else {
                  _cancelExpansionMotion();
                }
                provider.toggleExpand(index);
              },
              onLongPress: () => _showSourceMenu(rowContext, provider, source),
              child: _SourceRow(
                name: source.bookSourceName,
                expanded: isExpanded,
                loading: isExpanded && isLoadingKinds,
              ),
            ),
          ),
        ),
        KeyedSubtree(
          key: _kindsKeys.putIfAbsent(source.bookSourceUrl, GlobalKey.new),
          child: _KindsReveal(
            open: isExpanded && !isLoadingKinds,
            snap: source.bookSourceUrl == _snapCollapseUrl,
            progress: motion?.progress,
            // 有分類時等分類的第一屏建好、量好才開始（見 [_buildKindTags]）。
            onReady: motion == null || kinds.isNotEmpty
                ? null
                : () => _startExpansionMotion(motion),
            child: isExpanded && !isLoadingKinds
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppGrouped.rowPadding,
                      0,
                      AppGrouped.rowPadding,
                      AppSpacing.lg,
                    ),
                    child: kinds.isEmpty
                        ? UiText(
                            '沒有分類',
                            style: AppTextStyles.bodySm.copyWith(
                              color: AppChrome.of(context).sectionText,
                            ),
                          )
                        : _buildKindTags(
                            source,
                            kinds: kinds,
                            revealProgress: motion?.progress,
                            onReady: motion == null
                                ? null
                                : () => _startExpansionMotion(motion),
                          ),
                  )
                : null,
          ),
        ),
      ],
    );
  }

  /// 分類膠囊。展開時分類回來，展開完會露出的那一屏先建好、量好，才開始
  /// 播（[onReady]）：播的過程只畫已經建好的膠囊。
  Widget _buildKindTags(
    BookSource source, {
    required List<ExploreKind> kinds,
    required Animation<double>? revealProgress,
    required VoidCallback? onReady,
  }) {
    final chrome = AppChrome.of(context);
    final error = Theme.of(context).colorScheme.error;
    return LazyLegadoExploreKindFlow(
      kinds: kinds,
      scrollController: _scrollController,
      revealProgress: revealProgress,
      onReady: onReady,
      layouts: _kindLayouts,
      layoutKey: source.bookSourceUrl,
      tint: chrome.groupedBackground,
      errorColor: error,
      measureLabelWidth: _measureKindLabelWidth,
      onError: (kind) => _showKindError(context, kind),
      onOpen: (kind) => _navigateToExploreShow(source, kind),
    );
  }

  double _measureKindLabelWidth(String label) {
    final key = (
      label: label,
      textScaler: MediaQuery.textScalerOf(context),
      inheritedStyle: DefaultTextStyle.of(context).style,
      locale: Localizations.maybeLocaleOf(context),
      direction: Directionality.of(context),
      boldText: MediaQuery.boldTextOf(context),
      lineHeightScale: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
      letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
      wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
    );
    final cachedWidth = _kindWidthCache.remove(key);
    if (cachedWidth != null) {
      _kindWidthCache[key] = cachedWidth;
      return cachedWidth;
    }

    final width = GlassCapsule.measuredLabelWidth(context, label);
    _kindWidthCache[key] = width;
    if (_kindWidthCache.length > 128) {
      _kindWidthCache.remove(_kindWidthCache.keys.first);
    }
    return width;
  }

  void _showKindError(BuildContext context, ExploreKind kind) {
    showAppAlert<void>(
      context: context,
      title: '分類載入錯誤',
      content: SelectableText(kind.url ?? kind.title),
      actions: const [
        AppAlertAction(label: '關閉', value: null, isDefault: true),
      ],
    );
  }

  void _navigateToExploreShow(BookSource source, ExploreKind kind) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ExploreShowPage(
          sourceUrl: source.bookSourceUrl,
          exploreUrl: kind.url!,
          exploreName: kind.title,
        ),
      ),
    );
  }

  Future<void> _showSourceMenu(
    BuildContext rowContext,
    ExploreProvider provider,
    BookSource source,
  ) async {
    final action = await showContextPreviewMenu<_SourceAction>(
      context: rowContext,
      sourceRect: globalRectOf(rowContext),
      previewRadius: AppGrouped.cardRadius,
      // 底色在預覽裡取，選單開著時系統切換深淺也跟著換。
      preview: Builder(
        builder: (context) => Material(
          color: AppChrome.of(context).groupedSurface,
          child: _SourceRow(
            name: source.bookSourceName,
            expanded: false,
            loading: false,
          ),
        ),
      ),
      entries: [
        const GlassMenuItem(
          value: _SourceAction.edit,
          label: '編輯',
          icon: Icons.edit_outlined,
        ),
        const GlassMenuItem(
          value: _SourceAction.top,
          label: '置頂',
          icon: Icons.vertical_align_top_rounded,
        ),
        // 有登入網址的書源才能登入；沒有的一樣列出、灰掉（ADR 0059）。
        GlassMenuItem(
          value: _SourceAction.login,
          label: '登入',
          icon: Icons.login_rounded,
          enabled: source.hasLogin,
        ),
        const GlassMenuItem(
          value: _SourceAction.search,
          label: '搜尋',
          icon: Icons.search_rounded,
        ),
        const GlassMenuItem(
          value: _SourceAction.refresh,
          label: '重新整理分類',
          icon: Icons.refresh_rounded,
        ),
        const GlassMenuDivider(),
        const GlassMenuItem(
          value: _SourceAction.delete,
          label: '刪除',
          icon: Icons.delete_outline_rounded,
          destructive: true,
        ),
      ],
    );

    if (!mounted || action == null) return;

    try {
      switch (action) {
        case _SourceAction.edit:
          final full = await provider.getFullSource(source.bookSourceUrl);
          if (full != null && mounted) {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => SourceEditorPage(source: full)),
            );
          }
          return;
        case _SourceAction.top:
          await provider.topSource(source);
          return;
        case _SourceAction.login:
          final full = await provider.getFullSource(source.bookSourceUrl);
          if (full == null || !mounted) return;
          await openSourceLogin(context, full);
          return;
        case _SourceAction.search:
          final full = await provider.getFullSource(source.bookSourceUrl);
          if (full == null || !mounted) return;
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => SearchPage(initialSource: full)),
          );
          return;
        case _SourceAction.refresh:
          await provider.refreshKindsCache(source);
          return;
        case _SourceAction.delete:
          await _confirmDelete(provider, source);
          return;
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: UiText(failureMessage('書源操作', error))));
    }
  }

  Future<void> _confirmDelete(
    ExploreProvider provider,
    BookSource source,
  ) async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '刪除「${source.bookSourceName}」？',
      confirmLabel: '刪除',
      destructive: true,
      irreversible: true,
    );
    if (!confirmed) return;
    try {
      await provider.deleteSource(source);
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: UiText(failureMessage('刪除書源', error))));
    }
  }

  /// 不先收起就展開 [index] 時，若展開中的書源在它上方，該書源的分類區
  /// 會收掉、把下面整段往上拉。這裡讓它立即收合並同步扣掉捲動位置，
  /// 被點的書源留在原處，再由這次展開流程決定是否要一起捲到頁首。
  void _collapseExpandedAbove(ExploreProvider provider, int index) {
    final previous = provider.expandedIndex;
    if (previous < 0 || previous >= index) return;
    final previousUrl = provider.sources[previous].bookSourceUrl;
    final collapsing =
        _kindsKeys[previousUrl]?.currentContext?.size?.height ?? 0;
    if (collapsing <= 0 || !_scrollController.hasClients) return;

    _snapCollapseUrl = previousUrl;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _snapCollapseUrl = null;
    });
    final position = _scrollController.position;
    _scrollController.jumpTo(
      (position.pixels - collapsing).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
    );
  }

  void _beginExpansionMotion(String sourceUrl) {
    _cancelExpansionMotion();
    _activeMotion = _ExploreExpansionMotion(sourceUrl: sourceUrl, vsync: this);
  }

  void _cancelExpansionMotion() {
    final motion = _activeMotion;
    _activeMotion = null;
    if (motion == null) return;
    if (_scrollController.hasClients) {
      _scrollController.position.stopFollowing(motion.progress);
    }
    _retireExpansionMotion(motion);
  }

  void _retireExpansionMotion(_ExploreExpansionMotion motion) {
    motion.controller.stop();
    if (!mounted) {
      motion.dispose();
      return;
    }
    _retiringMotions.add(motion);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_retiringMotions.remove(motion)) motion.dispose();
    });
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _activeMotion?.interrupted = true;
    }
    return false;
  }

  void _startExpansionMotion(_ExploreExpansionMotion motion) {
    if (!mounted ||
        !identical(motion, _activeMotion) ||
        !_scrollController.hasClients) {
      return;
    }
    final sourceUrl = motion.sourceUrl;
    final itemContext = _itemKeys[sourceUrl]?.currentContext;
    if (itemContext == null) return;
    final target = itemContext.findRenderObject();
    if (target == null) return;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return;
    // 展開的書源捲到玻璃頁首下方，而不是被頁首蓋住。
    final position = _scrollController.position;
    final offset = math
        .max(
          position.minScrollExtent,
          viewport.getOffsetToReveal(target, 0).offset - _bodyPadding.top,
        )
        .toDouble();
    final needsScroll =
        (offset - position.pixels).abs() > 0.5 && !motion.interrupted;
    motion.controller.duration = needsScroll
        ? AppMotion.scroll
        : AppMotion.menu;
    if (needsScroll) {
      position.follow(motion.progress, offset);
      motion.controller.addStatusListener((status) {
        if (status != AnimationStatus.completed) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scrollController.hasClients) {
            _scrollController.position.stopFollowing(motion.progress);
          }
        });
      });
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      motion.controller.value = 1;
    } else {
      motion.controller.forward(from: 0);
    }
  }
}

/// 書源列：名稱、載入中指示與展開箭頭。
class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.name,
    required this.expanded,
    required this.loading,
  });

  final String name;
  final bool expanded;
  final bool loading;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppGrouped.rowMinHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppGrouped.rowPadding,
          vertical: AppSpacing.md,
        ),
        child: Row(
          children: [
            Expanded(
              child: DragOverflowText(
                child: UiText(
                  name,
                  translate: false,
                  maxLines: 1,
                  style: AppTextStyles.bodyBase.copyWith(
                    height: 1.3,
                    color: scheme.onSurface,
                    fontWeight: expanded ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ),
            if (loading) ...[
              SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: scheme.primary,
                  semanticsLabel: context.ui('正在載入分類'),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
            ],
            AnimatedRotation(
              turns: expanded ? 0.25 : 0,
              duration: AppMotion.menu,
              curve: AppMotion.menuCurve,
              child: Icon(
                Icons.chevron_right_rounded,
                size: 22,
                color: chrome.sectionText.withValues(alpha: 0.6),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 空頁之間的交叉淡換（[AppMotion.fade]）；系統關閉動畫時直接換。
class _FadeSwitch extends StatelessWidget {
  const _FadeSwitch({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.fade,
      switchInCurve: AppMotion.fadeCurve,
      switchOutCurve: AppMotion.fadeCurve,
      child: child,
    );
  }
}

/// 書源的分類區展開、收合：區塊高度從 0 長到內容高度（或反過來），分類
/// 膠囊跟著同一段進度淡入淡出，並被區塊邊緣裁住。收合時沿用展開時最後
/// 畫出的分類，provider 已經換去載入別的書源也一樣，最後一幀才拿掉；原本
/// 收合的第一幀分類就消失，留一塊空白再縮小。
class _KindsReveal extends StatefulWidget {
  const _KindsReveal({
    required this.open,
    required this.snap,
    this.progress,
    this.onReady,
    required this.child,
  });

  final bool open;

  /// 這一次切換直接到位、不播動畫（見 `_collapseExpandedAbove`）。
  final bool snap;

  /// 展開與書源置頂共用的進度；收合仍由本元件完成。
  final Animation<double>? progress;
  final VoidCallback? onReady;

  /// 展開時的內容；收合時可以是 null，沿用上一次的。
  final Widget? child;

  @override
  State<_KindsReveal> createState() => _KindsRevealState();
}

class _KindsRevealState extends State<_KindsReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.menu,
  )..addStatusListener(_onStatus);
  Animation<double> _internalShown = const AlwaysStoppedAnimation(0);
  Animation<double>? _listenedProgress;
  Widget? _last;
  double _lastShownValue = 0;
  double _targetShown = 0;
  int _readyGeneration = 0;
  bool _settingShownDirectly = false;

  @override
  void initState() {
    super.initState();
    _last = widget.open ? widget.child : null;
    _targetShown = widget.open ? 1 : 0;
    _controller.value = widget.open && widget.progress == null ? 1 : 0;
    _setInternalShown(AlwaysStoppedAnimation(_targetShown));
    _listenToProgress(widget.progress);
    if (widget.open && widget.progress != null) _scheduleReady();
  }

  @override
  void didUpdateWidget(_KindsReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.progress, widget.progress)) {
      _listenToProgress(widget.progress);
    }
    if (widget.open) _last = widget.child;

    final leftSharedProgress =
        oldWidget.progress != null && widget.progress == null;
    if (widget.progress != null) {
      if (!oldWidget.open && widget.open) _scheduleReady();
      return;
    }
    if (leftSharedProgress) {
      _animateShownTo(widget.open ? 1 : 0, snap: widget.open || widget.snap);
      return;
    }
    if (widget.open != oldWidget.open) {
      if (widget.open) {
        _animateShownTo(1, snap: widget.snap);
      } else {
        _animateShownTo(0, snap: widget.snap);
      }
    }
  }

  void _listenToProgress(Animation<double>? progress) {
    _listenedProgress?.removeListener(_rememberProgress);
    _listenedProgress = progress;
    _listenedProgress?.addListener(_rememberProgress);
    if (progress != null) _lastShownValue = progress.value;
  }

  void _rememberProgress() {
    final progress = _listenedProgress;
    if (progress != null) _lastShownValue = progress.value;
  }

  void _setInternalShown(Animation<double> shown) {
    _internalShown.removeListener(_rememberInternalProgress);
    _internalShown = shown;
    _internalShown.addListener(_rememberInternalProgress);
    _lastShownValue = shown.value;
  }

  void _rememberInternalProgress() {
    _lastShownValue = _internalShown.value;
  }

  void _animateShownTo(double target, {required bool snap}) {
    _targetShown = target;
    if (target == 1) _last = widget.child;
    if (snap || MediaQuery.disableAnimationsOf(context)) {
      _controller.stop();
      _settingShownDirectly = true;
      _controller.value = 1;
      _settingShownDirectly = false;
      _setInternalShown(AlwaysStoppedAnimation(target));
      if (target == 0) _last = null;
      return;
    }

    final start = _lastShownValue;
    _controller
      ..stop()
      ..duration = AppMotion.menu
      ..value = 0;
    _setInternalShown(
      Tween<double>(
        begin: start,
        end: target,
      ).chain(CurveTween(curve: AppMotion.menuCurve)).animate(_controller),
    );
    _controller.forward(from: 0);
  }

  void _scheduleReady() {
    final generation = ++_readyGeneration;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          generation != _readyGeneration ||
          !widget.open ||
          widget.progress == null) {
        return;
      }
      widget.onReady?.call();
    });
  }

  void _onStatus(AnimationStatus status) {
    if (_settingShownDirectly ||
        status != AnimationStatus.completed ||
        _targetShown != 0) {
      return;
    }
    _last = null;
    _setInternalShown(const AlwaysStoppedAnimation(0));
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _listenedProgress?.removeListener(_rememberProgress);
    _internalShown.removeListener(_rememberInternalProgress);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _last;
    final shown = widget.progress ?? _internalShown;
    if (child == null) {
      return const SizedBox(width: double.infinity);
    }
    return SizeTransition(
      sizeFactor: shown,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: shown, child: child),
    );
  }
}
