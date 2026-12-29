import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/features/search/widgets/hidden_book_rows.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';

import 'explore_book_details.dart';
import 'explore_show_provider.dart';
import 'widgets/explore_book_item.dart';
import 'widgets/explore_skeletons.dart';

/// ExploreShowPage - 探索結果列表頁面
/// (對標 Android ExploreShowActivity)
///
/// 顯示某個書源的某個分類下的書籍列表，支援無限滾動加載。
class ExploreShowPage extends StatefulWidget {
  final String sourceUrl;
  final String exploreUrl;
  final String exploreName;

  const ExploreShowPage({
    super.key,
    required this.sourceUrl,
    required this.exploreUrl,
    required this.exploreName,
  });

  @override
  State<ExploreShowPage> createState() => _ExploreShowPageState();
}

class _ExploreShowPageState extends State<ExploreShowPage> {
  /// 進場動畫播完時完成；書單等它才開始載入（ADR 0018）。
  Future<void>? _entrance;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entrance ??= TransitionSettled.entered(context);
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => ExploreShowProvider(
        sourceUrl: widget.sourceUrl,
        exploreUrl: widget.exploreUrl,
        exploreName: widget.exploreName,
        entrance: _entrance!,
      ),
      child: ExploreShowView(exploreName: widget.exploreName),
    );
  }
}

/// 「載入更多」那一列的高度：上下各 [AppSpacing.lg] 的留白加上轉圈本身的
/// 預設大小（36）。
const double _loadMoreHeight = AppSpacing.lg * 2 + 36;

/// 分類書單的畫面；[ExploreShowProvider] 由上層提供（[ExploreShowPage]）。
class ExploreShowView extends StatefulWidget {
  final String exploreName;

  const ExploreShowView({super.key, required this.exploreName});

  @override
  State<ExploreShowView> createState() => _ExploreShowViewState();
}

class _ExploreShowViewState extends State<ExploreShowView>
    with TickerProviderStateMixin {
  /// 到底以後轉圈列收掉了，先留著同高的空白（見 [_buildLoaded]）。
  bool _loadMoreLeft = false;
  late final _expansion = ExpandableRows<String>(
    vsync: this,
    changed: () {
      if (mounted) setState(() {});
    },
  );
  final _hideUndo = UndoNotice();

  /// 各本書的那一列。書與它的狀態都沒變時給清單同一個元件，隱藏一本、接著
  /// 載下一頁時，已經在畫面上的列就不必整列重建。
  final Expando<_ExploreBookRow> _rows = Expando();

  _ExploreBookRow _rowOf(ExploreShowProvider provider, SearchBook book) {
    final inShelf = provider.isInBookshelf(book);
    final built = _rows[book];
    if (built != null &&
        built.isInBookshelf == inShelf &&
        identical(built.details, provider.details) &&
        identical(built.source, provider.source) &&
        built.sourceName == widget.exploreName) {
      return built;
    }
    return _rows[book] = _ExploreBookRow(
      hideUndo: _hideUndo,
      book: book,
      details: provider.details,
      source: provider.source,
      isInBookshelf: inShelf,
      sourceName: widget.exploreName,
    );
  }

  @override
  void dispose() {
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ExploreShowProvider>();
    // 重新載入後又有下一頁：轉圈列照常畫，回來到底時再擋一次。
    if (provider.hasMore) _loadMoreLeft = false;

    return Scaffold(
      extendBodyBehindAppBar: true,
      // 發現分類是書源寫的，照原文（ADR 0066）。
      appBar: GlassNavHeader(title: widget.exploreName, translateTitle: false),
      // 從 Scaffold 內取內距，top 才包含延伸到下方的頁首高度。
      body: Builder(
        builder: (bodyContext) => _buildBody(bodyContext, provider),
      ),
    );
  }

  /// 書單讓出頁首與底部系統區。
  EdgeInsets _listPadding(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    return EdgeInsets.only(
          top: padding.top,
          bottom: padding.bottom + AppSpacing.xl,
        ) +
        ReadableWidth.insetOf(context);
  }

  /// 第一頁載入時留白，書到了照骨架換場換上。書列在底下一格建一列
  /// （[CoverRevealSlot]）、畫面上的封面解碼好才換場：原本書單到的那一格
  /// 一次建出畫面上的九本，電腦上就要 45–65ms（ADR 0029）。
  Widget _buildBody(BuildContext context, ExploreShowProvider provider) {
    return SkeletonSwitcher(
      loading: provider.isLoading && !provider.hasEntries,
      waitForCovers: CoverWait.brief,
      // 書單直接畫在頁面底色上：換場只遮骨架一層（ADR 0029）。
      backdrop: Theme.of(context).scaffoldBackgroundColor,
      // 還不知道有哪些書：載入中留白，書到了直接換場成書單
      //
      skeleton: const SizedBox.shrink(),
      builder: (_) => _buildLoaded(context, provider),
    );
  }

  Widget _buildLoaded(BuildContext context, ExploreShowProvider provider) {
    final padding = MediaQuery.paddingOf(context);
    Widget padState(Widget child) => Padding(
      padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
      child: child,
    );

    if (provider.errorMessage != null && !provider.hasEntries) {
      return padState(
        AppStateView(
          icon: Icons.error_outline_rounded,
          title: '分類載入失敗',
          description: provider.errorMessage,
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

    if (provider.isEmpty) {
      return padState(
        AppStateView(
          icon: Icons.inbox_outlined,
          title: '這個分類目前沒有內容',
          actions: [
            AppStateAction(
              label: '重新整理',
              icon: Icons.refresh_rounded,
              onPressed: provider.refresh,
            ),
          ],
        ),
      );
    }

    final showLoadMore = provider.hasMore || !_loadMoreLeft;
    if (provider.hidden.isEmpty) {
      _expansion.retainWhere((_) => false);
    }
    final hidden = HiddenBookRows(context, provider.hidden, _expansion);
    final visible = provider.books.length;
    // 上面少一本或多一本時，下面的列跟著各自的書走，不必整頁重建。
    Map<String, int>? indexByBook;
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.depth != 0 ||
            !notification.metrics.hasContentDimensions) {
          return false;
        }
        // 到底了、轉圈列先留著同高的空白（見下面 itemBuilder）：清單在最底
        // 時少掉這一列，最大捲動範圍跟著變短，整片內容會往下跳一格。捲到
        // 這一列離開畫面之後它只是畫面外的空白，這時才真的拿掉。
        if (!provider.hasMore &&
            !_loadMoreLeft &&
            notification.metrics.extentAfter >= _loadMoreHeight) {
          setState(() => _loadMoreLeft = true);
        }
        return false;
      },
      child: RefreshIndicator(
        edgeOffset: padding.top,
        onRefresh: () => provider.refresh(),
        child: ListView.separated(
          padding: _listPadding(context),
          itemCount: visible + hidden.length + (showLoadMore ? 1 : 0),
          findItemIndexCallback: (key) => key is ValueKey<String>
              ? (indexByBook ??= {
                  for (final (i, book) in provider.books.indexed)
                    BookListEntry.identity(book): i,
                })[key.value]
              : null,
          separatorBuilder: (_, index) =>
              index >= visible - 1 && hidden.length > 0
              ? const SizedBox.shrink()
              : const InsetSeparator(indent: ExploreBookItem.textIndent),
          itemBuilder: (context, index) {
            if (index >= visible && index < visible + hidden.length) {
              return hidden.build(context, index - visible);
            }
            if (index == visible + hidden.length) {
              // 到底了就只在原位留同高的空白，捲動範圍不變。
              if (!provider.hasMore) {
                return const SizedBox(height: _loadMoreHeight);
              }
              if (provider.errorMessage == null) {
                // loadMore 會同步通知監聽者，不能在排版途中呼叫。
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => provider.loadMore(),
                );
              }
              return _buildLoadMoreIndicator(context, provider);
            }
            final book = provider.books[index];
            return CoverRevealSlot(
              key: ValueKey(BookListEntry.identity(book)),
              placeholderBuilder: (context) => SizedBox(
                height: exploreBookRowHeight(
                  context,
                  book,
                  isInBookshelf: provider.isInBookshelf(book),
                ),
              ),
              child: _rowOf(provider, book),
            );
          },
        ),
      ),
    );
  }

  Widget _buildLoadMoreIndicator(
    BuildContext context,
    ExploreShowProvider provider,
  ) {
    // 轉圈、載入失敗的提示與到底留下的空白都一樣高：換成下一種時清單的
    // 捲動範圍不變，停在最底也不會跳。
    return SizedBox(
      height: _loadMoreHeight,
      child: provider.errorMessage != null
          ? InkWell(
              onTap: () => provider.loadMore(),
              child: Center(
                child: UiText(
                  '載入失敗，點擊重試',
                  style: AppTextStyles.bodyXs.copyWith(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ),
            )
          : const Center(child: LoadingSpinner()),
    );
  }
}

/// 書單的一列：建起來（畫到清單上）時，缺的封面與字數排進背景補，捲出
/// 清單時還沒開始的就不補。補到時只重建這一列的封面與那一行字
/// （[ExploreBookItem.extras]）。
class _ExploreBookRow extends StatefulWidget {
  const _ExploreBookRow({
    required this.hideUndo,
    required this.book,
    required this.details,
    required this.source,
    required this.isInBookshelf,
    required this.sourceName,
  });

  final UndoNotice hideUndo;
  final SearchBook book;
  final ExploreBookDetails details;
  final BookSource? source;
  final bool isInBookshelf;
  final String sourceName;

  @override
  State<_ExploreBookRow> createState() => _ExploreBookRowState();
}

class _ExploreBookRowState extends State<_ExploreBookRow> {
  /// 清單會先建好畫面外附近的列、捲走後也留著一陣子；列建起來不等於使用者
  /// 看得到。照它在捲動區裡實際的位置決定排不排隊。
  ScrollPosition? _position;
  bool _visible = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final position = Scrollable.maybeOf(context)?.position;
    if (!identical(position, _position)) {
      _position?.removeListener(_scheduleCheck);
      _position = position?..addListener(_scheduleCheck);
    }
    _scheduleCheck();
  }

  bool _checkScheduled = false;

  /// 捲動位置變的當下這一格還沒重新排版，量到的是上一格的位置；等這一格
  /// 畫完再量，同一格只量一次。
  void _scheduleCheck() {
    if (_checkScheduled) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      _checkVisible();
    });
  }

  @override
  void didUpdateWidget(_ExploreBookRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.book, widget.book) ||
        oldWidget.source != widget.source) {
      if (_visible) widget.details.hidden(oldWidget.book.bookUrl);
      _visible = false;
      _scheduleCheck();
    }
  }

  void _checkVisible() {
    if (!mounted) return;
    final box = context.findRenderObject();
    final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
    if (box is! RenderBox ||
        viewport is! RenderBox ||
        !box.attached ||
        !box.hasSize ||
        !viewport.hasSize) {
      return;
    }
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final visible = top < viewport.size.height && top + box.size.height > 0;
    if (visible == _visible) return;
    _visible = visible;
    final source = widget.source;
    if (visible && source != null) {
      widget.details.shown(source, widget.book);
    } else if (!visible) {
      widget.details.hidden(widget.book.bookUrl);
    }
  }

  @override
  void dispose() {
    _position?.removeListener(_scheduleCheck);
    widget.details.hidden(widget.book.bookUrl);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _item(onLongPress: _showMenu);

  void _showMenu(Rect rect) => unawaited(
    showHideBookMenu(
      // 這一列可能在選單開著時捲走，用整頁的 context。
      Scaffold.of(context).context,
      sourceRect: rect,
      book: widget.book,
      undo: widget.hideUndo,
      preview: _item(),
    ),
  );

  Widget _item({ValueChanged<Rect>? onLongPress}) => ExploreBookItem(
    book: widget.book,
    extras: widget.details.extrasOf(widget.book.bookUrl),
    isInBookshelf: widget.isInBookshelf,
    sourceName: widget.sourceName,
    onLongPress: onLongPress,
  );
}
