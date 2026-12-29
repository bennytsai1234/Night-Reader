import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/features/search/widgets/hidden_book_rows.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/rendering.dart'
    show BoxHitTestResult, PipelineOwner, RenderProxyBox, RenderSliver;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:provider/provider.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import 'search_model.dart';
import 'search_provider.dart';
import 'search_run.dart';
import 'models/search_scope.dart';

import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/explore/widgets/explore_book_item.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';

import 'ai_find/ai_find_page.dart';
import 'widgets/search_app_bar.dart';
import 'widgets/search_history_view.dart';
import 'widgets/search_result_item.dart';
import 'widgets/search_scope_sheet.dart';
import 'widgets/search_suggestion_view.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

/// SearchPage - 搜尋頁面
/// (對標 Legado SearchActivity)
class SearchPage extends StatefulWidget {
  final String? initialQuery;
  final BookSource? initialSource;

  /// 一開始搜哪一類書：從某本漫畫、有聲書帶書名進來時是它的類別；沒給時
  /// 是小說，給了 [initialSource] 時照那個書源。
  final BookSourceKind? initialKind;

  const SearchPage({
    super.key,
    this.initialQuery,
    this.initialSource,
    this.initialKind,
  });

  @override
  State<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends State<SearchPage> {
  /// 進場動畫播完時完成；書架、分組與搜尋紀錄等它才讀（ADR 0018）。
  Future<void>? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entrance ??= TransitionSettled.entered(context);
  }

  @override
  Widget build(BuildContext context) {
    final initialSource = widget.initialSource;
    return ChangeNotifierProvider(
      create: (_) => SearchProvider(
        entrance: _entrance!,
        initialScope: initialSource != null
            ? SearchScope.fromSource(initialSource)
            : null,
        initialKind:
            widget.initialKind ??
            (initialSource == null
                ? null
                : SearchProvider.searchKindOf(initialSource)),
        // 沒帶關鍵字打開時接回放到背景的那一次（ADR 0070）。
        resumeBackground: widget.initialQuery == null && initialSource == null,
      ),
      child: SearchView(
        initialQuery: widget.initialQuery,
        initialSource: initialSource,
      ),
    );
  }
}

/// 搜尋頁的畫面；[SearchProvider] 由上層提供（[SearchPage]）。
class SearchView extends StatefulWidget {
  final String? initialQuery;
  final BookSource? initialSource;

  const SearchView({super.key, this.initialQuery, this.initialSource});

  @override
  State<SearchView> createState() => _SearchViewState();
}

/// 搜尋頁首看得到的狀態；只有這些值變了才重建，搜尋進度與結果批次不會
/// 順便更新頁首。
typedef _TopBarState = ({
  BookSourceKind kind,
  List<BookSourceKind> kinds,
  Map<BookSourceKind, int> kindCounts,
  String scope,
  bool precision,
  bool unfinished,
});

/// 結果清單上方那幾個面板看得到的狀態。與結果無關的變動（例如書源失敗數）
/// 不必連同每一列一起重建，但面板要換成新的那一個。
typedef _PanelState = ({
  SearchStage stage,
  bool unfinished,
  bool saveFailed,
  bool canRetrySave,
  int failedSources,
  int failures,
  bool hasUnfilteredResults,
  bool hasActiveFilters,
  SearchResultSortMode sortMode,
});

/// 一列的書架狀態；結果本身沒變時它也會變（加入書架）。封面由每一列自己
/// 跟著變（[SearchResultItem.covers]）。
typedef _RowMeta = ({bool inShelf});

class _SearchViewState extends State<SearchView> with TickerProviderStateMixin {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _inputFocus = FocusNode();

  /// Scaffold 內容區的系統內距（含玻璃頁首）。
  EdgeInsets _bodyPadding = EdgeInsets.zero;

  late final SearchProvider _provider;

  /// 畫面上的結果。新的一批先排隊，等畫面上的淡入與位移都播完才換上
  /// （ADR 0037 策略三）；搜尋頁自己訂閱 provider，不讓每一次發布都重建整頁。
  List<SearchBook> _shownResults = const [];
  late final _expansion = ExpandableRows<String>(
    vsync: this,
    changed: () {
      if (mounted) setState(() {});
    },
  );
  final _hideUndo = UndoNotice();

  /// 最近一次套用的每一列資料，用來判斷 provider 的通知有沒有畫面上要
  /// 跟著變的書架狀態。
  List<_RowMeta> _rowMeta = const [];

  List<SearchBook>? _pendingResults;
  List<_RowMeta>? _pendingRowMeta;

  /// 結果的淡入與位移。還在播時，排隊中的批次等播完再放。
  late final _ResultMotion _motion = _ResultMotion(_onResultMotionSettled);
  bool _releaseScheduled = false;

  /// 這一輪搜尋已經出現過的結果；新一輪搜尋開始時清空。
  final Set<String> _knownResultKeys = {};

  /// 捲到底可以接著搜下一頁：接著搜一次就收起，讀者離開底部（清單變長也
  /// 算）或再拖一次才放開。回彈中下一頁剛好回來、或新書都併進原本的卡讓
  /// 清單沒變長時，不會一次甩到底就連搜好幾頁。
  bool _loadMoreArmed = true;

  /// 這一幀才串流進來的結果。只有這一幀就畫出來的列播淡入，落在畫面外、
  /// 之後才捲進來的列不播；幀結束時清空。
  final Set<String> _arrivingResultKeys = {};

  /// 頁面第一次建出來時已經在的結果（例如回到頁面）直接到位，不播淡入。
  bool _arrivalsPrimed = false;

  /// 結果會隨書源回傳重新排序、更換代表書；以合併卡的身分辨認同一本書。
  static String _resultKey(SearchBook book) => searchResultIdentity(book);

  /// 這一次建出的、之前不在畫面上的列要不要淡入。順序還會重排時（使用者
  /// 沒捲過），新建的列只會是重排從畫面外換進來的書：它沒有舊位置可以滑過來，
  /// 改成淡入，不在一幀內冒出來。順序固定後新建的列是捲進來的，不播。
  bool _fadeUnseenRows = false;

  /// 畫面上的結果列；結果有變時先記下位置，重排後各自從舊位置滑過去。
  final _ResultMoves _moves = _ResultMoves();

  static _TopBarState _topBarStateOf(SearchProvider provider) {
    final scope = provider.searchScope;
    return (
      kind: provider.kind,
      kinds: provider.kinds,
      kindCounts: provider.kindCounts,
      scope: scope.toString(),
      precision: provider.precisionSearch,
      unfinished: provider.stage.unfinished,
    );
  }

  static bool _sameTopBar(_TopBarState before, _TopBarState after) =>
      before.kind == after.kind &&
      listEquals(before.kinds, after.kinds) &&
      mapEquals(before.kindCounts, after.kindCounts) &&
      before.scope == after.scope &&
      before.precision == after.precision &&
      before.unfinished == after.unfinished;

  /// 面板最後一次照畫面上的結果畫出的狀態。結果還在排隊時面板也停在這裡，
  /// 工具列的數量不先於結果更新。
  _PanelState? _shownPanel;

  _PanelState _panelStateHeld(SearchProvider provider) {
    final shown = _shownPanel;
    if (_pendingResults != null && shown != null) return shown;
    return _shownPanel = _panelStateOf(provider);
  }

  static _PanelState _panelStateOf(SearchProvider provider) => (
    stage: provider.stage,
    unfinished: provider.isUnfinished,
    saveFailed: provider.backgroundSaveFailed,
    canRetrySave: provider.canRetryBackgroundSave,
    failedSources: provider.failedSources,
    failures: provider.sourceFailures.length,
    hasUnfilteredResults: provider.hasUnfilteredResults,
    hasActiveFilters: provider.hasActiveResultFilters,
    sortMode: provider.sortMode,
  );

  static List<_RowMeta> _rowMetaOf(
    SearchProvider provider,
    List<SearchBook> books,
  ) => [for (final book in books) (inShelf: provider.isInBookshelf(book))];

  /// 每次 provider 通知先比對畫面上真的會跟著變的東西；結果批次與列資料
  /// 先排隊、等 [_motion] 播完才換上，不讓新一批結果落在上一批的淡入裡。
  void _onProviderChanged() {
    final books = _provider.results;
    if (_provider.hidden.isEmpty) {
      _expansion.retainWhere((_) => false);
    }
    final resultsChanged = !listEquals(books, _shownResults);
    final metaChanged =
        !resultsChanged &&
        _shownResults.isNotEmpty &&
        !listEquals(_rowMeta, _rowMetaOf(_provider, _shownResults));

    if (!resultsChanged) {
      // 最新的結果就是畫面上的（例如篩選回原樣）：排隊中的批次已經過時。
      _pendingResults = null;
    }
    if (!metaChanged) _pendingRowMeta = null;
    if (!resultsChanged && !metaChanged) {
      // 只有在搜尋歷史那一頁整區會隨紀錄、進度與階段換內容。
      if (_shownResults.isEmpty) setState(() {});
      return;
    }

    if (resultsChanged) _pendingResults = books;
    if (metaChanged) _pendingRowMeta = _rowMetaOf(_provider, _shownResults);

    // 新的一次搜尋清空結果：直接換掉，不讓舊結果多留一段淡入。
    if (resultsChanged && books.isEmpty) {
      _applyPending();
      return;
    }
    if (!_motion.busy) _applyPending();
  }

  /// 畫面上的動畫播完了：把排隊中的一批一次放進去。
  void _onResultMotionSettled() {
    if (_pendingResults == null && _pendingRowMeta == null) return;
    if (_releaseScheduled) return;
    _releaseScheduled = true;
    // 最後一個動畫可能是在元件被拆掉時結束的，等這一幀建完再放。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _releaseScheduled = false;
      if (mounted) _applyPending();
    });
  }

  void _applyPending() {
    final results = _pendingResults;
    final rowMeta = _pendingRowMeta;
    if (results == null && rowMeta == null) return;
    if (!mounted) return;
    setState(() {
      if (results != null) {
        _shownResults = results;
        _pendingResults = null;
        _rowMeta = _rowMetaOf(_provider, results);
        _pendingRowMeta = null;
        _trackArrivals();
      } else if (rowMeta != null) {
        _rowMeta = rowMeta;
        _pendingRowMeta = null;
      }
    });
  }

  void _trackArrivals() {
    // 新一輪搜尋開始時會先清空結果。不看「是否搜尋中」：最後一批結果可能和
    // 搜尋完成在同一幀到，那一批也要淡入。
    if (_shownResults.isEmpty) _knownResultKeys.clear();
    final animate = _arrivalsPrimed;
    _arrivalsPrimed = true;
    _fadeUnseenRows = animate && !_provider.resultOrderHeld;
    _moves.rememberPositions();
    var arrived = false;
    for (final book in _shownResults) {
      final key = _resultKey(book);
      if (_knownResultKeys.add(key) && animate) {
        _arrivingResultKeys.add(key);
        arrived = true;
      }
    }
    if (arrived) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _arrivingResultKeys.clear(),
      );
    }
  }

  bool get _opensBlank =>
      widget.initialQuery == null && widget.initialSource == null;

  @override
  void initState() {
    super.initState();
    _provider = context.read<SearchProvider>();
    _shownResults = _provider.results;
    _rowMeta = _rowMetaOf(_provider, _shownResults);
    _trackArrivals();
    _provider.addListener(_onProviderChanged);
    if (_opensBlank) {
      // 接回的那一次搜尋：輸入框是它的關鍵字；開 App 時還在讀回的，讀好才
      // 接回，輸入框還空著就填上。
      _controller.text = _provider.lastSearchKey;
      _provider.onResumedLate = (key) {
        if (mounted && _controller.text.isEmpty) _controller.text = key;
      };
      return;
    }
    _controller.text = widget.initialQuery ?? '';
    unawaited(_searchWhenReady());
  }

  /// 帶著關鍵字或書源進來時，進場動畫播完、搜尋範圍讀好才開始搜尋：搜尋
  /// 要解析書源，不和換頁疊在一起（ADR 0018）。
  Future<void> _searchWhenReady() async {
    final provider = context.read<SearchProvider>();
    await provider.ready;
    if (!mounted) return;
    if (widget.initialSource != null) {
      unawaited(
        provider.searchInSource(widget.initialSource!, _controller.text),
      );
    } else if (_controller.text.isNotEmpty) {
      unawaited(provider.search(_controller.text));
    }
  }

  /// 頁面被不透明的整頁蓋住後，Overlay 會關掉這一頁的 TickerMode；跳出
  /// 選單、對話框與底部面板時不會。用它決定搜尋要不要暫停。
  ValueListenable<TickerModeData>? _tickerMode;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 點通知時這一頁已經在最上面就不再推一頁（ADR 0058）。
    context.read<SearchProvider>().route = pageRouteOf(context);
    final tickerMode = TickerMode.getValuesNotifier(context);
    if (tickerMode == _tickerMode) return;
    _tickerMode?.removeListener(_onTickerModeChanged);
    _tickerMode = tickerMode..addListener(_onTickerModeChanged);
    _onTickerModeChanged();
  }

  void _onTickerModeChanged() {
    final provider = context.read<SearchProvider>();
    if (_tickerMode!.value.enabled) {
      provider.resumeSearch();
      unawaited(
        TransitionSettled.uncovered(context).then((_) {
          if (mounted && _tickerMode!.value.enabled) {
            provider.showCollectedResults();
          }
        }),
      );
    } else {
      provider.pauseSearch();
    }
  }

  @override
  void dispose() {
    _provider.removeListener(_onProviderChanged);
    _tickerMode?.removeListener(_onTickerModeChanged);
    _controller.dispose();
    _expansion.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  /// 沒有字（或只有空白）不搜：「搜尋」鈕這時是灰的，鍵盤的搜尋鍵也不送出。
  void _onSearch(String value) {
    if (value.trim().isNotEmpty) {
      FocusScope.of(context, createDependency: false).unfocus();
      context.read<SearchProvider>().search(value);
    }
  }

  void _onBack() => Navigator.maybePop(context);

  void _onAiFind() {
    _inputFocus.unfocus();
    // 回來時這次找書可能已經存成「過去的找書」的一筆。
    unawaited(
      openAiFind(
        context,
        scope: _provider.searchScope,
      ).then((_) => _provider.loadPastFinds()),
    );
  }

  /// 頁首整塊快取起來：結果批次換上時頁面會重建，但頁首只跟著
  /// [_TopBarState] 變（[SearchAppBar] 收到的是同一個 widget 實例）；字級
  /// 改了、膠囊變高時才換一份。
  _SearchAppBarSlot? _cachedAppBarSlot;

  _SearchAppBarSlot _appBarSlotOf(BuildContext context) {
    final capsuleHeight = GlassCapsule.heightOf(context);
    final cached = _cachedAppBarSlot;
    if (cached != null && cached.capsuleHeight == capsuleHeight) return cached;
    return _cachedAppBarSlot = _SearchAppBarSlot(
      controller: _controller,
      focusNode: _inputFocus,
      onSearch: _onSearch,
      onScopePressed: _openScopeSheet,
      onBack: _onBack,
      onAiFind: _onAiFind,
      capsuleHeight: capsuleHeight,
    );
  }

  void _openScopeSheet() {
    final provider = context.read<SearchProvider>();
    SearchScopeSheet.show(
      context,
      currentScope: provider.searchScope,
      groups: provider.sourceGroups,
      onScopeChanged: (newScope) {
        unawaited(provider.updateSearchScope(newScope));
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = _provider;
    final hidden = context.select<SearchProvider, List<SearchBook>>(
      (p) => p.hidden,
    );
    final showResults =
        _shownResults.isNotEmpty || provider.isUnfinished || hidden.isNotEmpty;
    return Scaffold(
      extendBodyBehindAppBar: true,
      backgroundColor: AppChrome.of(context).groupedBackground,
      appBar: _appBarSlotOf(context),
      // 內距要從 Scaffold 內取得：延伸到頁首下方時 top 才包含頁首高度。
      body: Builder(
        builder: (bodyContext) {
          final padding = MediaQuery.paddingOf(bodyContext);
          _bodyPadding = padding;
          return Stack(
            children: [
              Positioned.fill(
                child: showResults
                    ? _buildResults(provider)
                    : _buildEmptyOrHistory(provider),
              ),
              // 蓋在結果上面而不是換掉它，打完字取消時結果和捲動位置還在。
              Positioned.fill(child: _buildSuggestions(provider)),
              Positioned(
                // 進度條在頁首淡出的下緣、第一個內容的正上方：再往上就被
                // 頁首遮罩蓋住（ADR 0075）。
                top: padding.top - 2,
                left: 0,
                right: 0,
                // 搜尋結束時停在最後的進度淡出，不在一幀內消失。
                child: ListenableBuilder(
                  listenable: provider.progressUpdates,
                  builder: (context, _) => _FadeSwap(
                    child: provider.stage.unfinished
                        ? KeyedSubtree(
                            key: const ValueKey('progress'),
                            child: LinearProgressIndicator(
                              value: provider.progress,
                              minHeight: 2,
                              backgroundColor: Colors.transparent,
                            ),
                          )
                        : const SizedBox(width: double.infinity, height: 2),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 輸入框有焦點、正在打一個還沒搜過的詞時，列出符合的搜尋紀錄與書架書名。
  /// 沒有焦點或還沒打字時不訂閱搜尋狀態，搜尋中每一批結果不經過這裡。
  Widget _buildSuggestions(SearchProvider provider) => ListenableBuilder(
    listenable: Listenable.merge([_controller, _inputFocus]),
    builder: (context, _) {
      if (!_inputFocus.hasFocus || _controller.text.trim().isEmpty) {
        return const SizedBox.shrink();
      }
      return ListenableBuilder(
        listenable: provider,
        builder: (context, _) {
          final input = _controller.text.trim();
          final suggestions = input != provider.lastSearchKey
              ? provider.suggestionsFor(input)
              : const <SearchSuggestion>[];
          if (suggestions.isEmpty) return const SizedBox.shrink();
          return ColoredBox(
            color: AppChrome.of(context).groupedBackground,
            child: SearchSuggestionView(
              suggestions: suggestions,
              onSelected: (word) {
                _controller.text = word;
                _onSearch(word);
              },
            ),
          );
        },
      );
    },
  );

  /// 清單頂端的狀態列；跟著結果或歷史一起捲動。
  List<Widget> _buildPanels(SearchProvider provider) {
    return [
      if (provider.backgroundSaveFailed)
        _buildFailurePanel(
          context,
          provider.stage.unfinished ? '搜尋進度未儲存' : '搜尋結果未儲存',
          [
            (
              label: '重試儲存',
              onPressed: provider.canRetryBackgroundSave
                  ? provider.retryBackgroundSave
                  : null,
            ),
          ],
        ),
      if (provider.stage.unfinished || provider.hasUnfilteredResults)
        _buildStatusSlot(context, provider)
      else if (provider.failedSources > 0)
        _buildFailurePanel(context, '${provider.failedSources} 個書源搜尋失敗', [
          (label: '查看', onPressed: () => _showFailureSheet(context)),
          if (provider.sourceFailures.isNotEmpty)
            (label: '重試', onPressed: provider.retryFailedSources),
        ]),
    ];
  }

  Widget _buildEmptyOrHistory(SearchProvider provider) {
    final state = _buildEmptyState(provider);
    if (state == null) {
      return SearchHistoryView(
        provider: provider,
        controller: _controller,
        onSearch: _onSearch,
        leading: _buildPanels(provider),
      );
    }
    final padding = _bodyPadding;
    return Padding(
      padding:
          EdgeInsets.only(top: padding.top, bottom: padding.bottom) +
          ReadableWidth.insetOf(context),
      child: Column(
        children: [
          ..._buildPanels(provider),
          Expanded(child: state),
        ],
      ),
    );
  }

  Widget? _buildEmptyState(SearchProvider provider) {
    if (provider.hasUnfilteredResults &&
        provider.results.isEmpty &&
        provider.hasActiveResultFilters) {
      return AppStateView(
        icon: Icons.filter_alt_off,
        title: '沒有符合篩選的結果',
        actions: [
          AppStateAction(
            label: '清除篩選',
            icon: Icons.clear_rounded,
            onPressed: provider.clearResultFilters,
          ),
        ],
      );
    }

    final searchAll = AppStateAction(
      label: '切換至全部書源',
      icon: Icons.public_rounded,
      onPressed: () =>
          provider.updateSearchScope(provider.searchScope..updateAll()),
    );
    if (provider.lastSearchKey.isNotEmpty && provider.totalSources == 0) {
      final scoped = !provider.searchScope.isAll;
      // 照類別搜時（頁首有類別膠囊）寫出是哪一類的書源。
      final sources = provider.kinds.length > 1
          ? provider.kind.sourceLabel
          : '書源';
      return AppStateView(
        icon: Icons.source_outlined,
        title: scoped ? '目前範圍沒有可搜尋的$sources' : '尚未加入可搜尋的書源',
        actions: [
          if (scoped) searchAll,
          AppStateAction(
            label: '管理書源',
            icon: Icons.source_outlined,
            onPressed: _openSourceManager,
          ),
        ],
      );
    }

    if (provider.lastSearchKey.isNotEmpty && provider.results.isEmpty) {
      // 這次搜的書源全部失敗：沒有結果是因為沒搜成，不是搜不到，只留上方的
      // 失敗提示條（查看、重試），不叫讀者去放寬條件。
      final searched = provider.searchedSourceCount;
      if (searched > 0 && provider.failedSources >= searched) {
        return const SizedBox.shrink();
      }
      final actions = [
        if (provider.precisionSearch)
          AppStateAction(
            label: '關閉精準搜尋並重試',
            icon: Icons.tune_rounded,
            onPressed: provider.togglePrecisionSearch,
          ),
        if (!provider.searchScope.isAll) searchAll,
      ];
      return AppStateView(
        icon: Icons.search_off,
        title: '找不到相關書籍',
        // 有按鈕就是按鈕說下一步；沒有按鈕時才寫（ADR 0009）。
        description: actions.isEmpty ? '放寬搜尋條件或搜尋範圍後再試一次。' : null,
        actions: actions,
      );
    }
    return null;
  }

  void _openSourceManager() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const SourceManagerPage()),
    );
  }

  /// 清單頂端的失敗提示條：卡片底色與圓角，左邊危險色圖示、
  /// 正文色的一行說明，右邊 15 號強調色的文字動作，兩顆之間一條 1 × 18 的
  /// 短豎線（同底部提示）。上下留白同進度那一格，從留白點到也算點在條上。
  Widget _buildFailurePanel(
    BuildContext context,
    String message,
    List<({String label, VoidCallback? onPressed})> actions,
  ) {
    final chrome = AppChrome.of(context);
    final separator = Color.alphaBlend(
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.32),
      chrome.groupedSurface,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppGrouped.margin,
        AppSpacing.sm,
        AppGrouped.margin,
        AppSpacing.xs,
      ),
      child: HitSlop(
        inflate: const EdgeInsets.only(
          top: AppSpacing.sm,
          bottom: AppSpacing.xs,
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: chrome.groupedSurface,
            borderRadius: AppGrouped.cardRadius,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: AppGlass.buttonSize),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(
                start: AppGrouped.rowPadding,
                end: AppSpacing.sm,
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: context.danger,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.md,
                      ),
                      // 只排一行；放不下時那一行可以拖。
                      child: DragOverflowText(
                        child: UiText(
                          message,
                          style: AppTextStyles.bodyBase,
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ),
                  for (final (i, action) in actions.indexed) ...[
                    if (i > 0)
                      ColoredBox(
                        color: separator,
                        child: const SizedBox(width: 1, height: 18),
                      ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: AppGlass.buttonSize,
                      ),
                      child: PlainTextAction(
                        label: action.label,
                        emphasized: true,
                        onPressed: action.onPressed,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 搜尋中的進度與結束後的結果工具列輪流佔同一格、高度相同，搜尋結束時
  /// 下面的結果不會被推動。
  Widget _buildStatusSlot(BuildContext context, SearchProvider p) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppGrouped.margin,
      AppSpacing.sm,
      AppGrouped.margin,
      AppSpacing.xs,
    ),
    // 進度與結果共用上下的留白。從留白起手橫滑也交給膠囊的捲動列。
    child: HitSlop(
      inflate: const EdgeInsets.only(top: AppSpacing.sm, bottom: AppSpacing.xs),
      child: _FadeSwap(
        alignment: AlignmentDirectional.centerStart,
        child: p.stage.unfinished
            ? KeyedSubtree(
                key: const ValueKey('progress'),
                child: _buildSearchProgress(p),
              )
            : KeyedSubtree(
                key: const ValueKey('toolbar'),
                child: _buildResultToolbar(context, p),
              ),
      ),
    ),
  );

  /// 進度那一列：剩不到三個書源時列出還在等哪幾個（[searchProgressText]）。
  /// 不想等了按頁首的「結束」，已找到的結果留著。右邊是「放到背景」，放到
  /// 背景後是「暫停」，暫停中是「繼續」（ADR 0070）。
  Widget _buildSearchProgress(SearchProvider p) => ListenableBuilder(
    listenable: p.progressUpdates,
    builder: (context, _) => _buildSearchProgressContent(p),
  );

  Widget _buildSearchProgressContent(SearchProvider p) {
    final stage = p.stage;
    final text = switch (stage) {
      SearchStage.pausing => backgroundWorkPausing,
      SearchStage.ending => backgroundWorkEnding,
      SearchStage.paused => '已暫停 ${p.completedSources}/${p.totalSources}',
      _ => searchProgressText(
        completed: p.completedSources,
        total: p.totalSources,
        waiting: p.waitingSources,
      ),
    };
    final action = switch (stage) {
      SearchStage.searching => PlainTextAction(
        label: '放到背景',
        small: true,
        onPressed: p.canMoveToBackground ? p.moveToBackground : null,
      ),
      SearchStage.paused => PlainTextAction(
        label: '繼續',
        small: true,
        onPressed: p.canResumeBackground
            ? () => unawaited(p.resumeBackground())
            : null,
      ),
      SearchStage.inBackground => PlainTextAction(
        label: '暫停',
        small: true,
        onPressed: p.pauseBackground,
      ),
      SearchStage.idle || SearchStage.pausing || SearchStage.ending => null,
    };
    return Padding(
      padding: const EdgeInsets.only(left: AppGrouped.rowPadding),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: GlassCapsule.heightOf(context)),
        child: Row(
          children: [
            Expanded(
              child: DragOverflowText(
                child: UiText(
                  text,
                  style: AppTextStyles.labelXs.copyWith(
                    height: 1.3,
                    color: AppChrome.of(context).sectionText,
                  ),
                  maxLines: 1,
                ),
              ),
            ),
            if (action != null) ...[
              const SizedBox(width: AppSpacing.md),
              HitSlop.toMinSize(
                const Size.square(AppGlass.buttonSize),
                child: action,
              ),
              const SizedBox(width: AppGrouped.rowPadding),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildResultToolbar(BuildContext context, SearchProvider p) {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            UiText(
              '${p.resultCount}/${p.unfilteredResultCount}',
              style: AppTextStyles.uiSm.copyWith(
                color: AppChrome.of(context).sectionText,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Builder(
              builder: (anchorContext) => GlassCapsule(
                label: '排序：${p.sortMode.displayName}',
                icon: Icons.sort_rounded,
                trailingIcon: Icons.expand_more_rounded,
                blur: false,
                onTap: () async {
                  final mode = await showGlassMenu<SearchResultSortMode>(
                    context: anchorContext,
                    anchor: globalRectOf(anchorContext),
                    entries: [
                      for (final mode in SearchResultSortMode.values)
                        GlassMenuItem(
                          value: mode,
                          label: mode.displayName,
                          checked: p.sortMode == mode,
                        ),
                    ],
                  );
                  if (mode != null) p.updateSortMode(mode);
                },
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            GlassCapsule(
              label: p.hasActiveResultFilters ? '篩選中' : '篩選',
              icon: p.hasActiveResultFilters
                  ? Icons.filter_alt
                  : Icons.filter_alt_outlined,
              selected: p.hasActiveResultFilters,
              blur: false,
              onTap: () => _showResultFilterSheet(context),
            ),
            // 一直在，沒有篩選時灰掉（ADR 0059）。
            const SizedBox(width: AppSpacing.sm),
            GlassCapsule(
              label: '清除',
              icon: Icons.close_rounded,
              tooltip: '清除篩選',
              blur: false,
              onTap: p.hasActiveResultFilters ? p.clearResultFilters : null,
            ),
            // 一直在，沒有失敗的書源時灰掉（ADR 0059）。
            const SizedBox(width: AppSpacing.sm),
            GlassCapsule(
              label: p.failedSources > 0
                  ? '${p.failedSources} 個書源失敗'
                  : '沒有書源失敗',
              icon: Icons.warning_amber_rounded,
              foregroundColor: p.failedSources > 0
                  ? Theme.of(context).colorScheme.error
                  : null,
              blur: false,
              onTap: p.failedSources > 0
                  ? () => _showFailureSheet(context)
                  : null,
            ),
          ],
        ),
      ),
    );
  }

  void _showFailureSheet(BuildContext context) {
    final searchProvider = context.read<SearchProvider>();
    AppBottomSheet.showCustom<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => ListenableBuilder(
        listenable: Listenable.merge([
          searchProvider,
          searchProvider.progressUpdates,
        ]),
        builder: (context, _) {
          final provider = searchProvider;
          final failures = provider.sourceFailures;
          return SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SheetHeader(
                    title: '失敗書源',
                    // 沒有可重試的、或還在搜尋時留在原位灰著（ADR 0059）。
                    trailing: PlainTextAction(
                      label: '重試',
                      onPressed: failures.isEmpty || provider.isSearching
                          ? null
                          : provider.retryFailedSources,
                    ),
                  ),
                  if (failures.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.xxl,
                      ),
                      child: UiText(
                        '沒有可查看的失敗明細',
                        textAlign: TextAlign.center,
                        style: AppTextStyles.bodyBase.copyWith(
                          color: AppChrome.of(context).sectionText,
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        padding: const EdgeInsets.only(
                          top: AppSpacing.sm,
                          bottom: AppSpacing.xl,
                        ),
                        itemCount: failures.length,
                        itemBuilder: (context, index) {
                          final failure = failures[index];
                          return GroupedSliceItem(
                            index: index,
                            count: failures.length,
                            child: GroupedRow(
                              translateTitle: false,
                              title: failure.source.bookSourceName,
                              subtitle: failure.message,
                              onTap: () => _showTextDialog(
                                context,
                                title: failure.source.bookSourceName,
                                text: failure.message,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  void _showResultFilterSheet(BuildContext context) {
    final provider = context.read<SearchProvider>();

    AppBottomSheet.showCustom<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      // 輸入框控制器由面板擁有，退場動畫結束後才釋放。
      builder: (_) => TextControllersScope(
        initialTexts: [provider.authorFilter, provider.blockedWords],
        // 面板在另一條路由上，拿不到頁面的 provider；用會跟著通知重建的
        // ChangeNotifierProvider.value 接過來，不是 Provider.value。
        builder: (_, fields) => ChangeNotifierProvider.value(
          value: provider,
          child: Consumer<SearchProvider>(
            builder: (context, p, _) {
              final [authorController, blockedController] = fields;
              final sources = p.availableSourceFilters;
              final primary = Theme.of(context).colorScheme.primary;
              return SafeArea(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.85,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SheetHeader(
                        title: '篩選搜尋結果',
                        trailing: PlainTextAction(
                          label: '清除',
                          onPressed: () {
                            authorController.clear();
                            p.clearResultFilters();
                          },
                        ),
                      ),
                      Flexible(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.only(bottom: AppSpacing.xl),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // 「只看有封面」「分類包含」拿掉了：封面
                              // 是書源給不給的事，分類字樣各書源寫法不
                              // 一（ADR 0030）。
                              GroupedSection(
                                topGap: AppSpacing.sm,
                                children: [
                                  GroupedSwitchRow(
                                    title: '只看已加入書架',
                                    value: p.onlyInBookshelf,
                                    onChanged: p.setOnlyInBookshelf,
                                  ),
                                  GroupedTextFieldRow(
                                    label: '作者包含',
                                    controller: authorController,
                                    hintText: '不限',
                                    onChanged: p.setAuthorFilter,
                                  ),
                                ],
                              ),
                              // 屏蔽詞記在手機上、每次搜尋都套用，「清除」
                              // 不清它：清的是這次搜尋的篩選。
                              GroupedSection(
                                children: [
                                  GroupedTextFieldRow(
                                    label: '屏蔽詞',
                                    controller: blockedController,
                                    hintText: '不屏蔽',
                                    onChanged: p.setBlockedWords,
                                  ),
                                ],
                              ),
                              if (sources.isEmpty)
                                const GroupedSection(
                                  children: [GroupedRow(title: '目前沒有可篩選的書源')],
                                )
                              else
                                GroupedSection(
                                  children: [
                                    for (final source in sources)
                                      Semantics(
                                        checked: p.sourceFilters.contains(
                                          source,
                                        ),
                                        child: GroupedRow(
                                          translateTitle: false,
                                          title: source,
                                          showChevron: false,
                                          onTap: () =>
                                              p.toggleSourceFilter(source),
                                          trailing: SizedBox(
                                            width: 22,
                                            child:
                                                p.sourceFilters.contains(source)
                                                ? Icon(
                                                    Icons.check_rounded,
                                                    size: 22,
                                                    color: primary,
                                                  )
                                                : null,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  void _showTextDialog(
    BuildContext context, {
    required String title,
    required String text,
  }) {
    showAppAlert<void>(
      context: context,
      title: title,
      translateTitle: false,
      content: SelectableText(text),
      actions: const [AppAlertAction(label: '關閉', value: null)],
    );
  }

  void _showBookMenu(SearchBook book, Rect rect) {
    unawaited(
      showHideBookMenu(
        context,
        sourceRect: rect,
        book: _provider.originalOf(book),
        undo: _hideUndo,
        preview: SearchResultItem(
          result: _aggregated(book),
          covers: _provider.covers,
          isInBookshelf: _provider.isInBookshelf(book),
        ),
      ),
    );
  }

  AggregatedSearchBook _aggregated(SearchBook book) => AggregatedSearchBook(
    book: book,
    sources: book.sourceLabels.isNotEmpty
        ? book.sourceLabels
        : [book.originName ?? '未知來源'],
  );

  Widget _buildResults(SearchProvider p) {
    final results = _shownResults;
    final hidden = HiddenBookRows(context, p.hidden, _expansion);
    // 面板自己訂閱狀態、馬上換（結束搜尋時工具列要立刻出現），不必等結果
    // 批次；清單本身只在結果換上時重建。
    final panels = <Widget>[
      _ResultPanels(buildPanels: _buildPanels, select: _panelStateHeld),
    ];
    final padding = _bodyPadding;
    // 重排時同一本書的列（連同它的狀態與畫面上的位置）跟著書走，才能從
    // 原本的位置滑到新位置。
    final indexByKey = <String, int>{
      for (var i = 0; i < results.length; i++) _resultKey(results[i]): i,
    };
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0) return false;
        final metrics = notification.metrics;
        // 使用者一開始捲，結果順序就固定，之後找到的書接在尾端。
        if (notification is ScrollUpdateNotification &&
            notification.dragDetails != null &&
            metrics.pixels > 0) {
          p.holdResultOrder();
        }
        if ((notification is ScrollStartNotification &&
                notification.dragDetails != null) ||
            metrics.extentAfter > 0) {
          _loadMoreArmed = true;
        }
        // 捲到底接著搜下一頁（同 Legado `SearchActivity.scrollToBottom`）。
        // 隱藏之後整頁不足一屏也能往上拖一次接著搜，不能因為沒有
        // 可捲動的書卡就卡在第一頁。
        final shortList = hidden.length > 0 && metrics.maxScrollExtent == 0;
        final draggedUp = notification is OverscrollNotification
            ? notification.overscroll > 0
            : notification is ScrollUpdateNotification &&
                  (notification.scrollDelta ?? 0) > 0;
        if (_loadMoreArmed &&
            (shortList
                ? draggedUp
                : notification is ScrollUpdateNotification &&
                      metrics.maxScrollExtent > 0) &&
            metrics.extentAfter <= 0 &&
            p.hasMorePages &&
            !p.isSearching) {
          _loadMoreArmed = false;
          unawaited(p.loadMorePages());
        }
        return false;
      },
      child: ListView.builder(
        physics: hidden.length > 0
            ? const AlwaysScrollableScrollPhysics()
            : null,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding:
            EdgeInsets.only(
              top: padding.top,
              bottom: padding.bottom + AppSpacing.xl,
            ) +
            ReadableWidth.insetOf(context),
        itemCount: panels.length + results.length + hidden.length,
        findChildIndexCallback: (key) {
          final index = key is ValueKey<String> ? indexByKey[key.value] : null;
          return index == null ? null : panels.length + index;
        },
        itemBuilder: (ctx, i) {
          if (i < panels.length) return panels[i];
          final index = i - panels.length;
          if (index >= results.length) {
            return hidden.build(ctx, index - results.length);
          }
          final book = results[index];
          final key = _resultKey(book);
          // 相關度排序時，每換一段就在那一段第一本書上方標出段名；順序固定
          // 後接到尾端的書若是前面的段，尾端會再出現一次同名的段。
          final tier = p.relevanceTierOf(book);
          final startsTier =
              tier != null &&
              (index == 0 || tier != p.relevanceTierOf(results[index - 1]));
          return _ResultEntrance(
            // 以書名＋作者當 key，「展開來源」等列內狀態才會跟著那本書，不會
            // 留在原本的位置。
            key: ValueKey(key),
            motion: _motion,
            animate: _arrivingResultKeys.contains(key) || _fadeUnseenRows,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (startsTier)
                  _RelevanceTierHeader(tier: tier, first: index == 0)
                else if (index > 0)
                  const InsetSeparator(indent: ExploreBookItem.textIndent),
                // 只有書卡滑動；段名與分隔線屬於清單的位置，照新版面。
                _ResultMove(
                  key: const ValueKey('book'),
                  moves: _moves,
                  motion: _motion,
                  child: SearchResultItem(
                    result: _aggregated(book),
                    covers: p.covers,
                    onOpen: (cover) => p.rememberOpenedCard(book, shown: cover),
                    onLongPress: (rect) => _showBookMenu(book, rect),
                    isInBookshelf: p.isInBookshelf(book),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 結果頁首只跟著 [_TopBarState] 重建；搜尋進度與結果批次的通知不會更新它。
class _SearchAppBarSlot extends StatelessWidget implements PreferredSizeWidget {
  const _SearchAppBarSlot({
    required this.controller,
    required this.focusNode,
    required this.onSearch,
    required this.onScopePressed,
    required this.onBack,
    required this.onAiFind,
    required this.capsuleHeight,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onSearch;
  final VoidCallback onScopePressed;
  final VoidCallback onBack;
  final VoidCallback onAiFind;

  /// 膠囊那一列多高（[GlassCapsule.heightOf]）；要先知道才排得出頁首的高度。
  final double capsuleHeight;

  @override
  Size get preferredSize =>
      GlassNavHeader(bottomHeight: capsuleHeight).preferredSize;

  @override
  Widget build(BuildContext context) {
    final provider = context.read<SearchProvider>();
    return Selector<SearchProvider, _TopBarState>(
      selector: (_, provider) => _SearchViewState._topBarStateOf(provider),
      shouldRebuild: (before, after) =>
          !_SearchViewState._sameTopBar(before, after),
      builder: (context, _, _) => SearchAppBar(
        controller: controller,
        focusNode: focusNode,
        provider: provider,
        onSearch: onSearch,
        onScopePressed: onScopePressed,
        onBack: onBack,
        onAiFind: onAiFind,
        capsuleHeight: capsuleHeight,
      ),
    );
  }
}

/// 結果清單最上面那組面板（進度或工具列、失敗書源）自己訂閱
/// provider；換成工具列時不必重建下面的結果列。
class _ResultPanels extends StatelessWidget {
  const _ResultPanels({required this.buildPanels, required this.select});

  final List<Widget> Function(SearchProvider provider) buildPanels;

  /// 面板要聽的狀態；結果還在排隊時停在畫面上那一批的狀態。
  final _PanelState Function(SearchProvider provider) select;

  @override
  Widget build(BuildContext context) {
    final provider = context.read<SearchProvider>();
    return Selector<SearchProvider, _PanelState>(
      selector: (_, provider) => select(provider),
      shouldRebuild: (before, after) => before != after,
      builder: (context, _, _) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: buildPanels(provider),
      ),
    );
  }
}

/// 畫面上正在播的結果淡入與位移；新一批結果等它們都停下才放。
class _ResultMotion {
  _ResultMotion(this._onSettled);

  final VoidCallback _onSettled;
  final Map<AnimationController, AnimationStatusListener> _playing = {};

  bool get busy => _playing.isNotEmpty;

  void begin(AnimationController controller) {
    if (_playing.containsKey(controller) || !controller.isAnimating) return;
    void listener(AnimationStatus status) {
      if (status.isAnimating) return;
      end(controller);
    }

    _playing[controller] = listener;
    controller.addStatusListener(listener);
  }

  void end(AnimationController controller) {
    final listener = _playing.remove(controller);
    if (listener == null) return;
    controller.removeStatusListener(listener);
    if (_playing.isEmpty) _onSettled();
  }
}

/// 同一格裡兩種內容交叉淡換（[AppMotion.fade]）；系統關閉動畫時直接換。
/// 兩者疊在一起、靠 [alignment] 對齊，淡換期間版面取較大的那個。
class _FadeSwap extends StatelessWidget {
  const _FadeSwap({
    this.alignment = AlignmentDirectional.center,
    required this.child,
  });

  final AlignmentGeometry alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : AppMotion.fade,
      switchInCurve: AppMotion.fadeCurve,
      switchOutCurve: AppMotion.fadeCurve,
      layoutBuilder: (current, previous) =>
          Stack(alignment: alignment, children: [...previous, ?current]),
      child: child,
    );
  }
}

/// 搜尋結果重新排序、上面多出或少掉一列時，這一本的書卡從原本的位置滑到新位置，
/// 不在一幀內跳過去。時長與曲線同新結果的淡入（[AppMotion.fade]），插進一本
/// 書時下面的列讓位和它淡入同時完成。
///
/// 結果有變、清單重建之前，頁面先叫 [_ResultMoves.rememberPositions] 記下
/// 每一列在清單裡的位置（這時版面還是上一幀的；清單重建時搬動過的列會
/// 失去位置紀錄，所以不能等列自己重建才量），畫出來時每一列再量一次；位置
/// 不同就從舊位置開始，平移回原位。量的是在整條清單裡的位置，和目前捲到
/// 哪裡無關。只是畫的位置平移，不改版面。
class _ResultMove extends StatefulWidget {
  const _ResultMove({
    super.key,
    required this.moves,
    required this.motion,
    required this.child,
  });

  final _ResultMoves moves;
  final _ResultMotion motion;
  final Widget child;

  @override
  State<_ResultMove> createState() => _ResultMoveState();
}

class _ResultMoveState extends State<_ResultMove>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
    value: 1,
  );
  late final Animation<double> _progress = CurvedAnimation(
    parent: _controller,
    curve: AppMotion.fadeCurve,
  );

  void _restart() {
    if (!mounted) return;
    _controller.forward(from: 0);
    widget.motion.begin(_controller);
  }

  @override
  void dispose() {
    widget.motion.end(_controller);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _ResultMoveBox(
    moves: widget.moves,
    progress: _progress,
    enabled: !MediaQuery.disableAnimationsOf(context),
    onMoved: _restart,
    child: widget.child,
  );
}

/// 畫面上所有搜尋結果列的登記處。
class _ResultMoves {
  final Set<_RenderResultMove> _rows = {};

  /// 結果有變、清單重建之前呼叫。
  void rememberPositions() {
    for (final row in _rows) {
      row.rememberPosition();
    }
  }
}

class _ResultMoveBox extends SingleChildRenderObjectWidget {
  const _ResultMoveBox({
    required this.moves,
    required this.progress,
    required this.enabled,
    required this.onMoved,
    required super.child,
  });

  final _ResultMoves moves;
  final Animation<double> progress;
  final bool enabled;
  final VoidCallback onMoved;

  @override
  _RenderResultMove createRenderObject(BuildContext context) =>
      _RenderResultMove(
        moves: moves,
        progress: progress,
        enabled: enabled,
        onMoved: onMoved,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderResultMove renderObject,
  ) {
    renderObject
      ..enabled = enabled
      ..onMoved = onMoved;
  }
}

class _RenderResultMove extends RenderProxyBox {
  _RenderResultMove({
    required this.moves,
    required this.progress,
    required this.enabled,
    required this.onMoved,
  });

  final _ResultMoves moves;

  /// 平移的進度；同一列一直是同一個（State 擁有）。
  final Animation<double> progress;

  bool enabled;
  VoidCallback onMoved;

  /// 平移從這個距離開始，隨進度收到 0。
  double _from = 0;

  /// 剛換了起點、動畫下一幀才從頭播：這一幀照起點畫。
  bool _restartPending = false;

  /// 清單重建前記下的位置（上一幀的版面）；畫出來時拿來比。
  double? _before;

  double get _shift => _restartPending ? _from : _from * (1 - progress.value);

  /// 這一列頂端在清單裡的位置：清單項目的排版位置加上這一列在項目裡的
  /// 位置。項目剛被搬動、還沒重新排版時量不到，回傳 null。
  double? _listOffset() {
    if (!attached || !hasSize) return null;
    RenderObject item = this;
    while (item.parent is! RenderSliver) {
      final parent = item.parent;
      if (parent == null) return null;
      item = parent;
    }
    if (item is! RenderBox) return null;
    final itemOffset = (item.parent! as RenderSliver).childScrollOffset(item);
    if (itemOffset == null) return null;
    return itemOffset + localToGlobal(Offset.zero, ancestor: item).dy;
  }

  void rememberPosition() {
    if (!attached || !enabled) return;
    _before = _listOffset();
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    progress.addListener(markNeedsPaint);
    moves._rows.add(this);
  }

  @override
  void detach() {
    moves._rows.remove(this);
    progress.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final before = _before;
    _before = null;
    if (before != null) {
      final now = _listOffset();
      if (now != null && (before - now).abs() > 0.5) {
        // 動畫途中又移動：從目前畫的位置接著滑，不跳回去。
        _from = _shift + before - now;
        _restartPending = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _restartPending = false;
          onMoved();
        });
      }
    }
    super.paint(context, offset.translate(0, _paintShift));
  }

  double get _paintShift => enabled ? _shift : 0.0;

  // 點擊與讀屏的位置跟著畫的位置走，滑動途中點到的就是看到的那一列。
  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(0, _paintShift, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return result.addWithPaintOffset(
      offset: Offset(0, _paintShift),
      position: position,
      hitTest: (result, position) =>
          super.hitTestChildren(result, position: position),
    );
  }
}

/// 相關度分段的段名，接在該段第一本書上方。
class _RelevanceTierHeader extends StatelessWidget {
  const _RelevanceTierHeader({required this.tier, required this.first});

  final int tier;
  final bool first;

  static const _labels = ['完全相符', '部分相符', '其他結果'];

  @override
  // 相關度分段是資料，用粗字（ADR 0076）；和上一段隔一段組間距，下面
  // 加上書卡自己的上內距也差不多是一段。
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      AppGrouped.margin + AppGrouped.rowPadding,
      first ? 0 : AppGrouped.sectionGap,
      AppGrouped.margin,
      AppSpacing.xs,
    ),
    child: Semantics(
      header: true,
      child: UiText(
        _labels[tier],
        style: AppTextStyles.bodyBase.copyWith(
          fontWeight: FontWeight.w600,
          height: 1.3,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    ),
  );
}

/// 串流進來的搜尋結果第一次出現時短暫淡入；結果是內容，只淡不移（ADR 0022）。
///
/// 要不要播在建立時就決定：同一列之後重建、或捲出畫面回收後再出現，都不再
/// 播。播完後透明度為 1，不再多出圖層。
class _ResultEntrance extends StatefulWidget {
  const _ResultEntrance({
    super.key,
    required this.motion,
    required this.animate,
    required this.child,
  });

  final _ResultMotion motion;
  final bool animate;
  final Widget child;

  @override
  State<_ResultEntrance> createState() => _ResultEntranceState();
}

class _ResultEntranceState extends State<_ResultEntrance>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  late final Animation<double> _opacity;

  @override
  void initState() {
    super.initState();
    if (!widget.animate) return;
    final controller = AnimationController(
      vsync: this,
      duration: AppMotion.fade,
    );
    _controller = controller;
    _opacity = CurvedAnimation(parent: controller, curve: AppMotion.fadeCurve);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = _controller;
    if (controller == null ||
        controller.isAnimating ||
        controller.isCompleted) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.value = 1;
    } else {
      controller.forward();
      widget.motion.begin(controller);
    }
  }

  @override
  void dispose() {
    final controller = _controller;
    if (controller != null) {
      widget.motion.end(controller);
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_controller == null) return widget.child;
    return FadeTransition(opacity: _opacity, child: widget.child);
  }
}
