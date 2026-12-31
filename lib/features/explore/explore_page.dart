import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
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
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/book/book_kind_mark.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/widgets/closing_sheet.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/kept_rows.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/lists/offscreen_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';

import 'explore_provider.dart';
import 'explore_show_page.dart';

import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'widgets/explore_skeletons.dart';
import 'widgets/explore_source_groups_sheet.dart';
import 'widgets/held_while_hidden.dart';
import 'widgets/lazy_legado_explore_kind_flow.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';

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

/// 頁首看得到的狀態；清單換了書源、頁首沒變時不重建。
typedef _HeaderState = ({
  bool enabled,
  String? selectedGroup,
  BookSourceKind kind,
  List<BookSourceKind> kinds,
});

/// 清單區看得到的狀態。
typedef _ListState = ({
  bool isLoadingSources,
  String? sourceLoadError,
  int? skeletonSourceCount,
  List<BookSource> sources,
  String searchQuery,
  String? selectedGroup,
});

typedef _ExploreSourceSelection = ({
  bool isExpanded,
  bool isLoadingKinds,
  List<ExploreKind> kinds,
});

_HeaderState _headerStateOf(ExploreProvider provider) => (
  enabled:
      provider.sourceLoadError == null &&
      provider.totalSourceCount > 0 &&
      !provider.isLoadingSources,
  selectedGroup: provider.selectedGroup,
  kind: provider.kind,
  kinds: provider.sourceLoadError == null ? provider.kinds : const [],
);

bool _headerChanged(_HeaderState before, _HeaderState after) =>
    before.enabled != after.enabled ||
    before.selectedGroup != after.selectedGroup ||
    before.kind != after.kind ||
    !listEquals(before.kinds, after.kinds);

_ListState _listStateOf(ExploreProvider provider) => (
  isLoadingSources: provider.isLoadingSources,
  sourceLoadError: provider.sourceLoadError,
  skeletonSourceCount: provider.skeletonSourceCount,
  sources: provider.sources,
  searchQuery: provider.searchQuery,
  selectedGroup: provider.selectedGroup,
);

/// 列的樣子只看是哪些書源、叫什麼名字；其餘欄位（啟用、分組、登入網址）用到時
/// 才照最新的讀，變了不重建清單。
bool _sameRows(List<BookSource> before, List<BookSource> after) {
  if (identical(before, after)) return true;
  if (before.length != after.length) return false;
  for (final (i, source) in before.indexed) {
    if (source.bookSourceUrl != after[i].bookSourceUrl ||
        source.bookSourceName != after[i].bookSourceName) {
      return false;
    }
  }
  return true;
}

bool _listChanged(_ListState before, _ListState after) =>
    before.isLoadingSources != after.isLoadingSources ||
    before.sourceLoadError != after.sourceLoadError ||
    before.skeletonSourceCount != after.skeletonSourceCount ||
    !_sameRows(before.sources, after.sources) ||
    before.searchQuery != after.searchQuery ||
    before.selectedGroup != after.selectedGroup;

/// 看不見時書源變了可以先記著。讀取中的骨架要換成內容時照常換：等露出來才
/// 換，讀者會看到一次骨架換場。
bool _canHoldList(_ListState before, _ListState after) =>
    before.isLoadingSources == after.isLoadingSources;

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

  /// 沒有捲動，但清單裡的書源換了位置：展開中的分類只建看得到的那一段，照
  /// 新位置重算。
  void sourcesMoved() => notifyListeners();
}

class _ExplorePageContentState extends State<_ExplorePageContent>
    with TickerProviderStateMixin {
  final _scrollController = _SourceScrollController();

  /// 換分組、換類型時整份清單換掉，畫面外的書源晚一格建。
  final _offscreen = OffscreenRows();

  /// 從分組面板換分組時，面板蓋著的書源列。
  final RowBatch _covered = RowBatch(first: 0, perFrame: 4);

  final KeptRows _rows = KeptRows();

  /// 清單上次照著畫的書源。
  List<BookSource>? _drawnSources;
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

  /// Scaffold 已把頁首高度算進內距，清單、骨架與空狀態共用同一份內距。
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
    _provider?.removeListener(_onFilterChanged);
    _provider?.removeListener(_restartRevealOnReload);
    _provider = provider
      ..addListener(_onFilterChanged)
      ..addListener(_restartRevealOnReload);
    _shownKind = provider.kind;
    _shownSearchQuery = provider.searchQuery;
    _searchController.text = provider.searchQuery;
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

  void _onFilterChanged() {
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
    if (kindChanged || filtersChanged) {
      _cancelExpansionMotion();
      _offscreen.holdForThisFrame();
    }
    if (kindChanged || _searchController.text.trim() != _shownSearchQuery) {
      _searchController.text = _shownSearchQuery!;
    }
    // 類型或篩選結果改變時從新清單頂端開始看。
    if ((kindChanged || filtersChanged) && _scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    if (orderSaveFailed) {
      _seenGroupOrderSaveFailureCount = _provider!.groupOrderSaveFailureCount;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        AppNotice.of(context).show(failureMessage('儲存分組順序', '設定寫不進去'));
      });
    }
  }

  /// 從分組面板選了 [group]：[sheet] 才剛開始收，它蓋著的列還看不到，不和看
  /// 得到的擠在同一格建；之後從上面開始一格補幾列。手機忙、面板一格收下去一大
  /// 段時，那一段裡的當下補完。畫面外的列最後才建。
  void _selectGroup(String? group, ClosingSheet sheet) {
    if (!mounted) return;
    int uncovered() =>
        ((sheet.top - _bodyPadding.top) / AppGrouped.rowMinHeight).ceil();
    final rows = (MediaQuery.sizeOf(context).height / AppGrouped.rowMinHeight)
        .ceil();
    var replaced = false;
    void uncover() {
      if (!mounted) return;
      if (replaced) {
        _covered.showExposed(
          top: (row) => row.localToGlobal(Offset.zero).dy,
          shown: sheet.top,
        );
        return;
      }
      // 這一格才換清單：看得到幾列照面板這一格收到哪裡算。
      replaced = true;
      _covered.begin(first: uncovered());
    }

    void stop(AnimationStatus status) {
      if (status.isAnimating) return;
      sheet.animation
        ..removeListener(uncover)
        ..removeStatusListener(stop);
    }

    sheet.animation
      ..addListener(uncover)
      ..addStatusListener(stop);
    _covered.begin(first: uncovered());
    _provider!.setGroupFilter(group);
    _offscreen.holdUntil(
      _frames((rows - uncovered()) ~/ _covered.perFrame + 2),
    );
  }

  static Future<void> _frames(int count) async {
    for (var i = 0; i < count; i++) {
      await SchedulerBinding.instance.endOfFrame;
    }
  }

  @override
  void dispose() {
    _provider?.removeListener(_onFilterChanged);
    _provider?.removeListener(_restartRevealOnReload);
    _activeMotion?.dispose();
    for (final motion in _retiringMotions) {
      motion.dispose();
    }
    _retiringMotions.clear();
    _scrollController.dispose();
    _offscreen.dispose();
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.read<ExploreProvider>();
    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: AppChrome.of(context).groupedBackground,
      appBar: PreferredSize(
        preferredSize: const GlassNavHeader().preferredSize,
        child: HeldWhileHidden<_HeaderState>(
          listenable: provider,
          select: () => _headerStateOf(provider),
          changed: _headerChanged,
          builder: (context, state) => _buildHeader(context, provider, state),
        ),
      ),
      // 內距要從 Scaffold 內取得：延伸到頁首下方時 top 才包含頁首高度。
      body: Builder(
        builder: (bodyContext) {
          _bodyPadding = MediaQuery.paddingOf(bodyContext);
          return HeldWhileHidden<_ListState>(
            listenable: provider,
            select: () => _listStateOf(provider),
            changed: _listChanged,
            canHold: _canHoldList,
            builder: (_, state) => SkeletonSwitcher(
              loading: state.isLoadingSources,
              skeleton: ExploreSourceListSkeleton(
                padding: _listPadding,
                count: state.skeletonSourceCount,
                // 重新讀取時手上已有的書源；第一次讀取時是空的。
                names: [
                  for (final source in state.sources) source.bookSourceName,
                ],
              ),
              builder: (_) => _buildSourceList(provider, state),
            ),
          );
        },
      ),
    );
  }

  /// 頁首一行：分組、搜尋框、類型。底部的島已經寫著在哪一頁，不另外放標題。
  Widget _buildHeader(
    BuildContext context,
    ExploreProvider provider,
    _HeaderState state,
  ) {
    final (:enabled, :selectedGroup, :kind, :kinds) = state;
    return GlassNavHeader(
      backgroundColor: AppChrome.of(context).groupedBackground,
      leading: GlassIconButton(
        icon: Icons.filter_list_rounded,
        tooltip: '分組',
        // 選了分組：清單只列這一組，用強調色標出來。
        color: selectedGroup == null
            ? null
            : Theme.of(context).colorScheme.primary,
        onPressed: enabled
            ? () => showExploreSourceGroupsSheet(
                context,
                provider,
                onSelected: _selectGroup,
              )
            : null,
      ),
      actions: [
        GlassMenuButton<BookSourceKind>(
          icon: BookKindMark.switchIconOf(kind),
          tooltip: '書源類型',
          // 三類都沒有發現書源（或讀取失敗）時整顆停用（ADR 0059）。
          enabled: kinds.isNotEmpty,
          entriesBuilder: (_) => [
            for (final each in ExploreProvider.switchableKinds)
              GlassMenuItem(
                value: each,
                label: '${each.sourceLabel}　${provider.kindCounts[each] ?? 0}',
                icon: BookKindMark.switchIconOf(each),
                checked: each == provider.kind,
                enabled: kinds.contains(each),
              ),
          ],
          onSelected: provider.setKind,
        ),
      ],
      search: SearchField(
        controller: _searchController,
        // 分組名稱照原文，前後的字照介面語言（ADR 0066）。
        hintText: selectedGroup == null
            ? context.ui('搜尋書源')
            : "${context.ui('在')}「$selectedGroup」${context.ui('搜尋')}",
        shortHintText: context.ui('搜尋書源'),
        translateHint: false,
        enabled: enabled,
        onChanged: provider.setSearchQuery,
      ),
    );
  }

  /// 狀態頁讓出頁首與底部浮動分頁列。
  Widget _padState(Widget child) {
    final padding = _bodyPadding;
    return Padding(
      padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
      child: child,
    );
  }

  /// 書源清單讓出頁首與底部浮動分頁列。
  EdgeInsets get _listPadding =>
      EdgeInsets.only(
        top: _bodyPadding.top,
        bottom: _bodyPadding.bottom + AppGrouped.sectionGap,
      ) +
      ReadableWidth.insetOf(context);

  Widget _buildSourceList(ExploreProvider provider, _ListState state) {
    if (state.sourceLoadError != null) {
      return _padState(
        AppStateView(
          icon: Icons.error_outline_rounded,
          title: '發現書源載入失敗',
          description: state.sourceLoadError!,
          tone: AppStateTone.error,
          actions: [
            AppStateAction(
              label: '重試',
              icon: Icons.refresh_rounded,
              onPressed: provider.refresh,
            ),
          ],
        ),
      );
    }

    if (state.sources.isEmpty &&
        state.searchQuery.isEmpty &&
        state.selectedGroup == null) {
      return _padState(
        StreamBuilder<bool>(
          stream: _hasSources,
          // 還不知道有沒有書源時兩種空頁都不畫，知道了才淡入對的那一種；
          // 之後匯入或刪光書源也是交叉淡換。
          builder: (context, snapshot) => FadeSwitch(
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
                actions: [
                  AppStateAction(
                    label: '匯入書源',
                    icon: Icons.download_rounded,
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const SourceManagerPage(),
                      ),
                    ),
                  ),
                ],
              ),
            },
          ),
        ),
      );
    }
    return _buildFilteredSourceList(provider, state);
  }

  /// 有書源、但沒有一個支援發現。
  Widget _buildNoExploreSources(ExploreProvider provider) {
    return AppStateView(
      icon: Icons.travel_explore_outlined,
      title: '沒有支援發現的書源',
      actions: [
        AppStateAction(
          label: '管理書源',
          icon: Icons.source_outlined,
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const SourceManagerPage()),
          ),
        ),
        AppStateAction(
          label: '重新整理',
          icon: Icons.refresh_rounded,
          onPressed: provider.refresh,
        ),
      ],
    );
  }

  Widget _buildFilteredSourceList(ExploreProvider provider, _ListState state) {
    if (state.sources.isEmpty) {
      return _padState(
        AppStateView(
          icon: Icons.search_off,
          title: '找不到符合條件的書源',
          actions: [
            AppStateAction(
              label: provider.searchQuery.isNotEmpty ? '清除搜尋' : '清除分組',
              icon: Icons.clear_rounded,
              onPressed: provider.searchQuery.isNotEmpty
                  ? () => provider.setSearchQuery('')
                  : () => provider.setGroupFilter(null),
            ),
            // 還沒清掉搜尋字時，第二個才是放寬到全部分組。
            if (provider.selectedGroup != null &&
                provider.searchQuery.isNotEmpty)
              AppStateAction(
                label: '搜尋全部分組',
                icon: Icons.filter_list_off_rounded,
                onPressed: () => provider.setGroupFilter(null),
              ),
          ],
        ),
      );
    }

    final sources = state.sources;
    if (!identical(sources, _drawnSources)) {
      _drawnSources = sources;
      // 沿用的列不重建，新位置要等這一格排好才知道。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollController.sourcesMoved();
      });
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: OffscreenRowsListView.builder(
        offscreen: _offscreen,
        controller: _scrollController,
        padding: _listPadding,
        itemCount: sources.length,
        findChildIndexCallback: (key) {
          if (key is! ValueKey<String>) return null;
          final index = sources.indexWhere(
            (source) => source.bookSourceUrl == key.value,
          );
          return index < 0 ? null : index;
        },
        itemBuilder: (context, index) => _buildSourceSlice(
          provider,
          sources[index],
          first: index == 0,
          last: index == sources.length - 1,
        ),
      ),
    );
  }

  /// 停用、匯入或換分組時，留下來的書源只要名稱和卡片的圓角沒變就沿用同一
  /// 個元件；展開與載入由裡面的 [Selector] 自己跟。
  Widget _buildSourceSlice(
    ExploreProvider provider,
    BookSource source, {
    required bool first,
    required bool last,
  }) {
    final url = source.bookSourceUrl;
    final name = source.bookSourceName;
    return _rows.of(
      url,
      (name, first, last),
      () => LaterRow(
        key: ValueKey(url),
        batch: _covered,
        height: AppGrouped.rowMinHeight,
        child: ThemeWhenShown(
          child: GroupedSliceItem(
            // 切片只看是不是第一列、最後一列。
            index: first ? 0 : 1,
            count: (first ? 1 : 2) + (last ? 0 : 1),
            child: Selector<ExploreProvider, _ExploreSourceSelection>(
              selector: (_, provider) {
                final isExpanded = provider.expandedSourceUrl == url;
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
                context,
                provider,
                source,
                isExpanded: selection.isExpanded,
                isLoadingKinds: selection.isLoadingKinds,
                kinds: selection.kinds,
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _toggleSource(ExploreProvider provider, String url, bool isExpanded) {
    final index = provider.sources.indexWhere(
      (source) => source.bookSourceUrl == url,
    );
    if (index < 0) return;
    if (!isExpanded) {
      _collapseExpandedAbove(provider, index);
      _beginExpansionMotion(url);
    } else {
      _cancelExpansionMotion();
    }
    provider.toggleExpand(index);
  }

  /// 列沿用到現在，選單照這個書源最新的資料（有沒有登入網址、發現規則）。
  void _openSourceMenu(
    BuildContext rowContext,
    ExploreProvider provider,
    String url,
  ) {
    final source = provider.sources
        .where((source) => source.bookSourceUrl == url)
        .firstOrNull;
    if (source != null) _showSourceMenu(rowContext, provider, source);
  }

  /// [context] 是這一列自己的：列會沿用，換主題、換字級時要靠它自己重建。
  Widget _buildSourceItem(
    BuildContext context,
    ExploreProvider provider,
    BookSource source, {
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
            child: PressInk(
              key: _itemKeys.putIfAbsent(source.bookSourceUrl, GlobalKey.new),
              onTap: () =>
                  _toggleSource(provider, source.bookSourceUrl, isExpanded),
              onLongPress: () =>
                  _openSourceMenu(rowContext, provider, source.bookSourceUrl),
              child: _SourceRow(
                name: source.bookSourceName,
                expanded: isExpanded,
                loading: isExpanded && isLoadingKinds,
              ),
            ),
          ),
        ),
        // 第一列分類往上多接的點擊範圍：書源列讓出這一截還有 44。
        HitSlop(
          inflate: const EdgeInsets.only(
            top: LazyLegadoExploreKindFlow.topSlop,
          ),
          child: KeyedSubtree(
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
                      // 左右和書源名、箭頭同一條線；上下同一般列的內距（上面
                      // 那一段在書源列裡）。
                      padding: const EdgeInsets.fromLTRB(
                        AppGrouped.rowPadding,
                        0,
                        AppGrouped.rowPadding,
                        AppSpacing.md,
                      ),
                      child: kinds.isEmpty
                          ? UiText(
                              '沒有分類',
                              style: AppTextStyles.bodySm.copyWith(
                                color: AppChrome.of(context).sectionText,
                              ),
                            )
                          : _buildKindTags(
                              context,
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
        ),
      ],
    );
  }

  /// 分類膠囊。展開時分類回來，展開完會露出的那一屏先建好、量好，才開始
  /// 播（[onReady]）：播的過程只畫已經建好的膠囊。
  Widget _buildKindTags(
    BuildContext context,
    BookSource source, {
    required List<ExploreKind> kinds,
    required Animation<double>? revealProgress,
    required VoidCallback? onReady,
  }) {
    final chrome = AppChrome.of(context);
    final error = Theme.of(context).colorScheme.error;
    // 最後一列往下多接的點擊範圍在底下的內距裡。
    return HitSlop(
      inflate: const EdgeInsets.only(
        bottom: LazyLegadoExploreKindFlow.bottomSlop,
      ),
      child: LazyLegadoExploreKindFlow(
        kinds: kinds,
        scrollController: _scrollController,
        revealProgress: revealProgress,
        onReady: onReady,
        layouts: _kindLayouts,
        layoutKey: source.bookSourceUrl,
        tint: chrome.groupedBackground,
        errorColor: error,
        measureLabelWidth: (label) => _measureKindLabelWidth(context, label),
        onError: _showKindError,
        onOpen: (kind) => _navigateToExploreShow(source, kind),
      ),
    );
  }

  double _measureKindLabelWidth(BuildContext context, String label) {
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

  void _showKindError(ExploreKind kind) {
    showAppAlert<void>(
      context: context,
      title: '分類載入錯誤',
      content: SelectableText(kind.url ?? kind.title),
      actions: const [AppAlertAction(label: '關閉', value: null)],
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
      AppNotice.of(context).show(failureMessage('書源操作', error));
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
      irreversible: true,
    );
    if (!confirmed) return;
    try {
      await provider.deleteSource(source);
      if (!mounted) return;
      AppNotice.of(context).show('已刪除書源');
    } catch (error) {
      if (!mounted) return;
      AppNotice.of(context).show(failureMessage('刪除書源', error));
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
                  ),
                ),
              ),
            ),
            if (loading) ...[
              LoadingSpinner(
                size: 16,
                strokeWidth: 2,
                color: scheme.primary,
                semanticsLabel: context.ui('正在載入分類'),
              ),
              const SizedBox(width: AppSpacing.sm),
            ],
            ExpandChevron.expanded(expanded),
          ],
        ),
      ),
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
