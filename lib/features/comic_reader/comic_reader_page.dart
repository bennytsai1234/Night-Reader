import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/features/reader/features/auto_page/auto_page_hold.dart';
import 'package:night_reader/features/reader/screen/sync_hint.dart';
import 'package:night_reader/features/reader/features/menu/reader_failure_layer.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/features/comic_reader/comic_page_view.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/comic/comic_chapter_download.dart';
import 'package:night_reader/core/comic/comic_chapter_numbers.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/network/offline_failures.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/features/about/external_url_launcher.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/progress_write_queue.dart';
import 'package:night_reader/features/reader/session/reader_session_facade.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_controller.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_departure.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_layout.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_panel.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/features/settings/comic_paper_tint.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_groups.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_device_channel.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/shared/widgets/text/steady_text_style.dart';
import 'package:night_reader/features/reader/screen/reader_volume_keys.dart';
import 'package:night_reader/features/reader/screen/reader_window_settings.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/reader/screen/deferred_reader_menus.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/navigation/status_bar.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/lists/grouped_section.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:night_reader/shared/theme/theme_reveal_scope.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';

import 'comic_page_source.dart';
import 'comic_paper_tint_row.dart';
import 'comic_progress_sync.dart';
import 'comic_reader_menu.dart';
import 'comic_strip_model.dart';
import 'comic_strip_view.dart';
import 'network_comic_page_source.dart';

/// 漫畫閱讀器：條漫加上閱讀選單。
/// 平常只有圖，點一下照閱讀偏好的點擊區域叫出選單或捲動；進度記「第幾話
/// 第幾張」（`Book.charOffset` 是第幾張，`visualOffsetPx` 是在那張讀到幾成，
/// 只用在這台回到原處）。
class ComicReaderPage extends StatefulWidget {
  const ComicReaderPage({
    super.key,
    required this.book,
    this.startChapter,
    this.initialChapters = const <BookChapter>[],
    this.pageSource,
  });

  final Book book;

  /// 從第幾話開頭讀；null 是接著上次讀到的地方。
  final int? startChapter;
  final List<BookChapter> initialChapters;

  /// 圖從哪裡來；null 時照書源（網路書）。測試與本地漫畫傳自己的。
  final ComicPageSource? pageSource;

  @override
  State<ComicReaderPage> createState() => _ComicReaderPageState();
}

enum _MoreAction {
  changeSource,
  refetchChapter,
  login,
  bookDetail,
  globalSettings,
}

class _ComicReaderPageState extends State<ComicReaderPage>
    with TickerProviderStateMixin, SyncHint<ComicReaderPage, ComicLocation>
    implements ReaderExitFlowDelegate {
  static const Duration _saveDelay = Duration(milliseconds: 400);

  final ReaderSettingsController _settings = ReaderSettingsController();
  final _menu = ReaderMenuController();
  late final _departure = ReaderMenuDeparture(_menu);
  final ValueNotifier<bool> _autoScrolling = ValueNotifier(false);
  final ValueNotifier<int> _currentChapter = ValueNotifier(0);
  final ValueNotifier<ComicMenuProgress> _progress = ValueNotifier(
    const ComicMenuProgress(chapterIndex: 0, pageIndex: 0, pageCount: 0),
  );
  final ReaderSidePanelController _chapterPanel = ReaderSidePanelController();
  final ComicStripController _strip = ComicStripController();

  /// 「更多」與裡面選的事做完之前，條漫停在原處；漫畫偏好不算，邊調速度
  /// 邊看。
  late final AutoPageHold _panelHold = AutoPageHold(_syncAutoScrollPause);

  /// 選單、目錄或面板蓋著時自動捲動暫停（同文字閱讀器）。
  void _syncAutoScrollPause() => _strip.setAutoScrollPaused(
    _menu.controlsVisible.value ||
        _chapterPanel.shown.value ||
        _panelHold.active,
  );

  /// 開書、跳章與換內容時蓋在條漫上的紙，和文字閱讀器同一套
  /// ：骨架長完停在最深，
  /// 畫面上的圖讀完才收住呼吸、照骨架換場掀開。
  late final LoadingVeilController _veil = LoadingVeilController(
    vsync: this,
    onHidden: () => _paperShown.value = false,
    rhythm: AppMotion.comicVeil,
  );

  /// 紙攔著觸控（蓋下起到掀開前）：點一下只叫出或收起選單，捲動、縮放、
  /// 音量鍵與自動捲動都不動條漫。紙那一層只照它與 [_paperShown] 重建，掀紙
  /// 開始與紙拿掉的那一幀不重建條漫與選單。
  final ValueNotifier<bool> _paperHolds = ValueNotifier(true);

  /// 紙在畫面上（蓋著、淡入或掀開中）。
  final ValueNotifier<bool> _paperShown = ValueNotifier(true);

  /// 紙整張蓋滿、還在等內容（[ComicStripView.covered]）。只有條漫聽它：
  /// 換話與掀紙前不為它重建選單與目錄。
  final ValueNotifier<bool> _stripCovered = ValueNotifier(true);

  /// 上下選單與亮度條建好了沒：開書時條漫先建，接著一幀建一塊
  /// （[DeferredReaderMenus]）。
  final ValueNotifier<bool> _menusReady = ValueNotifier(false);

  /// 這一次蓋紙（開書、跳章、換內容）；又蓋一次就換一個，等著掀的舊的
  /// 那次作廢。
  Object _paperRun = Object();

  /// 等畫面上的圖讀完的那一次（[ComicStripView.onScreenReady]）。
  Completer<void>? _screenWaiter;

  List<BookChapter> _chapters = const [];
  BookSource? _source;
  ComicStripModel? _model;
  double _initialFraction = 0;
  Object? _loadError;

  /// 因為手機沒有網路載不到的：開書（[_openPlace]）、哪一話、哪一張圖。
  final OfflineFailures _offline = OfflineFailures();
  static const Object _openPlace = 'open';

  /// 條漫畫出來時用到的設定：紙色與章名的繁簡。只有這兩項變了才重建條漫
  /// 與選單，拖亮度條這類每幀都通知的設定不重建它們。
  late ({ComicPaperTint tint, int chineseConvert}) _stripLook;

  ({ComicPaperTint tint, int chineseConvert}) get _stripLookNow => (
    tint: _settings.comicPaperTint,
    chineseConvert: _settings.chineseConvert,
  );

  void _onSettings() {
    final next = _stripLookNow;
    if (next != _stripLook) setState(() => _stripLook = next);
  }

  late final _progressWrites = ProgressWriteQueue<ComicLocation>(
    write: _save,
    debounce: _saveDelay,
  );
  ComicLocation? _location;

  ComicLocation get _readingLocation {
    final model = _model;
    return _location ??
        ComicLocation(
          model?.anchorChapter ?? _book.chapterIndex,
          model?.anchorPage ?? _book.charOffset,
          fraction: _initialFraction,
        );
  }

  late final ComicProgressSync _sync = ComicProgressSync(
    book: _book,
    bookDao: getIt<BookDao>(),
    current: () => _model == null ? null : _readingLocation,
    flush: _flush,
    titles: () => [for (final chapter in _chapters) chapter.title],
    ids: () => [for (final chapter in _chapters) chapter.url],
    jumpTo: _jumpToLanding,
    onProgressSuggestion: _showSyncHint,
    resumes: widget.startChapter == null,
    busy: () => _autoScrolling.value,
  );

  Book get _book => widget.book;

  /// 閱讀器開著時，開 App 或還原備份的清理不動這本書（[BooksInUse]）。
  late final BookInUse _inUse;

  StreamSubscription<AppEvent>? _moves;

  /// 這頁讀圖用的書源網址。書可能和其他頁面共用、那邊先改了 [_book] 的
  /// 網址，照這個比對是不是這本書的書源搬家。
  late String _origin;

  @override
  void initState() {
    super.initState();
    _inUse = BooksInUse.hold(widget.book.bookUrl);
    _origin = widget.book.origin;
    if (!widget.book.isLocal) {
      _moves = AppEventBus()
          .onName(AppEventBus.sourceMoved)
          .listen((event) => _followMove(event.data as SourceMovedEvent));
    }
    _strip.onAutoScrollStopped = () => _autoScrolling.value = false;
    _chapterPanel.shown.addListener(_syncAutoScrollPause);
    _menu.controlsVisible.addListener(() {
      _syncAutoScrollPause();
      if (_menu.controlsVisible.value) dismissSyncHint();
      final behind = _menuBehind;
      if (_menu.controlsVisible.value && behind != null) {
        _refreshProgress(behind.chapterIndex, behind.pageIndex);
      }
    });
    _stripLook = _stripLookNow;
    _settings.addListener(_onSettings);
    unawaited(_settings.loadSettings());
    // 點書當下就開始抓雲端進度，換頁動畫播完時不用再等一次。
    _sync.prefetch();
    // 紙上的骨架隨換頁動畫長出（同文字閱讀器開書）。
    _veil.cover();
    unawaited(_open());
    unawaited(_revealWhenReady(_paperRun));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _veil.reduceMotion = MediaQuery.disableAnimationsOf(context);
    _veil.skeletonReveal = SkeletonReveal.of(context);
  }

  @override
  void dispose() {
    dismissSyncHint();
    // 存好最後的位置再上傳（[ComicProgressSync.dispose] 會先 flush）。
    _sync.dispose();
    _inUse.release();
    unawaited(_moves?.cancel());
    _model?.dispose();
    _offline.dispose();
    _settings
      ..removeListener(_onSettings)
      ..dispose();
    _departure.dispose();
    _menu.dispose();
    _autoScrolling.dispose();
    _currentChapter.dispose();
    _progress.dispose();
    _chapterPanel.dispose();
    _veil.dispose();
    _paperHolds.dispose();
    _paperShown.dispose();
    _stripCovered.dispose();
    _menusReady.dispose();
    super.dispose();
  }

  // ─── 開書與進度 ─────────────────────────────────────────────────────

  Future<void> _open() async {
    try {
      var chapters = widget.initialChapters;
      if (chapters.isEmpty) {
        chapters = await getIt<ChapterDao>().getByBook(_book.bookUrl);
      }
      BookSource? source;
      if (!_book.isLocal) {
        source = await getIt<BookSourceDao>().getByUrl(_book.origin);
        if (source == null) throw StateError('找不到這本書的書源');
        // 目錄抓不到也要知道書源，失敗畫面才給得出「登入」「前往驗證」。
        _source = source;
        if (chapters.isEmpty) {
          chapters = await BookSourceService().getChapterList(source, _book);
          if (chapters.isEmpty) throw TocEmptyException('目錄是空的');
          if (_book.isInBookshelf) {
            chapters = await getIt<ChapterDao>().fillMissingChapters(
              _book.bookUrl,
              chapters,
              revision: await _inUse.revision,
            );
          }
        }
      }
      if (chapters.isEmpty) throw StateError('目錄是空的');
      // 換頁動畫播完才建條漫：建整條條漫與選單很重，放在動畫途中會掉幀
      // （ADR 0037 等靜止再放）；動畫期間畫和條漫同比例的骨架。
      await _routeSettled();
      if (!mounted) return;
      // 骨架長完才建條漫：建條漫那一幀很重，不落在骨架長出途中。
      await _veil.grown;
      if (!mounted) return;
      _sync.start();
      // 接著上次讀的地方開：先抓這本的雲端進度一下，比這台新就照它開。
      final resume = await _sync.openLocation();
      if (!mounted) return;
      // 等目錄或雲端進度時骨架可能已經開始呼吸：建條漫那一幀很重，先等這
      // 一口呼完、停在最深（ADR 0037「掀紙前建好正文畫面不在呼吸途中停」）。
      await _veil.settleBreath();
      if (!mounted) return;
      final start = widget.startChapter;
      final chapterIndex = (start ?? resume?.chapterIndex ?? _book.chapterIndex)
          .clamp(0, chapters.length - 1);
      final ComicPageSource pageSource;
      if (widget.pageSource case final given?) {
        pageSource = given;
      } else if (_book.isLocal) {
        // 本地漫畫：每話是書的資料夾裡的一個 CBZ（ADR 0052）。
        pageSource = ComicChapterFilesSource(
          (index) async =>
              LocalComicService.chapterPathOf(_book, chapters[index]) ??
              (throw StateError('這一話的檔案不在書的資料夾裡')),
        );
      } else {
        pageSource = NetworkComicPageSource(
          book: _book,
          // 開書途中書源搬家（[_followMove]）時已經換成新的。
          source: _source!,
          chapters: chapters,
        );
      }
      final model = ComicStripModel(
        source: pageSource,
        chapterCount: chapters.length,
        chapterIndex: chapterIndex,
        pageIndex: start == null ? resume?.pageIndex ?? _book.charOffset : 0,
        isReadable: (index) => !chapters[index].isSkippedWhenReading,
        offline: _offline,
      )..addListener(_onModel);
      setState(() {
        _chapters = chapters;
        _model = model;
        _initialFraction = start == null && !model.anchorMoved
            ? (resume?.fraction ?? _book.visualOffsetPx)
                  .clamp(0.0, 1.0)
                  .toDouble()
            : 0;
      });
      // 存的位置是分卷標題時，模型已經換到它後面那一話。
      _currentChapter.value = model.anchorChapter;
      _refreshProgress(model.anchorChapter, model.anchorPage);
      model.start();
      _sync.bookOpened();
      // 條漫建好、畫出來之後才建選單，一幀建一樣，紙這時停著不動；圖還沒
      // 讀完就照常停一下再呼吸。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      _menusReady.value = true;
      for (var i = 0; i < ReaderMenuLayout.pieces; i++) {
        await WidgetsBinding.instance.endOfFrame;
      }
      if (mounted && _screenWaiter != null) _veil.resumeBreath();
    } catch (error) {
      if (!mounted) return;
      _offline.failed(_openPlace, network: isNetworkFailure(error));
      setState(() => _loadError = error);
      _onScreenReady();
    }
  }

  /// 重開：紙淡入蓋過失敗畫面，蓋滿才重開。
  void _retryOpen() {
    unawaited(
      _replaceContent(() {
        setState(() => _loadError = null);
        unawaited(_open());
      }),
    );
  }

  // ─── 紙 ─────────────────────────────────────────────────────────────

  /// 換掉條漫的內容（跳章、重抓這一話、換目錄、重開）：紙以淡入蓋過現在
  /// 的圖，蓋滿才 [change]，接著長出骨架、等畫面上的圖讀完再掀（同文字
  /// 閱讀器跳章，ADR 0018、0037）。紙蓋著時又換一次，前一次作廢、只做
  /// 最後一次。傳回這次有沒有做到 [change]。
  Future<bool> _replaceContent(VoidCallback change) async {
    final run = _paperRun = Object();
    _stopAutoScroll();
    _screenWaiter = null;
    // 淡入的每一幀只畫紙，不重建條漫：紙蓋滿才換內容、重建。
    _paperHolds.value = true;
    _paperShown.value = true;
    _veil.cover(skeleton: false, fade: true);
    final covered = await _veil.covered;
    if (!mounted || !identical(run, _paperRun) || !covered) return false;
    _stripCovered.value = true;
    change();
    unawaited(_growThenReveal(run));
    return true;
  }

  /// 換好內容的那一幀（很重，整張紙蓋著、畫面不動）畫完才長出骨架。
  Future<void> _growThenReveal(Object run) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !identical(run, _paperRun)) return;
    _veil.showSkeleton();
    await _revealWhenReady(run);
  }

  /// 畫面上的圖讀完（或開書、這一話失敗）後掀紙：先收住呼吸、停在最深，
  /// 條漫照常畫好，再停 [AppMotion.stillGap] 才照骨架換場掀開（同文字閱讀
  /// 器的 `_revealWhenStill`，ADR 0035、0037）。
  Future<void> _revealWhenReady(Object run) async {
    bool current() => mounted && identical(run, _paperRun);
    if (_loadError == null) {
      final waiter = _screenWaiter = Completer<void>();
      _strip.checkScreenReady();
      await waiter.future;
      if (!current()) return;
    }
    await _veil.settleBreath();
    if (!current()) return;
    _stripCovered.value = false;
    // 條漫換回照常畫的那一幀之後才算停頓。
    await WidgetsBinding.instance.endOfFrame;
    if (!current()) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!current()) return;
    await Future<void>.delayed(AppMotion.stillGap);
    if (!mounted || !identical(run, _paperRun)) return;
    _paperHolds.value = false;
    _veil.reveal(SkeletonReveal.of(context));
  }

  void _onScreenReady() {
    final waiter = _screenWaiter;
    if (waiter == null || waiter.isCompleted) return;
    _screenWaiter = null;
    waiter.complete();
  }

  /// 紙蓋著時點一下：只叫出或收起選單。
  void _onPaperTap() {
    if (_menu.controlsVisible.value) {
      _menu.dismissControls();
    } else {
      _menu.showControls();
    }
  }

  /// 這一頁的進場動畫播完（沒有動畫時馬上完成）。
  Future<void> _routeSettled() async {
    // 開書從 initState 開始，那時還不能查上層的路由：先讓出一次。
    await Future<void>.value();
    if (!mounted) return;
    final animation = pageRouteOf(context)?.animation;
    if (animation == null || animation.isCompleted) return;
    final done = Completer<void>();
    void listener(AnimationStatus status) {
      if (status == AnimationStatus.forward ||
          status == AnimationStatus.reverse) {
        return;
      }
      animation.removeStatusListener(listener);
      if (!done.isCompleted) done.complete();
    }

    animation.addStatusListener(listener);
    await done.future;
  }

  void _onModel() {
    final shown = _progress.value;
    final at =
        _menuBehind ??
        (chapterIndex: shown.chapterIndex, pageIndex: shown.pageIndex);
    _refreshProgress(at.chapterIndex, at.pageIndex);
  }

  /// 選單要顯示的進度。選單收著時不推給它（收著也在元件樹上，推了就整塊
  /// 重建，捲動中每換一張就多花幾毫秒），打開的那一刻再補上。
  ({int chapterIndex, int pageIndex})? _menuBehind;

  void _refreshProgress(int chapterIndex, int pageIndex) {
    if (!_menu.controlsVisible.value) {
      _menuBehind = (chapterIndex: chapterIndex, pageIndex: pageIndex);
      return;
    }
    _menuBehind = null;
    _progress.value = ComicMenuProgress(
      chapterIndex: chapterIndex,
      pageIndex: pageIndex,
      pageCount: _model?.pageCountOf(chapterIndex) ?? 0,
    );
  }

  void _onLocation(ComicLocation location) {
    _location = location;
    _currentChapter.value = location.chapterIndex;
    _refreshProgress(location.chapterIndex, location.pageIndex);
    _progressWrites.schedule(location);
    _sync.located();
    _dismissSyncHintIfMoved();
  }

  Future<void> _save(ComicLocation location) async {
    final title = _titleOf(location.chapterIndex);
    final index = location.chapterIndex;
    final chapter = index >= 0 && index < _chapters.length
        ? _chapters[index]
        : null;
    // 閱讀器開著時檢查更新可能已換上新目錄、話數重新編號（書源在前面插了
    // 幾話）；閱讀器手上仍是開書時的目錄。寫進資料庫的序號照章節網址換成
    // 目前目錄的（書源換了網址的照換目錄時記下的新網址，換了網址又換了
    // 話數、只認得話名的照話名，[MovedChapters]），下次開書才落在同一話；
    // 新目錄裡沒有這一話時照閱讀器的序號寫。同文字閱讀器
    // （`ReaderProgressController`）。
    final chapterDao = getIt<ChapterDao>();
    int? movedAt;
    final saved = await chapterDao.transaction(() async {
      if (!await _inUse.isCurrent(getIt<BookDao>())) return false;
      final stored = chapter == null
          ? null
          : await MovedChapters.indexOf(
              chapterDao,
              _book.bookUrl,
              chapter.url,
              title: chapter.title,
              oldIndex: index,
              oldTotalCount: _chapters.length,
            );
      movedAt = await getIt<BookDao>().updateProgress(
        _book.bookUrl,
        stored ?? index,
        title,
        location.pageIndex,
        visualOffsetPx: location.fraction,
      );
      return true;
    });
    if (!saved) return;
    _book
      ..chapterIndex = location.chapterIndex
      ..charOffset = location.pageIndex
      ..visualOffsetPx = location.fraction
      ..durChapterTitle = title
      ..durChapterTime = DateTime.now().millisecondsSinceEpoch;
    if (movedAt case final time?) {
      _book.progressTime = time;
      _sync.moved();
    }
  }

  /// 換掉目前顯示的目錄或章節前先存位置。寫入失敗不重建畫面，
  /// 仍可按返回，交由離開流程決定是否保留書籍和再次儲存進度。
  Future<bool> _saveBeforeChange() async {
    try {
      await _flush();
      return mounted;
    } catch (error, stack) {
      _showNotice(failureMessage('儲存閱讀進度', error, stack));
      return false;
    }
  }

  Future<void> _flush() => _progressWrites.flush();

  /// 目錄裡的章名（存進度、換源、算缺幾話用）。
  String _titleOf(int index) =>
      index >= 0 && index < _chapters.length ? _chapters[index].title : '';

  /// 畫面上的章名：照閱讀偏好的繁簡轉換（同文字閱讀器的
  /// `ReaderChapterInfo.chapterTitleAt`）。
  String _shownTitleOf(int index) => ChineseDisplay.convert(
    _titleOf(index),
    convertType: _settings.chineseConvert,
  );

  int _gapBetween(int from, int to) =>
      ComicChapterNumbers.gapBetween(_titleOf(from), _titleOf(to));

  // ─── 操作 ───────────────────────────────────────────────────────────

  /// 點了條漫九格的第 [zone] 格：照閱讀偏好的點擊區域（和文字閱讀器同一個
  /// 值）。上一頁、下一頁是捲四分之三屏，上一章、下一章是上一話、下一話；
  /// 漫畫沒有字可以朗讀，「朗讀」當成喚起選單。選單開著時點哪裡都是收起。
  void _onTap(int zone) {
    if (_menu.controlsVisible.value) {
      _menu.dismissControls();
      return;
    }
    final actions = _settings.clickActions;
    final action = zone >= 0 && zone < actions.length
        ? ReaderTapAction.fromCode(actions[zone])
        : ReaderTapAction.menu;
    switch (action) {
      case ReaderTapAction.menu:
      case ReaderTapAction.toggleTts:
        _menu.showControls();
      case ReaderTapAction.prevPage:
        _strip.scrollByScreen(forward: false);
      case ReaderTapAction.nextPage:
        _strip.scrollByScreen(forward: true);
      case ReaderTapAction.prevChapter:
        _jumpRelative(forward: false);
      case ReaderTapAction.nextChapter:
        _jumpRelative(forward: true);
      case ReaderTapAction.openChapters:
        _openChapters();
      case ReaderTapAction.toggleAutoPage:
        _toggleAutoScroll();
      case ReaderTapAction.toggleDayNight:
        _toggleDayNight();
    }
  }

  void _openChapters() => _chapterPanel.open();

  void _dismissForReading() {
    _departure.cancel();
    _menu.dismissControls();
  }

  void _jumpTo(int chapterIndex) => unawaited(_jumpToLanding(chapterIndex, 0));

  /// 紙蓋滿後跳到第 [chapterIndex] 話第 [pageIndex] 張，傳回錨點有沒有落在
  /// 那一話那一張；紙蓋著時又跳了別處、或那一話載不下來是 false。
  Future<bool> _jumpToLanding(int chapterIndex, int pageIndex) async {
    if (_model == null) return false;
    Future<bool>? lands;
    final done = await _replaceContent(
      () => lands = _jumpModel(chapterIndex, pageIndex),
    );
    if (!done) return false;
    return lands!;
  }

  /// 條漫換到第 [chapterIndex] 話第 [pageIndex] 張（紙已經蓋滿），傳回
  /// [ComicStripModel.landsAt]。
  Future<bool> _jumpModel(int chapterIndex, int pageIndex) {
    final model = _model!;
    model.jumpTo(chapterIndex, pageIndex: pageIndex);
    final lands = model.landsAt(chapterIndex, pageIndex);
    // 那一話不能讀時錨點換到別話：記錨點落在的地方，不是要的那一話。
    _onLocation(ComicLocation(model.anchorChapter, model.anchorPage));
    return lands;
  }

  /// 拖進度條換到本話第 [page] 張：同文字閱讀器在本章內換位置，不蓋紙；
  /// 紙蓋著時不動。
  void _seekPage(int page) {
    if (_model == null || _paperHolds.value) return;
    _stopAutoScroll();
    unawaited(_jumpModel(_currentChapter.value, page));
  }

  /// 上一話、下一話：跳過分卷標題與付費章節（[BookChapter.isSkippedWhenReading]）。
  /// 這一側沒有能讀的話時，還有付費章節就是都要付費（ADR 0057），不然就是
  /// 到頭了。
  void _jumpRelative({required bool forward}) {
    final model = _model;
    if (model == null) return;
    final current = _currentChapter.value;
    final target = forward
        ? model.nextReadable(current)
        : model.previousReadable(current);
    if (target != null) {
      _jumpTo(target);
      return;
    }
    final rest = forward
        ? _chapters.skip(current + 1)
        : _chapters.take(current);
    _showNotice(
      rest.any((chapter) => chapter.isLocked)
          ? lockedChapterNotice
          : forward
          ? '已經是最後一話'
          : '已經是第一話',
    );
  }

  /// 正文已經在畫面上之後才抓到另一台較新的進度：先問要不要跳過去。
  void _showSyncHint(Future<void> Function() jump, String? chapterTitle) {
    final at = _sync.current();
    if (!mounted || at == null) return;
    offerSyncJump(at, jump, chapterTitle);
  }

  void _dismissSyncHintIfMoved() {
    final hintAt = syncHintAt;
    final now = _sync.current();
    if (hintAt != null &&
        now != null &&
        !ComicProgressSync.sameSpot(now, hintAt)) {
      dismissSyncHint();
    }
  }

  void _showNotice(String message) {
    if (mounted) AppNotice.maybeOf(context)?.show(message);
  }

  void _toggleAutoScroll() {
    if (_autoScrolling.value) {
      _stopAutoScroll();
      return;
    }
    // 紙蓋著時不開始：底下的條漫還沒露出來。
    if (_paperHolds.value) return;
    _autoScrolling.value = true;
    _menu.dismissControls();
    _strip.setAutoScroll(_settings.autoPageSpeed);
  }

  void _stopAutoScroll() {
    if (!_autoScrolling.value) return;
    _autoScrolling.value = false;
    _strip.setAutoScroll(0);
  }

  /// 深淺是整個 App 共用的設定，閱讀器切換後其他畫面一併跟著換。
  void _toggleDayNight() {
    final dark = StylePalette.of(context).brightness == Brightness.dark;
    final settings = context.read<SettingsProvider>();
    ThemeRevealScope.of(context).run(
      change: () =>
          settings.setThemeMode(dark ? ThemeMode.light : ThemeMode.dark),
    );
  }

  /// 漫畫偏好：開著時上下選單與亮度條收起，關掉後回到選單打開的樣子
  /// （同文字閱讀器的面板）。
  Future<void> _openPreferences() => openReaderMenuPanel<void>(
    context,
    open: () => ReaderMenuSheet.show<void>(
      context,
      settings: _settings,
      builder: (context) => _ComicPreferencesSheet(
        settings: _settings,
        onAutoScrollSpeed: (speed) {
          if (_autoScrolling.value) _strip.setAutoScroll(speed);
        },
      ),
    ),
    hideMenu: _menu.dismissControls,
    showMenu: _menu.showControls,
  );

  /// 「更多」：和文字閱讀器的「進階」同一種面板。
  Future<void> _showMore() => _panelHold.during(context, _pickMore);

  Future<void> _pickMore() async {
    final action = await openReaderMenuPanel(
      context,
      open: () => ReaderMenuSheet.showActions<_MoreAction>(
        context,
        settings: _settings,
        title: '更多',
        // 本地漫畫與沒有登入的書源用不到的項目灰著留在原位（ADR 0059）。
        groups: [
          // 內容來源。
          [
            AppSheetAction(
              label: '換源',
              icon: Icons.swap_horiz_rounded,
              value: _MoreAction.changeSource,
              enabled: !_book.isLocal,
            ),
            AppSheetAction(
              label: '重新取得本章',
              icon: Icons.refresh_rounded,
              value: _MoreAction.refetchChapter,
              enabled: !_book.isLocal,
            ),
            AppSheetAction(
              label: '登入',
              icon: Icons.login_rounded,
              value: _MoreAction.login,
              enabled: !_book.isLocal && (_source?.hasLogin ?? false),
            ),
          ],
          // 前往別的頁。
          const [
            AppSheetAction(
              label: '書籍詳情',
              icon: Icons.info_outline_rounded,
              value: _MoreAction.bookDetail,
            ),
            AppSheetAction(
              label: '全域系統設定',
              icon: Icons.settings_suggest_rounded,
              value: _MoreAction.globalSettings,
            ),
          ],
        ],
      ),
      hideMenu: _menu.dismissControls,
      showMenu: _menu.showControls,
    );
    if (!mounted || action == null) return;
    switch (action) {
      case _MoreAction.changeSource:
        await _showChangeSource();
      case _MoreAction.refetchChapter:
        await _refetchChapter();
      case _MoreAction.login:
        final source = _source;
        if (source == null) return;
        final changed = await openSourceLogin(context, source);
        if (changed && mounted) _model?.retryFailed();
      case _MoreAction.bookDetail:
        await _showBookDetail();
      case _MoreAction.globalSettings:
        final ticket = _departure.depart();
        final pushed = await ticket.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
        );
        if (!mounted || pushed == null) return;
        await TransitionSettled.uncovered(context);
        if (!mounted) return;
        final restored = await _inUse.replacement(getIt<BookDao>());
        if (!mounted) return;
        if (restored != null) {
          if (ModalRoute.of(context)?.isCurrent != true) return;
          unawaited(
            Navigator.of(context)
                .pushReplacement(BookOpenRoute(book: restored)),
          );
          return;
        }
        unawaited(_settings.loadSettings());
        _restoreMenu(ticket);
    }
  }

  /// 換源：清單只列漫畫源（ADR 0053）；選好後先抓目標那一話確認有圖，
  /// 再換掉書與目錄，用新書源重開閱讀器，接著讀同一話同一張。
  Future<void> _showChangeSource() async {
    final done = await ChangeSourceSheet.showForSwitch(
      context: context,
      constraints: ReaderMenuSheet.constraintsFor(context, _settings),
      book: _book,
      switchTo: _switchSource,
    );
    if (!mounted || done == null) return;
    unawaited(
      Navigator.of(context).pushReplacement(
        BookOpenRoute(book: done.migratedBook, initialChapters: done.chapters),
      ),
    );
  }

  Future<PreparedSourceSwitch> _switchSource(
    SearchBook candidate,
    SourceToc? toc,
  ) async {
    final service = SourceSwitchService(
      operationQuiescer: (oldBook) =>
          DownloadService().quiesceForSourceSwitch(oldBook),
      assetRetirer: BookCoverStorageService().handoffSourceSwitchAssets,
      keepShelfDownloaded: (bookUrl) =>
          DownloadService().keepShelfBookDownloaded(bookUrl),
    );
    await _flush();
    final location = _readingLocation;
    final title = _titleOf(location.chapterIndex);
    final prepared = await service.prepareSwitch(
      _book.copyWith(
        chapterIndex: location.chapterIndex,
        durChapterTitle: title,
        charOffset: location.pageIndex,
      ),
      candidate,
      targetChapterIndex: location.chapterIndex,
      targetChapterTitle: title.isEmpty ? null : title,
      toc: toc,
    );
    // 換源時文字書照字的位置對，漫畫沒有字：對到同名的那一話就接著同一
    // 張（新書源張數不同時，開書時夾在範圍內）。
    prepared.migratedBook.charOffset = prepared.targetChapter.title == title
        ? location.pageIndex
        : 0;
    await service.commitSwitch(_book, prepared);
    AppEventBus().fire(AppEventBus.upBookshelf);
    return prepared;
  }

  /// 書源從舊網址搬家（[AppEventBus.sourceMoved]）：資料庫裡這本書與書本
  /// 資料夾都已經改記新網址。照資料庫換上書與書源；下載好的話是照舊資料夾
  /// 打開的，照新網址重建條漫，停在原本那一張。
  Future<void> _followMove(SourceMovedEvent event) async {
    if (event.fromUrl != _origin) return;
    _origin = event.toUrl;
    final stored = await getIt<BookDao>().getByUrl(_book.bookUrl);
    final source = await getIt<BookSourceDao>().getByUrl(
      stored?.origin ?? event.toUrl,
    );
    if (!mounted) return;
    if (stored != null) {
      _book
        ..origin = stored.origin
        ..originName = stored.originName
        ..coverLocalPath = stored.coverLocalPath
        ..customCoverLocalPath = stored.customCoverLocalPath;
    } else {
      _book.origin = event.toUrl;
    }
    _origin = _book.origin;
    if (source != null) _source = source;
    if (_model == null) {
      setState(() {});
      return;
    }
    if (!await _saveBeforeChange()) return;
    unawaited(_replaceContent(() => _reloadChapters(_chapters)));
  }

  /// 刪掉這一話下載好的與抓到一半的圖，照書源重抓。
  Future<void> _refetchChapter() async {
    if (!await _saveBeforeChange()) return;
    final index = _currentChapter.value;
    final chapter = _chapters[index];
    final cbz = await ComicChapterDownload.cbzFor(_book, chapter);
    if (cbz != null) await cbz.delete();
    final partial = await ComicChapterDownload.partialDirFor(_book, chapter);
    if (await partial.exists()) await partial.delete(recursive: true);
    if (!mounted || _model == null) return;
    await _replaceContent(_restartChapter);
  }

  /// 重抓的那一話照書源重建條漫，停在原本那一張（紙已經蓋滿）。
  void _restartChapter() {
    final here = _readingLocation;
    final model = _model!;
    final source =
        widget.pageSource ??
        NetworkComicPageSource(
          book: _book,
          source: _source!,
          chapters: _chapters,
        );
    final fresh = ComicStripModel(
      source: source,
      chapterCount: _chapters.length,
      chapterIndex: here.chapterIndex,
      pageIndex: here.pageIndex,
      isReadable: (i) => !_chapters[i].isSkippedWhenReading,
      offline: _offline..clear(),
    )..addListener(_onModel);
    model
      ..removeListener(_onModel)
      ..dispose();
    setState(() {
      _model = fresh;
      _initialFraction = fresh.anchorMoved ? 0 : here.fraction;
      _location = null;
    });
    _currentChapter.value = fresh.anchorChapter;
    _refreshProgress(fresh.anchorChapter, fresh.anchorPage);
    fresh.start();
  }

  void _restoreMenu(ReaderMenuDepartureTicket ticket) {
    if (ticket.canDepart &&
        !_chapterPanel.isOnScreen &&
        (pageRouteOf(context)?.isCurrent ?? false)) {
      _menu.showControls();
    }
  }

  Future<void> _showBookDetail() async {
    final ticket = _departure.depart();
    if (!await _saveBeforeChange()) {
      if (mounted) _restoreMenu(ticket);
      return;
    }
    if (!mounted) return;
    final pushed = await ticket.push(
      context,
      MaterialPageRoute<String>(
        builder: (_) => BookDetailPage(book: _book, fromReader: true),
      ),
    );
    if (!mounted) return;
    if (pushed == null) return;
    final (targetUrl,) = pushed;
    await TransitionSettled.uncovered(context);
    if (!mounted) return;
    if (targetUrl == null) _restoreMenu(ticket);
    // 書籍詳情可能檢查到新的話：目錄變了就重讀，新的話接得上、點得到。
    final latest = await getIt<ChapterDao>().getByBook(_book.bookUrl);
    if (!mounted) return;
    final changed =
        latest.isNotEmpty &&
        (latest.length != _chapters.length ||
            latest.indexed.any(
              (entry) => entry.$2.url != _chapters[entry.$1].url,
            ));
    if (changed && !await _saveBeforeChange()) return;
    final chapters = changed ? latest : _chapters;
    final index = targetUrl == null
        ? -1
        : chapters.indexWhere((chapter) => chapter.url == targetUrl);
    if (!changed && index < 0) return;
    // 換目錄與跳到點的那一話在同一次蓋紙裡做完。
    unawaited(
      _replaceContent(() {
        if (changed) _reloadChapters(latest);
        if (index >= 0) unawaited(_jumpModel(index, 0));
      }),
    );
  }

  /// 換成新的目錄 [chapters]，條漫照網址留在原本那一話那一張。
  void _reloadChapters(List<BookChapter> chapters) {
    final model = _model;
    if (model == null) return;
    final here = _readingLocation;
    final url = _chapters[here.chapterIndex].url;
    final index = chapters.indexWhere((chapter) => chapter.url == url);
    final ComicPageSource source;
    if (widget.pageSource case final given?) {
      source = given;
    } else if (_book.isLocal) {
      source = ComicChapterFilesSource(
        (i) async =>
            LocalComicService.chapterPathOf(_book, chapters[i]) ??
            (throw StateError('這一話的檔案不在書的資料夾裡')),
      );
    } else {
      source = NetworkComicPageSource(
        book: _book,
        source: _source!,
        chapters: chapters,
      );
    }
    final fresh = ComicStripModel(
      source: source,
      chapterCount: chapters.length,
      chapterIndex: index < 0 ? 0 : index,
      pageIndex: index < 0 ? 0 : here.pageIndex,
      isReadable: (i) => !chapters[i].isSkippedWhenReading,
      offline: _offline..clear(),
    )..addListener(_onModel);
    model
      ..removeListener(_onModel)
      ..dispose();
    setState(() {
      _chapters = chapters;
      _model = fresh;
      _initialFraction = index < 0 || fresh.anchorMoved ? 0 : here.fraction;
      _location = null;
    });
    _currentChapter.value = fresh.anchorChapter;
    _refreshProgress(fresh.anchorChapter, fresh.anchorPage);
    fresh.start();
  }

  Future<void> _openWeb(String url) =>
      launchExternalUrlWithFeedback(context, url);

  /// 點書源膠囊：用瀏覽器開正在看的這一話。
  void _openChapterWeb() {
    final index = _currentChapter.value;
    final url = index >= 0 && index < _chapters.length
        ? _chapters[index].webPageUrl
        : null;
    if (url == null) {
      AppNotice.maybeOf(context)?.show('這一話沒有網頁可以開');
      return;
    }
    unawaited(_openWeb(url));
  }

  /// 離開：和文字閱讀器同一套（[ReaderPageExitCoordinator]）——沒加入
  /// 書架的書照「離開時詢問加入書架」問，不留的書清掉它的目錄與暫存。
  Future<void> _exit() => _exitCoordinator.handleExitIntent(
    context: context,
    provider: this,
    popNavigator: () => Navigator.of(context).pop(),
  );

  final ReaderPageExitCoordinator _exitCoordinator =
      ReaderPageExitCoordinator();

  @override
  Book get book => _book;

  @override
  bool shouldPromptAddToBookshelfOnExit() =>
      !_book.isInBookshelf && _settings.showAddToShelfAlert;

  @override
  Future<void> persistExitProgress() => _flush();

  @override
  Future<void> addCurrentBookToBookshelf() async {
    await const ReaderSessionFacade().addCurrentBookToBookshelf(
      inUse: _inUse,
      book: _book,
      chapters: _chapters,
      location: ReaderLocation(
        chapterIndex: _book.chapterIndex,
        charOffset: _book.charOffset,
        visualOffsetPx: _book.visualOffsetPx,
      ),
      chapterTitle: _titleOf(_book.chapterIndex),
      bookDao: getIt<BookDao>(),
      chapterDao: getIt<ChapterDao>(),
    );
    // 加入書架的漫畫整本下載（ADR 0008、0052）。
    unawaited(DownloadService().keepShelfBookDownloaded(_book.bookUrl));
  }

  @override
  Future<void> discardUnkeptBookStorage() =>
      BookStorageService().discardBook(_book);

  // ─── 畫面 ───────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final palette = StylePalette.of(context);
    final dark = palette.brightness == Brightness.dark;
    // 條漫與選單只隨 [_stripLook] 重建；設定的其他變動只重建外面這幾層
    // （狀態列、背光、音量鍵、加暗），拖亮度條時條漫不重建。
    final page = PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_chapterPanel.isOnScreen) {
          _chapterPanel.close();
        } else if (_menu.controlsVisible.value) {
          _menu.dismissControls();
        } else {
          unawaited(_exit());
        }
      },
      // 提示浮在紙上，淺色照閱讀選單的顏色；目錄或選單開著時比它們暗一階。
      child: ReaderNoticeSurface(
        menus: [_chapterPanel.shown, _menu.controlsVisible],
        child: Scaffold(
          backgroundColor: palette.readerBackground,
          body: SteadyTextStyle(child: _buildBody(context, palette, dark)),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: _settings,
      child: page,
      builder: (context, page) {
        final customBrightness = !_settings.brightnessAuto;
        return StatusBarHidden(
          hidden: _settings.hideStatusBar,
          hideNavigationBar: _settings.hideNavigationBar,
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
              statusBarBrightness: dark ? Brightness.dark : Brightness.light,
              systemNavigationBarColor: Colors.transparent,
              systemNavigationBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
            ),
            child: ReaderWindowSettings(
              keepScreenOn: _settings.keepScreenOn,
              backlight: customBrightness
                  ? ReaderBrightness.backlightFor(_settings.brightness)
                  : null,
              dim: customBrightness
                  ? ReaderBrightness.dimFor(
                      _settings.brightness,
                      maxDim: _settings.maxDim,
                    )
                  : 0,
              orientation: _settings.orientation,
              // 音量鍵翻頁同文字閱讀器（閱讀偏好的同一個開關）：選單、目錄
              // 開著，或漫畫還沒開好時照常調音量。
              child: ReaderVolumeKeys(
                enabled:
                    _settings.volumeKeyPage &&
                    ReaderDeviceChannel.supportsVolumeKeys &&
                    _model != null,
                blockers: [
                  _menu.controlsVisible,
                  _chapterPanel.shown,
                  _paperHolds,
                ],
                onKey: (volumeDown) => _strip.scrollByScreen(
                  forward: volumeDown != _settings.volumeKeyReversed,
                ),
                child: page!,
              ),
            ),
          ),
        );
      },
    );
  }

  /// 紙上骨架的方塊：和條漫還不知道寬高時的骨架同大小（寬滿、高是寬的
  /// [ComicStripModel.defaultAspectRatio] 倍），由上往下排滿畫面。
  List<Rect> _paperLines = const [];
  Size _paperSize = Size.zero;

  List<Rect> _paperLinesFor(Size size) {
    if (size == _paperSize) return _paperLines;
    _paperSize = size;
    final height = size.width * ComicStripModel.defaultAspectRatio;
    return _paperLines = [
      if (height > 0)
        for (var top = 0.0; top < size.height; top += height)
          Rect.fromLTWH(0, top, size.width, height),
    ];
  }

  /// 紙（[_veil]）：蓋著時點一下只叫出或收起選單，其他觸控不給條漫；掀開
  /// 中不攔觸控。
  Widget _buildPaper(StylePalette palette) => Positioned.fill(
    child: ValueListenableBuilder<bool>(
      valueListenable: _paperShown,
      builder: (context, shown, _) {
        if (!shown) return const SizedBox.shrink();
        return ValueListenableBuilder<bool>(
          valueListenable: _paperHolds,
          builder: (context, holds, veil) =>
              IgnorePointer(ignoring: !holds, child: veil),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _onPaperTap,
            child: LayoutBuilder(
              builder: (context, constraints) => LoadingVeil(
                controller: _veil,
                backgroundColor: palette.readerBackground,
                textColor: palette.readerText,
                lines: _paperLinesFor(constraints.biggest),
                blockRadius: Radius.zero,
              ),
            ),
          ),
        );
      },
    ),
  );

  Widget _buildBody(BuildContext context, StylePalette palette, bool dark) {
    final model = _model;
    if (model == null) {
      final loadError = _loadError;
      return Stack(
        fit: StackFit.expand,
        children: [
          if (loadError != null)
            ReaderFailureLayer(
              onBack: () => unawaited(_exit()),
              child: OfflineRetry(
                failures: _offline,
                place: _openPlace,
                onRetry: _retryOpen,
                builder: (_, offline) => ComicLoadError.view(
                  title: '打不開這本漫畫',
                  error: loadError,
                  offline: offline,
                  onRetry: _retryOpen,
                  remedy: SourceFailureRemedy.of(loadError.toString(), _source),
                ),
              ),
            ),
          _buildPaper(palette),
        ],
      );
    }
    final navigation = ReaderChapterNavigationState(
      chapterCount: _chapters.length,
      current: _currentChapter,
      scrub: _menu.scrub,
      titleFor: _shownTitleOf,
    );
    return ReaderSidePanel(
      controller: _chapterPanel,
      onOpenChanged: (open) {
        if (open) _dismissForReading();
      },
      panel: ReaderChaptersDrawer(
        shown: _chapterPanel.shown,
        settled: _chapterPanel.settled,
        preparing: _chapterPanel.preparing,
        onPreparing: _chapterPanel.waitFor,
        chapters: _chapters,
        currentChapter: _currentChapter,
        titleFor: _shownTitleOf,
        onChapterTap: (index) {
          // 付費章節不跳，目錄留著、只提示（ADR 0057）。
          if (_chapters[index].isLocked) {
            _showNotice(lockedChapterNotice);
            return;
          }
          _chapterPanel.close();
          _jumpTo(index);
        },
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: ComicStripView(
              key: ObjectKey(model),
              model: model,
              controller: _strip,
              foreground: palette.readerText,
              accent: palette.primary,
              initialFraction: _initialFraction,
              onLocation: _onLocation,
              onTap: _onTap,
              onDragStart: _dismissForReading,
              titleOf: _shownTitleOf,
              gapBetween: _gapBetween,
              webUrlOpener: (url) => unawaited(_openWeb(url)),
              remedyFor: (error) =>
                  SourceFailureRemedy.of(error.toString(), _source),
              pageTint: dark ? _stripLook.tint.color : null,
              covered: _stripCovered,
              onScreenReady: _onScreenReady,
            ),
          ),
          _buildPaper(palette),
          Positioned.fill(
            child: DeferredReaderMenus(
              ready: _menusReady,
              controlsVisible: _menu.controlsVisible,
              onHidden: _departure.menusHidden,
              builder: (controlsVisible, built) => ReaderMenuLayout(
                built: built,
                controlsVisible: controlsVisible,
                // 上下選單離邊 [AppGrouped.margin]，亮度條和它們的左緣對齊。
                brightnessSide: AppGrouped.margin,
                top: ReaderTopMenu(
                  controlsVisible: controlsVisible,
                  bookName: context.zh(_book.name),
                  navigation: navigation,
                  // 本地漫畫同本地書寫「本地」（ADR 0059），不能點。
                  originName: _book.isLocal ? '本地' : _book.originName,
                  onOpenOrigin: _book.isLocal ? null : _openChapterWeb,
                  onBack: () => unawaited(_exit()),
                  onAction: () => unawaited(_showMore()),
                ),
                bottom: ComicReaderBottomMenu(
                  controlsVisible: controlsVisible,
                  built: built,
                  progress: _progress,
                  chapterCount: _chapters.length,
                  autoScrolling: _autoScrolling,
                  dayNightIcon: dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                  dayNightTooltip: dark ? '淺色' : '深色',
                  onToggleAutoScroll: _toggleAutoScroll,
                  onToggleDayNight: _toggleDayNight,
                  onPrevChapter: () => _jumpRelative(forward: false),
                  onNextChapter: () => _jumpRelative(forward: true),
                  onSeekPage: _seekPage,
                  onOpenChapters: _openChapters,
                  onPreferences: _openPreferences,
                  onHidden: _departure.menusHidden,
                ),
                brightness: ListenableBuilder(
                  listenable: _settings,
                  builder: (context, _) => ReaderBrightnessBar(
                    auto: _settings.brightnessAuto,
                    level: _settings.brightness,
                    onAutoChanged: _settings.setBrightnessAuto,
                    onChanged: (level) =>
                        _settings.setBrightness(level, persist: false),
                    onChangeEnd: _settings.setBrightness,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 漫畫偏好面板：自動捲動速度、深色時的紙色，和閱讀偏好同一張點擊區域
/// 九格卡片（同一個值）。
class _ComicPreferencesSheet extends StatelessWidget {
  const _ComicPreferencesSheet({
    required this.settings,
    required this.onAutoScrollSpeed,
  });

  final ReaderSettingsController settings;

  /// 自動捲動中改了速度，條漫照新的速度接著捲。
  final ValueChanged<double> onAutoScrollSpeed;

  @override
  Widget build(BuildContext context) => ReaderSheetScaffold(
    title: '漫畫偏好',
    children: [
      GroupedSection(
        children: [
          GroupedContent(
            padding: GroupedContent.stepperPadding,
            child: NumberStepperRow(
              label: '自動捲動速度',
              value: settings.autoPageSpeed,
              min: ReaderSettingsController.minAutoPageSpeed,
              max: ReaderSettingsController.maxAutoPageSpeed,
              step: 0.01,
              displayScale: 100,
              unit: '%',
              onChanged: (speed) {
                settings.setAutoPageSpeed(speed);
                onAutoScrollSpeed(speed);
              },
            ),
          ),
        ],
      ),
      GroupedSection(
        header: '深色時的紙色',
        children: [
          GroupedContent(child: ComicPaperTintRow(settings: settings)),
        ],
      ),
      ReaderSettingsGroups.clickActionsOf(settings),
    ],
  );
}
