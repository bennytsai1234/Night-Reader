import 'dart:async';
import 'dart:io';

import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/replace_rule/replace_rule_deadline.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';

import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:provider/provider.dart';
import 'package:super_sliver_list/super_sliver_list.dart' as super_list;
import 'package:night_reader/shared/widgets/book/source_cover_image.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/change_cover_sheet.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/book_detail/widgets/book_shelf_metadata_sheet.dart';
import 'package:night_reader/core/models/recommendation/reading_status.dart';
import 'package:night_reader/features/recommendation/reading_status_actions.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/models/book/book_reading_state.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/content_quality/chapter_integrity_service.dart';
import 'package:night_reader/core/content_quality/content_quality.dart';
import 'package:night_reader/features/content_quality/book_quality_card.dart';
import 'package:night_reader/features/content_quality/chapter_repair_sheet.dart';
import 'package:night_reader/core/backup/export_book_service.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/source_debug_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';

import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/book/toc_search_dialog.dart';
import 'package:night_reader/shared/widgets/text/clause_text.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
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
import 'widgets/change_source_sheet.dart';
import 'widgets/page_color_cover.dart';

import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart'
    show formatMegabytes;

class BookDetailPage extends StatefulWidget {
  final Book? book;
  final AggregatedSearchBook? searchBook;

  /// 從閱讀器的「更多」開啟：閱讀鈕與點目錄回到原本的閱讀器（點章節時以
  /// 章節網址為結果 pop：這裡的目錄可能比閱讀器手上的新，序號對不上），
  /// 不另開一個閱讀器；加入／移出書架與換源留給
  /// 閱讀器自己處理，這裡不顯示，免得刪掉正在讀的正文或換掉書。
  final bool fromReader;

  const BookDetailPage({
    super.key,
    this.book,
    this.searchBook,
    this.fromReader = false,
  }) : assert(book != null || searchBook != null);

  @override
  State<BookDetailPage> createState() => _BookDetailPageState();
}

enum _MenuAction {
  readingStatus,
  checkUpdate,
  autoUpdate,
  download,
  changeCover,
  refreshCover,
  export,
  edit,
  shelfMetadata,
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
  bool refreshingCover,
});

/// 大頁首（書名、作者、封面、動作按鈕）看的書。
typedef _DetailHeaderShape = ({
  String name,
  String author,
  String? cover,
  String origin,
  String bookUrl,
  BookSourceKind kind,
  bool inShelf,
  bool local,
  bool loading,
});

/// 頁首以下的資訊分組（來源、分類、字數、最新章節與書源狀態）看的資料。
typedef _BookInfoShape = ({
  String originName,
  bool local,
  String? kind,
  String? wordCount,
  String? latestChapterTitle,
  String statusLabel,
  String statusDescription,
  bool healthy,
});

/// 載入中的骨架照哪本書排。
typedef _SkeletonShape = ({
  bool loading,
  int totalChapterNum,
  String intro,
  String originName,
  String? kind,
  String? wordCount,
  String? latestChapterTitle,
  bool local,
});

class _BookDetailPageState extends State<BookDetailPage>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollController = ScrollController();
  final super_list.ListController _chapterListController =
      super_list.ListController();
  final GlobalKey _tocKey = GlobalKey();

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
    _locateCover.dispose();
    _chapterListController.dispose();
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
    return ChangeNotifierProvider(
      create: (_) => BookDetailProvider(
        widget.searchBook ??
            AggregatedSearchBook(book: widget.book!, sources: []),
        entrance: _entrance!,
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
        cover: UnifiedCovers.coverOf(provider.book),
        origin: provider.book.origin,
        bookUrl: provider.book.bookUrl,
        kind: provider.book.bookKind,
        inShelf: provider.isInBookshelf,
        local: provider.book.isLocal,
        loading: provider.isLoading,
      ),
      builder: (context, shape, _) {
        final provider = context.read<BookDetailProvider>();
        final padding = MediaQuery.paddingOf(context);
        return SliverToBoxAdapter(
          child: Stack(
            // 封面氛圍照整個畫面寬，伸出內容欄。
            clipBehavior: Clip.none,
            children: [
              if (BookCoverAmbience.supports(shape.cover))
                Positioned(
                  left: -ReadableWidth.insetOf(context).left,
                  top: 0,
                  right: -ReadableWidth.insetOf(context).right,
                  // 書名之前完全漸隱成底色，書名與作者畫在純底色上。
                  height: padding.top + BookInfoHeader.titleTop,
                  child: BookCoverAmbience(
                    coverUrl: shape.cover,
                    bookName: context.zh(shape.name),
                    bookUrl: shape.bookUrl,
                    origin: shape.origin,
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
                  onToggleBookshelf: widget.fromReader
                      ? null
                      : () => _handleBookshelfToggle(context, provider),
                  onChangeSource: shape.local || widget.fromReader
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
    return Selector<BookDetailProvider, int>(
      selector: (_, provider) => provider.filteredChapters.length,
      builder: (context, chapterCount, child) => ChapterScrollbar(
        itemCount: chapterCount,
        visibleRange: () => _chapterListController.isAttached
            ? _chapterListController.visibleRange
            : null,
        onJumpTo: (index) => _jumpToTocRow(context, index),
        labelFor: (index) => context.zh(
          context.read<BookDetailProvider>().filteredChapters[index].title,
        ),
        padding: EdgeInsets.only(
          top: _headerExtent(context),
          bottom: padding.bottom,
        ),
        // 目錄換了只換捲軸的資訊，清單本身沿用同一個元件。
        child: child!,
      ),
      child: CustomScrollView(
        controller: _scrollController,
        slivers: [
          SliverPadding(
            padding: ReadableWidth.insetOf(context),
            sliver: SliverMainAxisGroup(
              slivers: [
                _buildDetailHeader(context),
                // 載入中骨架照這一輪開始時手上的書排；資料到了骨架先照頁面
                // 上的同一份資料變成內容的形狀，再在骨架底下排好內容，照骨架
                // 換場的設定換過去。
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
        ],
      ),
    );
  }

  /// 骨架只跟載入狀態與進頁時手上的書走：資料到了換場之後，進度、搜尋與
  /// 收放卷都不重建整段內容，各自聽自己的 Selector。
  Widget _buildSkeletonSwitcher(BuildContext context) {
    return Selector<BookDetailProvider, _SkeletonShape>(
      selector: (_, provider) {
        final book = provider.skeletonBook;
        return (
          loading: provider.isLoading,
          totalChapterNum: book.totalChapterNum,
          intro: book.getShownIntro(),
          originName: book.originName,
          kind: book.kind,
          wordCount: book.wordCount,
          latestChapterTitle: book.latestChapterTitle,
          local: book.isLocal,
        );
      },
      builder: (context, shape, _) {
        final provider = context.read<BookDetailProvider>();
        return SliverSkeletonSwitcher(
          loading: shape.loading,
          skeleton: BookDetailSkeleton(
            book: provider.skeletonBook,
            loaded: shape.loading ? null : provider,
          ),
          builder: (context) => _buildLoadedSlivers(context),
        );
      },
    );
  }

  /// 拖動目錄捲軸：第 [index] 列停在玻璃頁首下方。
  void _jumpToTocRow(BuildContext context, int index) {
    _cancelLocate();
    if (!_chapterListController.isAttached || !_scrollController.hasClients) {
      return;
    }
    final viewport = _scrollController.position.viewportDimension;
    _chapterListController.jumpToItem(
      index: index,
      scrollController: _scrollController,
      alignment: viewport <= 0
          ? 0
          : (_headerExtent(context) / viewport).clamp(0.0, 0.5),
    );
  }

  /// 載入完成後頁首以下的內容。跟著骨架換場出現的區塊不另外淡；之後才
  /// 出現的（例如目錄搜尋沒有結果的提示）第一次出現時淡入。每一塊各自聽
  /// 自己需要的資料，換了才重建。
  List<Widget> _buildLoadedSlivers(BuildContext context) {
    return [
      _buildSourceIssueSliver(context),
      _buildQualitySliver(context),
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
      ({String? message, bool loginRequired})
    >(
      selector: (_, provider) => (
        message: provider.sourceIssueMessage,
        loginRequired: provider.loginRequired,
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
              loginRequired: issue.loginRequired,
              onLogin: () => unawaited(_login(context)),
            ),
          ),
        );
      },
    );
  }

  Widget _buildQualitySliver(BuildContext context) {
    return Selector<
      BookDetailProvider,
      ({BookQualityOverview? overview, bool loading})
    >(
      selector: (_, provider) => (
        overview: provider.qualityOverview,
        loading: provider.qualityLoading,
      ),
      builder: (context, state, _) {
        final overview = state.overview;
        if (overview == null ||
            overview.abnormalCount == 0 ||
            overview.items.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        final provider = context.read<BookDetailProvider>();
        return SliverFadeIn(
          key: const ValueKey('content-quality'),
          sliver: SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppGrouped.sectionGap),
              child: BookQualityCard(
                overview: overview,
                onOpen: () => unawaited(_showQualityPanel(context, provider)),
                onWholeBookSwitch: provider.book.isLocal
                    ? null
                    : () => _showChangeSourceDialog(context, provider),
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _showQualityPanel(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final overview = provider.qualityOverview;
    if (overview == null || overview.items.isEmpty) return;
    await AppBottomSheet.show<void>(
      context: context,
      title: '正文異常章節',
      children: [
        Builder(
          builder: (sheetContext) => GroupedSection(
            topGap: 0,
            children: [
              for (final item in overview.items)
                GroupedRow(
                  title:
                      '第 ${item.chapterIndex + 1} 章'
                      '${item.displayedSourceName == null ? '' : '（顯示來源：${item.displayedSourceName}）'}',
                  subtitle: item.reasons.isEmpty
                      ? '正文可能異常'
                      : item.reasons.join('；'),
                  maxSubtitleLines: 3,
                  translateTitle: false,
                  translateSubtitle: false,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(_openChapterRepair(context, provider, item));
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openChapterRepair(
    BuildContext context,
    BookDetailProvider provider,
    ChapterQualitySummary summary,
  ) async {
    final integrity = provider.integrityService;
    if (integrity == null) return;
    final matching = provider.allChapters
        .where((c) => c.index == summary.chapterIndex)
        .toList();
    final chapter = matching.isNotEmpty
        ? matching.first
        : BookChapter(
            url: summary.chapterUrl,
            title: '第 ${summary.chapterIndex + 1} 章',
            bookUrl: provider.book.bookUrl,
            index: summary.chapterIndex,
          );
    await showChapterRepairSheet(
      context: context,
      book: provider.book,
      chapter: chapter,
      chapterIndex: summary.chapterIndex,
      chapterCount: provider.totalChapterCount > summary.chapterIndex
          ? provider.totalChapterCount
          : summary.chapterIndex + 1,
      summary: summary,
      integrity: integrity,
      onContentChanged: () => provider.loadQualityOverview(force: true),
      onWholeBookSwitch: provider.book.isLocal
          ? null
          : () async => _showChangeSourceDialog(context, provider),
    );
  }

  Widget _buildDetailsSliver(BuildContext context) {
    return Selector<BookDetailProvider, _BookInfoShape>(
      selector: (_, provider) => (
        originName: provider.book.originName,
        local: provider.book.isLocal,
        kind: provider.book.kind,
        wordCount: provider.book.wordCount,
        latestChapterTitle: provider.book.latestChapterTitle,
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
        return SliverFadeIn(
          key: const ValueKey('toc'),
          sliver: super_list.SuperSliverList(
            listController: _chapterListController,
            delegate: SliverChildBuilderDelegate(
              (ctx, i) => GroupedSliceItem(
                index: i,
                count: chapters.length,
                child: _BookTocRow(
                  row: i,
                  onOpen: (chapter) => _openChapter(ctx, provider, chapter),
                ),
              ),
              childCount: chapters.length,
            ),
          ),
        );
      },
    );
  }

  /// 點了目錄的一章：付費章節不開，只提示（ADR 0057）；從閱讀器開的詳情
  /// 帶章節回去，否則開閱讀器。
  void _openChapter(
    BuildContext context,
    BookDetailProvider provider,
    BookChapter chapter,
  ) {
    if (chapter.isLocked) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: UiText(lockedChapterNotice)));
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
        icon: Icons.error_outline,
        title: '書籍載入失敗',
        description: provider.loadErrorMessage,
        tone: AppStateTone.error,
        primaryAction: AppStateAction(
          label: '重試',
          icon: Icons.refresh,
          onPressed: provider.retryInitialization,
        ),
      ),
    );
  }

  PreferredSizeWidget _buildHeader(BuildContext context) {
    return PreferredSize(
      // Selector 不是 PreferredSizeWidget：高度照玻璃頁首自己的算法。
      preferredSize: const GlassNavHeader().preferredSize,
      child: Selector<BookDetailProvider, _NavHeaderShape>(
        selector: (_, provider) => (
          failed: provider.worldState == BookDetailWorldState.unavailable,
          ready: provider.hasReadyWorld,
          name: provider.book.name,
          cover: UnifiedCovers.coverOf(provider.book),
          local: provider.book.isLocal,
          inShelf: provider.isInBookshelf,
          canUpdate: provider.book.canUpdate,
          kind: provider.book.bookKind,
          checkingUpdate: provider.isRunning(BookDetailAction.checkUpdate),
          refreshingCover: provider.isRunning(BookDetailAction.refreshCover),
        ),
        builder: (context, shape, _) => _buildNavHeader(context, shape),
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
              const GlassMenuItem(
                value: _MenuAction.readingStatus,
                label: '閱讀狀態',
                icon: Icons.checklist_rounded,
              ),
              GlassMenuItem(
                value: _MenuAction.checkUpdate,
                label: shape.checkingUpdate ? '正在檢查更新…' : '檢查更新',
                icon: Icons.update_rounded,
                enabled: !shape.local && !shape.checkingUpdate,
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
              GlassMenuItem(
                value: _MenuAction.refreshCover,
                label: shape.refreshingCover ? '正在刷新封面…' : '刷新封面',
                icon: Icons.refresh_rounded,
                enabled: !shape.local && !shape.refreshingCover,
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
              const GlassMenuItem(
                value: _MenuAction.shelfMetadata,
                label: '分類與狀態',
                icon: Icons.account_tree_outlined,
              ),
              GlassMenuItem(
                value: _MenuAction.clearContent,
                label: shape.kind == BookSourceKind.audio
                    ? '清除已下載的音訊'
                    : '清除已下載的正文',
                icon: Icons.delete_sweep_outlined,
                destructive: true,
                enabled: onlineShelfBook,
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
      case _MenuAction.readingStatus:
        final picked = await showReadingStatusSheet(
          context,
          recordName: provider.book.recordName,
          bookUrl: provider.book.bookUrl,
          bookName: provider.book.name,
        );
        if (picked != null && context.mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: UiText('已標記為 ${picked.label}')));
        }
      case _MenuAction.checkUpdate:
        await _handleCheckUpdate(context, provider);
      case _MenuAction.autoUpdate:
        final result = await provider.setCanUpdate(!provider.book.canUpdate);
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: UiText(result.message)));
      case _MenuAction.download:
        unawaited(_showDownloadSheet(context, provider));
      case _MenuAction.export:
        await _handleExport(context, provider);
      case _MenuAction.edit:
        _showEditBookInfoDialog(context, provider);
      case _MenuAction.shelfMetadata:
        await showBookShelfMetadataSheet(context, provider);
      case _MenuAction.changeCover:
        _showChangeCoverSheet(context, provider);
      case _MenuAction.refreshCover:
        final messenger = ScaffoldMessenger.of(context);
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 10),
                  UiText('正在刷新封面…'),
                ],
              ),
            ),
          );
        final result = await provider.refreshCover();
        if (!context.mounted) return;
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: UiText(result.message)));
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
      duration: AppMotion.spring,
      curve: Curves.easeOutCubic,
    );
  }

  Future<void> _handleBookshelfToggle(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    // 加入或移出還在進行時，不再跳出反向操作的確認框。
    if (provider.isRunning(BookDetailAction.updateBookshelf)) return;
    if (provider.isInBookshelf) {
      final confirmed = await showAppConfirm(
        context: context,
        title: '把《${provider.book.name}》移出書架？',
        // 本地書在夜讀資料夾裡的那份原檔也會刪掉（BookStorageService）。
        message: provider.book.isLocal ? '夜讀裡的這份原檔與封面一起刪除。' : '下載的正文與封面一起刪除。',
        confirmLabel: '移出',
        destructive: true,
        irreversible: provider.book.isLocal,
      );
      if (!confirmed || !context.mounted) return;
      final result = await provider.setInBookshelf(false);
      if (!context.mounted) return;
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(content: UiText(result.message)));
      if (result.success && context.mounted) {
        Navigator.of(context).pop();
      }
      return;
    }

    var result = await provider.setInBookshelf(true);
    if (!context.mounted) return;
    if (!result.success && result.needsConfirmation) {
      final override = await showAppConfirm(
        context: context,
        title: '仍要加入《${provider.book.name}》？',
        message: '${result.message}\n加入後這本書可能無法閱讀，可稍後在書架檢查裡修復或換源。',
        confirmLabel: '仍要加入',
        destructive: true,
      );
      if (!override || !context.mounted) {
        messenger.showSnackBar(SnackBar(content: UiText(result.message)));
        return;
      }
      result = await provider.setInBookshelf(true, force: true);
      if (!context.mounted) return;
    }
    messenger.showSnackBar(SnackBar(content: UiText(result.message)));
  }

  Future<void> _handleCheckUpdate(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    final result = await provider.checkForUpdates();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: UiText(result.message)));
  }

  Future<void> _handleExport(
    BuildContext context,
    BookDetailProvider provider,
  ) async {
    if (provider.totalChapterCount == 0) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('沒有可匯出的章節')));
      return;
    }
    await provider.refreshCacheStatus();
    if (!context.mounted) return;
    final status = provider.cacheStatus;
    var fetchMissingRemote = false;
    if (!provider.book.isLocal && status.missingChapterCount > 0) {
      final decision = await showAppAlert<String>(
        context: context,
        title: '匯出可能不完整',
        message:
            '目前只快取 ${status.storedChapterCount}/${status.totalChapterCount} 章，'
            '仍缺 ${status.missingChapterCount} 章正文。',
        actions: const [
          AppAlertAction(label: '補抓並匯出', value: 'export', isDefault: true),
          AppAlertAction(label: '只匯出已快取', value: 'cached'),
          AppAlertAction(label: '先下載缺失章節', value: 'download'),
          AppAlertAction(label: '取消', value: 'cancel'),
        ],
      );
      if (!context.mounted || decision == null || decision == 'cancel') return;
      if (decision == 'download') {
        final result = await provider.queueDownloadMissing();
        if (!context.mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: UiText(result.message)));
        return;
      }
      fetchMissingRemote = decision == 'export';
    }

    // 補抓缺少的正文可能要好幾分鐘：選單顯示進度，期間不能再匯出一次。
    if (_exportProgress.value != null) return;
    _exportProgress.value = 0;
    try {
      final book = provider.book;
      final ruleDao = getIt<ReplaceRuleDao>();
      final rules = [
        ...await ruleDao.getEnabledForBookUrl(
          book.name,
          book.origin,
          book.bookUrl,
        ),
      ];
      // 跑太久的規則照閱讀器停用，之後的章不再帶它。
      final disabled = <ReplaceRule>[];
      await ExportBookService().exportToTxt(
        book,
        present: (chapter, raw) => ReaderContentTransformer.exportChapter(
          book: book,
          chapter: chapter,
          rawContent: raw,
          enabledRules: rules,
          onRuleTimedOut: (rule) {
            rules.removeWhere((candidate) => candidate.id == rule.id);
            disabled.add(rule);
            unawaited(ruleDao.updateEnabled(rule.id, false));
          },
        ),
        fetchMissingRemote: fetchMissingRemote,
        onProgress: (progress) {
          if (mounted) _exportProgress.value = progress;
        },
      );
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: UiText(
            [
              '已建立匯出檔案',
              for (final rule in disabled) replaceRuleDisabledNotice(rule),
            ].join('\n'),
          ),
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(failureMessage('匯出', e))));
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
    final messenger = ScaffoldMessenger.of(context);
    await provider.refreshCacheStatus();
    if (!context.mounted) return;
    final status = provider.cacheStatus;
    // 有聲書的音訊由使用者自己下載，清掉不會自動抓回來（ADR 0055）。
    final audio = provider.book.bookKind == BookSourceKind.audio;
    if (!status.hasContentCache) {
      messenger.showSnackBar(
        SnackBar(content: UiText(audio ? '這本書還沒有下載的音訊' : '這本書還沒有下載的正文')),
      );
      return;
    }
    final size = formatMegabytes(status.contentBytes);
    final confirmed = await showAppConfirm(
      context: context,
      title: audio
          ? '清除下載的 ${status.storedChapterCount} 集音訊？'
          : '清除下載的 ${status.storedChapterCount} 章正文？',
      message: audio
          ? '共 $size，之後線上聽，要離線聽得再下載；收聽進度留著。'
          : '共 $size，連同插圖；書架會自動重新下載，閱讀進度、書籤與標註留著。',
      confirmLabel: '清除',
      destructive: true,
    );
    if (!confirmed || !context.mounted) return;
    final result = await provider.clearStoredContent();
    if (!context.mounted) return;
    messenger.showSnackBar(SnackBar(content: UiText(result.message)));
  }

  Future<void> _queueDownload(
    BuildContext context,
    Future<StorageDownloadQueueResult> task,
  ) async {
    final result = await task;
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: UiText(result.message)));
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
      builder: (ctx, setDialogState, fields) => AppAlert<bool>(
        title: '指定下載範圍',
        // 錯誤寫在對話框裡；頁面的 SnackBar 會被對話框的遮罩蓋住。
        message: errorMessage,
        content: AlertGroupedCard(
          rows: [
            GroupedTextFieldRow(
              label: '從第幾集',
              controller: fields[0],
              keyboardType: TextInputType.number,
            ),
            GroupedTextFieldRow(
              label: '到第幾集',
              controller: fields[1],
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: const [
          AppAlertAction(label: '取消', value: false),
          AppAlertAction(label: '加入佇列', value: true, isDefault: true),
        ],
        onAction: (confirmed) {
          if (!confirmed) {
            Navigator.pop(ctx);
            return;
          }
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
        },
      ),
    );
  }

  /// 定位目前閱讀章節：目錄清掉搜尋、改回正序、展開那一卷，捲到目前這章。
  /// 目標就在畫面附近時照舊捲過去；離得遠或清單會換時，先蓋上頁面底色，
  /// 蓋滿才換清單、跳過去，再掀開（ADR 0037「清單原地定位」）。系統關閉
  /// 動畫時直接跳。
  Future<void> _locateCurrentChapter(BuildContext context) async {
    if (_locating) return;
    final provider = context.read<BookDetailProvider>();
    final still = MediaQuery.disableAnimationsOf(context);
    if (still || !_locateNeedsCover(provider)) {
      provider.resetTocViewForCurrentChapter();
      await WidgetsBinding.instance.endOfFrame;
      if (context.mounted) _scrollToCurrent(context, provider, animate: !still);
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

  /// 蓋上途中使用者開始捲動或拖捲軸：照原來的速度淡回，不跳。
  void _cancelLocate() {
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
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: UiText('目前閱讀章節不在目錄中')));
      return;
    }
    if (!_chapterListController.isAttached) return;
    final viewport = _scrollController.position.viewportDimension;
    // 章節停在玻璃頁首下方一點，不被頁首蓋住。
    final alignment = viewport <= 0
        ? 0.12
        : ((_headerExtent(context) + AppSpacing.xl) / viewport).clamp(0.0, 0.5);
    if (animate) {
      _chapterListController.animateToItem(
        index: index,
        scrollController: _scrollController,
        alignment: alignment,
        duration: (_) => const Duration(milliseconds: 320),
        curve: (_) => Curves.easeOutCubic,
      );
    } else {
      _chapterListController.jumpToItem(
        index: index,
        scrollController: _scrollController,
        alignment: alignment,
      );
    }
  }

  void _showPhotoView(BuildContext context, String url, String origin) {
    final isLocal = url.startsWith('local://') || url.startsWith('file://');
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => Scaffold(
          backgroundColor: Colors.black,
          extendBodyBehindAppBar: true,
          appBar: const GlassNavHeader(
            readable: false,
            backgroundColor: Colors.black,
            foregroundColor: Colors.white,
          ),
          body: Center(
            child: isLocal
                ? Image.file(
                    url.startsWith('local://')
                        ? File(url.replaceFirst('local://', ''))
                        : File(Uri.parse(url).toFilePath()),
                  )
                : Image(
                    image: SourceCoverImage(url, origin),
                    errorBuilder: (context, error, stackTrace) =>
                        const SizedBox.shrink(),
                  ),
          ),
        ),
      ),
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
        const AppAlertAction(label: '關閉', value: 'close', isDefault: true),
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

  /// 編輯書籍資訊：底部面板裡三組欄位，頁首右邊「儲存」。點面板外面或往下
  /// 拉不會關掉，免得改到一半的內容不見；儲存中連返回也擋住。儲存失敗的
  /// 原因用提示框說，捲到哪裡都看得到。
  void _showEditBookInfoDialog(BuildContext context, BookDetailProvider p) {
    var saving = false;
    var refreshingCover = false;
    AppBottomSheet.showCustom<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      builder: (ctx) => TextControllersScope(
        initialTexts: [
          p.book.name,
          p.book.author,
          // 預填畫面上看到的內容（使用者改過的優先）。
          p.book.getShownIntro(),
          p.book.customCoverUrl ?? p.book.coverUrl ?? '',
          p.book.kind ?? '',
          p.book.originName,
          p.book.tocUrl,
        ],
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
              await showAppAlert<void>(
                context: ctx,
                title: result.message,
                actions: const [
                  AppAlertAction(label: '知道了', value: null, isDefault: true),
                ],
              );
            }

            return PopScope(
              canPop: !saving,
              child: IgnorePointer(
                ignoring: saving,
                child: AppBottomSheet(
                  title: '編輯書籍資訊',
                  showDragHandle: false,
                  trailing: GlassTextButton(
                    label: saving ? '儲存中…' : '儲存',
                    emphasized: true,
                    onPressed: saving ? null : save,
                  ),
                  children: [
                    GroupedSection(
                      margin: EdgeInsets.zero,
                      topGap: AppSpacing.md,
                      children: [
                        field('書名', n),
                        field('作者', a),
                        field('分類', k),
                      ],
                    ),
                    GroupedSection(
                      margin: EdgeInsets.zero,
                      children: [
                        field('封面', c),
                        GroupedRow(
                          title: refreshingCover ? '正在刷新封面…' : '從書源刷新封面',
                          showChevron: !refreshingCover,
                          onTap: saving || refreshingCover
                              ? null
                              : () async {
                                  setSheetState(() => refreshingCover = true);
                                  final result = await p.refreshCover();
                                  if (!ctx.mounted) return;
                                  setSheetState(() => refreshingCover = false);
                                  if (result.success) {
                                    final cover = p.book.coverUrl ?? '';
                                    if (cover.isNotEmpty) c.text = cover;
                                  }
                                  ScaffoldMessenger.of(ctx)
                                    ..hideCurrentSnackBar()
                                    ..showSnackBar(
                                      SnackBar(content: UiText(result.message)),
                                    );
                                },
                        ),
                        field('來源名稱', sourceName),
                        field('目錄 URL', toc),
                      ],
                    ),
                    GroupedSection(
                      margin: EdgeInsets.zero,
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

/// 目錄的一列：只有「目前這章」的標記跟著閱讀進度換，整份目錄與其他列不
/// 重建（ADR 0037）。
class _BookTocRow extends StatelessWidget {
  const _BookTocRow({required this.row, this.onOpen});

  /// 在 [BookDetailProvider.filteredChapters] 裡的第幾列。
  final int row;
  final ValueChanged<BookChapter>? onOpen;

  @override
  Widget build(BuildContext context) {
    final provider = context.read<BookDetailProvider>();
    final chapter = provider.filteredChapters[row];
    return Selector<BookDetailProvider, bool>(
      selector: (_, provider) => provider.book.chapterIndex == chapter.index,
      builder: (context, _, _) =>
          bookTocRow(context, provider, row, onOpen: onOpen),
    );
  }
}
