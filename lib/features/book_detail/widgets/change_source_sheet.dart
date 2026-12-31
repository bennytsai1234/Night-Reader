import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/widgets/borrow_chapter_toc.dart';
import 'package:night_reader/features/source_login/source_browser_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_change_source_filter_bar.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_change_source_item.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/widgets/lists/hidden_first_frame.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';

/// 換源面板選源後的處理結果（成功/失敗 + 提示訊息）。
typedef ChangeSourceOutcome = ({bool success, String message});

/// 換源面板選源回呼。
///
/// 詳情頁情境不傳，沿用 [BookDetailProvider.changeSource]；閱讀器情境傳入走
/// [SourceSwitchService] 的回呼。回呼負責執行換源並回傳結果，由面板顯示
/// SnackBar、成功時 pop。[toc] 是清單已經抓好的它的詳情與目錄，交給
/// [SourceSwitchService.prepareSwitch] 就不用再抓一次。
typedef OnSelectSource = Future<ChangeSourceOutcome> Function(
  SearchBook selected,
  SourceToc? toc,
);

/// 換到 [selected]：準備好、寫進資料庫，回傳換好的結果。網站無法讀取
/// 或本機儲存失敗時，面板顯示原因，保留清單供讀者重試。
typedef SwitchToSource = Future<PreparedSourceSwitch> Function(
  SearchBook selected,
  SourceToc? toc,
);

/// 單章借源（ADR 0080）：用 [source] 書源抓好的 [toc] 的第 [index] 章蓋進
/// 主書源那一章；[cancelToken] 是關掉面板、改選別章時取消還沒寫進去的
/// 那次。網站搜不到、抓不到時丟 [isSourceSwitchUnavailable] 認得的錯，面板
/// 寫出原因、留著讓人選別的。
typedef BorrowFromSource = Future<void> Function(
  BookSource source,
  SourceToc toc,
  int index,
  CancelToken cancelToken,
);

/// 單章借源要借的主書源那一章 [chapter]，與借的做法 [borrowFrom]。
class ChapterBorrow {
  const ChapterBorrow({required this.chapter, required this.borrowFrom});

  final BookChapter chapter;
  final BorrowFromSource borrowFrom;
}

/// 面板裡那一行狀態改寫成的提示：換不成、借不成的原因，與能解決它的動作
/// （登入、前往驗證）。提示框會被面板蓋住，所以寫在面板裡。
typedef _Notice = ({
  String message,
  ({String label, VoidCallback onPressed})? action,
});

/// 選了書源、打開了它的目錄：[estimated] 是估計同一章在 [toc] 的第幾個。
typedef _Lender = ({
  SearchBook candidate,
  BookSource source,
  SourceToc toc,
  int estimated,
});

/// 清單一列的樣子；沒變就沿用原來那個元件。
typedef _RowLook = ({
  bool first,
  bool last,
  int? chapterCount,
  bool onShelf,
  bool enabled,
});

enum _SourceFilter { checkAuthor, excludeFarWordCount }

class ChangeSourceSheet extends StatefulWidget {
  final Book book;

  /// 詳情頁情境：提供 detailProvider，走既有 changeSource 行為。
  final BookDetailProvider? detailProvider;

  /// 閱讀器情境：提供自訂選源回呼（走 SourceSwitchService）。
  final OnSelectSource? onSelectSource;

  /// 單章借源（[showForBorrow]）：點書源打開它的目錄，點一章才借。
  final ChapterBorrow? borrow;

  /// 測試換掉搜尋（不連書源）。
  @visibleForTesting
  static BookDetailChangeSourceProvider Function(Book book)? createProvider;

  const ChangeSourceSheet({
    super.key,
    required this.book,
    this.detailProvider,
    this.onSelectSource,
    this.borrow,
  }) : assert(
         detailProvider != null || onSelectSource != null || borrow != null,
         'ChangeSourceSheet 需要 detailProvider、onSelectSource 或 borrow 其中之一',
       );

  /// 閱讀器的單章借源（ADR 0080）：和換源同一套搜尋與清單；點書源打開它
  /// 的目錄、捲到估計的那一章，點一章由 [borrowFrom] 借進主書源的
  /// [chapter]。借成了面板收起，回傳借的書源；關掉面板是 null，還沒寫進
  /// 去的那次跟著取消（已經寫進去的照樣回傳）。
  static Future<BookSource?> showForBorrow({
    required BuildContext context,
    required Book book,
    required BookChapter chapter,
    required BorrowFromSource borrowFrom,
    BoxConstraints? constraints,
  }) async {
    Future<BookSource?>? latest;
    await AppBottomSheet.showCustom<void>(
      context: context,
      constraints: constraints,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ChangeSourceSheet(
        book: book,
        borrow: ChapterBorrow(
          chapter: chapter,
          borrowFrom: (source, toc, index, cancelToken) {
            final borrowing = borrowFrom(source, toc, index, cancelToken);
            latest = borrowing.then<BookSource?>(
              (_) => source,
              onError: (_) => null,
            );
            return borrowing;
          },
        ),
      ),
    );
    return latest;
  }

  /// 閱讀器、漫畫閱讀器與有聲書播放器的換源：打開清單，選了一個就由
  /// [switchTo] 換源，回傳換好的結果，沒換成是 null。換源途中關掉清單
  /// （返回、點遮罩、下拉）不會取消這次換源：等它做完才回傳，呼叫端照樣
  /// 換到新書源，畫面不會停在已經換掉的舊書源（同 Legado，換源視窗關了
  /// 換源照樣做完）。
  static Future<PreparedSourceSwitch?> showForSwitch({
    required BuildContext context,
    required Book book,
    required SwitchToSource switchTo,
    BoxConstraints? constraints,
  }) async {
    Future<PreparedSourceSwitch?>? latest;
    await AppBottomSheet.showCustom<void>(
      context: context,
      constraints: constraints,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => ChangeSourceSheet(
        book: book,
        onSelectSource: (selected, toc) {
          final switching = switchTo(selected, toc);
          // 失敗由面板寫出原因（認不得的錯往上報），這裡只等它結束。
          latest = switching.then<PreparedSourceSwitch?>(
            (prepared) => prepared,
            onError: (_) => null,
          );
          return switching.then(
            (prepared) => (
              success: true,
              message: sourceSwitchedNotice(
                prepared.source.bookSourceName,
                prepared.targetChapter.title,
              ),
            ),
            onError: (Object error, StackTrace stackTrace) {
              if (!isSourceSwitchUnavailable(error)) {
                Error.throwWithStackTrace(error, stackTrace);
              }
              return (
                success: false,
                message: failureMessage('換源', error, stackTrace),
              );
            },
          );
        },
      ),
    );
    return latest;
  }

  @override
  State<ChangeSourceSheet> createState() => _ChangeSourceSheetState();
}

class _ChangeSourceSheetState extends State<ChangeSourceSheet> {
  /// 這塊面板的滑入動畫，播完才讀書源、開始搜尋。
  Future<void>? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entrance ??= TransitionSettled.enteredAndDrawn(context);
  }

  @override
  Widget build(BuildContext context) => ChangeNotifierProvider(
    create: (_) =>
        ChangeSourceSheet.createProvider?.call(widget.book) ??
        BookDetailChangeSourceProvider(widget.book, entrance: _entrance),
    child: _ChangeSourceContent(
      originalBook: widget.book,
      detailProvider: widget.detailProvider,
      onSelectSource: widget.onSelectSource,
      borrow: widget.borrow,
    ),
  );
}

class _ChangeSourceContent extends StatefulWidget {
  final Book originalBook;
  final BookDetailProvider? detailProvider;
  final OnSelectSource? onSelectSource;
  final ChapterBorrow? borrow;

  const _ChangeSourceContent({
    required this.originalBook,
    required this.detailProvider,
    required this.onSelectSource,
    required this.borrow,
  });

  @override
  State<_ChangeSourceContent> createState() => _ChangeSourceContentState();
}

class _ChangeSourceContentState extends State<_ChangeSourceContent>
    with HiddenFirstFrame {
  final TextEditingController _filterController = TextEditingController();
  bool _isSwitchingSource = false;

  /// 單章借源打開了目錄的那個書源；null 時列書源。
  _Lender? _lender;

  /// 正在借的那一次：關掉面板、回到書源清單、改點別章時取消。
  CancelToken? _borrowing;

  _Notice? _notice;

  /// 篩選框在固定位置與清單裡之間搬動時帶著輸入焦點。
  final _filterKey = GlobalKey();

  final ScrollController _scroll = ScrollController();

  /// 上一次是不是矮的版面，和那時面板最高到哪裡。
  bool _compact = false;
  double _room = double.infinity;

  /// 換成矮的版面時，為了露出篩選框往下捲了多少；換回來時扣掉。
  double _revealed = 0;

  /// 面板佔螢幕高度的比例。
  static const double _heightFactor = 0.75;

  /// 固定在清單上方的那幾塊加一點結果要多高：一般字級 320，字放大時跟著
  /// 長（最大字級約多 165）。
  static double _neededOf(BuildContext context) {
    final size = AppTextStyles.bodySm.fontSize!;
    final scale = MediaQuery.textScalerOf(context).scale(size) / size;
    return 320 + 165 * math.max(0, scale - 1);
  }

  /// 開著鍵盤時版面換了、或面板變矮，讓篩選框留在看得到的地方。
  ///
  /// 直拿開著鍵盤轉成橫拿：頁首改和結果一起捲、佔在篩選框上面，鍵盤反而變矮，
  /// 輸入框不會自己捲到游標（它只在鍵盤變高時捲）。
  void _followLayout({
    required bool compact,
    required double room,
    required bool keyboard,
  }) {
    // 還沒有清單、或剛從借源的目錄回來：清單從頭開始。
    if (!_scroll.hasClients) {
      _compact = false;
      _revealed = 0;
    }
    if (_compact && !compact) {
      // 頁首不在清單裡了：為它捲的那一截還回去，結果停在原本的位置。
      final position = _scroll.position;
      position.correctPixels(math.max(0, position.pixels - _revealed));
      _revealed = 0;
    }
    final covers = keyboard && compact && (!_compact || room < _room);
    _compact = compact;
    _room = room;
    if (!covers) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final field = _filterKey.currentContext;
      if (!mounted || !_compact || field == null || !field.mounted) return;
      final before = _scroll.offset;
      unawaited(
        Scrollable.ensureVisible(
          field,
          alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        ),
      );
      if (_scroll.offset > before) {
        // 多捲一點，篩選框不貼著鍵盤。
        _scroll.jumpTo(
          math.min(
            _scroll.position.maxScrollExtent,
            _scroll.offset + AppSpacing.xs,
          ),
        );
      }
      _revealed += _scroll.offset - before;
    });
  }

  @override
  void dispose() {
    _borrowing?.cancel();
    _scroll.dispose();
    _filterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lender = _lender;
    final panel = lender != null
        ? _buildLender(lender)
        : _buildSources(
            Provider.of<BookDetailChangeSourceProvider>(context, listen: false),
            _notice,
          );
    if (widget.borrow == null) return panel;
    // 返回、點遮罩、下拉關掉面板的那一刻就取消還沒寫進去的那次，不等面板
    // 退場播完（ADR 0080）。
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _borrowing?.cancel();
      },
      child: panel,
    );
  }

  /// 搜尋途中每個書源找到書都會通知一次：頁首、分組、進度條、來源數與清單各自
  /// 只聽自己畫的那幾項，不整塊重建。
  Widget _buildSources(
    BookDetailChangeSourceProvider provider,
    _Notice? notice,
  ) {
    final chrome = AppChrome.of(context);
    final media = MediaQuery.of(context);
    final compact = AppBottomSheet.isCompact(
      media,
      needed: _neededOf(context),
      maxHeightFactor: _heightFactor,
    );
    final height = compact
        ? math.min(
            media.size.height * _heightFactor,
            AppBottomSheet.compactMaxHeight(context),
          )
        : media.size.height * _heightFactor;
    _followLayout(
      compact: compact,
      room: height,
      keyboard: media.viewInsets.bottom > 0,
    );
    final header = _buildHeader(provider);
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: chrome.groupedBackground,
        borderRadius: AppRadius.topSheetXl,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 矮的面板（手機橫拿、小手機字放到最大）把頁首到狀態列放進清單，
          // 和結果一起捲。
          if (!compact || firstFrameHidden) header,
          // 面板還在畫面外的那一格先建頁首，其餘下一格補（ADR 0037 策略一）。
          if (!firstFrameHidden) ...[
            if (!compact) ...[
              BookDetailChangeSourceFilterBar(
                provider: provider,
                filterController: _filterController,
                fieldKey: _filterKey,
              ),
              // 進度條畫在篩選框與卡片之間的間隔裡。
              _progressGap(),
              _currentSource(),
              _currentStatus(provider, notice),
            ],
            Expanded(
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  if (compact) ...[
                    SliverToBoxAdapter(child: header),
                    SliverToBoxAdapter(
                      child: BookDetailChangeSourceGroupBar(provider: provider),
                    ),
                    // 篩選框停在最上面，結果捲上去也看得到；點擊範圍用上下
                    // 留的空白補到 44 高。
                    PinnedHeaderSliver(
                      child: ColoredBox(
                        color: chrome.groupedBackground,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: AppSpacing.sm),
                            HitSlop.toMinSize(
                              const Size(0, AppGlass.buttonSize),
                              child: BookDetailChangeSourceFilterField(
                                key: _filterKey,
                                provider: provider,
                                controller: _filterController,
                              ),
                            ),
                            _progressGap(),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(child: _currentSource()),
                    SliverToBoxAdapter(child: _currentStatus(provider, notice)),
                  ],
                  SliverIgnorePointer(
                    ignoring: _isSwitchingSource,
                    // 整份清單一起灰掉，換完或沒換成就恢復。
                    sliver: DisabledDim.sliver(
                      disabled: _isSwitchingSource,
                      sliver: _buildResults(provider),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _progressGap() => SizedBox(
    height: AppGrouped.sectionGap,
    child: Align(
      alignment: Alignment.topCenter,
      child: Selector<BookDetailChangeSourceProvider, bool>(
        selector: (_, p) => p.isSearching || _isSwitchingSource,
        builder: (_, busy, _) => busy
            ? const LinearProgressIndicator(minHeight: 2)
            : const SizedBox.shrink(),
      ),
    ),
  );

  /// 目前的書源固定在清單上方：一打開就看得到現在讀的是哪一個，不用在清單裡
  /// 找；它不參加搜尋，所以不會出現在下面的清單裡。
  Widget _currentSource() => GroupedSliceItem(
    index: 0,
    count: 1,
    child: BookDetailChangeSourceItem(
      searchBook: widget.originalBook.toSearchBook(),
      chapterCount: widget.originalBook.totalChapterNum > 0
          ? widget.originalBook.totalChapterNum
          : null,
      isCurrent: true,
    ),
  );

  Widget _currentStatus(
    BookDetailChangeSourceProvider provider,
    _Notice? notice,
  ) => _statusRow(
    _isSwitchingSource
        ? UiText(widget.borrow == null ? '正在切換來源…' : '正在載入目錄…')
        : notice != null
        ? UiText(notice.message)
        : ValueListenableBuilder(
            valueListenable: provider.statusText,
            builder: (_, text, _) => UiText(text),
          ),
    trailing: _isSwitchingSource
        ? null
        : _noticeAction(notice) ??
              Selector<BookDetailChangeSourceProvider, int>(
                selector: (_, p) => p.filteredResults.length,
                builder: (_, count, _) => count > 0
                    ? UiText('共 $count 個來源')
                    : const SizedBox.shrink(),
              ),
  );

  Widget _buildResults(BookDetailChangeSourceProvider provider) =>
      Selector<
        BookDetailChangeSourceProvider,
        ({List<SearchBook> sources, bool searching, bool none})
      >(
        // 每次搜到、篩選都換一份新的清單，同一份就是沒變。搜尋已經照同一本書
        // （繁簡、全半形、空白不同也算）篩過。
        selector: (_, p) => (
          sources: p.filteredResults,
          searching: p.isSearching,
          none: p.allResults.isEmpty,
        ),
        builder: (context, shown, _) {
          final sources = shown.sources;
          // 一個來源都沒找到時，上面那一行狀態已經寫了原因（沒找到、或書源都
          // 失敗），這裡不再寫一次；找到了但被篩選擋掉才提示。
          if (sources.isEmpty && !shown.searching) {
            return SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: shown.none
                    ? null
                    : UiText(
                        '沒有符合篩選的來源',
                        style: AppTextStyles.bodyBase.copyWith(
                          color: AppChrome.of(context).sectionText,
                        ),
                      ),
              ),
            );
          }
          _oldRows = _rows;
          _rows = Map.identity();
          return SliverPadding(
            padding: EdgeInsets.only(
              bottom:
                  MediaQuery.paddingOf(context).bottom + AppGrouped.sectionGap,
            ),
            sliver: SliverList.builder(
              itemCount: sources.length,
              // 快的書源會插到前面：換了位置的列照書找回來（[_rows]）。
              findChildIndexCallback: (key) {
                final index = sources.indexWhere(
                  (result) => identical(result, (key as ObjectKey).value),
                );
                return index < 0 ? null : index;
              },
              itemBuilder: (_, i) => _sourceRow(provider, sources, i),
            ),
          );
        },
      );

  /// 清單這次建出來的列與上次的。樣子沒變的沿用原來那一個，清單整列搬過去，
  /// 不重建。
  Map<SearchBook, (_RowLook, Widget)> _rows = Map.identity();
  Map<SearchBook, (_RowLook, Widget)> _oldRows = Map.identity();

  Widget _sourceRow(
    BookDetailChangeSourceProvider provider,
    List<SearchBook> sources,
    int index,
  ) {
    final result = sources[index];
    final look = (
      first: index == 0,
      last: index == sources.length - 1,
      chapterCount: provider.chapterCountOf(result),
      // 借源不受書架影響，照樣能借。
      onShelf: widget.borrow == null && provider.isOnShelf(result),
      enabled: !_isSwitchingSource,
    );
    final kept = _rows[result] ?? _oldRows[result];
    final row = kept != null && kept.$1 == look
        ? kept.$2
        : GroupedSliceItem(
            key: ObjectKey(result),
            index: look.first ? 0 : 1,
            count: (look.first ? 0 : 1) + (look.last ? 1 : 2),
            child: BookDetailChangeSourceItem(
              searchBook: result,
              chapterCount: look.chapterCount,
              onShelf: look.onShelf,
              onTap: look.enabled
                  ? () => _handleSelect(context, result, provider.tocOf(result))
                  : null,
            ),
          );
    _rows[result] = (look, row);
    return row;
  }

  Future<void> _handleSelect(
    BuildContext context,
    SearchBook result,
    SourceToc? toc,
  ) async {
    if (_isSwitchingSource) return;
    setState(() => _notice = null);
    if (widget.borrow != null) {
      return _openLender(
        context,
        context.read<BookDetailChangeSourceProvider>(),
        result,
        toc,
      );
    }
    setState(() => _isSwitchingSource = true);
    try {
      final select = widget.onSelectSource;
      final ChangeSourceOutcome outcome;
      if (select != null) {
        outcome = await select(result, toc);
      } else {
        final detailOutcome = await widget.detailProvider!.changeSource(
          result,
          toc: toc,
        );
        outcome = (
          success: detailOutcome.success,
          message: detailOutcome.message,
        );
      }
      if (!context.mounted) return;
      if (outcome.success) {
        AppNotice.of(context).show(outcome.message);
        Navigator.pop(context);
      } else {
        setState(() => _notice = (message: outcome.message, action: null));
      }
    } finally {
      if (mounted) setState(() => _isSwitchingSource = false);
    }
  }

  Widget _buildHeader(BookDetailChangeSourceProvider provider) =>
      Selector<
        BookDetailChangeSourceProvider,
        ({bool checkAuthor, bool excludeFarWordCount, bool searching})
      >(
        selector: (_, p) => (
          checkAuthor: p.checkAuthor,
          excludeFarWordCount: p.excludeFarWordCount,
          searching: p.isSearching,
        ),
        builder: (context, shown, _) => _header(
          provider,
          filtered: shown.checkAuthor || shown.excludeFarWordCount,
          searching: shown.searching,
        ),
      );

  Widget _header(
    BookDetailChangeSourceProvider provider, {
    required bool filtered,
    required bool searching,
  }) {
    final primary = Theme.of(context).colorScheme.primary;
    return SheetHeader(
      title: widget.borrow == null ? '更換來源' : '單章借源',
      // 左右各一顆：兩個篩選收進一顆選單，
      // 有一項開著時圖示用強調色。
      leading: GlassMenuButton<_SourceFilter>(
        icon: Icons.filter_list_rounded,
        tooltip: '篩選',
        color: filtered ? primary : null,
        enabled: !_isSwitchingSource,
        entriesBuilder: (_) => [
          GlassMenuItem(
            value: _SourceFilter.checkAuthor,
            label: '校驗作者',
            icon: Icons.person_outline_rounded,
            checked: provider.checkAuthor,
            toggle: true,
          ),
          GlassMenuItem(
            value: _SourceFilter.excludeFarWordCount,
            label: '不列字數差太多的',
            icon: Icons.straighten_rounded,
            checked: provider.excludeFarWordCount,
            toggle: true,
          ),
        ],
        onSelected: (filter) => switch (filter) {
          _SourceFilter.checkAuthor => provider.toggleCheckAuthor(),
          _SourceFilter.excludeFarWordCount =>
            provider.toggleExcludeFarWordCount(),
        },
      ),
      trailing: searching
          ? const SizedBox.square(
              dimension: AppGlass.buttonSize,
              child: Center(child: LoadingSpinner(size: 18, strokeWidth: 2)),
            )
          : GlassIconButton(
              icon: Icons.refresh_rounded,
              tooltip: '重新搜尋',
              onPressed: _isSwitchingSource ? null : provider.refreshSearch,
            ),
    );
  }

  /// 單章借源點了一個書源：抓好（清單沒留著時重抓）它的詳情與目錄，核對是
  /// 同一本小說，打開它的目錄、捲到估計的那一章（先比章名、再比章號，同
  /// 換源的對法）。
  Future<void> _openLender(
    BuildContext context,
    BookDetailChangeSourceProvider provider,
    SearchBook result,
    SourceToc? toc,
  ) async {
    final borrow = widget.borrow!;
    setState(() => _isSwitchingSource = true);
    try {
      final source = await provider.findSourceByUrl(result.origin);
      if (source == null) {
        throw SourceException('找不到對應書源', sourceUrl: result.origin);
      }
      // 單章借源只讀取選中的一章，不替換原書目錄。
      final loaded = toc != null && toc.matches(result)
          ? toc
          : await loadSourceToc(
              provider.service,
              source,
              result,
              requireComplete: false,
            );
      final book = widget.originalBook;
      final lenderBook = loaded.book;
      // 聚合源的書是哪一類抓完詳情才知道；作者兩邊都寫了才比。
      if (lenderBook.bookKind != BookSourceKind.novel ||
          !isChangeSourceMatch(
            lenderBook.name,
            lenderBook.author,
            book.name,
            book.author,
            checkAuthor: book.author.isNotEmpty && lenderBook.author.isNotEmpty,
          )) {
        throw SourceException('不是同一本書', sourceUrl: result.origin);
      }
      if (!mounted) return;
      setState(
        () => _lender = (
          candidate: result,
          source: source,
          toc: loaded,
          estimated: alignChapterIndex(
            oldIndex: borrow.chapter.index,
            oldTitle: borrow.chapter.title,
            oldTotalCount: book.totalChapterNum,
            newChapters: loaded.chapters,
          ),
        ),
      );
    } catch (error, stackTrace) {
      if (!isSourceSwitchUnavailable(error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      if (mounted) {
        setState(
          () => _notice = (
            message: failureMessage('借源', error, stackTrace),
            action: null,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSwitchingSource = false);
    }
  }

  /// 提示條的動作字最短兩個字（約 24～28 寬，看字型）：貼著列尾，右邊補到
  /// 44 的那一截在這一行外面（列的內距裡），照最窄的 24 算。
  static const double _noticeSlop = (AppGlass.buttonSize - 24) / 2;

  /// 夾在目前來源卡與清單中間的那一行：狀態與來源數是資料，用粗字（ADR
  /// 0076），上下一樣。列尾的動作字（[_noticeAction]）上下補到 44 時超出
  /// 這一行的那一截由整行接，[HitSlop] 收不到上層範圍外的點擊。
  Widget _statusRow(Widget text, {Widget? trailing}) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppGrouped.margin + AppGrouped.rowPadding,
      AppGrouped.sectionGap,
      AppGrouped.margin + AppGrouped.rowPadding,
      AppGrouped.sectionGap,
    ),
    child: DefaultTextStyle.merge(
      style: AppTextStyles.bodyBase.copyWith(
        fontWeight: FontWeight.w600,
        height: 1.3,
        color: Theme.of(context).colorScheme.onSurface,
      ),
      child: HitSlop(
        inflate: const EdgeInsets.only(right: _noticeSlop),
        minSize: const Size(0, AppGlass.buttonSize),
        child: Row(
          children: [
            Expanded(child: text),
            ?trailing,
          ],
        ),
      ),
    ),
  );

  Widget? _noticeAction(_Notice? notice) => switch (notice?.action) {
    // 字多寬就畫多寬，點擊範圍上下左右補到 44。
    final action? => HitSlop.toMinSize(
      const Size.square(AppGlass.buttonSize),
      child: PressScaleButton(
        builder: (_, states) => TextButton(
          statesController: states,
          style: PressScaleButton.style.merge(
            TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          onPressed: action.onPressed,
          child: UiText(action.label),
        ),
      ),
    ),
    null => null,
  };

  /// 借的書源的目錄：點一章就借（[_borrowChapter]），頁首左邊回到書源清單。
  Widget _buildLender(_Lender lender) {
    final chrome = AppChrome.of(context);
    final notice = _notice;
    final borrowing = _borrowing != null;
    return Container(
      height: MediaQuery.of(context).size.height * 0.75,
      decoration: BoxDecoration(
        color: chrome.groupedBackground,
        borderRadius: AppRadius.topSheetXl,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            alignment: Alignment.bottomCenter,
            children: [
              SheetHeader(
                title: '單章借源',
                leading: GlassIconButton(
                  icon: Icons.arrow_back_rounded,
                  tooltip: '返回',
                  onPressed: () {
                    _borrowing?.cancel();
                    setState(() {
                      _borrowing = null;
                      _notice = null;
                      _lender = null;
                    });
                  },
                ),
              ),
              if (borrowing) const LinearProgressIndicator(minHeight: 2),
            ],
          ),
          GroupedSliceItem(
            index: 0,
            count: 1,
            child: BookDetailChangeSourceItem(
              searchBook: lender.candidate,
              chapterCount: lender.toc.chapters.length,
            ),
          ),
          _statusRow(
            UiText(borrowing ? '正在借這一章…' : notice?.message ?? ''),
            trailing: borrowing ? null : _noticeAction(notice),
          ),
          Expanded(
            child: BorrowChapterToc(
              chapters: lender.toc.chapters,
              estimated: lender.estimated,
              onPick: (index) => unawaited(_borrowChapter(lender, index)),
              onLocked: () => setState(() {
                _borrowing?.cancel();
                _borrowing = null;
                _notice = (message: lockedChapterNotice, action: null);
              }),
            ),
          ),
        ],
      ),
    );
  }

  /// 借 [lender] 目錄的第 [index] 章；正在借別章時那一次先取消。借成了收起
  /// 面板；借不成在面板裡寫原因，借的書源要登入或網頁驗證時旁邊給「登入」
  /// 「前往驗證」，開的是借的書源，回來重借同一章（ADR 0038）。
  Future<void> _borrowChapter(_Lender lender, int index) async {
    _borrowing?.cancel();
    final cancelToken = CancelToken();
    setState(() {
      _borrowing = cancelToken;
      _notice = null;
    });
    try {
      await widget.borrow!.borrowFrom(
        lender.source,
        lender.toc,
        index,
        cancelToken,
      );
      // 已經在關（返回、點遮罩）的面板不再關一次：那會關到底下的閱讀器。
      if (mounted &&
          !cancelToken.isCancelled &&
          (ModalRoute.of(context)?.isCurrent ?? false)) {
        Navigator.pop(context);
      }
    } catch (error, stackTrace) {
      if (cancelToken.isCancelled || !mounted) return;
      if (!isSourceSwitchUnavailable(error)) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      final message = failureMessage('借源', error, stackTrace);
      setState(
        () => _notice = (
          message: message,
          action: _remedyFor(lender, index, message),
        ),
      );
    } finally {
      if (mounted && identical(_borrowing, cancelToken)) {
        setState(() => _borrowing = null);
      }
    }
  }

  ({String label, VoidCallback onPressed})? _remedyFor(
    _Lender lender,
    int index,
    String message,
  ) {
    final source = lender.source;
    void retry() {
      if (mounted && identical(_lender, lender)) {
        unawaited(_borrowChapter(lender, index));
      }
    }

    if (SourceVerificationException.describes(message)) {
      final request = SourceInteraction.verificationFor(source.bookSourceUrl);
      if (request == null) return null;
      return (
        label: '前往驗證',
        onPressed: () => unawaited(() async {
          await openSourceVerification(
            context,
            sourceUrl: source.bookSourceUrl,
            sourceName: source.bookSourceName,
            request: request,
          );
          retry();
        }()),
      );
    }
    if (LoginCheckException.describes(message) && source.hasLogin) {
      return (
        label: '登入',
        onPressed: () => unawaited(() async {
          if (await openSourceLogin(context, source)) retry();
        }()),
      );
    }
    return null;
  }
}
