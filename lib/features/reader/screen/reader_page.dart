import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/content_quality/reader_error_diagnoser.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/content_quality/chapter_repair_sheet.dart';
import 'package:night_reader/features/reader/screen/reader_quality_banner.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/backup/bookmark_highlight_export.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlight_sheet.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlights.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/features/about/external_url_launcher.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/shared/navigation/status_bar.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/screen/reader_chapter_info.dart';
import 'package:night_reader/features/reader/screen/reader_change_source.dart';
import 'package:night_reader/features/reader/screen/reader_borrow_chapter.dart';
import 'package:night_reader/features/reader/screen/reader_menu_pages.dart';
import 'package:night_reader/features/reader/screen/reader_source_remedy.dart';
import 'package:night_reader/features/reader/use_cases/reader_page_coordinator.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart';
import 'package:night_reader/features/reader/session/reader_session_facade.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/brightness/reader_dim_overlay.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/features/reader/screen/reader_volume_keys.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_sheets.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_effect.dart';
import 'package:night_reader/features/reader/features/settings/reader_reading_mode.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/screen/reader_device_channel.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/screen/reader_window_settings.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_reveal_scope.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/reader/session/reader_progress_sync.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/session/reader_state.dart';
import 'package:night_reader/core/models/recommendation/reading_status.dart';
import 'package:night_reader/features/recommendation/reading_status_actions.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    this.openTarget,
    this.initialChapters = const <BookChapter>[],
  });

  final Book book;
  final ReaderOpenTarget? openTarget;
  final List<BookChapter> initialChapters;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage>
    with WidgetsBindingObserver, TickerProviderStateMixin
    implements ReaderExitFlowDelegate {
  static const ReaderSessionFacade _sessionFacade = ReaderSessionFacade();

  /// 左側的目錄面板。
  final ReaderSidePanelController _chapterPanel = ReaderSidePanelController();
  final ReaderPageExitCoordinator _exitCoordinator =
      ReaderPageExitCoordinator();

  late final ReaderControllerHost _host;
  late final ReaderPageCoordinator _coordinator;

  /// 換源（[ReaderChangeSource]）。
  late final ReaderChangeSource _changeSource = ReaderChangeSource(
    context: () => context,
    mounted: () => mounted,
    book: widget.book,
    host: _host,
    info: _chapterInfo,
  );

  late final ReaderBorrowChapter _borrowChapter = ReaderBorrowChapter(
    context: () => context,
    mounted: () => mounted,
    book: widget.book,
    host: _host,
    showNotice: _showNotice,
  );

  /// 從閱讀選單開出去的頁面與面板（[ReaderMenuPages]）。
  late final ReaderMenuPages _menuPages = ReaderMenuPages(
    context: () => context,
    mounted: () => mounted,
    book: widget.book,
    initialChapters: widget.initialChapters,
    host: _host,
    info: _chapterInfo,
    coordinator: _coordinator,
    remedy: _remedy,
    changeSource: _changeSource,
    showNotice: _showNotice,
    retire: () {
      _host.retire();
      _progressSync.retire();
    },
    resume: () {
      _host.resume();
      _progressSync.resume();
    },
  );

  /// 讀不到正文時的按鈕列、登入與網頁驗證（[ReaderSourceRemedy]）。
  late final ReaderSourceRemedy _remedy = ReaderSourceRemedy(
    context: () => context,
    mounted: () => mounted,
    book: widget.book,
    host: _host,
    info: _chapterInfo,
    changeSource: _changeSource,
    borrowChapter: _borrowChapter,
    showNotice: _showNotice,
    jumpToChapter: _jumpToChapterFromDrawer,
    jumpToChapterAndWait: (index) => _coordinator.jumpToChapter(index),
    exit: _handleExitIntent,
    restoreMenuWhenUncovered: () => _menuPages.restoreMenuWhenUncovered(),
  );

  /// 目前章、章名與頁首頁尾的資訊（[ReaderChapterInfo]）。
  late final ReaderChapterInfo _chapterInfo = ReaderChapterInfo(
    book: widget.book,
    initialChapters: widget.initialChapters,
    openTarget: widget.openTarget,
    runtime: () => _host.runtime,
    chineseConvert: () => _host.settings.chineseConvert,
  );
  late final ReaderProgressSync _progressSync;

  final ValueNotifier<ProgressSnapshot?> _progress =
      ValueNotifier<ProgressSnapshot?>(null);

  /// 頁首頁尾資訊列的狀態；runtime 或設定的相關值變了才更新。
  late final ValueNotifier<ReaderInfoSnapshot> _info;

  /// 下方選單的朗讀與自動翻頁狀態；只有相關的值變了才更新。
  final ValueNotifier<ReaderMenuStatus> _menuStatus =
      ValueNotifier<ReaderMenuStatus>(const ReaderMenuStatus());

  /// 下方選單離畫面左右邊多遠；設定或畫面寬度變了才更新。
  final ValueNotifier<double> _menuInset = ValueNotifier<double>(0);

  /// 上一次建畫面或換相依時的畫面寬度；[ValueNotifier] 的通知可能落在
  /// 閱讀頁拆掉、不能再查 MediaQuery 的時候，用它算選單邊距。
  double? _viewportWidth;

  /// 正文取不到時的生命週期；只有變成（或離開）取不到才通知錯誤按鈕列。
  /// 目前章的顯示章名變了就加一（[ReaderChapterNavigationState.titles]）；
  /// 章名在通知之後才換成套過標題規則的（排好正文時），所以畫完這一幀
  /// 再對一次（[_scheduleSignalSync]）。
  final ValueNotifier<int> _titleRevision = ValueNotifier(0);
  String? _shownTitle;
  bool _signalSyncQueued = false;

  final ValueNotifier<ReaderLifecycle?> _lifecycle =
      ValueNotifier<ReaderLifecycle?>(null);

  /// 上一次建畫面時交給框架的 runtime 與目錄版本：只有這兩個換了，整頁才
  /// 需要重建（開書、換目錄）；跳章與改設定都各自聽自己的值。
  ReaderRuntime? _builtRuntime;
  int? _builtChapterRevision;
  int? _builtQualityRevision;

  /// 上一次排版用的版面與尺寸；runtime 換章或重載後照它再對一次排版與
  /// 內容設定，不必為此整頁重建。
  ReaderStylePreferences? _layoutStyle;
  Size? _lastViewportSize;
  String? _visibleNoticeMessage;

  /// 畫面上那則提示；收起時只清自己的（被下一則換掉的不清）。
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _visibleNotice;
  bool _rebuildQueued = false;

  /// 正在拆閱讀頁：runtime 拆掉時還會通知一次，那時不要再更新畫面或排重建。
  bool _disposing = false;
  StreamSubscription<String>? _settingsSaveFailures;
  StreamSubscription<String>? _hostNotices;

  /// 鏡頭挖孔與曲面邊緣佔掉的上緣高度；隱藏狀態列時頁首只依它決定。
  double? _topCutoutExtent;

  /// 開書的換頁動畫與骨架淡入都播完時完成；載入等它（ADR 0018）。
  final Completer<void> _entrance = Completer<void>();

  /// 從目錄跳章時，等目錄收起的那一下；收到底、目錄從畫面上拿掉時完成。
  Completer<void>? _drawerClosed;

  /// 目錄開著時音量鍵照常調音量。
  final ValueNotifier<bool> _drawerOpen = ValueNotifier(false);

  /// 正文的紙與頁首頁尾的骨架共用的呼吸（[SharedSkeletonBreath]）：誰先
  /// 出現都照同一個相位，紙停住呼吸時頁首頁尾一起停。
  late final SharedSkeletonBreath _skeletonBreath = SharedSkeletonBreath(
    vsync: this,
  );
  bool _entranceWatched = false;

  /// 只拿來計骨架淡入的時長（頁首頁尾骨架與照紀錄畫的正文骨架都是
  /// [AppMotion.fade]）：開書時和這一頁的第一幀同時開始，從目錄跳章時和
  /// 蓋紙同時開始。
  late final AnimationController _skeletonFadeIn = AnimationController(
    vsync: this,
    duration: AppMotion.fade,
  );

  /// 閱讀器開著時，開 App 或還原備份的清理不動這本書（[BooksInUse]）。
  late final BookInUse _inUse;

  @override
  void initState() {
    super.initState();
    _inUse = BooksInUse.hold(widget.book.bookUrl);
    _host = ReaderControllerHost(
      book: widget.book,
      initialChapters: widget.initialChapters,
      openTarget: widget.openTarget,
      entrance: _entrance.future,
      onChanged: _handleControllerChanged,
      isMounted: () => mounted,
      openLocation: (runtime) => _progressSync.openLocation(runtime),
    );
    _info = ValueNotifier<ReaderInfoSnapshot>(_infoSnapshot());
    _coordinator = ReaderPageCoordinator(host: _host, showNotice: _showNotice)
      ..openChapters = _openChapters
      ..toggleDayNight = _toggleDayNight;
    _settingsSaveFailures = _host.settings.saveFailures.listen(_showNotice);
    _hostNotices = _host.notices.listen(_showNotice);
    _progressSync = ReaderProgressSync(
      book: widget.book,
      runtime: () => _host.runtime,
      onProgressSuggestion: _showSyncHint,
      bookDao: _host.dependencies.bookDao,
      openTarget: widget.openTarget,
    )..start();
    unawaited(_host.opened.then((_) => _progressSync.bookOpened()));
    _host.menu.controlsVisible.addListener(_dismissSyncHintOnMenu);
    _progress.addListener(_dismissSyncHintIfMoved);
    _progress.addListener(_maybePromptFinishedAtLastChapter);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshTopCutoutExtent());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewportWidth = MediaQuery.sizeOf(context).width;
    _syncMenuInset();
    if (_entranceWatched) return;
    _entranceWatched = true;
    unawaited(_awaitEntrance());
  }

  /// 開書的換頁動畫與骨架淡入都播完才放行載入：載入在主執行緒上的工作
  /// 不和這兩段動畫搶同一幀。系統關閉動畫時骨架直接到位，只等換頁。
  Future<void> _awaitEntrance() async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (!reduceMotion) unawaited(_skeletonFadeIn.forward());
    await Future.wait([
      TransitionSettled.entered(context),
      if (!reduceMotion)
        TransitionSettled.until(_skeletonFadeIn, (s) => s.isCompleted),
    ]);
    if (mounted && !_entrance.isCompleted) _entrance.complete();
  }

  @override
  void didChangeMetrics() {
    // 旋轉或折疊會改變挖孔位置；狀態列顯示與否不影響查到的值。
    unawaited(_refreshTopCutoutExtent());
  }

  Future<void> _refreshTopCutoutExtent() async {
    final extent = await ReaderDeviceChannel.topCutoutExtent();
    // 取不到時保留上一次的值，避免頁首在暫態中跳回系統內距。
    if (!mounted || extent == null || extent == _topCutoutExtent) return;
    setState(() => _topCutoutExtent = extent);
  }

  @override
  void dispose() {
    _disposing = true;
    WidgetsBinding.instance.removeObserver(this);
    _drawerOpen.dispose();
    _chapterPanel.dispose();
    _skeletonBreath.dispose();
    unawaited(_settingsSaveFailures?.cancel());
    unawaited(_hostNotices?.cancel());
    _menuPages.dispose();
    _coordinator.dispose();
    _progress.dispose();
    _info.dispose();
    _menuStatus.dispose();
    _menuInset.dispose();
    _lifecycle.dispose();
    _titleRevision.dispose();
    _host.menu.controlsVisible.removeListener(_dismissSyncHintOnMenu);
    _progress.removeListener(_maybePromptFinishedAtLastChapter);
    // 在 runtime 釋放前：存好最後的位置再上傳。
    _progressSync.dispose();
    _host.dispose();
    _skeletonFadeIn.dispose();
    _inUse.release();
    super.dispose();
  }

  /// 問要不要跳到另一台的進度時，畫面停在的位置；一翻頁、捲動就收起提示。
  ReaderLocation? _syncHintAt;

  static const String _syncHintMessage = '另一台讀到較新的地方';

  void _showSyncHint(Future<void> Function() jump) {
    final runtime = _host.runtime;
    if (!mounted || runtime == null) return;
    _syncHintAt = runtime.state.visibleLocation;
    _showNotice(
      _syncHintMessage,
      action: (label: '跳過去', onPressed: () => unawaited(jump())),
      duration: const Duration(seconds: 6),
    );
  }

  void _dismissSyncHint() {
    _syncHintAt = null;
    if (_visibleNoticeMessage != _syncHintMessage) return;
    ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
  }

  void _dismissSyncHintOnMenu() {
    if (_syncHintAt != null && _host.menu.controlsVisible.value) {
      _dismissSyncHint();
    }
  }

  /// 同一章裡捲動、翻頁不通知整頁，只發布頁尾的進度（[_progress]）；發布
  /// 之前正文已經把讀到的位置交給 runtime，這時比得出動了沒有。
  void _dismissSyncHintIfMoved() {
    final hintAt = _syncHintAt;
    if (hintAt != null && _host.runtime?.state.visibleLocation != hintAt) {
      _dismissSyncHint();
    }
  }

  bool _finishedPromptBusy = false;

  /// 讀到最後一章尾聲時問一次「讀完了嗎？」，只由使用者明確選，不推論。
  void _maybePromptFinishedAtLastChapter() {
    if (_finishedPromptBusy || _disposing || !mounted) return;
    final snapshot = _progress.value;
    if (snapshot == null || snapshot.chapterCount <= 0) return;
    if (snapshot.chapterIndex < snapshot.chapterCount - 1) return;
    if (snapshot.chapterPercent < 80) return;
    _finishedPromptBusy = true;
    final book = widget.book;
    unawaited(() async {
      try {
        final picked = await maybePromptFinished(
          context,
          recordName: book.recordName,
          bookUrl: book.bookUrl,
          bookName: book.name,
          chapterIndex: snapshot.chapterIndex,
          chapterCount: snapshot.chapterCount,
        );
        if (picked != null && mounted) {
          _showNotice('已標記為 ${picked.label}');
        }
      } catch (error, stackTrace) {
        AppLog.e('最後一章的閱讀狀態提示失敗', error: error, stackTrace: stackTrace);
      } finally {
        _finishedPromptBusy = false;
      }
    }());
  }

  void _handleControllerChanged() {
    if (_disposing) return;
    _dismissSyncHintIfMoved();
    _remedy.drainNotice();
    _coordinator.maybeFollowTtsHighlight();
    _syncPageStructure();
    _syncMenuStatus();
    _syncMenuInset();
    _scheduleSignalSync();
  }

  /// 頁首頁尾、章名與排版設定在畫完這一幀才對，一幀只對一次（同原本整頁
  /// 重建的時機；排版設定每次都要算一次排版規格，一幀裡通知好幾次時不能
  /// 每次都算）：通知當下
  /// 畫面上是哪一章還沒更新（開書排好正文時資訊列先變 ready、目前章晚一點
  /// 才換過去），這時讀會照上一章的章名畫骨架；排好正文才換上套過標題
  /// 規則的章名也一樣。值沒變就不通知。
  void _scheduleSignalSync() {
    if (_signalSyncQueued) return;
    _signalSyncQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _signalSyncQueued = false;
      if (!mounted || _disposing) return;
      _syncInfo();
      _syncTitle();
      _syncRuntimeLayout();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _syncTitle() {
    final runtime = _host.runtime;
    final index = runtime == null
        ? _chapterInfo.openChapterIndex
        : _chapterInfo.currentChapterIndex(runtime);
    final title = _chapterInfo.displayTitleAt(index);
    if (title == _shownTitle) return;
    _shownTitle = title;
    _titleRevision.value++;
  }

  /// 排版與內容設定的重試只看 runtime 的狀態：換章、重載後再對一次，不必
  /// 跟著通知重建正文或選單。
  void _syncRuntimeLayout() {
    final runtime = _host.runtime;
    final size = _lastViewportSize;
    final style = _layoutStyle;
    if (runtime == null || size == null || style == null) return;
    _host.syncRuntimeConfiguration(runtime, size, style);
  }

  /// runtime、目錄或背景正文品質摘要更新了才整頁重建：跳章、捲動與改設定都只更新各自的小訊號。
  void _syncPageStructure() {
    final runtime = _host.runtime;
    if (identical(runtime, _builtRuntime) &&
        runtime?.chapterRevision == _builtChapterRevision &&
        runtime?.repository.qualityRevision == _builtQualityRevision) {
      return;
    }
    _scheduleRebuild();
  }

  ReaderInfoSnapshot _infoSnapshot() {
    final runtime = _host.runtime;
    final settings = _host.settings;
    final state = _chapterInfo.infoStateOf(runtime);
    return ReaderInfoSnapshot(
      state: state,
      target: state == ReaderInfoState.ready
          ? null
          : _chapterInfo.infoTargetOf(runtime),
      autoPaging: _host.autoPage?.isRunning ?? false,
      fontFamily: settings.readerFontFamily,
      use24HourClock: settings.use24HourClock,
      progressFractionDigits: settings.progressFractionDigits,
    );
  }

  void _syncInfo() {
    final next = _infoSnapshot();
    if (next != _info.value) _info.value = next;
    final lifecycle = _host.runtime?.state.lifecycle;
    final previous = _lifecycle.value;
    if (lifecycle != previous) _lifecycle.value = lifecycle;
    if (lifecycle == ReaderLifecycle.unavailable &&
        previous != ReaderLifecycle.unavailable) {
      unawaited(_maybeAutoFallback());
    }
  }

  bool _autoFallbackPending = false;

  Future<void> _maybeAutoFallback() async {
    final runtime = _host.runtime;
    if (runtime == null || widget.book.isLocal || _autoFallbackPending) return;
    final diagnosis = const ReaderErrorDiagnoser().diagnose(
      runtime.state.unavailableMessage,
    );
    if (!diagnosis.autoFallbackEligible) return;
    _autoFallbackPending = true;
    try {
      await _changeSource.autoFallback();
    } finally {
      _autoFallbackPending = false;
    }
  }

  void _syncMenuStatus() {
    final tts = _host.tts;
    final next = ReaderMenuStatus(
      isAutoPaging: _host.autoPage?.isRunning ?? false,
      ttsPhase: tts?.phase ?? ReaderTtsPhase.idle,
      sleepTimer: tts?.sleepTimer,
      ttsPlaying: tts?.isPlaying ?? false,
    );
    if (next != _menuStatus.value) _menuStatus.value = next;
  }

  void _syncMenuInset() {
    final width = _viewportWidth;
    if (!mounted || width == null) return;
    final inset = _host.settings.menuInsetFor(width);
    if (inset != _menuInset.value) _menuInset.value = inset;
  }

  void _scheduleRebuild() {
    if (!mounted || _disposing || _rebuildQueued) return;
    _rebuildQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rebuildQueued = false;
      if (mounted) setState(() {});
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    final settings = _host.settings;
    final menu = _host.menu;
    final runtime = _host.runtime;
    final palette = StylePalette.of(context);
    final isDarkBackground = palette.brightness == Brightness.dark;
    final mediaPadding = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    _viewportWidth = width;
    _builtRuntime = runtime;
    _builtChapterRevision = runtime?.chapterRevision;
    _builtQualityRevision = runtime?.repository.qualityRevision;

    final chapters = runtime?.chapters ?? widget.initialChapters;
    final navigation = ReaderChapterNavigationState(
      chapterCount: runtime?.chapterCount ?? widget.initialChapters.length,
      // 換章不通知閱讀頁：用到目前章的小元件各自聽它。
      current:
          runtime?.visibleChapterIndex ??
          _NoChapterYet(_chapterInfo.openChapterIndex),
      scrub: menu.scrub,
      titleFor: _chapterInfo.displayTitleAt,
      titles: _titleRevision,
    );

    // 正文自己的設定：只有排版的值變了才重建；朗讀、自動翻頁與標註各自
    // 往下聽，換章與捲動不重建正文。
    final content = _Select<ReaderStylePreferences>(
      listenable: settings,
      select: () => settings.readStyleFor(
        mediaPadding,
        viewportWidth: width,
        topInfoReservedExternally: true,
        bottomInfoReservedExternally: settings.showReadTitleAddition,
      ),
      builder: (context, style, _) => _Select<_ContentSignals>(
        listenable: Listenable.merge([settings, _host.tts, _host.autoPage]),
        select: () => (
          highlightColor: settings.highlightColor.resolve(palette),
          highlightStrength: settings.highlightStrength,
          readingMode: settings.readingMode,
          pageTurnOverlap: settings.pageTurnOverlap,
          pageTurnDuration: settings.pageTurnSpeed.duration,
          pageTurnEffect: settings.pageTurnEffect,
          contentSettingsGeneration: settings.contentSettingsGeneration,
          ttsPlaying: _host.tts?.isPlaying ?? false,
          autoPaging: _host.autoPage?.isRunning ?? false,
          ttsHighlight: _host.tts?.currentHighlight,
        ),
        builder: (context, signals, _) =>
            _buildContent(context, style, signals),
      ),
    );

    final chapterPanel = ReaderChaptersDrawer(
      shown: _chapterPanel.shown,
      chapters: chapters,
      currentChapter: navigation.current,
      titleFor: _chapterInfo.chapterTitleAt,
      listenable: runtime,
      onChapterTap: _jumpToChapterFromDrawer,
      bookmarks: _host.bookmarks.available ? _host.bookmarks : null,
      bookmarkChapter: (bookmark) => ReaderBookmarks.chapterIndexIn(
        bookmark,
        chapters,
        reversed: widget.book.getReverseToc(),
      ),
      onBookmarkTap: _jumpToBookmarkFromDrawer,
      onBookmarkDelete: _deleteBookmark,
      highlights: _host.highlights.available ? _host.highlights : null,
      highlightChapter: (highlight) => ReaderHighlights.chapterIndexIn(
        highlight,
        chapters,
        reversed: widget.book.getReverseToc(),
      ),
      onHighlightTap: _jumpToHighlightFromDrawer,
      onHighlightDelete: _coordinator.deleteHighlight,
      onExport: (items) => unawaited(
        shareBookmarksAndHighlights([
          (
            bookName: widget.book.name,
            bookAuthor: widget.book.author,
            items: items,
          ),
        ]),
      ),
    );

    // 閱讀頁框架的幾何只跟這些值走：字號、行距、亮度與朗讀狀態都各自往下
    // 聽，不重建選單與頁首頁尾。
    Widget tree = _Select<_ShellInputs>(
      listenable: settings,
      select: () => (
        hideStatusBar: settings.hideStatusBar,
        headerInfo: settings.headerInfo,
        footerInfo: settings.footerInfo,
        paddingHorizontal: settings.paddingHorizontalFor(width),
        paddingTop: settings.paddingTop,
        paddingBottom: settings.paddingBottom,
        footerOffset: settings.footerOffset,
        infoFontSize: settings.infoFontSize,
        edgeFade: settings.edgeFade,
      ),
      builder: (context, input, _) => ReaderPageShell(
        book: widget.book,
        content: content,
        chapterPanel: chapterPanel,
        chapterPanelController: _chapterPanel,
        backgroundColor: palette.readerBackground,
        infoColor: palette.readerInfo,
        textColor: palette.readerText,
        controlsVisible: menu.controlsVisible,
        showReadTitleAddition: settings.showReadTitleAddition,
        info: _info,
        originName: widget.book.originName,
        onOpenOrigin: widget.book.isLocal ? null : _openChapterWeb,
        progressListenable: _progress,
        navigation: navigation,
        menuStatus: _menuStatus,
        qualityBanner: _buildQualityBanner(runtime),
        hideStatusBar: input.hideStatusBar,
        headerInfo: input.headerInfo,
        footerInfo: input.footerInfo,
        paddingHorizontal: input.paddingHorizontal,
        menuInset: _menuInset,
        paddingTop: input.paddingTop,
        paddingBottom: input.paddingBottom,
        footerOffset: input.footerOffset,
        infoFontSize: input.infoFontSize,
        edgeFade: input.edgeFade,
        topCutoutExtent: _topCutoutExtent,
        dayNightIcon: isDarkBackground
            ? Icons.light_mode_rounded
            : Icons.dark_mode_rounded,
        dayNightTooltip: isDarkBackground ? '切換淺色模式' : '切換深色模式',
        onExitIntent: _handleExitIntent,
        onSystemBack: _handleSystemBack,
        onMore: () => unawaited(_menuPages.showMore()),
        onOpenDrawer: _openChapters,
        onTts: () => _menuPages.openPanel(_menuPages.showTts),
        onTimedTts: () => unawaited(_host.tts?.toggleTimed()),
        onInterface: () => _menuPages.openPanel(
          () => ReaderSettingsSheets.showInterfaceSettings(context, settings),
        ),
        onSettings: () => unawaited(_menuPages.openReadingPreferences()),
        onAutoPage: _coordinator.toggleAutoPage,
        onToggleDayNight: _toggleDayNight,
        onReplaceRule: () =>
            _menuPages.openPanel(() => _coordinator.openReplaceRule(context)),
        onAutoPageSettings: () =>
            unawaited(_menuPages.openReadingPreferences()),
        onReplaceRuleSettings: () =>
            unawaited(_menuPages.openReplaceRulePage()),
        onStopTts: () => unawaited(_host.tts?.stop()),
        onDayNightSettings: () => unawaited(
          _menuPages.openSettingsPage(const AppearanceSettingsPage()),
        ),
        onShowControls: menu.showControls,
        onDismissControls: menu.dismissControls,
        onPrevChapter: () => unawaited(_coordinator.jumpRelativeChapter(-1)),
        onNextChapter: () => unawaited(_coordinator.jumpRelativeChapter(1)),
        onScrubStart: menu.onScrubStart,
        onScrubbing: (percent) {
          menu.onScrubbing(percent);
          _coordinator.previewChapterPercent(percent);
        },
        onScrubEnd: (percent) {
          final drag = menu.onScrubEnd(percent);
          unawaited(_commitScrub(percent, drag));
        },
        brightnessControl: ReaderDeviceChannel.supportsWindowBrightness
            ? _ReaderBrightnessBar(settings: settings)
            : null,
        onMenuHidden: _menuPages.menusHidden,
        onChapterPanelChanged: (open) => _drawerOpen.value = open,
        onChapterPanelClosed: _handleDrawerClosed,
      ),
    );

    tree = SharedSkeletonBreathScope(breath: _skeletonBreath, child: tree);
    tree = _Select<double>(
      listenable: settings,
      select: () =>
          ReaderDeviceChannel.supportsWindowBrightness &&
              !settings.brightnessAuto
          ? ReaderBrightness.dimFor(
              settings.brightness,
              maxDim: settings.maxDim,
            )
          : 0,
      builder: (context, dim, child) => ReaderDimOverlay(
        dim: dim,
        // 頁首頁尾的骨架和正文的紙同一口呼吸。
        child: child!,
      ),
      child: tree,
    );
    tree = _Select<_VolumeKeyState>(
      listenable: Listenable.merge([settings, _menuStatus]),
      select: () => (
        enabled: settings.volumeKeyPage && !(_menuStatus.value.ttsPlaying),
        reversed: settings.volumeKeyReversed,
      ),
      builder: (context, state, child) => ReaderVolumeKeys(
        enabled: state.enabled,
        blockers: [menu.controlsVisible, _drawerOpen],
        onKey: (volumeDown) => unawaited(
          _coordinator.movePage(forward: volumeDown != state.reversed),
        ),
        child: child!,
      ),
      child: tree,
    );
    tree = _Select<_WindowSettingsState>(
      listenable: settings,
      select: () => (
        keepScreenOn: settings.keepScreenOn,
        backlight:
            ReaderDeviceChannel.supportsWindowBrightness &&
                !settings.brightnessAuto
            ? ReaderBrightness.backlightFor(settings.brightness)
            : null,
        orientation: settings.orientation,
      ),
      builder: (context, state, child) => ReaderWindowSettings(
        keepScreenOn: state.keepScreenOn,
        backlight: state.backlight,
        orientation: state.orientation,
        child: child!,
      ),
      child: tree,
    );

    return _Select<(bool, bool)>(
      listenable: settings,
      select: () => (settings.hideStatusBar, settings.hideNavigationBar),
      builder: (context, bars, child) => StatusBarHidden(
        hidden: bars.$1,
        hideNavigationBar: bars.$2,
        child: AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: isDarkBackground
                ? Brightness.light
                : Brightness.dark,
            statusBarBrightness: isDarkBackground
                ? Brightness.dark
                : Brightness.light,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarIconBrightness: isDarkBackground
                ? Brightness.light
                : Brightness.dark,
          ),
          child: child!,
        ),
      ),
      child: tree,
    );
  }

  Widget _buildContent(
    BuildContext context,
    ReaderStylePreferences style,
    _ContentSignals signals,
  ) {
    _layoutStyle = style;
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        _lastViewportSize = size;

        final runtime = _host.ensureRuntime(size, style);
        _host.syncRuntimeConfiguration(runtime, size, style);

        final palette = StylePalette.of(context);
        return Stack(
          fit: StackFit.expand,
          // 正文會畫出這一區，由閱讀頁框架裁切（見 ReaderTextView）。
          clipBehavior: Clip.none,
          children: [
            ReaderTextView(
              skeletonBreath: _skeletonBreath,
              runtime: runtime,
              backgroundColor: palette.readerBackground,
              textColor: palette.readerText,
              style: style,
              viewportController: _host.viewportController,
              ttsHighlight: signals.ttsHighlight,
              controlsVisible: _host.menu.controlsVisible,
              textSelectionEnabled: !signals.autoPaging && !signals.ttsPlaying,
              onSelectionBlocked: () => _showNotice(
                (_host.tts?.isPlaying ?? false) ? '朗讀中不能選字' : '自動翻頁中不能選字',
              ),
              onHideText: (selection) =>
                  unawaited(_coordinator.hideText(selection)),
              onReplaceText: (selection) =>
                  unawaited(_coordinator.replaceText(context, selection)),
              onAiReplaceText: (selection) =>
                  unawaited(_coordinator.findReplaceRules(context, selection)),
              onBookmarkText: _host.bookmarks.available
                  ? (selection) =>
                        unawaited(_coordinator.addBookmark(selection))
                  : null,
              marks: _host.bookmarks.marks,
              onHighlightText: _host.highlights.available
                  ? (selection) =>
                        unawaited(_coordinator.addHighlight(selection))
                  : null,
              onReadAloudText: _host.tts == null
                  ? null
                  : (location) =>
                        unawaited(_host.tts!.startFromSelection(location)),
              highlights: _host.highlights.marks,
              onHighlightTap: _host.highlights.available
                  ? (id) => unawaited(_showHighlight(id))
                  : null,
              highlightColor: signals.highlightColor,
              highlightStrength: signals.highlightStrength,
              onContentTapUp: _handleContentTap,
              progressListenable: _progress,
              bookUrl: widget.book.bookUrl,
              skeletonPages: _host.dependencies.skeletonPages,
              readingMode: signals.readingMode,
              pageTurnOverlap: signals.pageTurnOverlap,
              pageTurnDuration: signals.pageTurnDuration,
              pageTurnEffect: signals.pageTurnEffect,
            ),
            // 取不到正文的按鈕列只淡入、不移動（docs/design/motion.md）；
            // 直接插進去的話，紙掀開的那一幀會突然多出一整排按鈕。
            ValueListenableBuilder<ReaderLifecycle?>(
              valueListenable: _lifecycle,
              builder: (context, lifecycle, _) => AnimatedSwitcher(
                duration: AppMotion.fade,
                switchInCurve: AppMotion.fadeCurve,
                switchOutCurve: AppMotion.fadeCurve,
                child: lifecycle == ReaderLifecycle.unavailable
                    ? Align(
                        key: const ValueKey('reader-remedy'),
                        alignment: Alignment.bottomCenter,
                        child: SafeArea(
                          minimum: const EdgeInsets.all(24),
                          child: _remedy.errorActions(runtime),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        );
      },
    );
  }

  void _openChapters() => _chapterPanel.open();

  /// 深淺是整個 App 共用的設定，閱讀器切換後其他畫面一併跟著換。
  void _toggleDayNight() {
    final dark = StylePalette.of(context).brightness == Brightness.dark;
    // 暈開中連按時這一下排到暈完才執行，那時閱讀器可能已經關掉：設定先取好。
    final settings = context.read<SettingsProvider>();
    ThemeRevealScope.of(context).run(
      change: () =>
          settings.setThemeMode(dark ? ThemeMode.light : ThemeMode.dark),
    );
  }

  void _handleContentTap(TapUpDetails details) {
    _coordinator.handleTap(details, _lastViewportSize);
  }

  /// 系統返回先收掉正在操作的東西（目錄由頁面框架先處理），都沒有才
  /// 離開閱讀器。
  void _handleSystemBack() {
    if (_host.viewportController.dismissSelection?.call() ?? false) return;
    if (_host.menu.controlsVisible.value) {
      _host.menu.dismissControls();
      return;
    }
    _handleExitIntent();
  }

  /// 點目錄的一章（登入或驗證回來、取不到的是別章時也走這裡）：目錄與選單
  /// 馬上收起、紙蓋上、頁首頁尾淡入骨架，這幾段動畫都播完才開始載入
  /// （ADR 0018）。取不到正文時紙掀開回到原處，提示原因。付費章節不跳，
  /// 目錄留著、只提示（ADR 0057）。
  void _jumpToChapterFromDrawer(int index) {
    if (_host.runtime?.chapterAt(index)?.isLocked ?? false) {
      _showNotice(lockedChapterNotice);
      return;
    }
    final settled = _closeDrawerForJump();
    unawaited(_coordinator.jumpToChapter(index, settled: settled));
  }

  void _jumpToBookmarkFromDrawer(Bookmark bookmark) {
    final settled = _closeDrawerForJump();
    unawaited(_coordinator.jumpToBookmark(bookmark, settled: settled));
  }

  void _jumpToHighlightFromDrawer(Highlight highlight) {
    final settled = _closeDrawerForJump();
    unawaited(_coordinator.jumpToHighlight(highlight, settled: settled));
  }

  /// 點正文上已畫的標註：打開標註面板，換顏色、樣子或刪掉。
  Future<void> _showHighlight(int id) async {
    final highlights = _host.highlights;
    final highlight = highlights.byId(id);
    if (highlight == null) return;
    await ReaderMenuSheet.show<void>(
      context,
      settings: _host.settings,
      builder: (_) => ReaderHighlightSheet(
        highlight: highlight,
        onChanged: (next) => unawaited(highlights.save(next)),
        onDelete: _coordinator.deleteHighlight,
      ),
    );
  }

  /// 從目錄面板跳過去：收起面板與選單、蓋上紙；傳回面板收完、紙蓋好的
  /// 時候，跳轉等它才開始載入（ADR 0018）。
  Future<void> _closeDrawerForJump() {
    final drawerClosed = _chapterPanel.isOpen
        ? (_drawerClosed ??= Completer<void>()).future
        : Future<void>.value();
    _chapterPanel.close();
    _host.menu.dismissControls();
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    // 目錄收起途中又點了一章：骨架淡入照原本那次的時間走完，不重算。
    if (!reduceMotion && !_skeletonFadeIn.isAnimating) {
      unawaited(_skeletonFadeIn.forward(from: 0));
    }
    return Future.wait([
      drawerClosed,
      if (!reduceMotion)
        TransitionSettled.until(_skeletonFadeIn, (s) => s.isCompleted),
    ]);
  }

  void _deleteBookmark(Bookmark bookmark) {
    final bookmarks = _host.bookmarks;
    unawaited(bookmarks.remove(bookmark));
    _showNotice(
      '已刪除書籤',
      action: (
        label: '復原',
        onPressed: () => unawaited(bookmarks.restore(bookmark)),
      ),
    );
  }

  void _handleDrawerClosed() {
    _drawerClosed?.complete();
    _drawerClosed = null;
  }

  void _showNotice(
    String message, {
    ReaderNoticeAction? action,
    Duration duration = const Duration(milliseconds: 4000),
  }) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    // 同樣的字還在畫面上就不再跳（同一個錯一直重複時）；帶按鈕的提示（例如
    // 「復原」）每一則綁著不同的資料，照樣換上這一則。
    if (action == null && _visibleNoticeMessage == message) return;
    _visibleNoticeMessage = message;
    messenger.hideCurrentSnackBar();
    final controller = messenger.showSnackBar(
      SnackBar(
        content: UiText(message),
        action: action == null
            ? null
            : SnackBarAction(
                label: context.ui(action.label),
                onPressed: action.onPressed,
              ),
        // 帶按鈕的提示預設不會自己收起，會一直蓋在正文上。
        persist: false,
        duration: duration,
      ),
    );
    _visibleNotice = controller;
    unawaited(
      controller.closed.then<void>((_) {
        if (!identical(_visibleNotice, controller)) return;
        _visibleNotice = null;
        _visibleNoticeMessage = null;
      }),
    );
  }

  void _handleExitIntent() {
    unawaited(
      _exitCoordinator.handleExitIntent(
        context: context,
        provider: this,
        // 閱讀器一律從書架以 App 層級的路由打開。
        popNavigator: () => Navigator.of(context, rootNavigator: true).pop(),
      ),
    );
  }

  /// 拖動條放開：跳到選定位置。正文排到新位置的那一幀才發布頁尾進度，
  /// 所以等跳轉做完再過一幀，拖動條才改回跟閱讀進度。
  /// [drag] 是這一次拖動的編號：連續放開兩次時，先做完的舊跳轉不解除
  /// 新一次的停留。
  Future<void> _commitScrub(double percent, int drag) async {
    try {
      await _coordinator.commitChapterPercent(percent);
    } finally {
      if (mounted) {
        WidgetsBinding.instance
          ..addPostFrameCallback((_) {
            // 排進來之後、這一幀之前閱讀器可能已經關掉。
            if (mounted) _host.menu.onScrubSettled(drag);
          })
          ..ensureVisualUpdate();
      }
    }
  }

  @override
  Book get book => widget.book;

  @override
  bool shouldPromptAddToBookshelfOnExit() {
    return !widget.book.isInBookshelf && _host.settings.showAddToShelfAlert;
  }

  @override
  Future<void> persistExitProgress() async {
    await _host.flushProgress();
  }

  @override
  Future<void> addCurrentBookToBookshelf() async {
    final runtime = _host.runtime;
    final location =
        runtime?.state.visibleLocation ??
        ReaderLocation(
          chapterIndex: widget.book.chapterIndex,
          charOffset: widget.book.charOffset,
          visualOffsetPx: widget.book.visualOffsetPx,
        );
    final chapters = runtime?.chapters ?? widget.initialChapters;
    await _sessionFacade.addCurrentBookToBookshelf(
      book: widget.book,
      chapters: chapters,
      location: location,
      chapterTitle: _chapterInfo.chapterTitleAt(location.chapterIndex),
      bookDao: _host.dependencies.bookDao,
      chapterDao: _host.dependencies.chapterDao,
    );
    // 加入書架的書整本下載（ADR 0008）。
    unawaited(DownloadService().keepShelfBookDownloaded(widget.book.bookUrl));
    if (mounted) setState(() {});
  }

  @override
  Future<void> discardUnkeptBookStorage() {
    return _host.bookStorageService.discardBook(widget.book);
  }

  /// 點書源膠囊：用瀏覽器開正在讀的這一章（同 Legado 點章節網址）。
  Widget? _buildQualityBanner(ReaderRuntime? runtime) {
    if (runtime == null) return null;
    final index = runtime.state.visibleLocation.chapterIndex;
    final summary = runtime.repository.qualityFor(index);
    if (summary == null || !summary.isAbnormal) return null;
    return ReaderQualityBanner(
      summary: summary,
      onOpenRepair: () => unawaited(_showRepairPanelForCurrent()),
      onViewOriginal: () => unawaited(_previewOriginalForCurrent()),
      onRefetch: () => unawaited(_quickRefetchCurrent()),
      onFetchAlternative: () => unawaited(_quickFetchAlternativeCurrent()),
    );
  }

  Future<void> _reloadAfterContentRepair() async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    try {
      await runtime.reloadContentPreservingLocation();
    } catch (error) {
      _showNotice('重新載入正文失敗：$error');
    }
  }

  Future<void> _showRepairPanelForCurrent() async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    final index = _chapterInfo.currentChapterIndex(runtime);
    final chapter = _chapterInfo.chapterAt(index);
    final summary = runtime.repository.qualityFor(index);
    final integrity = runtime.repository.integrityService;
    if (chapter == null || summary == null || integrity == null) {
      _showNotice('目前章節沒有可處理的異常');
      return;
    }
    await showChapterRepairSheet(
      context: context,
      book: widget.book,
      chapter: chapter,
      chapterIndex: index,
      chapterCount: runtime.chapterCount,
      summary: summary,
      integrity: integrity,
      onContentChanged: _reloadAfterContentRepair,
      onWholeBookSwitch: widget.book.isLocal ? null : _changeSource.show,
      onRefetch: () => runtime.repository.refetchCurrentChapter(index),
      onFetchAlternative: () =>
          runtime.repository.fetchAlternativeForChapter(index),
    );
  }

  Future<void> _previewOriginalForCurrent() async {
    final runtime = _host.runtime;
    if (runtime == null || !mounted) return;
    final index = _chapterInfo.currentChapterIndex(runtime);
    final repository = runtime.repository;
    if (repository.integrityService == null) return;
    try {
      final original = await repository.originalContentForChapter(index);
      if (!mounted) return;
      if (original == null) {
        _showNotice('找不到原始內容');
        return;
      }
      await showAppAlert<void>(
        context: context,
        title: '原始內容',
        content: SizedBox(
          height: 280,
          child: SingleChildScrollView(child: UiText(original)),
        ),
        actions: const [AppAlertAction(label: '關閉', value: null)],
      );
    } catch (error) {
      _showNotice('讀取原始內容失敗：$error');
    }
  }

  Future<void> _quickRefetchCurrent() async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    final index = _chapterInfo.currentChapterIndex(runtime);
    if (runtime.repository.integrityService == null) return;
    try {
      final outcome = await runtime.repository.refetchCurrentChapter(index);
      await _reloadAfterContentRepair();
      _showNotice(
        outcome.summary.isAbnormal
            ? '已重新抓取，仍有警告：${outcome.summary.primaryReason}'
            : '已重新抓取',
      );
    } catch (error) {
      _showNotice('重新抓取失敗：$error');
    }
  }

  Future<void> _quickFetchAlternativeCurrent() async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    final index = _chapterInfo.currentChapterIndex(runtime);
    if (runtime.repository.integrityService == null) return;
    try {
      final outcome = await runtime.repository.fetchAlternativeForChapter(
        index,
      );
      await _reloadAfterContentRepair();
      _showNotice('已從「${outcome.summary.displayedSourceName ?? '替代書源'}」取得本章');
    } catch (error) {
      _showNotice('換源取得本章失敗：$error');
    }
  }

  void _openChapterWeb() {
    final runtime = _host.runtime;
    final index = _chapterInfo.currentChapterIndex(runtime);
    final chapter = _chapterInfo.chapterAt(index);
    final url = chapter?.webPageUrl;
    if (url == null) {
      _showNotice('這一章沒有網頁可以開');
      return;
    }
    unawaited(launchExternalUrlWithFeedback(context, url));
  }
}

/// 第一幀還沒有 Runtime 時的目前章：要開的那一章，不會變。
/// Runtime 建好後開書會通知閱讀頁重建，改聽
/// [ReaderRuntime.visibleChapterIndex]。
class _NoChapterYet implements ValueListenable<int> {
  const _NoChapterYet(this.value);

  @override
  final int value;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

/// 監聽 [listenable]，只有 [select] 選到的值變了才重建。
///
/// 和 provider 的 `Selector` 同一個作法，用在沒有 provider 的控制器上：
/// 字號、亮度、朗讀這類小訊號各自只讓用到它的那一塊重建（ADR 0029 做法 3）。
class _Select<T> extends StatefulWidget {
  const _Select({
    required this.listenable,
    required this.select,
    required this.builder,
    this.child,
  });

  final Listenable listenable;
  final T Function() select;
  final Widget Function(BuildContext context, T value, Widget? child) builder;

  /// 不隨 [listenable] 重建的固定子樹。
  final Widget? child;

  @override
  State<_Select<T>> createState() => _SelectState<T>();
}

class _SelectState<T> extends State<_Select<T>> {
  late T _value = widget.select();

  @override
  void initState() {
    super.initState();
    widget.listenable.addListener(_sync);
  }

  @override
  void didUpdateWidget(_Select<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_sync);
      widget.listenable.addListener(_sync);
    }
    // 父層重建時選到的值可能跟著換（例如畫面寬度）；下一次 build 會用到。
    _value = widget.select();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    if (!mounted) return;
    final value = widget.select();
    if (value == _value) return;
    setState(() => _value = value);
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value, widget.child);
}

/// 閱讀頁框架的幾何：只有這些值變了才重建框架與選單的外框。
typedef _ShellInputs = ({
  bool hideStatusBar,
  ReaderInfoSlots headerInfo,
  ReaderInfoSlots footerInfo,
  double paddingHorizontal,
  double paddingTop,
  double paddingBottom,
  double footerOffset,
  double infoFontSize,
  double edgeFade,
});

/// 正文自己的設定：排版以外的值各自往下聽，不重建整頁。
typedef _ContentSignals = ({
  Color highlightColor,
  double highlightStrength,
  ReaderReadingMode readingMode,
  int pageTurnOverlap,
  Duration pageTurnDuration,
  ReaderPageTurnEffect pageTurnEffect,
  int contentSettingsGeneration,
  bool ttsPlaying,
  bool autoPaging,
  ReaderTtsHighlight? ttsHighlight,
});

/// 音量鍵翻頁：設定與朗讀狀態變了才更新。
typedef _VolumeKeyState = ({bool enabled, bool reversed});

/// 視窗亮度與方向：設定變了才更新。
typedef _WindowSettingsState = ({
  bool keepScreenOn,
  double? backlight,
  ReaderOrientation orientation,
});

/// 閱讀選單裡的亮度條：自己聽設定，拖動時只重建這一條。
class _ReaderBrightnessBar extends StatelessWidget {
  const _ReaderBrightnessBar({required this.settings});

  final ReaderSettingsController settings;

  @override
  Widget build(BuildContext context) {
    return _Select<(bool, double)>(
      listenable: settings,
      select: () => (settings.brightnessAuto, settings.brightness),
      builder: (context, state, _) => ReaderBrightnessBar(
        auto: state.$1,
        level: state.$2,
        onAutoChanged: settings.setBrightnessAuto,
        onChanged: (level) => settings.setBrightness(level, persist: false),
        onChangeEnd: settings.setBrightness,
      ),
    );
  }
}
