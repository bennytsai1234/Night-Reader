import 'dart:collection';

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
import 'widgets/legado_explore_kind_flow.dart';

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

/// 分組選單裡「全部」的值；分組名稱都是字串，不會和它撞在一起。
const Object _allGroups = Object();

/// 類型鈕與它的選單上，每一類書源的圖示：漫畫、有聲同搜尋結果封面上的
/// 類別記號，小說是文字頁。
class _ExplorePageContentState extends State<_ExplorePageContent> {
  static final _twoHanCharacters = RegExp(
    r'^\p{Script=Han}{2}$',
    unicode: true,
  );

  final _scrollController = ScrollController();

  /// 沒有發現書源時用到：連一個書源都沒有時改成帶去匯入。
  late final Stream<bool> _hasSources = getIt.isRegistered<BookSourceDao>()
      ? getIt<BookSourceDao>().watchHasAny()
      : Stream<bool>.value(true);
  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  final Map<String, GlobalKey> _kindsKeys = <String, GlobalKey>{};
  final LinkedHashMap<_ExploreKindWidthKey, double> _kindWidthCache =
      LinkedHashMap<_ExploreKindWidthKey, double>();

  /// 直接展開下一個書源時，上方被收合的書源；它這一幀立即收合，不播動畫。
  String? _snapCollapseUrl;

  /// Scaffold 內容區的系統內距（含玻璃頁首與底部浮動分頁列）。
  EdgeInsets _bodyPadding = EdgeInsets.zero;

  /// 監聽的 provider 與上次列的類別：類別一換（從類型鈕，或書源變動跟著
  /// 換）就回到清單頂端。在 provider 通知時、重建之前捲，新清單第一幀就在
  /// 頂端。
  ExploreProvider? _provider;
  BookSourceKind? _shownKind;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<ExploreProvider>();
    if (identical(provider, _provider)) return;
    _provider?.removeListener(_scrollToTopOnKindChange);
    _provider = provider..addListener(_scrollToTopOnKindChange);
    _shownKind = provider.kind;
  }

  void _scrollToTopOnKindChange() {
    final kind = _provider!.kind;
    if (kind == _shownKind) return;
    _shownKind = kind;
    // 換了一整份清單，從頂端開始看。
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  @override
  void dispose() {
    _provider?.removeListener(_scrollToTopOnKindChange);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ExploreProvider>();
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
  }

  /// 頁首和書架一樣是「圓鈕＋置中標題」，清單從頁首下方同一條線開始。
  /// 左側分組鈕、右側類型鈕一直在（ADR 0059）：沒有分組或書源讀取失敗時
  /// 分組鈕灰掉；類型選單裡沒有發現書源的那一類灰掉。
  GlassNavHeader _buildHeader(ExploreProvider provider) {
    final hasGroups =
        provider.sourceLoadError == null && provider.groups.isNotEmpty;
    final kinds = provider.sourceLoadError == null
        ? provider.kinds
        : const <BookSourceKind>[];
    return GlassNavHeader(
      morph: true,
      title: '發現',
      backgroundColor: AppChrome.of(context).groupedBackground,
      leading: GlassMenuButton<Object>(
        icon: Icons.filter_list_rounded,
        tooltip: '分組',
        enabled: hasGroups,
        entriesBuilder: (_) => [
          GlassMenuItem(
            value: _allGroups,
            label: '全部　${provider.allGroupCount}',
            checked: provider.selectedGroup == null,
          ),
          for (final group in provider.groups)
            GlassMenuItem(
              translate: false,
              value: group,
              label: '$group　${provider.groupCounts[group] ?? 0}',
              checked: provider.selectedGroup == group,
            ),
        ],
        onSelected: (value) {
          final group = value == _allGroups ? null : value as String;
          // provider 對同一分組是切換語意；再點一次已選的分組不取消。
          if (group != provider.selectedGroup) {
            provider.setGroupFilter(group);
          }
        },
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
        // 和書架、我的一樣從頁首下方同一條線開始。
        top: _bodyPadding.top,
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
            label: '清除條件',
            icon: Icons.clear,
            onPressed: () {
              if (provider.selectedGroup != null) {
                provider.setGroupFilter(null);
              } else {
                provider.setSearchQuery('');
              }
            },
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
    return ListView.builder(
      controller: _scrollController,
      padding: _listPadding,
      itemCount: count,
      itemBuilder: (context, index) {
        final source = provider.sources[index];
        final isExpanded = provider.expandedIndex == index;
        return GroupedSliceItem(
          index: index,
          count: count,
          child: _buildSourceItem(provider, source, index, isExpanded),
        );
      },
    );
  }

  Widget _buildSourceItem(
    ExploreProvider provider,
    BookSource source,
    int index,
    bool isExpanded,
  ) {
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
                if (!isExpanded) _collapseExpandedAbove(provider, index);
                provider.toggleExpand(index);
                if (!isExpanded) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    _ensureSourceVisible(source.bookSourceUrl);
                  });
                }
              },
              onLongPress: () => _showSourceMenu(rowContext, provider, source),
              child: _SourceRow(
                name: source.bookSourceName,
                expanded: isExpanded,
                loading: isExpanded && provider.isLoadingKinds,
              ),
            ),
          ),
        ),
        KeyedSubtree(
          key: _kindsKeys.putIfAbsent(source.bookSourceUrl, GlobalKey.new),
          child: _KindsReveal(
            open: isExpanded && !provider.isLoadingKinds,
            snap: source.bookSourceUrl == _snapCollapseUrl,
            child: isExpanded && !provider.isLoadingKinds
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppGrouped.rowPadding,
                      0,
                      AppGrouped.rowPadding,
                      AppSpacing.lg,
                    ),
                    child: provider.expandedKinds.isEmpty
                        ? UiText(
                            '沒有分類',
                            style: AppTextStyles.bodySm.copyWith(
                              color: AppChrome.of(context).sectionText,
                            ),
                          )
                        : _buildKindTags(provider, source),
                  )
                : null,
          ),
        ),
      ],
    );
  }

  Widget _buildKindTags(ExploreProvider provider, BookSource source) {
    final kinds = provider.expandedKinds;
    final chrome = AppChrome.of(context);
    final error = Theme.of(context).colorScheme.error;
    // 漢字的筆畫比文字行框中心低約 1/16 字級，依目前字級挪回中線。
    final shortHanRise =
        (MediaQuery.textScalerOf(context).scale(AppTextStyles.uiSm.fontSize!) /
                16)
            .clamp(0.0, GlassCapsule.verticalPadding);

    return LegadoExploreKindFlow(
      styles: kinds.map((kind) => kind.effectiveStyle).toList(),
      minimumWidths: [
        for (final kind in kinds)
          if (kind.title.characters.length == 2)
            _minimumKindCapsuleWidth(kind.title)
          else
            null,
      ],
      children: kinds.map((kind) {
        final isError = kind.title.startsWith('ERROR:');
        final hasUrl = kind.url != null && kind.url!.isNotEmpty;
        return GlassCapsule(
          label: isError ? '分類載入失敗' : kind.title,
          translate: isError,
          maxLines: kind.title.characters.length == 2 ? 1 : 2,
          contentRise: _twoHanCharacters.hasMatch(kind.title)
              ? shortHanRise
              : 0,
          blur: false,
          tint: chrome.groupedBackground,
          foregroundColor: isError ? error : null,
          onTap: isError
              ? () => _showKindError(context, kind)
              : hasUrl
              ? () => _navigateToExploreShow(source, kind)
              : null,
        );
      }).toList(),
    );
  }

  double _minimumKindCapsuleWidth(String label) {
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

    final width = GlassCapsule.preferredLabelWidth(context, label);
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
  /// 被點的書源留在原處；之後的 [_ensureSourceVisible] 才量得到正確位置。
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

  Future<void> _ensureSourceVisible(String sourceUrl) async {
    final itemContext = _itemKeys[sourceUrl]?.currentContext;
    if (itemContext == null || !_scrollController.hasClients) return;
    final target = itemContext.findRenderObject();
    if (target == null) return;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return;
    // 展開的書源捲到玻璃頁首下方，而不是被頁首蓋住。
    final headerExtent = _bodyPadding.top;
    final position = _scrollController.position;
    final offset = (viewport.getOffsetToReveal(target, 0).offset - headerExtent)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    await _scrollController.animateTo(
      offset,
      duration: AppMotion.scroll,
      curve: AppMotion.scrollCurve,
    );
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
    required this.child,
  });

  final bool open;

  /// 這一次切換直接到位、不播動畫（見 `_collapseExpandedAbove`）。
  final bool snap;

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
    value: widget.open ? 1 : 0,
  )..addStatusListener((_) => setState(() {}));
  // 收合也是先快後慢，和展開同一條曲線。
  late final Animation<double> _shown = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.menuCurve,
    reverseCurve: AppMotion.menuCurve.flipped,
  );
  late Widget? _last = widget.open ? widget.child : null;

  @override
  void didUpdateWidget(_KindsReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.open) _last = widget.child;
    if (widget.open == oldWidget.open) return;
    if (widget.snap || MediaQuery.disableAnimationsOf(context)) {
      _controller.value = widget.open ? 1 : 0;
    } else if (widget.open) {
      _controller.forward();
    } else {
      _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = _last;
    if (_controller.isDismissed || child == null) {
      return const SizedBox(width: double.infinity);
    }
    return SizeTransition(
      sizeFactor: _shown,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: _shown, child: child),
    );
  }
}
