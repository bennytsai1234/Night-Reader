import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, RenderSliverMultiBoxAdaptor;
import 'package:provider/provider.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:super_sliver_list/super_sliver_list.dart' as super_list;
import 'package:night_reader/shared/widgets/book/source_cover_image.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/change_cover_sheet.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/models/book/book_reading_state.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
import 'package:night_reader/core/backup/export_book_service.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/widgets/lists/hidden_first_frame.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/lists/offscreen_rows.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/source_debug_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';

import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/book/remove_from_shelf.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/discard_changes_scope.dart';
import 'package:night_reader/shared/widgets/book/toc_search_dialog.dart';
import 'package:night_reader/shared/widgets/text/clause_text.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/zoomable_image_viewer.dart';
import 'package:night_reader/shared/widgets/book/chapter_scrollbar.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'widgets/book_cover_ambience.dart';
import 'widgets/book_detail_skeleton.dart';
import 'widgets/book_info_header.dart';
import 'widgets/book_info_intro.dart';
import 'widgets/book_info_toc_bar.dart';
import 'widgets/book_read_capsule.dart';
import 'widgets/book_toc_chapter_row.dart';
import 'widgets/mine_scan_row.dart';
import 'widgets/change_source_sheet.dart';
import 'widgets/page_color_cover.dart';

import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart'
    show formatMegabytes;

/// 匯出完的提示：補抓不到的章略過、檔案照樣建，寫缺幾章；一章都沒有時
/// 沒建檔案。
@visibleForTesting
String exportResultNotice(BookExportResult result) => switch (result) {
  BookExportResult(created: false) => '沒有可匯出的章節',
  BookExportResult(missingChapters: 0) => '已建立匯出檔案',
  BookExportResult(:final missingChapters) => '已建立匯出檔案，缺 $missingChapters 章',
};

/// 目錄一列的樣子；沒變就沿用原來那個元件。
typedef _TocSliceLook = ({
  BookChapter chapter,
  String title,
  bool locked,
  TocVolumes volumes,
  int volume,
  bool first,
  bool last,
  (int, int)? place,
});

class BookDetailPage extends StatefulWidget {
  final Book? book;
  final AggregatedSearchBook? searchBook;

  /// 點進來的那張卡上畫的封面與給它的書源；沒給時照書自己的。
  final CoverRef? cover;

  /// 從閱讀器的「進階」（漫畫是「更多」）開啟：閱讀鈕與點目錄回到原本的閱讀器（點章節時以
  /// 章節網址為結果 pop：這裡的目錄可能比閱讀器手上的新，序號對不上），
  /// 不另開一個閱讀器；加入／移出書架與換源留給
  /// 閱讀器自己處理，這裡不顯示，免得刪掉正在讀的正文或換掉書。
  final bool fromReader;

  const BookDetailPage({
    super.key,
    this.book,
    this.searchBook,
    this.cover,
    this.fromReader = false,
  }) : assert(book != null || searchBook != null);

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

enum _MenuAction {
  checkUpdate,
  autoUpdate,
  download,
  changeCover,
  export,
  edit,
  clearContent,
}

/// 玻璃頁首與選單看的書：換了才重建頁首。
typedef _NavHeaderShape = ({
  bool failed,
  bool ready,
  String name,
  String? cover,
  bool local,
  bool inShelf,
  bool canUpdate,
  BookSourceKind kind,
  bool checkingUpdate,
  bool changingSource,
  bool clearingContent,
});

/// 大頁首（書名、作者、封面、動作按鈕）看的書。
typedef _DetailHeaderShape = ({
  String name,
  String author,
  CoverRef? cover,
  String bookUrl,
  BookSourceKind kind,
  bool inShelf,
  bool updatingShelf,
  bool changingSource,
  bool local,
  bool loading,
});

/// 頁首以下的資訊分組（來源、分類、字數、最新章節與書源狀態）看的資料。
typedef _BookInfoShape = ({
  (String, String, BookSourceKind, String?, String?) identity,
  List<String> words,
  String originName,
  bool local,
  String? kind,
  String? wordCount,
  String? latestChapterTitle,
  bool atLatestChapter,
  String statusLabel,
  String statusDescription,
  bool healthy,
});

/// 載入中的骨架照哪本書排（null：沒有存著的書，留白）。
typedef _SkeletonShape = ({bool loading, Book? book});

class _BookDetailPageState extends State<BookDetailPage>
    with TickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();

  /// 目錄分卷的展開與收起；哪些卷收著由 [BookDetailProvider] 記。
  late final _volumeMotion = RowMotion<int>(vsync: this);
  final super_list.ListController _chapterListController =
      super_list.ListController();
  final GlobalKey _tocKey = GlobalKey();

  /// 目錄清單本身：捲軸照它排好的列讀位置。
  final GlobalKey _tocListKey = GlobalKey();

  /// 目錄換倒序、搜尋時整份列都換掉，畫面外的晚一格建。
  final _offscreen = OffscreenRows();

  /// 資料到了，目錄第一批列（連同畫面外預留的）在骨架底下分幾格補。補完才
  /// 換場，所以最多三格：平板一次有二十幾列，一格就多補幾列，不讓換場更晚。
  final _firstTocRows = RowBatch(first: 2, perFrame: 3, withinFrames: 3);

  BookDetailProvider? _tocOf;
  ({int revision, bool reversed, bool searching})? _shownToc;

  void _onTocChanged() {
    final toc = _tocShape(_tocOf!);
    final before = _shownToc!;
    if (toc.revision == before.revision) return;
    _shownToc = toc;
    // 收放卷的列要滑到畫面外，不能不建。
    if (toc.reversed != before.reversed || toc.searching || before.searching) {
      _offscreen.holdForThisFrame();
    }
  }

  static ({int revision, bool reversed, bool searching}) _tocShape(
    BookDetailProvider provider,
  ) => (
    revision: provider.tocRevision,
    reversed: provider.isReversed,
    searching: provider.hasActiveTocSearch,
  );

  /// 匯出全書的進度（0–1）；null 表示沒有在匯出。只有選單那一項看它，
  /// 不通知整頁（ADR 0018）。
  final ValueNotifier<double?> _exportProgress = ValueNotifier(null);

  /// 大頁首捲進玻璃頁首底下後，頁首標題淡入顯示書名。
  final ValueNotifier<bool> _titleCollapsed = ValueNotifier(false);

  /// 有封面氛圍時，玻璃頁首的漸隱帶在頁頂是透明的，讓氛圍鋪到頁首後面；往下
  /// 捲到氛圍離開頁首時恢復正常濃度（漸隱帶底色的不透明度，0 透明、1 正常）。
  final ValueNotifier<double> _headerOpacity = ValueNotifier(0);

  /// 進場動畫播完時完成；詳情等它才開始載入（ADR 0018）。
  Future<void>? _entrance;

  /// 目標在附近時的捲動。途中收卷會移除章節，要能立刻停止追那一列。
  late final _chapterScroll = AnimationController(
    vsync: this,
    duration: AppMotion.scroll,
  );

  /// 定位目前閱讀章節時蓋在內容上的頁面底色（0 透明、1 蓋滿）：目標離畫面
  /// 遠時蓋滿才跳、跳完再掀開，不捲過中間的每一列（ADR 0037）。
  late final AnimationController _locateCover = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
  );
  late final Animation<double> _locateCoverOpacity = CurvedAnimation(
    parent: _locateCover,
    curve: AppMotion.fadeCurve,
  );

  /// 頁面底色蓋滿時內容不畫、不接點擊、不給讀屏；只有包著內容的那幾層
  /// 聽它，不重建整頁。
  final ValueNotifier<bool> _contentCovered = ValueNotifier(false);

  /// 正在蓋上、跳、掀開：這段時間再按定位不理。
  bool _locating = false;

  /// 清單還在重排、捲動尚未開始時，也能取消這一次定位。
  int _locateRequest = 0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _entrance ??= TransitionSettled.entered(context);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _exportProgress.dispose();
    _titleCollapsed.dispose();
    _headerOpacity.dispose();
    _contentCovered.dispose();
    _chapterScroll.dispose();
    _locateCover.dispose();
    _volumeMotion.dispose();
    _chapterListController.dispose();
    _offscreen.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final offset = _scrollController.offset;
    _titleCollapsed.value = offset > BookInfoHeader.collapseOffset;
    _headerOpacity.value = (offset / BookInfoHeader.titleTop).clamp(0.0, 1.0);
  }

  /// 玻璃頁首（狀態列＋工具列＋漸隱）佔用的高度。
  double _headerExtent(BuildContext context) =>
      AppGlass.headerBottomOf(MediaQuery.paddingOf(context).top);

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProxyProvider<SettingsProvider?, BookDetailProvider>(
      create: (_) {
        final provider = BookDetailProvider(
          widget.searchBook ??
              AggregatedSearchBook(book: widget.book!, sources: []),
          entrance: _entrance!,
          cover: widget.cover,
          cancelVolumeMotion: _volumeMotion.clear,
        );
        _shownToc = _tocShape(provider);
        return (_tocOf = provider)..addListener(_onTocChanged);
      },
      update: (_, settings, provider) => provider!
        ..setHideUnreadChapterTitles(
          settings?.hideUnreadChapterTitles ?? false,
        ),
      // 頁面本身不聽 Provider：資料變了只重建看得到它的那一塊（ADR 0037）。
      child: Scaffold(
        extendBodyBehindAppBar: true,
        extendBody: true,
        backgroundColor: AppChrome.of(context).groupedBackground,
        appBar: _buildHeader(context),
        // 內距要從 Scaffold 內取得：延伸到頁首下方時 top 才包含頁首高度，
        // bottom 才包含底部的浮動閱讀鈕。
        body: Builder(
          builder: (bodyContext) => Stack(
            children: [
              Positioned.fill(
                child: NotificationListener<ScrollStartNotification>(
                  onNotification: _onScrollStart,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: _contentCovered,
                    builder: (context, covered, child) => PaintedWhen(
                      shown: !covered,
                      child: IgnorePointer(
                        ignoring: covered,
                        child: ExcludeSemantics(
                          excluding: covered,
                          child: child!,
                        ),
                      ),
                    ),
                    child: _buildBody(bodyContext),
                  ),
                ),
              ),
              // 定位目前閱讀章節時蓋住內容的頁面底色；玻璃頁首與閱讀鈕不在
              // body 裡，不被蓋。
              Positioned.fill(
                child: PageColorCover(
                  opacity: _locateCoverOpacity,
                  color: AppChrome.of(context).groupedBackground,
                ),
              ),
              // 閱讀鈕後方墊一條漸隱帶，同主頁分頁列：簡介與目錄捲到
              // 膠囊底下時越往螢幕底緣越淡。
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Selector<BookDetailProvider, bool>(
                  selector: (_, provider) => provider.hasReadyWorld,
                  builder: (context, ready, _) => FloatingTabBarFade(
                    color: AppChrome.of(context).groupedBackground,
                    hidden: !ready,
                  ),
                ),
              ),
            ],
          ),
        ),
        bottomNavigationBar:
            Selector<
              BookDetailProvider,
              ({bool started, bool listen, bool visible})
            >(
              selector: (_, provider) => (
                started: provider.book.hasStartedReading,
                listen: provider.book.bookKind == BookSourceKind.audio,
                visible: provider.hasReadyWorld,
              ),
              builder: (context, capsule, _) => BookReadCapsule(
                started: capsule.started,
                listen: capsule.listen,
                visible: capsule.visible,
                onPressed: widget.fromReader
                    ? () => Navigator.of(context).pop()
                    : () => _openReaderFromCapsule(context),
              ),
            ),
      ),
    );
  }

  /// 載入失敗換成錯誤頁；其餘時候目錄與資訊一直是同一棵子樹，資料到了只
  /// 換各自聽的那一塊。
  Widget _buildBody(BuildContext context) {
    return Selector<BookDetailProvider, bool>(
      selector: (_, provider) =>
          provider.worldState == BookDetailWorldState.unavailable,
      builder: (context, failed, _) =>
          failed ? _buildLoadError(context) : _buildContent(context),
    );
  }

  void _openReaderFromCapsule(BuildContext context) {
    final provider = context.read<BookDetailProvider>();
    _navigateToReader(
      context,
      provider.book,
      ReaderOpenTarget.resume(provider.book),
      provider.allChapters,
    );
  }

  /// 大頁首的書名、作者與封面；載入中動作按鈕畫骨架。
  Widget _buildDetailHeader(BuildContext context) {
    return Selector<BookDetailProvider, _DetailHeaderShape>(
      selector: (_, provider) => (
        name: provider.book.name,
        author: provider.book.author,
        cover: provider.cover,
        bookUrl: provider.book.bookUrl,
        kind: provider.book.bookKind,
        inShelf: provider.isInBookshelf,
        updatingShelf: provider.isRunning(BookDetailAction.updateBookshelf),
        changingSource: provider.isRunning(BookDetailAction.changeSource),
        local: provider.book.isLocal,
        loading: provider.isLoading,
      ),
      builder: (context, shape, _) {
        final provider = context.read<BookDetailProvider>();
        final padding = MediaQuery.paddingOf(context);
        return SliverToBoxAdapter(
          child: Stack(
            // 預覽沒有動作列時，短書名與封面仍在內容欄中央。
            fit: StackFit.passthrough,
            // 封面氛圍照整個畫面寬，伸出內容欄。
            clipBehavior: Clip.none,
            children: [
              if (BookCoverAmbience.supports(shape.cover?.url))
                Positioned(
                  left: -ReadableWidth.insetOf(context).left,
                  top: 0,
                  right: -ReadableWidth.insetOf(context).right,
                  // 書名之前完全漸隱成底色，書名與作者畫在純底色上。
                  height: padding.top + BookInfoHeader.titleTop,
                  child: BookCoverAmbience(
                    coverUrl: shape.cover?.url,
                    bookName: context.zh(shape.name),
                    bookUrl: shape.bookUrl,
                    origin: shape.cover?.origin,
                    kind: shape.kind,
                  ),
                ),
              Padding(
                padding: EdgeInsets.only(top: padding.top),
                child: BookInfoHeader(
                  book: provider.book,
                  provider: provider,
                  loading: shape.loading,
                  showPhotoView: _showPhotoView,
                  // 加入或移出還在寫時灰掉，做完才能再按。
                  onToggleBookshelf: widget.fromReader || shape.updatingShelf
                      ? null
                      : () => _handleBookshelfToggle(context, provider),
                  // 換源清單收掉後可能還在換，換完才能再開。
                  onChangeSource:
                      shape.local || widget.fromReader || shape.changingSource
                      ? null
                      : () => _showChangeSourceDialog(context, provider),
                  onShowToc: _scrollToToc,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 書名、作者與封面一進頁就畫出，載入中只有動作按鈕與頁首以下顯示
  /// 骨架；資料到了照骨架換場（[SliverSkeletonSwitcher]）換成內容。
  Widget _buildContent(BuildContext context) {
    final padding = MediaQuery.paddingOf(context);
    final slivers = [
      SliverPadding(
        padding: ReadableWidth.insetOf(context),
        sliver: SliverMainAxisGroup(
          slivers: [
            _buildDetailHeader(context),
            // 載入中骨架照這一輪開始時手上存著的書排，只畫有依據的部分；
            // 資料到了在骨架底下排好內容，照骨架換場換過去，骨架不變形。
            _buildSkeletonSwitcher(context),
            // 底部讓出浮動閱讀鈕（已含在 padding.bottom 裡）。
            SliverPadding(
              padding: EdgeInsets.only(
                bottom: padding.bottom + AppGrouped.sectionGap,
              ),
            ),
          ],
        ),
      ),
    ];
    return Selector<BookDetailProvider, int>(
      selector: (_, provider) => provider.filteredChapters.length,
      builder: (context, chapterCount, child) {
        // 捲軸在畫的時候讀位置，頁首高度先在這裡取好。
        final header = _headerExtent(context);
        return ChapterScrollbar(
          itemCount: chapterCount,
          position: () => _tocPosition(header),
          onJumpTo: (index) => _jumpToTocRow(header, index),
          labelFor: (index) =>
              context.zh(context.read<BookDetailProvider>().tocTitleAt(index)),
          padding: EdgeInsets.only(top: header, bottom: padding.bottom),
          // 目錄換了只換捲軸的資訊，清單本身沿用同一個元件。
          child: child!,
        );
      },
      child: ListenableBuilder(
        listenable: _offscreen,
        // [slivers] 是同一份，換預留範圍時內容不重建。
        builder: (_, _) => CustomScrollView(
          controller: _scrollController,
          scrollCacheExtent: _offscreen.extent,
          slivers: slivers,
        ),
      ),
    );
  }

  /// 骨架只跟載入狀態與進頁時手上的書走：資料到了換場之後，進度、搜尋與
  /// 收放卷都不重建整段內容，各自聽自己的 Selector。
  Widget _buildSkeletonSwitcher(BuildContext context) {
    return Selector<BookDetailProvider, _SkeletonShape>(
      selector: (_, provider) =>
          (loading: provider.isLoading, book: provider.skeletonBook),
      builder: (context, shape, _) {
        final book = shape.book;
        return SliverSkeletonSwitcher(
          loading: shape.loading,
          skeleton: book == null
              ? const SizedBox.shrink()
              : BookDetailSkeleton(book: book),
          builder: (context) => _buildLoadedSlivers(context),
          rows: _firstTocRows,
        );
      },
    );
  }

  /// 目錄捲軸把列放上去的位置（`jumpToItem` 的 alignment）：玻璃頁首下方。
  double _tocAlignment(double headerExtent) {
    final viewport = _scrollController.position.viewportDimension;
    return viewport <= 0 ? 0 : (headerExtent / viewport).clamp(0.0, 0.5);
  }

  /// 目錄捲軸讀的位置，和 [_jumpToTocRow] 同一個基準：照已經排好的列，
  /// 每一列跳過去時清單會停在哪（[RenderAbstractViewport.getOffsetToReveal]，
  /// 同 `jumpToItem`）反推現在停在第幾列；排好的列以外照平均列高推。
  ChapterScrollPosition? _tocPosition(double headerExtent) {
    final sliver = _tocListKey.currentContext?.findRenderObject();
    if (sliver is! RenderSliverMultiBoxAdaptor ||
        sliver.firstChild == null ||
        !_chapterListController.isAttached ||
        !_scrollController.hasClients) {
      return null;
    }
    final count = _chapterListController.numberOfItems;
    if (count == 0) return null;
    final rowExtent = _chapterListController.totalExtent / count;
    final viewport = RenderAbstractViewport.of(sliver);
    final alignment = _tocAlignment(headerExtent);
    double rowAt(double pixels) {
      int? lastIndex;
      late double lastOffset;
      for (var c = sliver.firstChild; c != null; c = sliver.childAfter(c)) {
        final index = sliver.indexOf(c);
        final offset = viewport.getOffsetToReveal(c, alignment).offset;
        if (offset > pixels) {
          return lastIndex == null
              ? index - (offset - pixels) / rowExtent
              : lastIndex +
                    (index - lastIndex) *
                        (pixels - lastOffset) /
                        (offset - lastOffset);
        }
        lastIndex = index;
        lastOffset = offset;
      }
      return lastIndex! + (pixels - lastOffset) / rowExtent;
    }

    final position = _scrollController.position;
    final last = (count - 1).toDouble();
    return (
      row: rowAt(position.pixels).clamp(0.0, last),
      end: rowAt(position.maxScrollExtent).clamp(0.0, last),
    );
  }

  /// 拖動目錄捲軸：第 [index] 列停在玻璃頁首下方；過了最後一頁就停在底。
  void _jumpToTocRow(double headerExtent, int index) {
    _cancelLocate();
    if (!_chapterListController.isAttached || !_scrollController.hasClients) {
      return;
    }
    final end = _tocPosition(headerExtent)?.end;
    if (end != null && index > end) {
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      return;
    }
    _chapterListController.jumpToItem(
      index: index,
      scrollController: _scrollController,
      alignment: _tocAlignment(headerExtent),
    );
  }

  /// 載入完成後頁首以下的內容。跟著骨架換場出現的區塊不另外淡；之後才
  /// 出現的（例如目錄搜尋沒有結果的提示）第一次出現時淡入。每一塊各自聽
  /// 自己需要的資料，換了才重建。
  List<Widget> _buildLoadedSlivers(BuildContext context) {
    if (context.read<BookDetailProvider>().sharedLink) {
      return [_buildSourceIssueSliver(context), _buildIntroSliver(context)];
    }
    return [
      _buildSourceIssueSliver(context),
      _buildDetailsSliver(context),
      _buildIntroSliver(context),
      SliverToBoxAdapter(child: SizedBox(key: _tocKey)),
      _buildTocBarSliver(context),
      _buildTocSliver(context),
    ];
  }

  Widget _buildSourceIssueSliver(BuildContext context) {
    return Selector<
      BookDetailProvider,
      ({String? message, bool loginRequired, Book? shelfBook})
    >(
      selector: (_, provider) => (
        message: provider.sourceIssueMessage,
        loginRequired: provider.loginRequired,
        shelfBook: provider.sharedShelfBook,
      ),
      builder: (context, issue, _) {
        final message = issue.message ?? '';
        if (message.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        return SliverFadeIn(
          key: const ValueKey('source-issue'),
          sliver: SliverToBoxAdapter(
            child: BookSourceIssue(
              message: message,
              action: switch (issue) {
                (shelfBook: final book?, message: _, loginRequired: _) => (
                  label: '打開',
                  // 換掉這頁：那本打開後，返回要回到搜尋結果。
                  onTap: () => unawaited(
                    Navigator.of(context).pushReplacement(
                      MaterialPageRoute<void>(
                        builder: (_) => BookDetailPage(book: book),
                      ),
                    ),
                  ),
                ),
                (loginRequired: true, message: _, shelfBook: _) => (
                  label: '登入',
                  onTap: () => unawaited(_login(context)),
                ),
                _ => null,
              },
            ),
          ),
        );
      },
    );
  }

  Widget _buildDetailsSliver(BuildContext context) {
    return Selector2<BookDetailProvider, SettingsProvider?, _BookInfoShape>(
      selector: (_, provider, settings) => (
        identity: (
          provider.book.bookUrl,
          provider.book.origin,
          provider.book.bookKind,
          provider.book.fileFingerprint,
          provider.book.charset,
        ),
        words: provider.book.bookKind == BookSourceKind.novel
            ? settings?.mineWords ?? const []
            : const [],
        originName: provider.book.originName,
        local: provider.book.isLocal,
        kind: provider.book.kind,
        wordCount: provider.book.wordCount,
        latestChapterTitle: provider.book.latestChapterTitle,
        atLatestChapter: BookInfoDetails.atLatestChapter(provider.book),
        statusLabel: provider.sourceStatusLabel,
        statusDescription: provider.sourceStatusDescription,
        healthy: provider.sourceStatusIsHealthy,
      ),
      builder: (context, shape, _) {
        final provider = context.read<BookDetailProvider>();
        return SliverFadeIn(
          key: const ValueKey('details'),
          sliver: SliverToBoxAdapter(
            child: BookInfoDetails(
              book: provider.book,
              statusChip: SourceStatusChip.of(provider),
              mineScan: shape.words.isEmpty
                  ? null
                  : MineScanRow(book: provider.book, words: shape.words),
              onShowSourceOptions: () => _showSourceOptions(
                context,
                context.read<BookDetailProvider>().book,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildIntroSliver(BuildContext context) {
    return Selector<BookDetailProvider, String>(
      selector: (_, provider) => provider.book.getShownIntro(),
      builder: (context, _, _) => SliverFadeIn(
        key: const ValueKey('intro'),
        sliver: SliverToBoxAdapter(
          child: BookInfoIntro(book: context.read<BookDetailProvider>().book),
        ),
      ),
    );
  }

  Widget _buildTocBarSliver(BuildContext context) {
    return Selector<
      BookDetailProvider,
      ({int count, int total, bool searching, bool reversed})
    >(
      selector: (_, provider) => (
        // 章數不算分卷。
        count: provider.filteredChapters
            .where((chapter) => !chapter.isVolume)
            .length,
        total: provider.tocVolumes.chapterCount,
        searching: provider.hasActiveTocSearch,
        reversed: provider.isReversed,
      ),
      builder: (context, shape, _) => SliverFadeIn(
        key: const ValueKey('toc-bar'),
        sliver: BookInfoTocBar(
          provider: context.read<BookDetailProvider>(),
          onSearch: () => _showSearchTocDialog(context),
          onLocateCurrent: () => _locateCurrentChapter(context),
        ),
      ),
    );
  }

  Widget _buildTocSliver(BuildContext context) {
    return Selector<BookDetailProvider, ({int revision, bool empty})>(
      selector: (_, provider) => (
        revision: provider.tocRevision,
        empty: provider.hasActiveTocSearch && provider.filteredChapters.isEmpty,
      ),
      builder: (context, shape, _) {
        final provider = context.read<BookDetailProvider>();
        if (shape.empty) {
          return SliverFadeIn(
            key: const ValueKey('toc-empty'),
            sliver: SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xl,
                  vertical: AppSpacing.xxxl,
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.search_off,
                      size: 44,
                      color: AppChrome.of(context).sectionText,
                    ),
                    const SizedBox(height: AppSpacing.md),
                    UiText(
                      '找不到相符章節',
                      style: AppTextStyles.bodyBase.copyWith(
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    GlassTextButton(
                      label: '清除搜尋',
                      onPressed: provider.clearTocSearch,
                      // 同目錄組標題的按鈕：在頁面底色上跟著淡入，不模糊。
                      blur: false,
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        final chapters = provider.filteredChapters;
        _oldTocSlices = _tocSlices;
        _tocSlices = {};
        return SliverFadeIn(
          key: const ValueKey('toc'),
          sliver: super_list.SuperSliverList(
            key: _tocListKey,
            listController: _chapterListController,
            delegate: SliverChildBuilderDelegate(
              (ctx, i) => KeyedSubtree(
                key: ValueKey(_tocRowId(provider, i)),
                child: LaterRow(
                  batch: _firstTocRows,
                  height: tocRowExtentOf(ctx),
                  child: _tocSlice(ctx, provider, i),
                ),
              ),
              childCount: chapters.length,
              findChildIndexCallback: (key) {
                final (:grouped, :id) =
                    (key as ValueKey<({bool grouped, int id})>).value;
                // 換了排法，上一種的編號對不上：第幾章當成第幾列，會把舊的列
                // 搬到很後面，多建出中間那些列。
                if (grouped != provider.groupsVolumes) return null;
                if (grouped) return provider.displayRowOf(id);
                return id < chapters.length ? id : null;
              },
            ),
          ),
        );
      },
    );
  }

  /// 清單拿什麼認目錄的第 [row] 列。照卷排時認章節：收放卷後底下的列只是換了
  /// 位置，整列搬過去。其他時候認第幾列：換倒序、搜尋時看得到的每一列都換成
  /// 別章，留著那一列只換字，不必整列拆掉重做。
  static ({bool grouped, int id}) _tocRowId(
    BookDetailProvider provider,
    int row,
  ) => provider.groupsVolumes
      ? (grouped: true, id: provider.displayPositionAt(row))
      : (grouped: false, id: row);

  /// 目錄這次建出來的列與上次的，照章節的位置記。分卷展開、收完時底下的列只是
  /// 換了位置，樣子沒變的沿用原來那一個：清單整列搬過去，不重建（ADR 0037）。
  Map<int, (_TocSliceLook, Widget)> _tocSlices = {};
  Map<int, (_TocSliceLook, Widget)> _oldTocSlices = {};

  /// 目錄的第 [row] 列。
  Widget _tocSlice(BuildContext context, BookDetailProvider provider, int row) {
    final count = provider.filteredChapters.length;
    final position = provider.displayPositionAt(row);
    final volume = provider.groupsVolumes
        ? provider.tocVolumes.volumeAt(position)
        : -1;
    final look = (
      chapter: provider.filteredChapters[row],
      // 章節會就地改章名、改成買過，同一個物件也要看。
      title: provider.tocTitleAt(row),
      locked: provider.filteredChapters[row].isLocked,
      volumes: provider.tocVolumes,
      volume: volume,
      first: row == 0,
      last: row == count - 1,
      // 正在動的那一段接圓角要看在第幾列。
      place: provider.movingRowsOf(volume) == null ? null : (row, count),
    );
    final kept = _tocSlices[position] ?? _oldTocSlices[position];
    final slice = kept != null && kept.$1 == look
        ? kept.$2
        : _drawTocSlice(provider, look, position);
    _tocSlices[position] = (look, slice);
    return slice;
  }

  /// 短卷開始收起時列數與順序都沒變，卷名和卷內各章也要接上動作。只看這一列的
  /// 變化，逐幀的高度和圓角交給 [RowMotion]。這一列會跟著章節換位置，在第幾列
  /// 畫的時候才問；沿用時整份清單可能已經換過一份（沒有結果的搜尋清掉後），
  /// 點擊一律從這一列自己的位置出發。
  Widget _drawTocSlice(
    BookDetailProvider provider,
    _TocSliceLook look,
    int position,
  ) {
    final chapter = look.chapter;
    final volume = look.volume;
    return Selector<
      BookDetailProvider,
      ({bool current, String? hidden, bool collapsed, int? moving})
    >(
      selector: (_, p) => (
        current: p.book.chapterIndex == chapter.index,
        hidden: p.hiddenTocTitle(position),
        collapsed: p.isVolumeCollapsed(position),
        moving: p.movingRowsOf(volume),
      ),
      builder: (ctx, shape, _) {
        final row = provider.displayRowOf(position);
        if (row == null) return const SizedBox.shrink();
        final count = provider.filteredChapters.length;
        final head = chapter.isVolume ? null : shape.moving;
        final below = chapter.isVolume ? shape.moving : null;
        final index = position - volume - 1;
        return _volumeMotion.reveal(
          volume,
          index: index,
          head: head,
          rounded: head != null && row - index + head >= count,
          child: GroupedSliceItem(
            index: look.first ? 0 : 1,
            count: (look.first ? 0 : 1) + (look.last ? 1 : 2),
            tail: below != null && row + below == count - 1
                ? _volumeMotion.tailOf(position)
                : null,
            child: ConstrainedBox(
              // 和閱讀器的目錄同一個列高（扣掉另外畫的分隔線）。
              constraints: BoxConstraints(
                minHeight: tocRowExtentOf(ctx) - AppGlass.hairline,
              ),
              child: bookTocRow(
                ctx,
                provider,
                row,
                volumeMotion: _volumeMotion,
                onOpen: (chapter) => _openChapter(ctx, provider, chapter),
                onToggleVolume: (title, position) =>
                    _toggleVolume(title, provider, position),
              ),
            ),
          ),
        );
      },
    );
  }

  /// [title] 是分卷那一列。
  void _toggleVolume(
    BuildContext title,
    BookDetailProvider provider,
    int position,
  ) {
    _cancelLocate();
    final opening = provider.isVolumeCollapsed(position);
    final chapters = provider.tocVolumes.countOf(position);
    final head = math.min(chapters, RowMotion.headRows(context, title: title));
    final moving = _volumeMotion.run(
      context,
      position,
      opening: opening,
      whole: () => head == chapters,
      onDone: () {
        if (!mounted || provider.movingRowsOf(position) == null) return;
        final row = provider.filteredChapters.indexOf(
          provider.allChapters[position],
        );
        if (!opening && row >= 0) {
          RowMotion.forgetRows(
            _chapterListController,
            _scrollController,
            first: row + 1,
            count: head,
          );
        }
        provider.finishVolume(position);
      },
    );
    provider.toggleVolume(position, moving: moving ? head : null);
  }

  /// 點了目錄的一章：付費章節不開，只提示（ADR 0057）；從閱讀器開的詳情
  /// 帶章節回去，否則開閱讀器。
  void _openChapter(
    BuildContext context,
    BookDetailProvider provider,
    BookChapter chapter,
  ) {
    if (chapter.isLocked) {
      AppNotice.of(context).show(lockedChapterNotice);
    } else if (widget.fromReader) {
      Navigator.of(context).pop(chapter.url);
    } else {
      _navigateToReader(
        context,
        provider.book,
        ReaderOpenTarget.chapterStart(chapter.index),
        provider.allChapters,
      );
    }
  }

  Widget _buildLoadError(BuildContext context) {
    final provider = context.read<BookDetailProvider>();
    final padding = MediaQuery.paddingOf(context);
    return Padding(
      padding: EdgeInsets.only(top: padding.top, bottom: padding.bottom),
      child: AppStateView(
        icon: Icons.error_outline_rounded,
        title: '書籍載入失敗',
        description: provider.loadErrorMessage,
        tone: AppStateTone.error,
        actions: [
          AppStateAction(
            label: '重試',
            icon: Icons.refresh_rounded,
            onPressed: provider.retryInitialization,
          ),
        ],
      ),
    );
  }

  PreferredSizeWidget _buildHeader(BuildContext context) {
    return PreferredSize(
      // Selector 不是 PreferredSizeWidget：高度照玻璃頁首自己的算法。
      preferredSize: const GlassNavHeader().preferredSize,
      // 點下去那一格要建整頁的骨幹，下一格建資訊與簡介；頁首等到頁面露出來的
      // 那一格（ADR 0037 策略一）。
      child: AfterHiddenFrame.untilShown(
        // 先佔滿頁首的高度，內容不必在露出來那一格往下移、再排一次。
        placeholder: const SizedBox.expand(),
        child: Selector<BookDetailProvider, _NavHeaderShape>(
          selector: (_, provider) => (
            failed: provider.worldState == BookDetailWorldState.unavailable,
            ready: provider.hasReadyWorld,
            name: provider.book.name,
            cover: provider.cover?.url,
            local: provider.book.isLocal,
            inShelf: provider.isInBookshelf,
            canUpdate: provider.book.canUpdate,
            kind: provider.book.bookKind,
            checkingUpdate: provider.isRunning(BookDetailAction.checkUpdate),
            changingSource: provider.isRunning(BookDetailAction.changeSource),
            clearingContent: provider.isRunning(BookDetailAction.clearContent),
          ),
          builder: (context, shape, _) => _buildNavHeader(context, shape),
        ),
      ),
    );
  }

  Widget _buildNavHeader(BuildContext context, _NavHeaderShape shape) {
    final background = AppChrome.of(context).groupedBackground;
    final onlineShelfBook = !shape.local && shape.inShelf;
    GlassNavHeader header(Color background) => GlassNavHeader(
      backgroundColor: background,
      titleWidget: ValueListenableBuilder<bool>(
        valueListenable: _titleCollapsed,
        // 書名一進頁就畫在大頁首裡，捲上去之後才由頁首標題接手。
        builder: (context, collapsed, _) => NavHeaderTitle(
          shape.failed ? '書籍詳情' : context.zh(shape.name),
          translate: shape.failed,
          visible: collapsed || shape.failed,
        ),
      ),
      actions: [
        // 匯出進度只換選單這一顆，不通知整頁（ADR 0018）。
        ValueListenableBuilder<double?>(
          valueListenable: _exportProgress,
          builder: (context, exportProgress, _) => GlassMenuButton<_MenuAction>(
            enabled: shape.ready,
            onSelected: (v) => _handleMenuSelection(context, v),
            // 每一項都在；這本書用不到的灰掉（ADR 0059）。
            entriesBuilder: (ctx) => [
              GlassMenuItem(
                value: _MenuAction.checkUpdate,
                label: shape.checkingUpdate ? '正在檢查更新…' : '檢查更新',
                icon: Icons.update_rounded,
                // 換源途中查的是換掉的那本，查了也不算。
                enabled:
                    !shape.local &&
                    !shape.checkingUpdate &&
                    !shape.changingSource,
              ),
              GlassMenuItem(
                value: _MenuAction.autoUpdate,
                label: '自動檢查更新',
                icon: Icons.autorenew_rounded,
                checked: onlineShelfBook && shape.canUpdate,
                toggle: true,
                enabled: onlineShelfBook,
              ),
              // 文字書與漫畫在書架上整本自動下載（ADR 0008），只有有聲書的音訊
              // 要自己選範圍下載（ADR 0055）。
              GlassMenuItem(
                value: _MenuAction.download,
                label: '下載音訊',
                icon: Icons.download_rounded,
                enabled: shape.kind == BookSourceKind.audio,
              ),
              const GlassMenuItem(
                value: _MenuAction.changeCover,
                label: '換封面',
                icon: Icons.image_outlined,
              ),
              // 漫畫是圖、有聲書是音訊，沒有文字可以匯出（ADR 0055、0052）。
              GlassMenuItem(
                value: _MenuAction.export,
                label: exportProgress == null
                    ? '匯出全書'
                    : '正在匯出 ${(exportProgress * 100).round()}%',
                icon: Icons.ios_share_rounded,
                enabled:
                    shape.kind == BookSourceKind.novel &&
                    exportProgress == null,
              ),
              const GlassMenuItem(
                value: _MenuAction.edit,
                label: '編輯資訊',
                icon: Icons.edit_outlined,
              ),
              GlassMenuItem(
                value: _MenuAction.clearContent,
                label: switch (shape.kind) {
                  BookSourceKind.audio => '清除已下載的音訊',
                  BookSourceKind.comic => '清除已下載的漫畫',
                  _ => '清除已下載的正文',
                },
                icon: Icons.delete_sweep_outlined,
                destructive: true,
                enabled: onlineShelfBook && !shape.clearingContent,
              ),
            ],
          ),
        ),
      ],
    );
    // 沒有封面氛圍時漸隱帶維持正常濃度；有的話跟著捲動由透明恢復。
    if (shape.failed || !BookCoverAmbience.supports(shape.cover)) {
      return header(background);
    }
    return ValueListenableBuilder<double>(
      valueListenable: _headerOpacity,
      builder: (context, opacity, _) =>
          header(background.withValues(alpha: opacity)),
    );
  }

  Future<void> _handleMenuSelection(
    BuildContext context,
    _MenuAction action,
  ) async {
    final provider = context.read<BookDetailProvider>();
    switch (action) {
      case _MenuAction.checkUpdate:
        await _handleCheckUpdate(context, provider);
      case _MenuAction.autoUpdate:
        final result = await provider.setCanUpdate(!provider.book.canUpdate);
        if (!context.mounted) return;
        AppNotice.of(context).show(result.message);
      case _MenuAction.download:
        unawaited(_showDownloadSheet(context, provider));
      case _MenuAction.export:
        await _handleExport(context, provider);
      case _MenuAction.edit:
        _showEditBookInfoDialog(context, provider);
      case _MenuAction.changeCover:
        _showChangeCoverSheet(context, provider);
      case _MenuAction.clearContent:
        await _handleClearContent(context, provider);
    }
  }

  void _scrollToToc() {
    final tocContext = _tocKey.currentContext;
    if (tocContext == null || !_scrollController.hasClients) return;
    final target = tocContext.findRenderObject();
    if (target == null) return;
    final viewport = RenderAbstractViewport.maybeOf(target);
    if (viewport == null) return;
    final position = _scrollController.position;
    // 目錄組標題停在玻璃頁首下方。
    final offset =
        (viewport.getOffsetToReveal(target, 0).offset - _headerExtent(context))
            .clamp(position.minScrollExtent, position.maxScrollExtent);
    _scrollController.animateTo(
      offset,
      duration: AppMotion.scroll,
      curve: AppMotion.scrollCurve,
    );
  }

  Future<void> _handleBookshelfToggle(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final notices = AppNotice.of(context);
    // 加入或移出還在進行時，不再跳出反向操作的確認框。
    if (provider.isRunning(BookDetailAction.updateBookshelf)) return;
    if (provider.isInBookshelf) {
      final confirmed = await confirmRemoveFromShelf(context, [provider.book]);
      if (!confirmed || !context.mounted) return;
      final result = await provider.setInBookshelf(false);
      if (!context.mounted) return;
      notices.show(result.message);
      if (result.success && context.mounted) {
        Navigator.of(context).pop();
      }
      return;
    }

    final result = await provider.setInBookshelf(true);
    if (!context.mounted) return;
    notices.show(result.message);
  }

  Future<void> _handleCheckUpdate(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final result = await provider.checkForUpdates();
    if (!context.mounted) return;
    AppNotice.of(context).show(result.message);
  }

  Future<BookDetailCacheStatus?> _readCacheStatus(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    try {
      await provider.refreshCacheStatus();
      return provider.cacheStatus;
    } catch (error, stack) {
      if (context.mounted) {
        AppNotice.of(context).show(failureMessage('查詢下載內容', error, stack));
      }
      return null;
    }
  }

  Future<void> _handleExport(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    if (provider.totalChapterCount == 0) {
      AppNotice.of(context).show('沒有可匯出的章節');
      return;
    }
    final status = await _readCacheStatus(context, provider);
    if (!context.mounted || status == null) return;
    // 缺正文時先問，答應了才補抓；不缺的不找書源，書源刪了也照樣匯出。
    // 付費還沒買的匯出跳過，總數與缺的都不算它們。
    final missing = status.exportMissingCount;
    final fetchMissingRemote = !provider.book.isLocal && missing > 0;
    if (fetchMissingRemote) {
      final total = status.exportableChapterCount;
      final confirmed = await showAppConfirm(
        context: context,
        title: '匯出可能不完整',
        message: '共 $total 章，還缺 $missing 章正文。',
        confirmLabel: '補抓並匯出',
      );
      if (!context.mounted || !confirmed) return;
    }

    // 補抓缺少的正文可能要好幾分鐘：選單顯示進度，期間不能再匯出一次。
    if (_exportProgress.value != null) return;
    _exportProgress.value = 0;
    try {
      final book = provider.book;
      final ruleDao = getIt<ReplaceRuleDao>();
      final rules = [
        ...await ruleDao.getEnabledForBook(book.name, book.origin),
      ];
      // 跑太久的規則照閱讀器停用，之後的章不再帶它。
      final result = await ExportBookService().exportToTxt(
        book,
        present: (chapter, raw) => ReaderContentTransformer.exportChapter(
          book: book,
          chapter: chapter,
          rawContent: raw,
          enabledRules: rules,
          onRuleTimedOut: (rule) {
            rules.removeWhere((candidate) => candidate.id == rule.id);
            unawaited(ruleDao.updateEnabled(rule.id, false));
          },
        ),
        fetchMissingRemote: fetchMissingRemote,
        onProgress: (progress) {
          if (mounted) _exportProgress.value = progress;
        },
      );
      if (!context.mounted) return;
      AppNotice.of(context).show(exportResultNotice(result));
    } catch (e) {
      if (!context.mounted) return;
      AppNotice.of(context).show(failureMessage('匯出', e));
    } finally {
      if (mounted) _exportProgress.value = null;
      // 本地 EPUB 匯出前可能重轉、換了目錄與進度（匯出失敗也可能已經換
      // 了）：照資料庫重讀，之後開閱讀器才帶新目錄。
      if (mounted && provider.book.isLocal) {
        await provider.reloadAfterReading();
      }
    }
  }

  Future<void> _showDownloadSheet(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final choice = await showAppActionSheet<String>(
      context: context,
      title: '下載音訊',
      actions: const [
        AppSheetAction(
          label: '從這一集起下載到結尾',
          value: 'from_current',
          icon: Icons.vertical_align_bottom_outlined,
        ),
        AppSheetAction(
          label: '從這一集起下載後 10 集',
          value: 'next_10',
          icon: Icons.keyboard_arrow_down_outlined,
        ),
        AppSheetAction(
          label: '從這一集起下載後 50 集',
          value: 'next_50',
          icon: Icons.keyboard_double_arrow_down_outlined,
        ),
        // 已下載的集會跳過，所以不另放「下載全部未下載的」。
        AppSheetAction(
          label: '下載全部',
          value: 'all',
          icon: Icons.library_books_outlined,
        ),
        AppSheetAction(
          label: '指定範圍',
          value: 'range',
          icon: Icons.tune_outlined,
        ),
      ],
    );
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case 'from_current':
        unawaited(_queueDownload(context, provider.queueDownloadFromCurrent()));
      case 'next_10':
        unawaited(_queueDownload(context, provider.queueDownloadNext(10)));
      case 'next_50':
        unawaited(_queueDownload(context, provider.queueDownloadNext(50)));
      case 'all':
        unawaited(_queueDownload(context, provider.queueDownloadAll()));
      case 'range':
        _showDownloadRangeDialog(context, provider);
    }
  }

  /// 清掉這本書已下載的正文與插圖，書架自動下載重抓（ADR 0008、0050）：
  /// 插圖功能之前存的章，要這樣才補得到圖。
  Future<void> _handleClearContent(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final notices = AppNotice.of(context);
    final status = await _readCacheStatus(context, provider);
    if (!context.mounted || status == null) return;
    // 有聲書的音訊由使用者自己下載，清掉不會自動抓回來（ADR 0055）。
    final kind = provider.book.bookKind;
    final audio = kind == BookSourceKind.audio;
    final comic = kind == BookSourceKind.comic;
    if (!status.hasContentCache) {
      notices.show(switch (kind) {
        BookSourceKind.audio => '這本書還沒有下載的音訊',
        BookSourceKind.comic => '這本書還沒有下載的漫畫',
        _ => '這本書還沒有下載的正文',
      });
      return;
    }
    final count = status.completeCount;
    final title = switch (kind) {
      _ when status.onlyPartial => '清除尚未完成的下載檔？',
      _ when count == 0 => '清除這本書的離線檔案？',
      BookSourceKind.audio => '清除下載的 $count 集音訊？',
      BookSourceKind.comic => '清除下載的 $count 話漫畫？',
      _ => '清除下載的 $count 章正文？',
    };
    final size = formatMegabytes(status.contentBytes);
    final parts = status.partialBytes;
    final usage = switch (parts) {
      0 when status.onlyPartial => '目前只有未完成的空檔案。',
      null when !audio && !comic => '共 $size，包含插圖。',
      null => '共 $size。',
      _ when status.onlyPartial => '共 $size。',
      0 => '共 $size，另有未完成的空檔案。',
      _ => '共 $size，含未完成檔案 ${formatMegabytes(parts)}。',
    };
    final confirmed = await showAppConfirm(
      context: context,
      title: title,
      message: audio
          ? '$usage一併取消排隊和下載中的集數。保留收聽進度，離線收聽需重新下載。'
          : '$usage保留閱讀進度、書籤與標註。書架會自動重新下載，可能使用行動網路。',
      confirmLabel: '清除',
    );
    if (!confirmed || !context.mounted) return;
    final result = await provider.clearStoredContent();
    if (!context.mounted) return;
    notices.show(result.message);
  }

  Future<void> _queueDownload(
    BuildContext context,
    Future<StorageDownloadQueueResult> task,
  ) async {
    final result = await task;
    if (!context.mounted) return;
    AppNotice.of(context).show(result.message);
  }

  void _showDownloadRangeDialog(
    BuildContext context,
    BookDetailProvider provider,
  ) {
    String? errorMessage;
    showStatefulAppAlert<void>(
      context: context,
      fieldTexts: [
        '${provider.book.chapterIndex + 1}',
        '${provider.totalChapterCount}',
      ],
      builder: (ctx, setDialogState, fields) {
        void confirm() {
          if (!fields.every((field) => field.isFilled)) return;
          final startValue = int.tryParse(fields[0].text.trim());
          final endValue = int.tryParse(fields[1].text.trim());
          if (startValue == null ||
              endValue == null ||
              startValue <= 0 ||
              endValue < startValue) {
            setDialogState(() => errorMessage = '請輸入有效的集數範圍');
            return;
          }
          Navigator.pop(ctx);
          _queueDownload(
            context,
            provider.queueDownloadRange(startValue - 1, endValue - 1),
          );
        }

        return FilledTextBuilder.all(
          controllers: fields,
          builder: (context, filled) => AppAlert<bool>(
            title: '指定下載範圍',
            // 錯誤寫在對話框裡；頁面的 SnackBar 會被對話框的遮罩蓋住。
            message: errorMessage,
            // 第一格的完成鍵跳到下一格，最後一格的完成鍵就是「加入佇列」。
            content: AlertGroupedCard(
              rows: [
                GroupedTextFieldRow(
                  label: '從第幾集',
                  controller: fields[0],
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.next,
                ),
                GroupedTextFieldRow(
                  label: '到第幾集',
                  controller: fields[1],
                  keyboardType: TextInputType.number,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => confirm(),
                ),
              ],
            ),
            actions: [
              const AppAlertAction(label: '取消', value: false),
              AppAlertAction(label: '加入佇列', value: true, enabled: filled),
            ],
            onAction: (confirmed) => confirmed ? confirm() : Navigator.pop(ctx),
          ),
        );
      },
    );
  }

  /// 定位目前閱讀章節：目錄清掉搜尋、改回正序、展開那一卷，捲到目前這章。
  /// 目標就在畫面附近時照舊捲過去；離得遠或清單會換時，先蓋上頁面底色，
  /// 蓋滿才換清單、跳過去，再掀開（ADR 0037「清單原地定位」）。系統關閉
  /// 動畫時直接跳。
  Future<void> _locateCurrentChapter(BuildContext context) async {
    if (_locating) return;
    _cancelLocate();
    final provider = context.read<BookDetailProvider>();
    final still = MediaQuery.disableAnimationsOf(context);
    if (still || !_locateNeedsCover(provider)) {
      final request = _locateRequest;
      provider.resetTocViewForCurrentChapter();
      await WidgetsBinding.instance.endOfFrame;
      if (context.mounted && request == _locateRequest) {
        _scrollToCurrent(context, provider, animate: !still);
      }
      return;
    }
    _locating = true;
    if (await _coverContent()) {
      // 換清單、跳、畫出新的列各在一幀，都在蓋滿時做完。
      _contentCovered.value = true;
      provider.resetTocViewForCurrentChapter();
      await _nextFrame();
      if (context.mounted) {
        _scrollToCurrent(context, provider, animate: false);
      }
      await _nextFrame();
    }
    if (!mounted) return;
    _contentCovered.value = false;
    try {
      await _locateCover.reverse().orCancel;
    } on TickerCanceled {
      // 頁面拆掉了。
    }
    _locating = false;
  }

  /// 要不要蓋上才定位：清單會換（有搜尋、倒序、那一卷收著），或目前這章
  /// 離畫面上的列超過一個畫面。不在目錄裡（含空目錄）不蓋，照舊提示。
  bool _locateNeedsCover(BookDetailProvider provider) {
    final chapterIndex = provider.book.chapterIndex;
    if (!provider.allChapters.any((c) => c.index == chapterIndex)) {
      return false;
    }
    if (provider.hasActiveTocSearch || provider.isReversed) return true;
    final index = provider.displayIndexForChapter(chapterIndex);
    final range = _chapterListController.isAttached
        ? _chapterListController.visibleRange
        : null;
    if (index < 0 || range == null) return true;
    final (first, last) = range;
    final span = last - first + 1;
    return index < first - span || index > last + span;
  }

  /// 頁面底色淡入到蓋滿。途中開始捲動（改成淡回）或頁面拆掉時為 false。
  Future<bool> _coverContent() async {
    try {
      await _locateCover.forward().orCancel;
    } on TickerCanceled {
      return false;
    }
    // 下一幀開頭才換清單：重的工作不落在顏色還在變的那一幀，也不接在它
    // 畫完之後拖慢下一幀。
    await _nextFrame();
    return mounted && _locateCover.isCompleted;
  }

  /// 下一幀開始、建畫面之前。
  Future<void> _nextFrame() {
    final started = Completer<void>();
    WidgetsBinding.instance.scheduleFrameCallback((_) => started.complete());
    return started.future;
  }

  /// 改點卷名、捲動或拖捲軸時停止定位。正在蓋上的底色照原速淡回。
  void _cancelLocate() {
    _locateRequest++;
    _chapterScroll.stop();
    if (_locateCover.status == AnimationStatus.forward) {
      unawaited(_locateCover.reverse());
    }
  }

  bool _onScrollStart(ScrollStartNotification notification) {
    if (notification.depth == 0 && notification.dragDetails != null) {
      _cancelLocate();
    }
    return false;
  }

  /// 目錄捲到目前這章，停在玻璃頁首下方一點；不在目錄裡就提示。
  void _scrollToCurrent(
    BuildContext context,
    BookDetailProvider provider, {
    required bool animate,
  }) {
    if (!_scrollController.hasClients) return;
    final index = provider.displayIndexForChapter(provider.book.chapterIndex);
    if (index < 0) {
      AppNotice.of(context).show('目前這一章不在目錄裡');
      return;
    }
    if (!_chapterListController.isAttached) return;
    final viewport = _scrollController.position.viewportDimension;
    // 章節停在玻璃頁首下方一點，不被頁首蓋住。
    final alignment = viewport <= 0
        ? 0.12
        : ((_headerExtent(context) + AppSpacing.xl) / viewport).clamp(0.0, 0.5);
    if (animate) {
      _scrollToNearbyChapter(provider, index, alignment);
    } else {
      _chapterListController.jumpToItem(
        index: index,
        scrollController: _scrollController,
        alignment: alignment,
      );
    }
  }

  /// 清單的 animateToItem 不能中止，收卷後還會繼續查舊的列號。
  /// 跟捲軸一樣照排好的列算位置。目標還在畫面外，先按最靠近它的列高推算，
  /// 一排到就用它自己的位置。
  void _scrollToNearbyChapter(
    BookDetailProvider provider,
    int index,
    double alignment,
  ) {
    final sliver = _tocListKey.currentContext?.findRenderObject();
    if (sliver is! RenderSliverMultiBoxAdaptor) return;
    final position = _scrollController.position;
    if (position.minScrollExtent == position.maxScrollExtent) return;
    final start = position.pixels;
    final revision = provider.tocRevision;
    void tick() {
      final first = sliver.firstChild;
      if (!sliver.attached ||
          first == null ||
          provider.tocRevision != revision) {
        _chapterScroll.stop();
        return;
      }
      var anchor = first;
      while (sliver.indexOf(anchor) < index) {
        final next = sliver.childAfter(anchor);
        if (next == null) break;
        anchor = next;
      }
      final viewport = RenderAbstractViewport.of(sliver);
      final offset = viewport.getOffsetToReveal(anchor, alignment).offset;
      final target =
          offset + (index - sliver.indexOf(anchor)) * anchor.size.height;
      final end = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      final t = AppMotion.scrollCurve.transform(_chapterScroll.value);
      final pixels = start + (end - start) * t;
      if (pixels != position.pixels) position.jumpTo(pixels);
    }

    _chapterScroll.addListener(tick);
    _chapterScroll.forward(from: 0).whenCompleteOrCancel(() {
      _chapterScroll.removeListener(tick);
    });
  }

  void _showPhotoView(BuildContext context, String url, String origin) {
    final ImageProvider image;
    if (url.startsWith('local://')) {
      image = FileImage(File(url.replaceFirst('local://', '')));
    } else if (url.startsWith('file://')) {
      image = FileImage(File(Uri.parse(url).toFilePath()));
    } else {
      image = SourceCoverImage(url, origin);
    }
    Navigator.push(
      context,
      ZoomableImageViewer.route(image, showBackButton: true),
    );
  }

  /// 目錄要登入才讀得到：開書源的登入，登入資料變了就重新載入。
  Future<void> _login(BuildContext context) async {
    final provider = context.read<BookDetailProvider>();
    final source = provider.currentSource;
    if (source == null) return;
    final changed = await openSourceLogin(context, source);
    if (changed && context.mounted) await provider.retryInitialization();
  }

  Future<void> _showSourceOptions(BuildContext context, Book b) async {
    final provider = context.read<BookDetailProvider>();
    final source = provider.currentSource;
    final chrome = AppChrome.of(context);
    final action = await showAppAlert<String>(
      context: context,
      title: b.originName,
      translateTitle: false,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          UiText(
            '狀態：${provider.sourceStatusLabel}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: AppSpacing.xs),
          ClauseText(
            provider.sourceStatusDescription,
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.sm),
          UiText(
            b.origin,
            translate: false,
            textAlign: TextAlign.center,
            style: TextStyle(color: chrome.sectionText),
          ),
        ],
      ),
      actions: [
        AppAlertAction(label: '詳情', value: 'detail', enabled: source != null),
        AppAlertAction(label: '除錯', value: 'debug', enabled: source != null),
        const AppAlertAction(label: '關閉', value: 'close'),
      ],
    );
    if (source == null || !context.mounted) return;
    if (action == 'detail') {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SourceEditorPage(source: source)),
      );
    } else if (action == 'debug') {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SourceDebugPage(source: source, debugKey: b.name),
        ),
      );
    } else {
      return;
    }
    // 編輯或除錯改的書源只寫進資料庫；返回動畫播完再重讀，下次進編輯頁
    // 才不會帶著舊規則（ADR 0018）。
    if (!mounted) return;
    await TransitionSettled.uncovered(this.context);
    if (mounted) await provider.reloadSource();
  }

  Future<void> _navigateToReader(
    BuildContext context,
    Book b,
    ReaderOpenTarget openTarget,
    List<BookChapter> initialChapters,
  ) async {
    final provider = context.read<BookDetailProvider>();
    await Navigator.push(
      context,
      BookOpenRoute(
        book: b,
        openTarget: openTarget,
        initialChapters: initialChapters,
      ),
    );
    // 閱讀器改的進度、加入書架與換源都只寫進資料庫；回來時照資料庫重新
    // 顯示。返回動畫播完才重建，不和返回疊在一起（ADR 0018）。閱讀器裡
    // 換源是換掉閱讀器那一頁，這時這裡就收到結果，但上面還蓋著新的閱讀
    // 器，同樣等它關掉。
    if (!mounted) return;
    await TransitionSettled.uncovered(this.context);
    if (mounted) await provider.reloadAfterReading();
  }

  void _showChangeSourceDialog(BuildContext context, BookDetailProvider p) {
    if (p.book.isLocal) return;
    AppBottomSheet.showCustom(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ChangeSourceSheet(book: p.book, detailProvider: p),
    );
  }

  Future<void> _showSearchTocDialog(BuildContext context) {
    final provider = context.read<BookDetailProvider>();
    return showTocSearchDialog(
      context,
      initial: provider.tocSearchQuery,
      onChanged: provider.setSearchQuery,
    );
  }

  /// 編輯書籍資訊：底部面板裡三組欄位，頁首右邊「儲存」。沒改任何欄位時
  /// 返回、叉叉、點面板外面、往下拉都直接收起；改過就先問「放棄這次的
  /// 修改？」（[DiscardChangesScope]）；儲存中連返回也擋住。儲存失敗的
  /// 原因用提示框說，捲到哪裡都看得到；書已在別台移出書架時用底部提示說，
  /// 面板與打的字留著。
  void _showEditBookInfoDialog(BuildContext context, BookDetailProvider p) {
    var saving = false;
    p.beginInfoEdit();
    final initialTexts = [
      p.book.name,
      p.book.author,
      // 預填畫面上看到的內容（使用者改過的優先）。
      p.book.getShownIntro(),
      p.book.customCoverUrl ?? p.book.coverUrl ?? '',
      p.book.kind ?? '',
      p.book.originName,
      p.book.tocUrl,
    ];
    AppBottomSheet.showCustom<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => TextControllersScope(
        initialTexts: initialTexts,
        builder: (ctx, fields) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            final [n, a, i, c, k, sourceName, toc] = fields;
            GroupedTextFieldRow field(
              String label,
              TextEditingController controller,
            ) => GroupedTextFieldRow(
              label: label,
              controller: controller,
              maxLines: 1,
              minLines: 1,
            );
            Future<void> save() async {
              if (saving) return;
              setSheetState(() => saving = true);
              final result = await p.updateBookInfo(
                n.text,
                a.text,
                i.text,
                c.text,
                kind: k.text,
                originName: sourceName.text,
                tocUrl: toc.text,
              );
              if (!ctx.mounted) return;
              if (result.success) {
                Navigator.pop(ctx);
                return;
              }
              setSheetState(() => saving = false);
              if (result.bookRemoved) {
                AppNotice.of(ctx).show(result.message);
                return;
              }
              await showAppAlert<void>(
                context: ctx,
                title: result.message,
                actions: const [AppAlertAction(label: '關閉', value: null)],
              );
            }

            // 改到哪個欄位都重算有沒有改過；面板本體不跟著重畫。
            return ListenableBuilder(
              listenable: Listenable.merge(fields),
              child: IgnorePointer(
                ignoring: saving,
                child: AppBottomSheet(
                  title: '編輯書籍資訊',
                  // 書名沒有字時存不了，按鈕先灰著。
                  trailing: FilledTextBuilder(
                    controller: n,
                    builder: (context, filled) => GlassTextButton(
                      label: saving ? '儲存中…' : '儲存',
                      emphasized: true,
                      onPressed: saving || !filled ? null : save,
                    ),
                  ),
                  children: [
                    GroupedSection(
                      children: [
                        field('書名', n),
                        field('作者', a),
                        field('分類', k),
                      ],
                    ),
                    GroupedSection(
                      children: [
                        field('封面', c),
                        field('來源名稱', sourceName),
                        field('目錄 URL', toc),
                      ],
                    ),
                    GroupedSection(
                      children: [
                        GroupedRow(title: '簡介', showChevron: false),
                        GroupedTextFieldRow(
                          controller: i,
                          minLines: 3,
                          maxLines: 8,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              builder: (ctx, sheet) => DiscardChangesScope(
                dirty: fields.indexed.any(
                  (entry) => entry.$2.text != initialTexts[entry.$1],
                ),
                blocked: saving,
                child: sheet!,
              ),
            );
          },
        ),
      ),
    );
  }

  void _showChangeCoverSheet(BuildContext context, BookDetailProvider p) =>
      AppBottomSheet.showCustom(
        context: context,
        isScrollControlled: true,
        builder: (ctx) => ChangeNotifierProvider.value(
          value: p,
          child: ChangeCoverSheet(bookName: p.book.name, author: p.book.author),
        ),
      );
}
