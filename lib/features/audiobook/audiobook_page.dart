import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/features/source_login/remedy_or_retry.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/network/offline_failures.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/about/app_log_page.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/screen/frame_pieces.dart';
import 'package:night_reader/features/reader/screen/listen_select.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:night_reader/features/reader/screen/reader_window_settings.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/glass/header_scroll_fade.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/paced_rows.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';

import 'audiobook_player.dart';
import 'playback_steps.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';

/// 有聲書播放器：集數清單是主體，
/// 控制在底部的浮動玻璃膠囊，膠囊上方是倍速、定時、播放模式三顆圓鈕。
/// 畫面只看 [AudiobookPlayer]，離開這頁照樣在播。
class AudiobookPage extends StatefulWidget {
  const AudiobookPage({
    super.key,
    required this.book,
    this.chapterIndex,
    this.play = true,
    this.player,
  });

  final Book book;

  /// 從目錄點了某一集時是那一集、從頭播；null 時接著上次聽的地方。
  final int? chapterIndex;

  /// 打開就接著播；false（從桌面捷徑進來）停在上次的地方等使用者按播放。
  /// 這本書本來就在播時照樣播著。
  final bool play;

  /// 測試換成自己的播放器；平常是 [AudiobookPlayer.instance]。
  final AudiobookPlayer? player;

  @override
  State<AudiobookPage> createState() => _AudiobookPageState();
}

enum _MoreAction { changeSource, login, keepAwake, copyUrl, editSource, log }

class _AudiobookPageState extends State<AudiobookPage> {
  late final AudiobookPlayer _player =
      widget.player ?? AudiobookPlayer.instance;

  /// 已下載的集（[BookChapterFiles.baseNameFor]）；清單畫小勾。
  final ValueNotifier<Set<String>> _downloaded = ValueNotifier(const {});

  /// 這本書的下載做完時重讀已下載的集（清單畫小勾）。
  StreamSubscription<AppEvent>? _downloads;

  /// 集數清單的捲動；第一次畫清單時照正在播的那集決定起點。
  ScrollController? _listScroll;
  ScrollController? _skeletonScroll;

  /// 換頁動畫播完了：這之後才開書、才把骨架換成清單（ADR 0037 等靜止
  /// 再放）。換頁途中建整份清單、播換場，每一幀都超過上限。
  final ValueNotifier<bool> _entered = ValueNotifier(false);

  /// 清單那一塊聽的全部（[_bodyInputs]）；換了只重建清單，不動控制列。
  late final Listenable _bodyChanges = Listenable.merge([
    _player,
    _entered,
    _downloaded,
  ]);

  /// 頁首先建，接著一格一塊：書資訊與清單的骨架、控制列的膠囊、播放鍵、上方
  /// 圓鈕。整頁都擠在換頁的第一格會超過上限；那幾格這一頁還沒露出來，看不出
  /// 先後。不是推入的（開 App 就在這一頁）或系統關閉動畫時一次建好。
  final FramePieces _built = FramePieces(_ControlDock.lastPiece);

  /// 底部控制列；自己聽播放器，頁面重建時不跟著重建。
  late final Widget _dock = _ControlDock(player: _player, built: _built);

  /// 已經提示過的播放錯誤：同一次失敗只跳一次提示（重試又失敗會再跳）。
  String? _noticedError;

  /// 這一頁跳出、還在畫面上的失敗提示；提示掛在整個 App 共用的那一層，
  /// 離開這一頁時要自己收掉。
  NoticeHandle? _notice;

  /// 這次失敗是不是因為手機沒有網路；只記這一頁開著時的失敗。
  final OfflineFailures _offline = OfflineFailures();
  AudiobookFailure? _seenFailure;

  /// 失敗後離開過 App（關螢幕、切到別的 App）：網路回來重新載入時不接著出聲。
  bool _leftSinceFailure = false;
  late final AppLifecycleListener _lifecycle;

  /// 播放器不影響階段的提示（例如通話中按播放沒出聲）。
  late final StreamSubscription<String> _notices;

  /// 抓到另一台較新的進度：問要不要跳過去。
  late final StreamSubscription<AudiobookProgressSuggestion> _suggestions;

  /// 畫面上那則問要不要跳的提示，與彈出時按過的次數；按了播放、暫停、
  /// 拖動或換集就收起。
  NoticeHandle? _suggestionNotice;
  int? _suggestionInteractions;

  @override
  void initState() {
    super.initState();
    // 進來之前就留著的失敗不再跳一次；按播放重試又失敗才跳。
    _noticedError = _playbackError;
    _seenFailure = _player.failure;
    _lifecycle = AppLifecycleListener(onHide: () => _leftSinceFailure = true);
    _notices = _player.notices.listen(_showNotice);
    _suggestions = _player.progressSuggestions.listen(_showProgressSuggestion);
    // 點書當下就開始抓雲端進度，換頁動畫播完才開書，多賺動畫的時間。
    if (widget.chapterIndex == null) _player.prefetchProgress(widget.book);
    _player.addListener(_onPlayerChanged);
    // 提示跳出來之後系統才說沒有網路：換一則說明。
    _offline.addListener(() {
      _noticedError = null;
      _onPlayerChanged();
    });
    unawaited(_start());
  }

  /// 另一台較新的進度：先問要不要跳過去，不自動跳。
  void _showProgressSuggestion(AudiobookProgressSuggestion suggestion) {
    if (!mounted) return;
    _hideProgressSuggestion();
    _suggestionInteractions = _player.interactions;
    _suggestionNotice = AppNotice.of(context).syncHint(
      suggestion.message,
      action: (
        label: context.ui('跳過去'),
        onPressed: () => unawaited(suggestion.jump()),
      ),
      resume: false,
    );
  }

  void _hideProgressSuggestion() {
    _suggestionNotice?.close();
    _suggestionNotice = null;
    _suggestionInteractions = null;
  }

  /// 播放失敗：跳一則提示寫原因；能解決時（登入、前往驗證）旁邊給那一顆。
  void _onPlayerChanged() {
    // 書源換了網址（[AudiobookPlayer.reloadBookOrigin]）：書本資料夾跟著搬了，
    // 照新網址重讀已下載的集數。
    final origin = _downloadedOrigin;
    if (origin != null &&
        _player.isCurrent(widget.book) &&
        _player.book!.origin != origin) {
      unawaited(_loadDownloaded());
    }
    if (_suggestionInteractions case final interactions?
        when _player.interactions != interactions) {
      _hideProgressSuggestion();
    }
    _syncOffline();
    final error = _playbackError;
    if (error == _noticedError) return;
    _noticedError = error;
    if (error == null || !mounted) return;
    final remedy = SourceFailureRemedy.of(error, _player.source);
    _showNotice(
      remedy == null && _offline.isOffline(_failedPlace)
          ? offlineNotice
          : error,
      action: remedy == null
          ? null
          : (
              label: context.ui(remedy.label),
              onPressed: () {
                if (mounted) unawaited(_runRemedy(context, remedy));
              },
            ),
    );
  }

  void _showNotice(String message, {NoticeAction? action}) {
    if (mounted) _notice = AppNotice.of(context).show(message, action: action);
  }

  /// 這本書某一集播不出來的原因；整本打不開由狀態畫面顯示，不算在這裡。
  String? get _playbackError =>
      _player.isCurrent(widget.book) && _player.phase == AudiobookPhase.failed
      ? _player.error
      : null;

  /// 這本書現在失敗的地方：整本打不開，或哪一集；沒有失敗是 null。
  Object? get _failedPlace =>
      !_player.isCurrent(widget.book) || _player.failure == null
      ? null
      : _player.phase == AudiobookPhase.openFailed
      ? 'open'
      : _player.chapterIndex;

  /// 記下新的一次失敗；播得出來了就清掉。
  void _syncOffline() {
    final failure = _player.failure;
    if (_player.playing || _player.phase == AudiobookPhase.paused) {
      _offline.clear();
    }
    if (identical(failure, _seenFailure)) return;
    _seenFailure = failure;
    final place = _failedPlace;
    if (failure == null || place == null) return;
    _offline.failed(place, network: failure.network);
    _leftSinceFailure = switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden || AppLifecycleState.paused => true,
      _ => false,
    };
  }

  /// 登入或驗證回來：有錯就重試（[_retry]）。
  Future<void> _runRemedy(
    BuildContext context,
    SourceFailureRemedy remedy,
  ) async {
    if (await remedy.run(context) && mounted) _retry();
  }

  /// 重試：打不開就照原本的方式重開這本書，本來就不出聲的（從桌面捷徑進來）
  /// 開好停著；不然重播，[AudiobookPlayer.play] 會重載失敗的那一集。播放器
  /// 已經換成別本書時不動它。
  void _retry() {
    if (!_player.isCurrent(widget.book)) return;
    if (_player.phase == AudiobookPhase.openFailed) {
      unawaited(_player.retryFailed(resume: true));
    } else {
      unawaited(_player.play());
    }
  }

  Future<void> _start() async {
    // initState 裡還不能查上層的路由：先讓出一次。
    await Future<void>.value();
    if (!mounted) return;
    await TransitionSettled.entered(context);
    if (!mounted) return;
    _entered.value = true;
    unawaited(
      _player.open(
        widget.book,
        chapterIndex: widget.chapterIndex,
        play: widget.play,
      ),
    );
    unawaited(_loadDownloaded());
    _downloads = AppEventBus().onName(AppEventBus.upBookshelf).listen((event) {
      if (event.data == widget.book.bookUrl) unawaited(_loadDownloaded());
    });
  }

  /// [_downloaded] 照哪個書源網址的書本資料夾讀的。
  String? _downloadedOrigin;

  Future<void> _loadDownloaded() async {
    final book = _player.isCurrent(widget.book) ? _player.book! : widget.book;
    _downloadedOrigin = book.origin;
    try {
      final files = await BookChapterFiles.downloaded(book);
      if (mounted) _downloaded.value = files.keys.toSet();
    } catch (_) {
      // 讀不到資料夾就當作都沒下載；播放時照樣從網路抓。
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _built.enter(context);
  }

  @override
  void dispose() {
    _player.removeListener(_onPlayerChanged);
    _lifecycle.dispose();
    _offline.dispose();
    _built.dispose();
    _entered.dispose();
    _downloaded.dispose();
    unawaited(_notices.cancel());
    unawaited(_suggestions.cancel());
    _suggestionNotice?.close();
    _notice?.close();
    unawaited(_downloads?.cancel());
    _listScroll?.dispose();
    _skeletonScroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    // 播放器每換一次狀態就通知；每一塊只在自己顯示的值變了才重建，按一顆鍵
    // 不連整份集數清單一起重排（ADR 0029 做法 3）。
    return ListenSelect(
      listenable: _player,
      select: () => _player.keepAwake,
      builder: (context, keepAwake, child) => ReaderWindowSettings(
        keepScreenOn: keepAwake,
        backlight: null,
        dim: 0,
        orientation: ReaderOrientation.system,
        child: child!,
      ),
      child: ListenSelect(
        listenable: _player,
        select: () => _book.name,
        builder: (context, name, child) => Scaffold(
          extendBodyBehindAppBar: true,
          backgroundColor: chrome.groupedBackground,
          appBar: GlassNavHeader(
            translateTitle: false,
            title: context.zh(name),
            actions: [_buildMoreButton(context)],
          ),
          body: child,
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: FramePiece(
                index: 1,
                built: _built,
                child: ListenSelect(
                  listenable: _bodyChanges,
                  select: _bodyInputs,
                  builder: (context, _, _) => OfflineRetry(
                    failures: _offline,
                    place: _failedPlace,
                    onRetry: () => unawaited(
                      _player.retryFailed(resume: !_leftSinceFailure),
                    ),
                    builder: (context, offline) =>
                        _buildBody(context, _book, offline: offline),
                  ),
                ),
              ),
            ),
            Positioned(left: 0, right: 0, bottom: 0, child: _dock),
          ],
        ),
      ),
    );
  }

  /// 畫面上的這本書：播放器已經換到它時是播放器手上的那一份。
  Book get _book =>
      _player.isCurrent(widget.book) ? _player.book! : widget.book;

  /// 清單與失敗畫面用到的值；播到哪一集、播著沒有由每一列自己看。書是同一個
  /// 物件、內容直接改，所以比欄位。
  Object _bodyInputs() {
    final book = _book;
    return (
      _entered.value,
      _downloaded.value,
      _player.isCurrent(widget.book),
      _player.chapters,
      _player.phase == AudiobookPhase.openFailed ? _player.error : null,
      _failedPlace,
      _player.source,
      book.name,
      book.getRealAuthor(),
      UnifiedCovers.coverOf(book),
      book.originName,
      book.totalChapterNum,
    );
  }

  Widget _buildMoreButton(BuildContext context) {
    return GlassMenuButton<_MoreAction>(
      onSelected: (action) => _onMore(context, action),
      // 按鈕只跟著書名重建：書源、狀態都在打開選單時才讀。
      entriesBuilder: (_) {
        final source = _player.source;
        return [
          const GlassMenuItem(
            value: _MoreAction.changeSource,
            label: '換源',
            icon: Icons.swap_horiz_rounded,
          ),
          // 書源沒有登入、或還沒載入時灰著（ADR 0059）。
          GlassMenuItem(
            value: _MoreAction.login,
            label: '登入',
            icon: Icons.login_rounded,
            enabled: source != null && source.hasLogin,
          ),
          GlassMenuItem(
            value: _MoreAction.keepAwake,
            label: '保持喚醒',
            icon: Icons.light_mode_outlined,
            checked: _player.keepAwake,
            toggle: true,
          ),
          GlassMenuItem(
            value: _MoreAction.copyUrl,
            label: '複製音訊網址',
            icon: Icons.link_rounded,
            enabled: _player.request != null,
          ),
          const GlassMenuDivider(),
          GlassMenuItem(
            value: _MoreAction.editSource,
            label: '編輯書源',
            icon: Icons.edit_outlined,
            enabled: source != null,
          ),
          const GlassMenuItem(
            value: _MoreAction.log,
            label: '日誌',
            icon: Icons.article_outlined,
          ),
        ];
      },
    );
  }

  Future<void> _onMore(BuildContext context, _MoreAction action) async {
    final source = _player.source;
    switch (action) {
      case _MoreAction.changeSource:
        await _changeSource(context);
      case _MoreAction.login:
        if (source == null) return;
        final changed = await openSourceLogin(context, source);
        if (changed &&
            mounted &&
            _player.isCurrent(widget.book) &&
            _player.error != null) {
          _retry();
        }
      case _MoreAction.keepAwake:
        _player.toggleKeepAwake();
      case _MoreAction.copyUrl:
        final url = _player.request?.url;
        if (url == null) return;
        await Clipboard.setData(ClipboardData(text: url));
        if (!context.mounted) return;
        AppNotice.of(context).show('已複製音訊網址');
      case _MoreAction.editSource:
        if (source == null) return;
        await Navigator.of(context).push<bool>(
          MaterialPageRoute(builder: (_) => SourceEditorPage(source: source)),
        );
        // 規則或網址可能改了：播放器換上存好的書源（網址換了的話，已下載的
        // 集數由 [_onPlayerChanged] 照新網址重讀）。
        await _player.reloadBookOrigin();
      case _MoreAction.log:
        await Navigator.of(context)
            .push<void>(MaterialPageRoute(builder: (_) => const AppLogPage()));
    }
  }

  /// 換源：只列有聲書源（ADR 0053），選了就存好這一集聽到哪，照閱讀器的
  /// 換源搬到新書源，再換成新書源的播放器，從同一集接著聽。
  Future<void> _changeSource(BuildContext context) async {
    final book = _player.isCurrent(widget.book) ? _player.book! : widget.book;
    final service = SourceSwitchService(
      operationQuiescer: (oldBook) =>
          DownloadService().quiesceForSourceSwitch(oldBook),
      assetRetirer: BookCoverStorageService().handoffSourceSwitchAssets,
      keepShelfDownloaded: (bookUrl) =>
          DownloadService().keepShelfBookDownloaded(bookUrl),
    );
    final prepared = await ChangeSourceSheet.showForSwitch(
      context: context,
      book: book,
      switchTo: (candidate, toc) async {
        if (_player.isCurrent(book) && !await _player.saveProgress()) {
          throw SourceException('收聽進度沒有存好，請再試一次');
        }
        final prepared = await service.prepareSwitch(
          book,
          candidate,
          targetChapterIndex: book.chapterIndex,
          targetChapterTitle: book.durChapterTitle,
          toc: toc,
        );
        await service.commitSwitch(book, prepared);
        AppEventBus().fire(AppEventBus.upBookshelf);
        return prepared;
      },
    );
    if (prepared == null || !context.mounted) return;
    await _player.stop();
    if (!context.mounted) return;
    await Navigator.of(context)
        .pushReplacement(BookOpenRoute(book: prepared.migratedBook));
  }

  /// 目錄還沒到時畫骨架，到了照骨架換場換成清單（ADR 0024）；頁首下的書
  /// 資訊開頁就有，兩層一樣，換場時看不出來。
  Widget _buildBody(BuildContext context, Book book, {required bool offline}) {
    final current = _player.isCurrent(widget.book);
    final chapters = current ? _player.chapters : const <BookChapter>[];
    final error = current && _player.phase == AudiobookPhase.openFailed
        ? _player.error
        : null;
    if (error != null) {
      return Padding(
        padding: EdgeInsets.only(
          top: _headerTop(context),
          bottom: _dockTop(context),
        ),
        child: RemedyOrRetry(
          remedy: SourceFailureRemedy.of(error, _player.source),
          onRetry: _retry,
          builder: (_, first) => AppStateView(
            icon: Icons.error_outline_rounded,
            title: offline ? offlineTitle : '有聲書打不開',
            description: offline ? offlineHint : error,
            tone: AppStateTone.error,
            actions: [first],
          ),
        ),
      );
    }
    return SkeletonSwitcher(
      loading: chapters.isEmpty || !_entered.value,
      backdrop: AppChrome.of(context).groupedBackground,
      // 骨架底下一格建幾列，都建好才換場，不擠在同一格（ADR 0029）。
      waitForCovers: CoverWait.brief,
      slotsPerFrame: _rowsPerFrame,
      skeleton: _buildSkeleton(context, book),
      builder: (context) => _buildList(context, book, chapters),
    );
  }

  /// 清單的骨架：書資訊照真的畫，只留已知集數的列框；捲到和清單一樣的位置。
  Widget _buildSkeleton(BuildContext context, Book book) {
    final count = math.max(book.totalChapterNum, 1);
    final index = (widget.chapterIndex ?? book.chapterIndex).clamp(
      0,
      count - 1,
    );
    return ExcludeSemantics(
      child: _scrollView(
        context,
        book: book,
        episodes: book.totalChapterNum,
        controller: _skeletonScroll ??= ScrollController(
          initialScrollOffset: _offsetFor(context, book, index, count),
        ),
        physics: const NeverScrollableScrollPhysics(),
        // 卡片的底只畫一塊，每列只留分隔線：不包 `Material` 與圓角裁切，
        // 打開的那一格和換頁途中呼吸的每一格才都來得及。
        rows: SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          sliver: DecoratedSliver(
            decoration: BoxDecoration(
              color: AppChrome.of(context).groupedSurface,
              borderRadius: BorderRadius.circular(AppGrouped.radius),
            ),
            sliver: SliverFixedExtentList(
              itemExtent: _rowExtentOf(context),
              delegate: SliverChildBuilderDelegate(
                (context, i) => i == 0
                    ? const SizedBox.shrink()
                    : const Align(
                        alignment: Alignment.topCenter,
                        child: InsetSeparator(indent: AppGrouped.rowPadding),
                      ),
                childCount: book.totalChapterNum.clamp(0, count),
                addAutomaticKeepAlives: false,
                addRepaintBoundaries: false,
                addSemanticIndexes: false,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context,
    Book book,
    List<BookChapter> chapters,
  ) {
    final scroll = _listScroll ??= ScrollController(
      initialScrollOffset: _offsetFor(
        context,
        book,
        _player.chapterIndex,
        chapters.length,
      ),
    );
    return _scrollView(
      context,
      book: book,
      episodes: chapters.where((c) => !c.isVolume).length,
      controller: scroll,
      rows: SliverFixedExtentList(
        itemExtent: _rowExtentOf(context),
        delegate: SliverChildBuilderDelegate((context, i) {
          final chapter = chapters[i];
          return CoverRevealSlot(
            child: _sliceOf(
              context,
              i,
              chapters.length,
              chapter.isVolume
                  ? TocVolumeRow(
                      title: context.zh(chapter.title),
                      count: _volumeSize(chapters, i),
                      unit: '集',
                    )
                  : ListenSelect(
                      listenable: _player,
                      select: () => _stateOf(i),
                      builder: (context, state, _) => _EpisodeRow(
                        chapter: chapter,
                        state: state,
                        position: _player.position,
                        downloaded: _downloaded.value.contains(
                          BookChapterFiles.baseNameFor(chapter),
                        ),
                        // 付費章節不放，只提示（ADR 0057）。
                        onTap: chapter.isLocked
                            ? () =>
                                  AppNotice.of(context)
                                      .show(lockedChapterNotice)
                            : () => unawaited(_player.playChapter(i)),
                      ),
                    ),
            ),
          );
        }, childCount: chapters.length),
      ),
    );
  }

  /// 骨架底下一格建幾列：一列很輕，三列還在一格之內；一次一列的話，骨架要多
  /// 停兩百多毫秒才換成清單。
  static const int _rowsPerFrame = 3;

  /// 每列一樣高（含上方的分隔線），清單排好前就算得出正在播的那集在哪裡。
  static double _rowExtentOf(BuildContext context) =>
      _EpisodeRow.heightOf(context) + AppGlass.hairline;

  /// 分組卡片裡的第 [i] 列；第一列沒有分隔線，那一點高度補在列裡。
  static Widget _sliceOf(BuildContext context, int i, int count, Widget row) =>
      GroupedSliceItem(
        index: i,
        count: count,
        child: SizedBox(
          height: i == 0
              ? _rowExtentOf(context)
              : _EpisodeRow.heightOf(context),
          child: row,
        ),
      );

  Widget _scrollView(
    BuildContext context, {
    required Book book,
    required int episodes,
    required ScrollController controller,
    required Widget rows,
    ScrollPhysics? physics,
  }) {
    // 平板上收進內容欄，和頁首、其他清單頁一樣。
    final column = ReadableWidth.insetOf(context);
    return CustomScrollView(
      controller: controller,
      physics: physics,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.only(top: _headerTop(context)) + column,
          sliver: SliverToBoxAdapter(
            child: _BookHeader(
              book: book,
              sourceName: _sourceNameOf(book),
              episodes: episodes,
            ),
          ),
        ),
        const SliverToBoxAdapter(
          child: SizedBox(height: AppGrouped.sectionGap),
        ),
        SliverPadding(padding: column, sliver: rows),
        SliverToBoxAdapter(
          child: SizedBox(height: _dockTop(context) + AppGrouped.sectionGap),
        ),
      ],
    );
  }

  /// 書源名稱：書記著加入書架時的，書源讀到後用書源現在的。
  String _sourceNameOf(Book book) =>
      (_player.isCurrent(book) ? _player.source?.bookSourceName : null) ??
      book.originName;

  /// 第一個內容的上緣：這裡的 context 在 [Scaffold] 的 body 裡，上方內距已經
  /// 含頁首與它下緣的淡出（同 [GroupedListView.topOf]），不再加一次頁首。
  static double _headerTop(BuildContext context) =>
      GroupedListView.topOf(context);

  /// 圓鈕上緣離螢幕底部多遠。清單捲到底時最後一列離圓鈕再空
  /// [AppGrouped.sectionGap]，和頁首下面那一段一樣。
  static double _dockTop(BuildContext context) =>
      _ControlDock.heightOf(context) + MediaQuery.paddingOf(context).bottom;

  /// 打開時清單捲到哪裡：正在播的第 [index] 列（共 [count] 列）在第一個
  /// 畫面就看得到時不捲，否則捲到它在頁首與圓鈕之間約三分之一高的地方。
  static double _offsetFor(
    BuildContext context,
    Book book,
    int index,
    int count,
  ) {
    final media = MediaQuery.of(context);
    final listTop =
        _headerTop(context) +
        _BookHeader.heightOf(context, book) +
        AppGrouped.sectionGap;
    final rowExtent = _rowExtentOf(context);
    final rowTop = listTop + index * rowExtent;
    final visibleTop = _headerTop(context);
    final visibleBottom = media.size.height - _dockTop(context);
    if (rowTop + rowExtent <= visibleBottom) return 0;
    final end =
        listTop + count * rowExtent + AppGrouped.sectionGap + _dockTop(context);
    final target = rowTop - visibleTop - (visibleBottom - visibleTop) / 3;
    return target.clamp(0.0, math.max(0.0, end - media.size.height));
  }

  /// 第 [index] 個分卷底下有幾集（到下一個分卷為止）。
  static int _volumeSize(List<BookChapter> chapters, int index) {
    var count = 0;
    for (var i = index + 1; i < chapters.length; i++) {
      if (chapters[i].isVolume) break;
      count++;
    }
    return count;
  }

  _EpisodeState _stateOf(int index) {
    final current = _player.chapterIndex;
    if (index < current) return _EpisodeState.finished;
    if (index > current) return _EpisodeState.ahead;
    return _player.playing ? _EpisodeState.playing : _EpisodeState.paused;
  }
}

/// 頁首下的小封面、書名、「作者 · 書源」與「共 N 集」。
class _BookHeader extends StatelessWidget {
  const _BookHeader({
    required this.book,
    required this.sourceName,
    required this.episodes,
  });

  static const double coverWidth = 72;
  static const double coverHeight = coverWidth * 7 / 5;

  final Book book;
  final String sourceName;
  final int episodes;

  static TextStyle get _titleStyle => AppTextStyles.titleMd;
  static TextStyle get _metaStyle => AppTextStyles.bodySm;

  /// 這一塊多高：封面與右側文字取高的那個。清單排好前就要知道正在播的
  /// 那集在哪裡（[_AudiobookPageState._offsetFor]）。
  static double heightOf(BuildContext context, Book book) {
    final scaler = MediaQuery.textScalerOf(context);
    final width =
        MediaQuery.sizeOf(context).width -
        ReadableWidth.cardInsetOf(context).horizontal -
        coverWidth -
        AppSpacing.lg;
    // 畫面上的書名在 Material 底下，字樣合併了主題內文的字族（標點字型、
    // 介面字型）；量的時候也要合併，不然換行與畫面的不一樣。
    final title = TextPainter(
      text: TextSpan(
        text: context.zh(book.name),
        style:
            Theme.of(context).textTheme.bodyMedium?.merge(_titleStyle) ??
            _titleStyle,
      ),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 2,
    )..layout(maxWidth: math.max(0, width));
    // 畫出來的每一行都進位到整數。
    final metaLine = AppTextStyles.lineHeightOf(
      context,
      _metaStyle,
    ).ceilToDouble();
    final text = title.height + AppSpacing.xs + metaLine + 2 + metaLine;
    title.dispose();
    return math.max(coverHeight, text);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final byline = [
      context.zh(book.getRealAuthor()),
      sourceName,
    ].where((text) => text.trim().isNotEmpty).join(' · ');
    return Container(
      height: heightOf(context, book),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
      child: Row(
        children: [
          SizedBox(
            width: coverWidth,
            child: AspectRatio(
              aspectRatio: 5 / 7,
              // 沒有封面或載不到時畫有聲書的預設封面；書名用畫面上顯示的
              // （繁簡轉換後），星星與音量條才和書架、書籍詳情的同一本一樣。
              child: switch (UnifiedCovers.coverOf(book)) {
                (url: final url?, :final origin) when url.trim().isNotEmpty =>
                  BookCoverWidget(
                    coverUrl: url,
                    origin: origin,
                    bookName: context.zh(book.name),
                    bookUrl: book.bookUrl,
                    kind: BookSourceKind.audio,
                    width: coverWidth,
                    height: coverHeight,
                  ),
                _ => ClipRRect(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  child: DefaultBookCover(
                    bookName: context.zh(book.name),
                    bookUrl: book.bookUrl,
                    kind: BookSourceKind.audio,
                  ),
                ),
              },
            ),
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 頁首一直顯示書名：這一份捲進頁首前淡掉，不疊在一起。
                HeaderScrollFade(
                  child: DragOverflowText(
                    child: UiText(
                      context.zh(book.name),
                      translate: false,
                      maxLines: 2,
                      style: AppTextStyles.titleMd.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
                if (byline.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  DragOverflowText(
                    child: UiText(
                      byline,
                      translate: false,
                      maxLines: 1,
                      style: AppTextStyles.bodySm.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
                if (episodes > 0) ...[
                  const SizedBox(height: 2),
                  DragOverflowText(
                    child: UiText(
                      '共 $episodes 集',
                      maxLines: 1,
                      style: AppTextStyles.bodySm.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

enum _EpisodeState { finished, playing, paused, ahead }

/// 集數清單的一列（列高 48，字放大時跟著長高）：右側只寫收聽狀態——聽完、聽到幾分幾秒、
/// 正在播的音波圖示、已下載的小勾。
class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.chapter,
    required this.state,
    required this.position,
    required this.downloaded,
    required this.onTap,
  });

  static const double height = 48;

  /// 每一列實際多高：集名與分卷標題（[GroupedRow]，一行字加上下內距）都放得
  /// 下。清單照固定的列高換算捲動位置，所以先算好，不讓各列自己長高。
  static double heightOf(BuildContext context) => math.max(
    height,
    MediaQuery.textScalerOf(context).scale(AppTextStyles.bodyBase.fontSize!) *
            1.3 +
        AppSpacing.md * 2,
  );

  final BookChapter chapter;
  final _EpisodeState state;
  final ValueNotifier<Duration> position;
  final bool downloaded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final current =
        state == _EpisodeState.playing || state == _EpisodeState.paused;
    final titleColor = switch (state) {
      _EpisodeState.finished => scheme.onSurfaceVariant,
      _EpisodeState.playing => scheme.primary,
      _ => scheme.onSurface,
    };
    final status = switch (state) {
      _EpisodeState.finished => UiText(
        '聽完',
        style: AppTextStyles.bodySm.copyWith(color: scheme.onSurfaceVariant),
      ),
      _EpisodeState.playing => Icon(
        Icons.graphic_eq_rounded,
        size: 20,
        color: scheme.primary,
      ),
      _EpisodeState.paused => ValueListenableBuilder<Duration>(
        valueListenable: position,
        builder: (context, at, _) => UiText(
          '聽到 ${formatPlayTime(at)}',
          style: AppTextStyles.bodySm.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
      _EpisodeState.ahead => null,
    };
    return Semantics(
      button: true,
      selected: current,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          height: heightOf(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppGrouped.rowPadding,
            ),
            child: Row(
              children: [
                Expanded(
                  child: DragOverflowText(
                    child: UiText(
                      context.zh(chapter.title),
                      translate: false,
                      maxLines: 1,
                      style: AppTextStyles.bodyBase.copyWith(
                        color: titleColor,
                        fontWeight: current ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                ),
                if (status != null) ...[
                  const SizedBox(width: AppSpacing.md),
                  status,
                ],
                if (downloaded) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Icon(
                    Icons.download_done_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 播放時間：一小時內「mm:ss」，以上「h:mm:ss」。
String formatPlayTime(Duration value) {
  String two(int n) => n.toString().padLeft(2, '0');
  final seconds = value.inSeconds % 60;
  final minutes = value.inMinutes % 60;
  final hours = value.inHours;
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
}

/// 底部：膠囊上方的三顆圓鈕（倍速、定時、播放模式）與浮動玻璃膠囊（集名、
/// 進度條、五顆控制鍵）。
///
/// 和閱讀選單同一套配色：清單的卡片和 App 的玻璃在淺色可以同色，用 App 的
/// 玻璃會和底下的清單連成一片。
class _ControlDock extends StatelessWidget {
  const _ControlDock({required this.player, required this.built});

  /// 圓鈕、間距與膠囊的高度。
  static double heightOf(BuildContext context) =>
      AppGlass.buttonSize +
      AppSpacing.md +
      _capsuleHeightOf(context) +
      AppSpacing.sm;

  /// 一般字級下膠囊高 148；集名與時間那兩行字放大多少，膠囊就跟著長多少，
  /// 控制鍵才不會被擠出去。
  static double _capsuleHeightOf(BuildContext context) {
    double grown(TextStyle style) => math.max(
      0,
      AppTextStyles.lineHeightOf(context, style) -
          style.fontSize! * style.height!,
    );
    return 148 + grown(AppTextStyles.uiMd) + grown(AppTextStyles.labelSm);
  }

  /// 膠囊與進度條、播放鍵、上方圓鈕各是第幾塊；第一塊是上面的清單。
  static const int _capsulePiece = 2;
  static const int _controlsPiece = 3;
  static const int lastPiece = 4;

  static SliderThemeData sliderThemeOf(BuildContext context) =>
      ReaderBottomMenu.sliderThemeOf(context, ReaderMenuStyle.of(context));

  /// 膠囊內容的左右緣：進度條的軌道從這裡畫起（兩端各留半顆圓鈕），時間的字
  /// 與最左、最右那兩顆鈕看得到的圖示也切齊這條線。
  static double trackInsetOf(SliderThemeData theme) =>
      theme.thumbShape!.getPreferredSize(true, false).width / 2;

  final AudiobookPlayer player;

  /// 頁面建到第幾塊（[FramePiece]）。
  final ValueListenable<int> built;

  @override
  Widget build(BuildContext context) {
    final menuStyle = ReaderMenuStyle.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final tint = menuStyle.glassTintOf(context);
    final dock = Padding(
      padding: ReadableWidth.cardInsetOf(context)
          .copyWith(bottom: bottomInset + AppSpacing.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FramePiece(
            index: lastPiece,
            built: built,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                ListenSelect(
                  listenable: player,
                  select: () => player.speed,
                  builder: (_, speed, _) => GlassIconButton(
                    icon: Icons.speed_rounded,
                    label: '${_speedText(speed)}×',
                    tooltip: '倍速',
                    tint: tint,
                    color: menuStyle.foreground,
                    onPressed: () => _showSpeed(context),
                  ),
                ),
                SleepTimerButton(
                  timer: player.sleepTimer,
                  tooltip: '定時',
                  tint: tint,
                  color: menuStyle.foreground,
                  accent: menuStyle.accent,
                  accentMuted: menuStyle.accentMuted,
                  onPressed: () => _showTimer(context),
                ),
                ListenSelect(
                  listenable: player,
                  select: () => player.mode,
                  builder: (_, mode, _) => GlassIconButton(
                    icon: _modeIcon(mode),
                    tooltip: mode.label,
                    tint: tint,
                    color: menuStyle.foreground,
                    onPressed: player.cycleMode,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: _capsuleHeightOf(context),
            child: GlassSurface(
              borderRadius: AppRadius.cardXl,
              tint: tint,
              grouped: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                child: Column(
                  children: [
                    ListenSelect(
                      listenable: player,
                      select: () => player.chapter?.title ?? '',
                      builder: (context, title, _) => DragOverflowText(
                        child: UiText(
                          context.zh(title),
                          translate: false,
                          maxLines: 1,
                          style: AppTextStyles.uiMd.copyWith(
                            color: menuStyle.foreground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    ListenSelect(
                      listenable: player,
                      select: () => player.duration,
                      builder: (_, total, _) =>
                          _ProgressBar(player: player, total: total),
                    ),
                    const Spacer(),
                    FramePiece(
                      index: _controlsPiece,
                      built: built,
                      child: _Controls(player: player),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return FramePiece(
      index: _capsulePiece,
      built: built,
      child: DerivedTheme(derive: ReaderMenuStyle.menuThemeOf, child: dock),
    );
  }

  static String _speedText(double speed) {
    final text = speed.toStringAsFixed(2);
    return text.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  static IconData _modeIcon(AudiobookPlayMode mode) => switch (mode) {
    AudiobookPlayMode.inOrder => Icons.playlist_play_rounded,
    AudiobookPlayMode.singleLoop => Icons.repeat_one_rounded,
    AudiobookPlayMode.shuffle => Icons.shuffle_rounded,
    AudiobookPlayMode.listLoop => Icons.repeat_rounded,
  };

  void _showSpeed(BuildContext context) {
    unawaited(
      AppBottomSheet.showCustom<void>(
        context: context,
        builder: (sheetContext) => ListenableBuilder(
          listenable: player,
          builder: (context, _) => AppBottomSheet(
            title: '倍速',
            children: [
              GroupedSection(
                children: [
                  GroupedContent(
                    padding: GroupedContent.stepperPadding,
                    child: NumberStepperRow(
                      label: '倍速',
                      value: player.speed,
                      min: AudiobookPlayer.minSpeed,
                      max: AudiobookPlayer.maxSpeed,
                      step: 0.25,
                      fractionDigits: 2,
                      trimZeroFraction: true,
                      unit: '倍',
                      onChanged: (value) => unawaited(player.setSpeed(value)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showTimer(BuildContext context) {
    final card = SleepTimerSection.card(player.sleepTimer);
    unawaited(
      AppBottomSheet.showCustom<void>(
        context: context,
        builder: (_) => AppBottomSheet(
          title: '定時',
          children: [
            card.withRows([for (final row in card.children) _LaterCard(row)]),
          ],
        ),
      ),
    );
  }
}

/// 定時面板的那張卡片：面板還在畫面外的那一格先佔好高度，露出來的那一格才建
/// （[PaceableRow]）。整張和面板擠在點下去的那一格，會慢一拍才滑出來
/// （ADR 0037 策略一）。
class _LaterCard extends StatelessWidget implements PaceableRow {
  const _LaterCard(this.child);

  final Widget child;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(child, context: context, width: width);

  @override
  Widget build(BuildContext context) => child;
}

/// 進度條與已播／總長；播著時只有這一塊跟著位置重建，看得出差別才重建
/// （[PlaybackSteps]）。拖動時畫拖到的位置（[_scrubbing]），不跟著播放位置跳
/// 回去，放開才跳過去（同漫畫的進度條）。
///
/// 不看有沒有開讀屏：Android 上任何無障礙服務（自動點擊、隨選朗讀）讀過一次
/// 畫面，系統給的讀屏狀態就一直是開著的，照它重建等於每次回報都重畫。讀屏念的
/// 百分比和畫面上的時間一起更新；讀屏、開關控制與鍵盤往前往後跳，則從播放器
/// 當下的位置算（[_landing]）。
class _ProgressBar extends StatefulWidget {
  const _ProgressBar({required this.player, required this.total});

  final AudiobookPlayer player;

  /// 這一集多長；換了才重建。
  final Duration? total;

  @override
  State<_ProgressBar> createState() => _ProgressBarState();
}

class _ProgressBarState extends State<_ProgressBar> {
  /// 拖到的位置（毫秒）；沒在拖時是 null。
  double? _scrubbing;

  /// 手指按下時是哪一集、總長多少（毫秒），只在按下時記。拖的途中換了集、
  /// 重載這一集（總長先變成沒有）或總長變了，這次拖動就整次作廢
  /// （[_dropStaleDrag]）：進度條跟著播放位置，手指再移動、放開都不算，下一次
  /// 按下才重新記。
  (int, int)? _dragIn;

  /// 手指（或滑鼠）正按在進度條上。
  bool _touching = false;

  /// 這一次調整的落點要加多少（毫秒）：手指拖到哪就是哪，是 0；讀屏與鍵盤是從
  /// 滑桿手上的位置加減一步，補上它比播放器慢了多少。
  double _behind = 0;

  final FocusNode _focus = FocusNode(debugLabel: '有聲書進度條');
  late bool _focused = _focus.hasFocus;

  AudiobookPlayer get player => widget.player;

  (int, int) get _playingIn =>
      (player.chapterIndex, player.duration?.inMilliseconds ?? 0);

  @override
  void initState() {
    super.initState();
    player.addListener(_dropStaleDrag);
    _focus.addListener(_syncFocused);
  }

  @override
  void didUpdateWidget(_ProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.player, player)) return;
    oldWidget.player.removeListener(_dropStaleDrag);
    player.addListener(_dropStaleDrag);
    _dragIn = null;
    _scrubbing = null;
  }

  @override
  void dispose() {
    player.removeListener(_dropStaleDrag);
    _focus.dispose();
    super.dispose();
  }

  void _syncFocused() {
    if (_focused != _focus.hasFocus) setState(() => _focused = _focus.hasFocus);
  }

  /// 播放器一換集、重載就查，不等下一幀：同一幀裡重載完，總長又和原來一樣。
  void _dropStaleDrag() {
    if (_dragIn == null || _dragIn == _playingIn) return;
    setState(_endDrag);
  }

  void _endDrag() {
    _dragIn = null;
    _scrubbing = null;
  }

  void _startChange(double shown) {
    _dragIn = _playingIn;
    _behind = _touching ? 0 : player.position.value.inMilliseconds - shown;
  }

  /// 滑桿報的位置 [ms] 實際落在哪；滑桿已經到頭或到尾時就是頭尾。
  double _landing(double ms, int max) =>
      ms <= 0 || ms >= max ? ms : (ms + _behind).clamp(0, max).toDouble();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final total = widget.total;
    final sliderTheme = _ControlDock.sliderThemeOf(context);
    final timeStyle = AppTextStyles.labelSm.copyWith(
      color: scheme.onSurfaceVariant,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return PlaybackSteps(
      position: player.position,
      total: total,
      // 進度條約 330 點寬，一格不到一點。
      steps: 400,
      seconds: true,
      everyReport: _focused,
      builder: (context, played) {
        final max = total?.inMilliseconds ?? 0;
        final scrubbing = _scrubbing;
        final at = scrubbing == null
            ? played
            : Duration(milliseconds: scrubbing.round());
        final value = max <= 0
            ? 0.0
            : at.inMilliseconds.clamp(0, max).toDouble();
        return Column(
          children: [
            SliderTheme(
              data: sliderTheme,
              child: SizedBox(
                height: 28,
                child: Listener(
                  onPointerDown: (_) => _touching = true,
                  onPointerUp: (_) => _touching = false,
                  onPointerCancel: (_) => _touching = false,
                  child: Slider(
                    focusNode: _focus,
                    value: value,
                    max: max <= 0 ? 1 : max.toDouble(),
                    // 讀屏與鍵盤每調一次也照這三步走。
                    onChangeStart: _startChange,
                    onChanged: max <= 0
                        ? null
                        : (ms) {
                            if (_dragIn != _playingIn) return;
                            setState(() => _scrubbing = _landing(ms, max));
                          },
                    onChangeEnd: (ms) {
                      final moved = _scrubbing != null && _dragIn == _playingIn;
                      setState(_endDrag);
                      if (!moved) return;
                      final to = _landing(ms, max).round();
                      unawaited(player.seek(Duration(milliseconds: to)));
                    },
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: _ControlDock.trackInsetOf(sliderTheme),
              ),
              // 兩端各一個時間；窄手機把字放很大、並排放不下時一起縮小。
              child: LayoutBuilder(
                builder: (context, box) => FittedBox(
                  fit: BoxFit.scaleDown,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: box.maxWidth),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        UiText(formatPlayTime(at), style: timeStyle),
                        const SizedBox(width: AppSpacing.sm),
                        UiText(
                          total == null ? '--:--' : formatPlayTime(total),
                          style: timeStyle,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 上一集、倒退 10 秒、播放鍵（主色實心圓）、快轉 10 秒、下一集；播放狀態變了
/// 只重建那一顆。
class _Controls extends StatelessWidget {
  const _Controls({required this.player});

  static const double _playSize = 52;
  static const double _iconSize = 28;

  /// 上一集、下一集的圖形離 [_iconSize] 的圖示框邊多遠（24 格裡空 6 格）。
  static const double _skipIconInset = _iconSize * 6 / 24;

  final AudiobookPlayer player;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // 最左、最右兩顆只把圖示往外挪到軌道的兩端，鈕與點擊範圍不動。
    final outward =
        (kMinInteractiveDimension - _iconSize) / 2 +
        _skipIconInset -
        _ControlDock.trackInsetOf(_ControlDock.sliderThemeOf(context));
    Widget button(
      IconData icon,
      String tooltip,
      VoidCallback? onPressed, {
      double shift = 0,
    }) => PressScaleButton(
      builder: (_, states) => IconButton(
        statesController: states,
        style: PressScaleButton.style,
        icon: Transform.translate(
          offset: Offset(shift, 0),
          child: Icon(icon, size: _iconSize),
        ),
        tooltip: tooltip,
        color: scheme.onSurface,
        onPressed: onPressed,
      ),
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        // 頭尾沒有上一集、下一集時灰掉（ADR 0059）。
        ListenSelect(
          listenable: player,
          select: () => player.hasPrevious,
          builder: (_, enabled, _) => button(
            Icons.skip_previous_rounded,
            '上一集',
            enabled ? () => unawaited(player.previous()) : null,
            shift: -outward,
          ),
        ),
        button(
          Icons.replay_10_rounded,
          '倒退 10 秒',
          () => unawaited(player.skipBy(-AudiobookPlayer.skipStep)),
        ),
        ListenSelect(
          listenable: player,
          select: () => (player.playing, player.loading),
          builder: (context, value, _) {
            final (playing, loading) = value;
            return Semantics(
              button: true,
              // 接著聽一律叫「繼續」，同朗讀與下載。
              label: context.ui(playing ? '暫停' : '繼續'),
              excludeSemantics: true,
              // 排除子語意也排除了 PressScale 的點擊：讀屏的點擊接在這裡。
              onTap: () => unawaited(player.toggle()),
              child: PressScale(
                onTap: () => unawaited(player.toggle()),
                child: Container(
                  width: _playSize,
                  height: _playSize,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                  child: loading
                      ? Padding(
                          padding: const EdgeInsets.all(15),
                          child: CircularProgressIndicator(
                            strokeWidth: 2.5,
                            color: scheme.onPrimary,
                          ),
                        )
                      : Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 32,
                          color: scheme.onPrimary,
                        ),
                ),
              ),
            );
          },
        ),
        button(
          Icons.forward_10_rounded,
          '快轉 10 秒',
          () => unawaited(player.skipBy(AudiobookPlayer.skipStep)),
        ),
        ListenSelect(
          listenable: player,
          select: () => player.hasNext,
          builder: (_, enabled, _) => button(
            Icons.skip_next_rounded,
            '下一集',
            enabled ? () => unawaited(player.next()) : null,
            shift: outward,
          ),
        ),
      ],
    );
  }
}
