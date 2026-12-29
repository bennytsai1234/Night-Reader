import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/features/reader/screen/sync_hint.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/backup/bookmark_highlight_export.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlight_sheet.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlights.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/features/reader/book_map/reader_book_map.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/features/about/external_url_launcher.dart';
import 'package:night_reader/features/settings/appearance_settings_page.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/navigation/status_bar.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/features/reader/text_view/core/progress_snapshot.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/screen/reader_chapter_info.dart';
import 'package:night_reader/features/reader/screen/reader_change_source.dart';
import 'package:night_reader/features/reader/screen/reader_borrow_chapter.dart';
import 'package:night_reader/features/reader/screen/reader_menu_pages.dart';
import 'package:night_reader/features/reader/screen/reader_renamed_book.dart';
import 'package:night_reader/features/reader/screen/reader_source_remedy.dart';
import 'package:night_reader/features/reader/use_cases/reader_page_coordinator.dart';
import 'package:night_reader/features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart';
import 'package:night_reader/features/reader/session/reader_session_facade.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness_bar.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/screen/reader_side_panel.dart';
import 'package:night_reader/features/reader/screen/reader_volume_keys.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_sheets.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/screen/reader_window_settings.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/features/reader/text_view/reader_text_colors.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_reveal_scope.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/reader/session/reader_progress_sync.dart';
import 'package:night_reader/features/reader/session/reader_read_time_scope.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/session/reader_state.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_highlight.dart';

class ReaderPage extends StatefulWidget {
  const ReaderPage({
    super.key,
    required this.book,
    this.openTarget,
    this.startAction,
    this.initialChapters = const <BookChapter>[],
  });

  final Book book;
  final ReaderOpenTarget? openTarget;
  final ReaderStartAction? startAction;
  final List<BookChapter> initialChapters;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage>
    with
        TickerProviderStateMixin,
        SyncHint<ReaderPage, ReaderLocation>,
        RouteAware
    implements ReaderExitFlowDelegate {
  static const ReaderSessionFacade _sessionFacade = ReaderSessionFacade();

  /// 左側的目錄面板。
  final ReaderSidePanelController _chapterPanel = ReaderSidePanelController();
  final ReaderPageExitCoordinator _exitCoordinator =
      ReaderPageExitCoordinator();
  final ReaderBookMapController _bookMap = ReaderBookMapController();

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
    openBookMap: _bookMap.show,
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

  /// 以前用別的書名看過時提醒（[ReaderRenamedBook]）。
  late final ReaderRenamedBook _renamedBook = ReaderRenamedBook(
    book: widget.book,
    runtime: () => _host.runtime,
    onFound: (readAs, acknowledge) {
      if (!mounted ||
          _disposing ||
          pageRouteOf(context)?.isCurrent != true ||
          _info.value.state != ReaderInfoState.ready ||
          _host.menu.controlsVisible.value ||
          _drawerOpen.value ||
          _bookMap.open.value ||
          syncHintAt != null ||
          (_visibleNotice?.visible ?? false)) {
        return false;
      }
      _showNotice(
        '看過《$readAs》，是同一本',
        action: (label: '知道了', onPressed: acknowledge),
      );
      return true;
    },
  );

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

  /// 上一次排版用的版面與尺寸；runtime 換章或重載後照它再對一次排版與
  /// 內容設定，不必為此整頁重建。
  ReaderStylePreferences? _layoutStyle;
  Size? _lastViewportSize;
  NoticeHandle? _visibleNotice;
  final _undo = <ReaderUndoKind, UndoNotice>{};
  bool _rebuildQueued = false;

  /// 正在拆閱讀頁：runtime 拆掉時還會通知一次，那時不要再更新畫面或排重建。
  bool _disposing = false;
  StreamSubscription<String>? _settingsSaveFailures;
  StreamSubscription<String>? _hostNotices;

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
      inUse: _inUse,
      initialChapters: widget.initialChapters,
      openTarget: widget.openTarget,
      entrance: _entrance.future,
      chapterPanelShown: _chapterPanel.shown,
      onChanged: _handleControllerChanged,
      isMounted: () => mounted,
      openLocation: (runtime) => _progressSync.openLocation(runtime),
    );
    _info = ValueNotifier<ReaderInfoSnapshot>(_infoSnapshot());
    _coordinator =
        ReaderPageCoordinator(
            host: _host,
            showNotice: _showNotice,
            showUndo: _showUndo,
          )
          ..openChapters = _openChapters
          ..toggleDayNight = _toggleDayNight;
    _settingsSaveFailures = _host.settings.saveFailures.listen(_showNotice);
    _hostNotices = _host.notices.listen(_showNotice);
    _progressSync = ReaderProgressSync(
      book: widget.book,
      runtime: () => _host.runtime,
      onProgressSuggestion: _showSyncHint,
      onJumped: () async => _host.tts?.followManualJump(),
      bookDao: _host.dependencies.bookDao,
      openTarget: widget.openTarget,
    )..start();
    unawaited(_host.opened.then((_) => _progressSync.bookOpened()));
    _host.menu.controlsVisible.addListener(_dismissSyncHintOnMenu);
    _bookMap.open.addListener(_onBookMapToggled);
    _progress.addListener(_dismissSyncHintIfMoved);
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
  ///
  /// 上下選單與亮度條不是進場要畫的：換頁的第一幀只建頁首頁尾、紙與骨架，
  /// 選單在正文掀開、畫面停下後才建（[_buildMenusWhenStill]，ADR 0037 策略
  /// 一）。這之前叫出選單時當下就建（[ReaderPageShell.menusReady]）。
  Future<void> _awaitEntrance() async {
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (!reduceMotion) unawaited(_skeletonFadeIn.forward());
    await Future.wait([
      TransitionSettled.entered(context),
      if (!reduceMotion)
        TransitionSettled.until(_skeletonFadeIn, (s) => s.isCompleted),
    ]);
    if (!mounted || _disposing) return;
    if (!_entrance.isCompleted) _entrance.complete();
    _buildMenusWhenStill();
  }

  /// 選單等正文掀開、畫面完全停下才建：每一幀畫完時看，正文還在排或紙還
  /// 蓋著、有動畫要跑（換頁、掀紙），或已經排了下一幀，就等下一幀畫完再看；
  /// 都沒有才在下一幀建，那一幀只建選單、畫面不動。開始載入與排版的那幾幀
  /// 閱讀頁與選單的配色都還會變，選單建在之後不必跟著重建。等的期間不另外
  /// 排幀。
  ///
  /// 正文排好了沒（[_info]）在一幀畫完後才更新（[_scheduleSignalSync]），
  /// 更新完要再看一次：這一幀先看過時它還是舊的，頁首頁尾都不顯示時又沒有
  /// 東西跟著重畫，等不到下一幀。
  void _buildMenusWhenStill() {
    _awaitingMenus = true;
    _queueMenusCheck();
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _awaitingMenus = false;
  bool _menusCheckQueued = false;

  void _queueMenusCheck() {
    if (_menusCheckQueued) return;
    _menusCheckQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _menusCheckQueued = false;
      _buildMenusIfStill();
    });
  }

  void _buildMenusIfStill() {
    if (!mounted || _disposing || !_awaitingMenus) return;
    final binding = WidgetsBinding.instance;
    final busy =
        _info.value.state == ReaderInfoState.loading ||
        (_host.viewportController.isTextCovered?.call() ?? false) ||
        binding.transientCallbackCount > 0 ||
        binding.hasScheduledFrame;
    if (busy) {
      _queueMenusCheck();
    } else {
      _awaitingMenus = false;
      _menusReady.value = true;
      _renamedBook.start(ReaderReadTimeScope.maybeOf(context));
      // 用 pageRouteOf 不用 ModalRoute.of：後者會讓整頁跟著面板開關重建。
      if (widget.startAction != null &&
          _info.value.state == ReaderInfoState.ready &&
          (pageRouteOf(context)?.isCurrent ?? false)) {
        switch (widget.startAction) {
          case ReaderStartAction.bookmark:
            unawaited(_coordinator.addBookmarkAtTop());
          case ReaderStartAction.advanced:
            unawaited(_menuPages.showAdvanced());
          case null:
            break;
        }
      }
    }
  }

  /// 上下選單與亮度條建好了沒（[_awaitEntrance]）。
  final ValueNotifier<bool> _menusReady = ValueNotifier(false);

  @override
  void dispose() {
    _canShareMarks = null;
    appRouteObserver.unsubscribe(this);
    dismissSyncHint();
    _visibleNotice?.close();
    _renamedBook.dispose();
    _remedy.dispose();
    _disposing = true;
    _drawerOpen.dispose();
    _menusReady.dispose();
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
    // 在 runtime 釋放前：存好最後的位置再上傳。
    _progressSync.dispose();
    _host.dispose();
    _chapterPanel.dispose();
    _bookMap.dispose();
    _skeletonFadeIn.dispose();
    _inUse.release();
    super.dispose();
  }

  void _showSyncHint(Future<void> Function() jump, String? chapterTitle) {
    final runtime = _host.runtime;
    if (!mounted || runtime == null) return;
    final at = runtime.state.visibleLocation;
    void offer() => offerSyncJump(at, jump, chapterTitle);
    if (_bookMap.open.value) {
      _hintAfterMap = (at: at, offer: offer);
    } else {
      offer();
    }
  }

  /// 地圖開著時收到的同步提示；收起地圖後還停在原本的位置才提。
  ({ReaderLocation at, VoidCallback offer})? _hintAfterMap;

  /// 底部的提示不蓋住地圖：打開時收起，開著時等它收起再提。
  void _onBookMapToggled() {
    if (_bookMap.open.value) {
      dismissSyncHint();
      _visibleNotice?.close();
      return;
    }
    final hint = _hintAfterMap;
    _hintAfterMap = null;
    if (hint != null &&
        mounted &&
        _host.runtime?.state.visibleLocation == hint.at) {
      hint.offer();
    }
  }

  void _dismissSyncHintOnMenu() {
    if (syncHintAt != null && _host.menu.controlsVisible.value) {
      dismissSyncHint();
    }
  }

  /// 同一章裡捲動、翻頁不通知整頁，只發布頁尾的進度（[_progress]）；發布
  /// 之前正文已經把讀到的位置交給 runtime，這時比得出動了沒有。
  void _dismissSyncHintIfMoved() {
    final hintAt = syncHintAt;
    if (hintAt != null && _host.runtime?.state.visibleLocation != hintAt) {
      dismissSyncHint();
    }
  }

  void _handleControllerChanged() {
    if (_disposing) return;
    _dismissSyncHintIfMoved();
    _remedy
      ..drainNotice()
      ..syncUnavailable();
    _coordinator.maybeFollowTtsHighlight();
    _renamedBook.chapterMayHaveChanged();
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
      _buildMenusIfStill();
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

  /// runtime 或目錄換了才整頁重建：跳章、捲動與改設定都只更新各自的小訊號。
  void _syncPageStructure() {
    final runtime = _host.runtime;
    if (identical(runtime, _builtRuntime) &&
        runtime?.chapterRevision == _builtChapterRevision) {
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
      clockFormat: settings.clockFormat,
      progressFractionDigits: settings.progressFractionDigits,
    );
  }

  void _syncInfo() {
    final next = _infoSnapshot();
    if (next != _info.value) _info.value = next;
    final lifecycle = _host.runtime?.state.lifecycle;
    if (lifecycle != _lifecycle.value) _lifecycle.value = lifecycle;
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
        bottomInfoReservedExternally: true,
      ),
      builder: (context, style, _) => _Select<_ContentSignals>(
        listenable: Listenable.merge([settings, _host.tts, _host.autoPage]),
        select: () => (
          highlightColor: settings.highlightColor.resolve(palette),
          highlightStrength: settings.highlightStrength,
          pageTurnOverlap: settings.pageTurnOverlap,
          fadeRepeatedLines: settings.fadeRepeatedLines,
          pageTurnDuration: settings.pageTurnSpeed.duration,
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
      bookmarkChapters: (bookmarks) => ReaderBookmarks.chapterIndexesIn(
        bookmarks,
        chapters,
        reversed: widget.book.getReverseToc(),
      ),
      onBookmarkTap: _jumpToBookmarkFromDrawer,
      onBookmarkDelete: _deleteBookmark,
      highlights: _host.highlights.available ? _host.highlights : null,
      highlightChapters: (highlights) => ReaderHighlights.chapterIndexesIn(
        highlights,
        chapters,
        reversed: widget.book.getReverseToc(),
      ),
      onHighlightTap: _jumpToHighlightFromDrawer,
      onHighlightDelete: _coordinator.deleteHighlight,
      onExport: (items) => unawaited(_exportMarks(items, chapters)),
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
        menusReady: _menusReady,
        info: _info,
        originName: widget.book.originName,
        onOpenOrigin: widget.book.isLocal ? null : _openChapterWeb,
        progressListenable: _progress,
        navigation: navigation,
        menuStatus: _menuStatus,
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
        topCutoutExtent: StatusBarStableInset.topCutoutExtentOf(context),
        dayNightIcon: isDarkBackground
            ? Icons.light_mode_rounded
            : Icons.dark_mode_rounded,
        dayNightTooltip: isDarkBackground ? '切換淺色模式' : '切換深色模式',
        lifecycle: _lifecycle,
        failure: (_) => switch (_host.runtime) {
          final runtime? => _remedy.failure(runtime),
          null => const SizedBox.shrink(),
        },
        onExitIntent: _handleExitIntent,
        onSystemBack: _handleSystemBack,
        onAddBookmark: _host.bookmarks.available
            ? () {
                menu.dismissControls();
                unawaited(_coordinator.addBookmarkAtTop());
              }
            : null,
        onOpenDrawer: _openChapters,
        onTts: () => _menuPages.openPanel(_menuPages.showTts),
        onTimedTts: () => unawaited(_host.tts?.toggleTimed()),
        onInterface: () => _menuPages.openPanel(
          () => ReaderSettingsSheets.showInterfaceSettings(context, settings),
        ),
        onAdvanced: () => unawaited(_menuPages.showAdvanced()),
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
        brightnessControl: _ReaderBrightnessBar(settings: settings),
        onMenuHidden: _menuPages.menusHidden,
        onChapterPanelChanged: (open) {
          _drawerOpen.value = open;
          if (!open) _canShareMarks = null;
          if (open) menu.dismissControls();
        },
        onChapterPanelClosed: _handleDrawerClosed,
      ),
    );

    tree = ReaderBookMap(
      controller: _bookMap,
      host: _host,
      canOpen: () => !_chapterPanel.isOnScreen,
      showNotice: _showNotice,
      child: tree,
    );
    // 頁首頁尾的骨架和正文的紙同一口呼吸。
    tree = SharedSkeletonBreathScope(breath: _skeletonBreath, child: tree);
    tree = _Select<_VolumeKeyState>(
      listenable: Listenable.merge([settings, _menuStatus]),
      select: () => (
        enabled: settings.volumeKeyPage && !(_menuStatus.value.ttsPlaying),
        reversed: settings.volumeKeyReversed,
      ),
      builder: (context, state, child) => ReaderVolumeKeys(
        enabled: state.enabled,
        blockers: [menu.controlsVisible, _drawerOpen, _bookMap.open],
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
        backlight: settings.brightnessAuto
            ? null
            : ReaderBrightness.backlightFor(settings.brightness),
        dim: settings.brightnessAuto
            ? 0
            : ReaderBrightness.dimFor(
                settings.brightness,
                maxDim: settings.maxDim,
              ),
        orientation: settings.orientation,
      ),
      builder: (context, state, child) => ReaderWindowSettings(
        keepScreenOn: state.keepScreenOn,
        backlight: state.backlight,
        dim: state.dim,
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
        final theme = context.watch<ThemeSettingsProvider?>();
        Widget content(Color color) => Stack(
          fit: StackFit.expand,
          // 正文會畫出這一區，由閱讀頁框架裁切（見 ReaderTextView）。
          clipBehavior: Clip.none,
          children: [
            ReaderTextView(
              skeletonBreath: _skeletonBreath,
              runtime: runtime,
              backgroundColor: palette.readerBackground,
              textColor: color,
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
              pageTurnOverlap: signals.pageTurnOverlap,
              fadeRepeatedLines:
                  signals.fadeRepeatedLines &&
                  !signals.autoPaging &&
                  !signals.ttsPlaying,
              pageTurnDuration: signals.pageTurnDuration,
            ),
          ],
        );

        return ReaderTextColors(
          palette: palette,
          enabled: theme?.eveningText ?? false,
          manualNight: theme?.manualTextNight,
          playing: signals.ttsPlaying,
          sentence: signals.ttsHighlight,
          builder: content,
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
    if (_bookMap.close()) return;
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
        highlight: highlights.draftOf(id) ?? highlight,
        onChanged: (next) => unawaited(_saveHighlight(highlights, next)),
        onDelete: _coordinator.deleteHighlight,
      ),
    );
  }

  Future<void> _saveHighlight(
    ReaderHighlights highlights,
    Highlight next, {
    bool retry = false,
  }) async {
    try {
      final saved = await highlights.update(next);
      if (!mounted ||
          _disposing ||
          !identical(highlights, _host.highlights) ||
          highlights.draftOf(next.id) != null) {
        return;
      }
      if (!saved) {
        _showNotice('標註已變更，未儲存這次編輯');
      } else if (retry) {
        _showNotice('已儲存標註');
      }
    } catch (error, stack) {
      if (!mounted ||
          _disposing ||
          !identical(highlights, _host.highlights) ||
          !identical(highlights.draftOf(next.id), next)) {
        return;
      }
      _canShareMarks = null;
      _offerNoteRetry(highlights, next, failureMessage('儲存標註', error, stack));
    }
  }

  void _offerNoteRetry(
    ReaderHighlights highlights,
    Highlight draft,
    String message,
  ) {
    _showNotice(
      message,
      action: (
        label: '重試儲存',
        onPressed: () {
          if (!mounted ||
              _disposing ||
              !identical(highlights, _host.highlights) ||
              !identical(highlights.draftOf(draft.id), draft)) {
            return;
          }
          unawaited(_saveHighlight(highlights, draft, retry: true));
        },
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

  Future<void> _deleteBookmark(Bookmark bookmark) async {
    final bookmarks = _host.bookmarks;
    try {
      await bookmarks.remove(bookmark);
    } catch (error, stackTrace) {
      _showNotice(failureMessage('刪除書籤', error, stackTrace));
      return;
    }
    _showUndo(
      ReaderUndoKind.deleteBookmark,
      '已刪除書籤',
      (count) => '已刪除 $count 個書籤',
      () => bookmarks.restore(bookmark),
    );
  }

  /// 書籤和標註兩個分頁共用一次匯出。離開又回來時，即使內容沒變也要重按。
  bool Function()? _canShareMarks;

  @override
  void didPushNext() => _canShareMarks = null;

  @override
  void didPop() => _canShareMarks = null;

  Future<void> _exportMarks(
    List<BookmarkHighlightExportItem> Function() items,
    List<BookChapter> chapters,
  ) async {
    if (!mounted ||
        _disposing ||
        !_drawerOpen.value ||
        _canShareMarks?.call() == true) {
      return;
    }
    final route = pageRouteOf(context);
    if (route == null || !route.isCurrent) return;
    appRouteObserver.subscribe(this, route);

    final book = widget.book;
    final name = book.name;
    final author = book.author;
    final bookmarks = _host.bookmarks;
    final highlights = _host.highlights;
    final bookmarkRevision = bookmarks.revision;
    final highlightRevision = highlights.revision;
    Future<void>? pending() =>
        bookmarks.pendingUpdate() ?? highlights.pendingUpdate();
    final url = book.bookUrl;
    final reversed = book.getReverseToc();
    final revision = _host.runtime?.chapterRevision;
    // 抓正文也可能直接補章名，目錄版本不會跟著換。
    final titles = [for (final chapter in chapters) chapter.title];
    bool canShare() {
      if (!identical(_canShareMarks, canShare) ||
          !route.isCurrent ||
          widget.book.bookUrl != url ||
          widget.book.name != name ||
          widget.book.author != author ||
          bookmarks.revision != bookmarkRevision ||
          highlights.revision != highlightRevision ||
          widget.book.getReverseToc() != reversed ||
          _host.runtime?.chapterRevision != revision ||
          chapters.length != titles.length) {
        return false;
      }
      for (var i = 0; i < titles.length; i++) {
        if (chapters[i].title != titles[i]) return false;
      }
      return true;
    }

    _canShareMarks = canShare;
    try {
      while (canShare()) {
        final waiting = pending();
        if (waiting == null) break;
        await waiting;
      }
      if (!canShare()) return;
      if (highlights.unsaved case final draft?) {
        _offerNoteRetry(highlights, draft, '標註尚未儲存，這次沒有匯出');
        return;
      }
      final before = bookmarks.value;
      final notes = highlights.value;
      final snapshot = (bookName: name, bookAuthor: author, items: items());
      final changes = Listenable.merge([bookmarks, highlights]);
      void marksChanged() {
        if (!identical(_canShareMarks, canShare)) return;
        if (!_sameMarks(before, bookmarks.value, (b) => b.toJson()) ||
            !_sameMarks(notes, highlights.value, (h) => h.toJson())) {
          _canShareMarks = null;
        }
      }

      changes.addListener(marksChanged);
      try {
        await shareBookmarksAndHighlights(
          [snapshot],
          canShare: canShare,
          pendingUpdate: pending,
        );
      } finally {
        changes.removeListener(marksChanged);
      }
    } catch (error) {
      if (canShare()) _showNotice(failureMessage('匯出', error));
    } finally {
      if (identical(_canShareMarks, canShare)) _canShareMarks = null;
    }
  }

  // 其他書異動也會收到本書清單，只有內容真的變了才取消。
  static bool _sameMarks<T>(
    List<T> before,
    List<T> now,
    Map<String, dynamic> Function(T) fields,
  ) {
    if (identical(before, now)) return true;
    if (before.length != now.length) return false;
    for (var i = 0; i < before.length; i++) {
      if (!mapEquals(fields(before[i]), fields(now[i]))) return false;
    }
    return true;
  }

  void _handleDrawerClosed() {
    _drawerClosed?.complete();
    _drawerClosed = null;
  }

  void _showUndo(
    ReaderUndoKind kind,
    String message,
    String Function(int) plural,
    Future<void> Function() undo,
  ) {
    if (!mounted) return;
    _undo
        .putIfAbsent(kind, UndoNotice.new)
        .show(
          context,
          message: (count) => count == 1 ? message : plural(count),
          undo: undo,
        );
  }

  void _showNotice(String message, {NoticeAction? action}) {
    if (!mounted) return;
    final current = _visibleNotice;
    if (action == null &&
        current != null &&
        current.visible &&
        current.message == message) {
      return;
    }
    _visibleNotice = AppNotice.maybeOf(context)?.show(
      message,
      action: action == null
          ? null
          : (
              label: context.ui(action.label),
              onPressed: () {
                if (mounted) action.onPressed();
              },
            ),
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

  /// 離開前（返回動畫還沒開始、畫面靜止）存好進度，也記下畫面上這一頁給
  /// 下次開書的骨架；拆閱讀頁落在返回動畫的最後一幀，那時只剩拆元件。
  @override
  Future<void> persistExitProgress() async {
    _host.autoPage?.stop();
    _host.viewportController.prepareForExit?.call();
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
      inUse: _inUse,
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
  int pageTurnOverlap,
  bool fadeRepeatedLines,
  Duration pageTurnDuration,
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
  double dim,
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
