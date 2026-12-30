import 'dart:async';
import 'dart:ui' as ui;

import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/diagnostics/crash_handler.dart';
import 'package:night_reader/core/database/default_data.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/playback/system_playback.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/audiobook/audiobook_mini_button.dart';
import 'package:night_reader/features/about/update_check_runner.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/home/tab_pages.dart';
import 'package:night_reader/features/home/tab_scrub.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/navigation/back_swipe.dart';
import 'package:night_reader/shared/navigation/open_book_routes.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/glass/lens_motion.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';

Color _groupedBackground(BuildContext context) =>
    AppChrome.of(context).groupedBackground;

Future<void> _exploreSourcesRead(BuildContext context) =>
    context.read<ExploreProvider>().firstSources;

/// 「我的」都是固定的入口列，沒有資料要等。拖著切換第一次經過它時頁面正在
/// 移動，整頁不能到那時才建（ADR 0037 策略四）。
Future<void> _nothingToRead(BuildContext context) async {}

void _exploreInView(BuildContext context, bool inView) =>
    context.read<ExploreProvider>().inView = inView;

const List<MainDestination> _defaultDestinations = [
  MainDestination(
    icon: Icons.auto_stories_outlined,
    label: '書架',
    page: BookshelfPage(),
  ),
  MainDestination(
    icon: Icons.explore_outlined,
    label: '發現',
    page: ExplorePage(),
    background: _groupedBackground,
    prebuild: _exploreSourcesRead,
    onInView: _exploreInView,
  ),
  MainDestination(
    icon: Icons.person_outline,
    label: '我的',
    page: SettingsPage(),
    // 「我的」是 GroupedListView，底色是分組底色。
    background: _groupedBackground,
    prebuild: _nothingToRead,
    scrollsToTopWhenLeft: true,
  ),
];

class MainPage extends StatefulWidget {
  const MainPage({
    super.key,
    this.destinations,
    this.onDestinationDoubleTap,
    this.onLaunchSettled,
  });

  final List<MainDestination>? destinations;
  final MainDestinationDoubleTapCallback? onDestinationDoubleTap;

  /// 開 App 的進場播完後呼叫一次，App 層的啟動維護從這裡開始（ADR 0018）。
  final VoidCallback? onLaunchSettled;

  @override
  State<MainPage> createState() => _MainPageState();
}

/// 在其他分頁用 Android 手勢返回回書架時，換頁跟著拖曳走到哪一段。
enum _Follow { none, dragging, committing, cancelling }

/// 換頁疊層的狀態：舊頁快照、這一趟要怎麼播。只有疊層聽它
/// （[_SwitchLayer]）：換頁開始、中途中斷與收尾時只重建疊層那一塊，主頁、
/// 分頁列與各分頁不跟著重建（ADR 0037）。換頁的進度仍在
/// [_MainPageState._switch]。
class _SwitchScene extends ChangeNotifier {
  ui.Image? outgoing;
  Color outgoingBackground = const Color(0x00000000);
  Color outgoingFade = const Color(0x00000000);

  /// 快照是從哪一個分頁拍的。
  int outgoingIndex = 0;
  bool forward = true;

  /// 換頁停在起點、準備新分頁中（[AppTransitionSwitch.held]）。
  bool held = false;

  /// 手指按著切換島拖著切換；分頁這時不接別根手指。
  bool scrubbed = false;

  /// 每一趟換頁給不同的值（[AppTransitionSwitch.trip]）。
  int trip = 0;

  /// 拍下新的舊頁、開始這一趟。[outgoing] 換人或收尾時由呼叫端
  /// [ui.Image.dispose]。
  void start({
    required ui.Image outgoing,
    required int outgoingIndex,
    required Color outgoingBackground,
    required Color outgoingFade,
    required bool forward,
  }) {
    this.outgoing = outgoing;
    this.outgoingIndex = outgoingIndex;
    this.outgoingBackground = outgoingBackground;
    this.outgoingFade = outgoingFade;
    this.forward = forward;
    trip++;
    notifyListeners();
  }

  /// 還停在起點、螢幕上仍是同一張快照時改去別的分頁：只換方向與趟次。
  void turnTo({required bool forward}) {
    this.forward = forward;
    trip++;
    notifyListeners();
  }

  void hold(bool value) {
    if (held == value) return;
    held = value;
    notifyListeners();
  }

  void scrub(bool value) {
    if (scrubbed == value) return;
    scrubbed = value;
    notifyListeners();
  }

  /// 收掉這一趟：舊頁快照不再蓋在分頁上。
  void end() {
    outgoing = null;
    held = false;
    notifyListeners();
  }
}

/// 換頁疊層：換頁中把舊頁快照蓋在分頁上，播完原樣露出分頁。只有這一塊
/// 聽 [_SwitchScene]，收尾那一幀不重建主頁（ADR 0037）。
class _SwitchLayer extends StatelessWidget {
  const _SwitchLayer({
    required this.scene,
    required this.boundaryKey,
    required this.animation,
    required this.follow,
    required this.incomingBackground,
    required this.incoming,
  });

  /// 整個換頁畫面（快照與分頁疊好的樣子）的邊界；換頁中改去別的分頁時
  /// 從這裡拍下換到一半的樣子。
  final GlobalKey boundaryKey;
  final _SwitchScene scene;
  final Animation<double> animation;
  final bool follow;
  final Color incomingBackground;
  final Widget incoming;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: scene,
    // 分頁本身換頁與否都掛在同一個位置、同一個實例，疊層重建時不跟著重建。
    child: incoming,
    builder: (context, incoming) {
      final outgoing = scene.outgoing;
      return _IgnoreTouch(
        ignoring: outgoing != null || scene.scrubbed,
        child: RepaintBoundary(
          key: boundaryKey,
          child: AppTransitionSwitch(
            trip: scene.trip,
            transition: AppPageTransition.current.value,
            animation: animation,
            forward: scene.forward,
            outgoing: outgoing == null
                ? null
                : RawImage(image: outgoing, fit: BoxFit.fill),
            incoming: incoming!,
            follow: follow,
            held: scene.held,
            outgoingBackground: scene.outgoingBackground,
            incomingBackground: incomingBackground,
          ),
        ),
      );
    },
  );
}

/// 換頁與拖著切換時擋掉分頁的觸控，但不碰讀屏樹：換頁開始與播完時翻動
/// [IgnorePointer] 會讓整頁的讀屏資料重算（收尾那一幀多出 1–2ms）。
/// 換頁中舊頁快照已包在 [ExcludeSemantics] 裡，讀屏直接讀新分頁。
class _IgnoreTouch extends SingleChildRenderObjectWidget {
  const _IgnoreTouch({required this.ignoring, super.child});

  final bool ignoring;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderIgnoreTouch(ignoring: ignoring);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderIgnoreTouch renderObject,
  ) {
    renderObject.ignoring = ignoring;
  }
}

class _RenderIgnoreTouch extends RenderProxyBox {
  _RenderIgnoreTouch({required this.ignoring});

  bool ignoring;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      !ignoring && super.hitTest(result, position: position);
}

class _MainPageState extends State<MainPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  // 切換分頁時只更新焦點、換頁疊層和分頁列，保留主頁外框與分頁實例。
  final _selection = ValueNotifier<int>(0);
  int get _currentIndex => _selection.value;
  DateTime _lastTapTime = DateTime(0);
  NoticeHandle? _exitNotice;

  late final PageController _pageController = PageController(
    initialPage: _currentIndex,
    // 進出整頁編輯換捲動物理時 [TabPages] 會換一個新的位置，跟著它換。
    onAttach: (position) =>
        position.isScrollingNotifier.addListener(_onStillChanged),
    onDetach: (position) =>
        position.isScrollingNotifier.removeListener(_onStillChanged),
  );

  /// 分頁的 [TabPages]；從這裡拍下換頁前的畫面。
  final GlobalKey _pagesKey = GlobalKey();

  /// 換頁的進度；換頁中 [_SwitchScene.outgoing] 是換頁前畫面的快照。跟著
  /// 返回手勢時進度由手勢寫入，結束由 [handleCommitBackGesture]／
  /// [handleCancelBackGesture] 處理。
  late final AnimationController _switch = AnimationController(vsync: this)
    ..addStatusListener((status) {
      if (status.isCompleted && _follow == _Follow.none) _finishSwitch();
    });
  final _SwitchScene _scene = _SwitchScene();

  /// 換頁中與拖著切換時，分頁列的膠囊不跟頁面的捲動位置，照 [_currentIndex]
  /// 用彈簧滑過去（見 [FloatingTabBar.direct]）。
  final ValueNotifier<bool> _tabBarDirect = ValueNotifier(false);
  _Follow _follow = _Follow.none;
  final PredictiveBackTracker _back = PredictiveBackTracker();

  /// 跟著返回手勢時，每一格把換頁放到重新取樣後的進度。
  late final Ticker _backTicker = createTicker((_) {
    if (_follow != _Follow.dragging) return;
    final progress = _back.progress;
    if (progress != null) _switch.value = progress;
  });

  late final List<MainDestination> _destinations =
      widget.destinations ?? _defaultDestinations;

  /// 分頁進入整頁編輯時由分頁設為 true（見 [FloatingTabBarScope]）。
  final ValueNotifier<bool> _tabBarHidden = ValueNotifier(false);

  /// [MainDestination.scrollsToTopWhenLeft] 的分頁各自的捲動 controller。
  late final Map<int, ScrollController> _scrollToTopControllers = {
    for (var i = 0; i < _destinations.length; i++)
      if (_destinations[i].scrollsToTopWhenLeft) i: ScrollController(),
  };

  @override
  void deactivate() {
    // 分頁卸下時那段捲動會收掉，這時不再收尾。
    _scrub = null;
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    openBookRoutes.removeListener(_followCover);
    for (final controller in _scrollToTopControllers.values) {
      controller.dispose();
    }
    _backTicker.dispose();
    _holdTimer?.cancel();
    _disposeRetiring();
    final outgoing = _scene.outgoing;
    _scene.dispose();
    _tabBarDirect.dispose();
    // 返回手勢送完或彈回途中被移除：停下換頁時的收尾（[handleCommitBackGesture]、
    // [handleCancelBackGesture]）照 [_follow] 判斷，先作廢，不去動已卸下的分頁。
    _follow = _Follow.none;
    _switch.dispose();
    outgoing?.dispose();
    _pageController.dispose();
    _tabBarHidden.dispose();
    _selection.dispose();
    super.dispose();
  }

  /// 從背景回來時同步一次：別台在這段時間讀的進度、加的書，書架上馬上看得
  /// 到；退到背景時也同步一次，把這台的改動送上去。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _reportInView();
    // 回到前景抓別台的改動；退到背景把這台的改動（例如剛改的設定）送上去。
    if (!_launchWorkStarted) return;
    if (state == AppLifecycleState.resumed) {
      unawaited(FontLibrary.instance.recheckPhoneFont());
      SyncService.instance.syncAfterResume();
    } else if (state == AppLifecycleState.paused) {
      SyncService.instance.syncBeforeBackground();
    }
  }

  bool _launchWorkStarted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scene.addListener(_onStillChanged);
    // 關掉動畫時點分頁直接到位，不經過換頁與捲動。
    _selection.addListener(_reportInView);
    openBookRoutes.addListener(_followCover);
    _tabBarHidden.addListener(_buildAwaiting);
    if (_scrollToTopControllers.isNotEmpty) {
      _pageController.addListener(_scrollLeftTabsToTop);
    }
    // 真正的主頁面等開 App 的進場播完才開始背景工作（[_onLaunchSettled]）。
    if (widget.destinations != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _startPrebuilds();
        unawaited(_initDeferredStartupData());
      });
    }
  }

  /// 開 App 的進場播完：啟動維護、書架補下載與檢查更新、接著上次沒下載完
  /// 的書、App 更新檢查這時才開始。原本第一幀後就開始，書架讀完的那一刻
  /// 正好是書架換場開始，這些工作留在主執行緒的部分全疊在換場上（ADR 0018）。
  ///
  /// 多台手機同步（ADR 0039）也在這時同步第一次。
  ///
  /// 這些工作依序開始，每件之間隔一格的時間（60Hz 一格約 16ms）：各自留在
  /// 主執行緒的同步部分落在不同的格，不會全擠在換場結束的那一格（ADR
  /// 0029）。不用 [Priority.idle] 的閒置工作：只要畫面上還有動畫（別的
  /// 分頁的骨架呼吸）就一直輪不到，等這些工作的資料的骨架會永遠停著。
  ///
  /// 要預先建好的分頁（[MainDestination.prebuild]）也在這時開始，和這串
  /// 工作並行，不排在它們後面。
  void _onLaunchSettled() {
    _startPrebuilds();
    unawaited(_startLaunchWork());
  }

  static const Duration _launchWorkGap = Duration(milliseconds: 16);

  Future<void> _startLaunchWork() async {
    _launchWorkStarted = true;
    final tasks = <void Function()>[
      // 同步排第一個：開 App 後馬上點書，閱讀器要等它的閱讀進度做完。
      () => unawaited(SyncService.instance.start()),
      () => unawaited(_initDeferredStartupData()),
      _refreshShelfOnceLoaded,
      () => unawaited(
        context.read<DownloadService?>()?.resumeRestoredDownloads(),
      ),
      () => unawaited(_runAutomaticUpdateCheck()),
      // 上次是不是系統層的閃退：照系統記的原因寫進崩潰日誌。
      () => unawaited(CrashHandler.recordPreviousExits()),
      // 先啟動閱讀器的內容轉換 worker：第一次開書不必在載入時現生 isolate。
      () => unawaited(ReaderContentTransformWorker.instance.warmUp()),
      () => widget.onLaunchSettled?.call(),
    ];
    for (final task in tasks) {
      await Future<void>.delayed(_launchWorkGap);
      if (!mounted) return;
      task();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pages = RepaintBoundary(
      key: _pagesKey,
      // 分頁列收起時鎖住左右換頁；只重建這一塊，整頁不跟著重建。
      child: ValueListenableBuilder<bool>(
        valueListenable: _tabBarHidden,
        builder: (context, hidden, _) => TabPages(
          controller: _pageController,
          physics: hidden ? const NeverScrollableScrollPhysics() : null,
          onPageChanged: (idx) {
            // 滑著經過或滑到的分頁都畫過了。
            if (_prebuilding == null && _scene.outgoing == null) {
              _visited.add(idx);
            }
            // 預先建分頁時頁面借去那一頁一幀，目前的分頁沒有換；拖著切換時
            // 放手才算選了分頁。
            if (_prebuilding != null || _scrub != null) return;
            _selection.value = idx;
          },
          children: List.generate(_destinations.length, (index) {
            Widget page = FloatingTabBarScope(
              hidden: _tabBarHidden,
              child: _destinations[index].page,
            );
            final scroll = _scrollToTopControllers[index];
            if (scroll != null) {
              page = PrimaryScrollController(controller: scroll, child: page);
            }
            // 換配色時沒露出來的分頁晚一點換；整個主頁被蓋住時，各分頁分開
            // 幾幀補換。
            page = ThemeWhenShown(child: page);
            // 分頁保留內容，但離開後不能再接收輸入或在返回主頁時取回焦點。
            return ValueListenableBuilder<int>(
              valueListenable: _selection,
              child: page,
              builder: (_, selected, child) =>
                  ExcludeFocus(excluding: index != selected, child: child!),
            );
          }),
        ),
      ),
    );
    final page = PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        _handleBackIntent();
      },
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            // 換頁與否分頁都包在同一個位置，換頁開始與結束時不搬動、不重建。
            ValueListenableBuilder<int>(
              valueListenable: _selection,
              child: pages,
              builder: (context, selected, child) => _SwitchLayer(
                scene: _scene,
                boundaryKey: _switchKey,
                animation: _switch,
                follow: _follow != _Follow.none,
                incomingBackground: _destinations[selected].backgroundOf(
                  context,
                ),
                incoming: child!,
              ),
            ),
            // 分頁列後方的漸隱帶，顏色跟著頁面位置在相鄰分頁的背景色間過渡。
            // 整頁編輯時收掉，由分頁墊在自己的編輯工具列後面。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: AnimatedBuilder(
                animation: Listenable.merge([
                  _pageController,
                  _switch,
                  _tabBarHidden,
                ]),
                builder: (context, _) => FloatingTabBarFade(
                  color: _fadeColor(context),
                  hidden: _tabBarHidden.value,
                ),
              ),
            ),
            // 離開播放器還在播時，搜尋鈕上方的圓鈕（ADR 0055）。
            if (widget.destinations == null)
              // 分頁列的樣子改了（置中、搜尋鈕大小）時搜尋鈕跟著移，圓鈕照樣
              // 疊在它正上方。
              ValueListenableBuilder<TabBarLook>(
                valueListenable: TabBarLook.current,
                builder: (context, _, _) {
                  final right = FloatingTabBar.searchRightOf(
                    context,
                    tabCount: _destinations.length,
                  );
                  return Positioned(
                    right: right,
                    bottom: AudiobookMiniButton.bottomOf(context),
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _tabBarHidden,
                      builder: (context, hidden, _) =>
                          AudiobookMiniButton(hidden: hidden, right: right),
                    ),
                  );
                },
              ),
          ],
        ),
        extendBody: true,
        // 分頁列收起時只重建這一列，主頁與分頁不跟著重建。
        bottomNavigationBar: ListenableBuilder(
          listenable: Listenable.merge([_tabBarHidden, _selection]),
          builder: (context, _) => FloatingTabBar(
            // 換頁中頁面直接到位，膠囊改照選取的分頁用彈簧滑過去：點下去、
            // 放開拖曳的當下就往要去的分頁滑，不等頁面準備好。返回手勢還沒
            // 確定返回前，膠囊留在原本的分頁。
            controller: _pageController,
            direct: _tabBarDirect,
            currentIndex:
                _follow == _Follow.dragging || _follow == _Follow.cancelling
                ? _scene.outgoingIndex
                : _currentIndex,
            hidden: _tabBarHidden.value,
            items: [
              for (final destination in _destinations)
                FloatingTabItem(
                  icon: destination.icon,
                  label: destination.label,
                ),
            ],
            onSearch: widget.destinations == null ? _openSearch : null,
            onTap: (index) {
              if (_scene.outgoing == null && _currentIndex == index) {
                _queuedIndex = null;
                if (DateTime.now().difference(_lastTapTime).inMilliseconds <
                    300) {
                  _handleDoubleTap(index);
                }
                _lastTapTime = DateTime.now();
                return;
              }
              _slideTo(index);
            },
            onDrag: _onTabDrag,
            onDrop: _onTabDrop,
          ),
        ),
      ),
    );
    // 開 App 的進場只在真正的主頁面播（ADR 0025）。
    return _WhenRouteCurrent(
      onChanged: _onCoverChanged,
      child: widget.destinations == null
          ? LaunchEntrance(
              onFinished: _onLaunchSettled,
              prepared: _launchPrepared,
              child: page,
            )
          : page,
    );
  }

  /// 開 App 的準備工作：書架讀完、繁簡字典載入完、系統播放資訊的媒體工作
  /// 階段開好（[LaunchEntrance.prepared]、[SystemPlayback.ready]）；開著
  /// 「離開時」選了會解鎖的選項時，還要等解鎖、鎖的畫面淡出播完（ADR 0083）。
  Future<void> _launchPrepared() => Future.wait([
    context.read<BookshelfProvider>().firstLoad,
    ChineseDisplay.loaded,
    SystemPlayback.instance.ready(),
    AppLock.instance.whenOpen(),
  ]);

  /// 點分頁：頁面和按住島拖過去時一樣，像底片一路滑到 [index]（[TabScrub]），
  /// 和膠囊一起停妥。滑到一半點別的分頁，帶著當下的速度改過去。
  ///
  /// 換頁動畫還在播（返回鍵、返回手勢）時照 [_switchTo] 接手。
  void _slideTo(int index) {
    if (_prebuilding == null &&
        (_scene.outgoing != null ||
            _follow != _Follow.none ||
            MediaQuery.disableAnimationsOf(context))) {
      _switchTo(index);
      return;
    }
    if (_lens != null) return;
    if (index != _currentIndex) _exitNotice?.close();
    _selection.value = index;
    // 正蓋著圖畫還沒畫過的分頁：畫完就往這裡滑（[_uncover]）。
    if (_prebuilding == null) _slideToSelected();
  }

  /// 頁面滑到選取的分頁。路上有還沒畫過的分頁時，先蓋著目前的畫面把它們畫好
  /// （[_drawAhead]）再滑，整頁建起來的那一格不落在滑動裡。
  void _slideToSelected() {
    if (_scrub == null) {
      final ahead = _undrawnOnTheWay(_pagePosition().round());
      final boundary = _pagesKey.currentContext?.findRenderObject();
      if (ahead != null &&
          boundary is RenderRepaintBoundary &&
          boundary.hasSize) {
        _drawAhead(
          ahead,
          boundary.toImageSync(
            pixelRatio: MediaQuery.devicePixelRatioOf(context),
          ),
        );
        return;
      }
    }
    _glide();
  }

  void _glide() {
    final still = MediaQuery.disableAnimationsOf(context);
    final scrub = still ? null : _scrub ?? _startScrub();
    if (scrub == null) {
      _jumpToTab(_currentIndex);
    } else {
      scrub.glideTo(_currentIndex);
    }
  }

  /// 從 [from] 滑到選取的分頁，途中（含終點）第一個還沒畫過的分頁。
  int? _undrawnOnTheWay(int from) {
    final step = (_currentIndex - from).sign;
    for (var index = from; index != _currentIndex;) {
      index += step;
      if (!_visited.contains(index)) return index;
    }
    return null;
  }

  /// 在其他分頁按返回鍵回書架：和一般頁面返回一樣，播「外觀與主題 → 換頁
  /// 動畫」選的那一種，不滑過中間的分頁。點分頁見 [_slideTo]。
  ///
  /// 換頁中又點了別的分頁時，從畫面現在的樣子接著換過去（[_retarget]），
  /// 不等這段播完、也不跳到這段的終點。跟著返回手勢時照舊記下最後要去的
  /// 分頁，手勢結束再換（[_finishSwitch]）。
  ///
  /// 手指正按著島拖著切換時不換，由放手決定停在哪（[_onTabDrop]）；放手後頁面
  /// 還在滑時，從當下的樣子換過去。
  void _switchTo(int index) {
    if (_lens != null) return;
    if (_prebuilding != null && index == _scene.outgoingIndex) {
      // 蓋著的就是這一頁：取消剛點的分頁，畫完留在原處。
      if (index != _currentIndex) _exitNotice?.close();
      _selection.value = index;
      return;
    }
    if (index != _currentIndex) _exitNotice?.close();
    if (_follow != _Follow.none) {
      _queuedIndex = index == _currentIndex ? null : index;
      return;
    }
    if (_scene.outgoing != null) {
      _retarget(index);
      return;
    }
    _endSwitch();
    if (!_beginSwitch(index)) {
      _tabBarDirect.value = false;
      _pageController.jumpToPage(index);
      return;
    }
    _startSwitch();
  }

  /// 手指按著島拖著切換時膠囊在第幾個分頁；沒在拖是 null。
  double? _lens;

  /// 跟著膠囊走的頁面；放手後一直到停妥。
  TabScrub? _scrub;

  /// 按住島拖著切換：頁面跟著膠囊連續走，不播換頁動畫。換頁還在播或跟著返回
  /// 手勢時先等它走完，再從那個分頁接上（[_endSwitch]）。系統關閉動畫時，
  /// 膠囊跨過中線就直接換。
  void _onTabDrag(double lens) {
    if (_lens == null) _queuedIndex = null;
    _lens = lens;
    if (MediaQuery.disableAnimationsOf(context)) {
      final index = LensMotion.cellAt(lens, from: _currentIndex);
      if (index != _currentIndex) _jumpToTab(index);
      return;
    }
    if (_scene.outgoing != null || _follow != _Follow.none) return;
    _followLens(lens);
  }

  void _followLens(double lens) {
    final scrub = _scrub ?? _startScrub();
    if (scrub == null) return;
    // 放手後頁面還在滑就又按住時，也要重新擋掉別根手指。
    _scene.scrub(true);
    scrub.follow(lens);
  }

  /// 拖著切換放手，停在 [index]。
  void _onTabDrop(int index) {
    _lens = null;
    final scrub = _scrub;
    if (scrub == null) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _jumpToTab(index);
      } else if (_scene.outgoing != null) {
        // 換頁還沒播完就放手：照點分頁接著換過去。
        _slideTo(index);
      }
      return;
    }
    if (index != _currentIndex) _exitNotice?.close();
    _scene.scrub(false);
    _selection.value = index;
    scrub.settle(index);
  }

  void _jumpToTab(int index) {
    if (_pagePosition() != index) _pageController.jumpToPage(index);
  }

  TabScrub? _startScrub() {
    if (_tabBarHidden.value || !_pageController.hasClients) return null;
    final position = _pageController.position;
    if (position is! ScrollPositionWithSingleContext) return null;
    final scrub = TabScrub(
      position,
      vsync: this,
      page: _pagePosition(),
      viewport: () => _pageController.position.viewportDimension,
      onSettled: () {
        final settled = _currentIndex;
        _scrub = null;
        _tabBarDirect.value = false;
        _pageController.jumpToPage(settled);
      },
      onInterrupted: _onScrubInterrupted,
    );
    _scrub = scrub;
    _tabBarDirect.value = true;
    position.beginActivity(scrub);
    return scrub;
  }

  /// 頁面停妥前被手指接走：分頁照頁面的位置算，和左右滑一樣。
  void _onScrubInterrupted() {
    if (_scrub == null) return;
    _scrub = null;
    _scene.scrub(false);
    _tabBarDirect.value = false;
    _selection.value = _pagePosition().round();
  }

  /// 換頁的第一幀要拍快照、排新分頁（第一次來還要整頁建起來），常常很重；
  /// 這一幀停在起點，畫完才開始（ADR 0037 策略一）。原本一開始就計時，第一
  /// 幀花掉的時間直接被跳過，點下去就掉幀（ADR 0018）。膠囊不等，點下去就
  /// 滑向要去的分頁。
  ///
  /// 新分頁的字第一次上螢幕時才建字的貼圖：平移這類換頁的頭幾幀新分頁還在
  /// 畫面外，2026-11-05 手機上第一次切到「發現」，貼圖的 20ms 落在第二幀。
  /// 預先建好的分頁（[MainDestination.prebuild]）進場播完就畫過了，和畫過
  /// 的分頁一樣畫完第一幀就開始。還沒畫過的分頁（別的分頁，或預先建好之前
  /// 就切過來），停著的這段新分頁原樣畫在舊頁的快照底下
  /// （[AppTransitionSwitch.held]），貼圖這時就建好，再停 [AppMotion.stillGap]
  /// 才開始換。分頁要真的畫過這一幀才算去過：還沒畫出來就改去別頁，下次來
  /// 還是第一次。
  void _startSwitch() {
    _scene.hold(true);
    final trip = _scene.trip;
    final index = _currentIndex;
    final firstVisit = !_visited.contains(index);
    _switch
      ..duration = AppPageTransition.current.value.duration
      ..value = 0;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scene.trip != trip || _scene.outgoing == null) return;
      _visited.add(index);
      _holdTimer = Timer(firstVisit ? AppMotion.stillGap : Duration.zero, () {
        _holdTimer = null;
        if (!mounted || _scene.trip != trip || _scene.outgoing == null) return;
        _scene.hold(false);
        _switch.forward(from: 0);
      });
    });
  }

  /// 畫面上已經畫過的分頁（字的貼圖已經建好）；一開始在書架。
  final Set<int> _visited = {0};

  /// 正在預先建的分頁（[_prebuildNow]）：頁面借去那一頁畫一幀。
  int? _prebuilding;

  /// 資料讀好、等畫面靜止才建的分頁；各等各的。
  final Set<int> _awaitingStill = {};

  /// 正在等播到一半的動畫停下（[_buildAwaiting]）。
  bool _settling = false;

  /// 等各個要預先建的分頁讀好資料（[MainDestination.prebuild]），再在畫面
  /// 靜止時建好。
  void _startPrebuilds() {
    for (var index = 0; index < _destinations.length; index++) {
      final ready = _destinations[index].prebuild;
      if (ready == null || _visited.contains(index)) continue;
      unawaited(
        ready(context).then(
          (_) => _prebuildWhenStill(index),
          onError: (Object error, StackTrace stack) => AppLog.e(
            'Tab prebuild failed: $error',
            error: error,
            stackTrace: stack,
          ),
        ),
      );
    }
  }

  /// 在下一幀畫完時預先建 [index]：那時頁面剛畫好，拍下的快照就是螢幕上
  /// 的樣子。畫面不靜止就等 [_buildAwaiting]，不為了等而多畫一幀（例如開
  /// App 後馬上開書，讀書的整段時間都不必多畫）。
  void _prebuildWhenStill(int index, {bool retake = false}) {
    if (!mounted || _visited.contains(index)) return;
    if (!_canPrebuild()) {
      _awaitingStill.add(index);
      _buildAwaitingWhenUncovered();
      return;
    }
    if (!_needsPrebuild(index)) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) => _prebuildNow(index, retake: retake))
      ..ensureVisualUpdate();
  }

  /// 會讓 [_canPrebuild] 變成可以的事發生時呼叫：換頁收尾（[_scene]）、左右
  /// 滑停下（`isScrollingNotifier`）、離開整頁編輯（[_tabBarHidden]）、蓋在
  /// 上面的頁移走（[_buildAwaitingWhenUncovered]）。可以了就建等著的分頁。
  ///
  /// 面板與編輯工具列從這時才開始收起，重的那一幀不落在它們的動畫裡
  /// （ADR 0037 策略二）：動畫本來就要畫的每一幀畫完時看，停了才建。目前的
  /// 分頁有一直在播的動畫時最多等 [AppMotion.latencySettle]，不會一直輪不到。
  void _buildAwaiting() {
    if (_settling || _awaitingStill.isEmpty || !_canPrebuild()) return;
    _settling = true;
    final binding = WidgetsBinding.instance;
    Duration? started;
    void check(Duration now) {
      if (mounted && _canPrebuild()) {
        started ??= now;
        if (binding.transientCallbackCount > 0 &&
            now - started! < AppMotion.latencySettle) {
          binding.addPostFrameCallback(check);
          return;
        }
        final awaiting = _awaitingStill.toList();
        _awaitingStill.clear();
        awaiting.forEach(_prebuildNow);
      }
      _settling = false;
    }

    binding
      ..addPostFrameCallback(check)
      ..ensureVisualUpdate();
  }

  /// 上面的頁、面板或對話框移走了：返回的轉場播完才算露出來。
  void _buildAwaitingWhenUncovered() {
    if (_awaitingStill.isEmpty) return;
    unawaited(
      TransitionSettled.uncovered(context).then((_) {
        if (mounted) _buildAwaiting();
      }),
    );
  }

  /// 預先建分頁：和第一次切過去停著的那一幀一樣（[_startSwitch]），把
  /// 目前的分頁拍成圖整張蓋著，頁面借去 [index] 畫一幀——分頁建起來、
  /// 排好版、字的貼圖也建好；畫完就換回原本的分頁、拿掉這張圖。螢幕上一直
  /// 是同一個畫面，分頁列的膠囊不動；這一兩幀裡點分頁以外的地方不算。之後
  /// 第一次切到它，和第二次一樣不再停 [AppMotion.stillGap]。
  ///
  /// 圖用一般畫畫面的方式拍（[RenderRepaintBoundary.toImage]），和螢幕上
  /// 一模一樣：`toImageSync` 拍的半透明處差 1 階，蓋上、拿掉時整片跳一下
  /// （ADR 0035）。圖要等一下才拿得到，這段時間畫了新的一幀，圖就不是螢幕
  /// 上的樣子，丟掉馬上重拍一次；重拍的那張照用：封面淡入時圖只差幾幀，
  /// 這一兩幀本來就停在建分頁上，等它靜下來反而可能一直輪不到。
  ///
  /// 途中畫面不靜止了就再等（[_prebuildWhenStill]）：不用 [Priority.idle] 的
  /// 閒置工作，書架上有動畫時會一直輪不到（ADR 0029）。這一幀裡點了別的
  /// 分頁，畫完就滑過去（[_uncover]）。
  void _prebuildNow(int index, {bool retake = false}) {
    if (!mounted) return;
    final boundary = _pagesKey.currentContext?.findRenderObject();
    if (!_canPrebuild() || boundary is! RenderRepaintBoundary) {
      _prebuildWhenStill(index);
      return;
    }
    if (!_needsPrebuild(index)) return;
    var drawn = false;
    WidgetsBinding.instance.addPostFrameCallback((_) => drawn = true);
    boundary.toImage(pixelRatio: MediaQuery.devicePixelRatioOf(context)).then(
      (image) {
        if (!mounted) {
          image.dispose();
        } else if (!_canPrebuild()) {
          image.dispose();
          _prebuildWhenStill(index);
        } else if (!_needsPrebuild(index)) {
          image.dispose();
        } else if (drawn && !retake) {
          image.dispose();
          _prebuildWhenStill(index, retake: true);
        } else {
          _drawAhead(index, image);
        }
      },
      onError: (Object error, StackTrace stack) => AppLog.e(
        'Tab prebuild snapshot failed: $error',
        error: error,
        stackTrace: stack,
      ),
    );
  }

  bool _needsPrebuild(int index) =>
      !_visited.contains(index) && _currentIndex != index;

  /// 畫面靜止、停在某個分頁上：沒在換頁、手指沒在左右滑、沒被別的頁蓋住、
  /// 不在整頁編輯中。
  bool _canPrebuild() => !_tabBarHidden.value && _isStill();

  /// 停在某個分頁上、整頁露在最上層：沒在換頁、手指沒在左右滑、沒被別的頁
  /// 蓋住。
  bool _isStill() {
    final boundary = _pagesKey.currentContext?.findRenderObject();
    return _scene.outgoing == null &&
        _scrub == null &&
        _follow == _Follow.none &&
        boundary is RenderRepaintBoundary &&
        boundary.hasSize &&
        _pageController.hasClients &&
        !_pageController.position.isScrollingNotifier.value &&
        _pagePosition() == _currentIndex &&
        (pageRouteOf(context)?.isCurrent ?? true) &&
        // 別的頁返回的轉場還在播時也算蓋著。
        (pageRouteOf(context)?.secondaryAnimation?.isDismissed ?? true);
  }

  /// 換頁或左右滑開始、停下。
  void _onStillChanged() {
    _reportInView();
    _buildAwaiting();
  }

  /// 有頁面、面板或對話框蓋上來，或開始移走。
  void _onCoverChanged({required bool current}) {
    _followCover();
    _reportInView();
    if (!current) return;
    _buildAwaitingWhenUncovered();
    // 返回的轉場播完才算露出來。
    unawaited(
      TransitionSettled.uncovered(context).then((_) => _reportInView()),
    );
  }

  /// 蓋在首頁上、還沒整個移走的頁面、面板與選單。面板與選單自己收起，首頁的
  /// 轉場動畫不跟著動，看不出收完了沒。
  final Set<TransitionRoute<dynamic>> _covers = {};

  /// 記下蓋上來的那一個，等它收起的動畫播完、真的拿掉了再看一次。收起途中又
  /// 蓋上別的（例如選單點完開面板）時，後面那個也在 [_covers] 裡。
  void _followCover() {
    final cover = openBookRoutes.top;
    if (!mounted ||
        cover is! TransitionRoute<dynamic> ||
        cover == pageRouteOf(context) ||
        !_covers.add(cover)) {
      return;
    }
    unawaited(
      cover.completed.whenComplete(() {
        _covers.remove(cover);
        _reportInView();
      }),
    );
  }

  /// 上次回報看得到的分頁；換頁中、被蓋住或 App 在背景時是 null。
  int? _inView;

  /// 看得到的分頁變了就告訴它（[MainDestination.onInView]）。
  void _reportInView() {
    if (!mounted) return;
    final foreground = switch (WidgetsBinding.instance.lifecycleState) {
      null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };
    final previous = _inView;
    final index = foreground && _covers.isEmpty && _isStill()
        ? _currentIndex
        : null;
    if (index == previous) return;
    _inView = index;
    if (previous != null) {
      _destinations[previous].onInView?.call(context, false);
    }
    if (index != null) _destinations[index].onInView?.call(context, true);
  }

  /// 蓋上 [cover]（頁面現在的樣子），頁面借去 [index] 畫一幀再換回來。途中
  /// 點了別的分頁，換回來後才滑過去（[_slideToSelected]）；那時路上還沒畫過
  /// 的分頁也趁蓋著一起畫好，再停 [AppMotion.stillGap] 等字的貼圖。
  void _drawAhead(int index, ui.Image cover) {
    final page = _pagePosition();
    final from = page.round();
    _switch.value = 0;
    _tabBarDirect.value = true;
    _scene
      ..start(
        outgoing: cover,
        outgoingIndex: from,
        outgoingBackground: _destinations[from].backgroundOf(context),
        outgoingFade: _fadeColor(context),
        forward: index > from,
      )
      ..hold(true);
    _drawUnderCover(index, page);
  }

  void _drawUnderCover(int index, double page) {
    _prebuilding = index;
    final trip = _scene.trip;
    _pageController.jumpToPage(index);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _prebuilding != index || _scene.trip != trip) return;
      _visited.add(index);
      _drawRest(page);
    });
  }

  /// 蓋著的這張圖底下，接著畫要滑過去的路上還沒畫過的分頁；都好了才拿掉圖。
  /// 停著等時又點了別的分頁也回到這裡，不重拍：頁面這時停在別的分頁上，拍到的
  /// 不是螢幕上的樣子。
  void _drawRest(double page, {bool rested = false}) {
    final from = _scene.outgoingIndex;
    if (_currentIndex == from || MediaQuery.disableAnimationsOf(context)) {
      _uncover(page);
    } else if (_undrawnOnTheWay(from) case final next?) {
      _drawUnderCover(next, page);
    } else if (rested) {
      _uncover(page);
    } else {
      _holdTimer = Timer(
        AppMotion.stillGap,
        () => _drawRest(page, rested: true),
      );
    }
  }

  /// 拿掉 [_drawAhead] 蓋著的圖、頁面放回 [page]；這段期間點了別的分頁就滑
  /// 過去。島被按住時 [_endSwitch] 已經讓頁面接上手指。
  void _uncover(double page) {
    final position = _pageController.position;
    position.jumpTo(page * position.viewportDimension);
    _prebuilding = null;
    _endSwitch();
    if (_lens == null && _pagePosition() != _currentIndex) _glide();
  }

  /// 換頁中改去 [index]。還停在起點準備時，螢幕上仍是舊頁的快照，只換掉
  /// 要去的分頁。已經在播時，把螢幕上換到一半的樣子原樣拍成一張圖，當作
  /// 新一趟的舊頁：不跳到這段的終點（原本跳過去，連點時畫面閃一下），也不
  /// 等這段播完（等的話連點一下要等最多 0.7 秒）。兩種都照一般換頁停在起點
  /// （[_startSwitch]）：這一幀整張蓋著這張圖、新分頁原樣畫在底下，第一次
  /// 到的分頁一樣停 [AppMotion.stillGap]，新一趟的第一幀和螢幕上的一模一樣，
  /// 「展開」這類起點就露出一小塊新頁的動畫也不例外。
  void _retarget(int index) {
    if (index == _currentIndex) return;
    _prebuilding = null;
    _holdTimer?.cancel();
    _holdTimer = null;
    if (_scene.held) {
      _selection.value = index;
      _scene.turnTo(forward: index > _scene.outgoingIndex);
    } else {
      final boundary = _switchKey.currentContext?.findRenderObject();
      if (boundary is! RenderRepaintBoundary || !boundary.hasSize) {
        _queuedIndex = index;
        return;
      }
      final image = boundary.toImageSync(
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
      );
      final previous = _scene.outgoing;
      final from = _currentIndex;
      final fade = _fadeColor(context);
      final background = _destinations[from].backgroundOf(context);
      _switch.stop();
      _selection.value = index;
      _scene.start(
        outgoing: image,
        outgoingIndex: from,
        outgoingBackground: background,
        outgoingFade: fade,
        forward: index > from,
      );
      if (previous != null) _retireOutgoing(previous);
    }
    _pageController.jumpToPage(index);
    _startSwitch();
  }

  /// 主頁換頁的整個畫面（舊頁快照與新分頁疊好的樣子）；換頁中改去別的分頁
  /// 時從這裡拍下換到一半的樣子（[_retarget]）。
  final GlobalKey _switchKey = GlobalKey();

  /// [_switchTo] 停在起點的計時器。
  Timer? _holdTimer;

  /// 收尾後暫時握著的舊頁快照：讓收尾那一幀卸下 [RawImage] 時只降參考計數，
  /// 不在那一幀的 `FINALIZE TREE` 裡同步釋放整張畫面的點陣圖；等畫面靜止
  /// （[AppMotion.stillGap]）後才真正釋放（ADR 0036 第 2 條）。
  final List<ui.Image> _retiringImages = [];
  Timer? _retireTimer;

  void _retireOutgoing(ui.Image image) {
    _retiringImages.add(image);
    _retireTimer?.cancel();
    _retireTimer = Timer(AppMotion.stillGap, _disposeRetiring);
  }

  void _disposeRetiring() {
    _retireTimer?.cancel();
    _retireTimer = null;
    for (final image in _retiringImages) {
      image.dispose();
    }
    _retiringImages.clear();
  }

  /// 跟著返回手勢時又點的分頁（只記最後一個），手勢送完或彈回才換過去。
  int? _queuedIndex;

  /// 換頁自己播完（含返回手勢送完或彈回）：收掉這段，有記下的分頁就在
  /// 這段的最後一幀畫完之後才換過去，和播完後點一下分頁一樣：拍快照
  /// 不擠在最後一幀裡，排新分頁的那一幀畫面停在原處（ADR 0037 策略一）。
  void _finishSwitch() {
    _endSwitch();
    if (_queuedIndex == null) return;
    Timer.run(() {
      final next = _queuedIndex;
      _queuedIndex = null;
      if (!mounted || next == null || next == _currentIndex) return;
      _slideTo(next);
    });
  }

  /// 拍下換頁前的畫面、把分頁換到 [index]，交給 [AppTransitionSwitch]；
  /// 關閉動畫或還沒畫出來時不開始，回傳 false。
  bool _beginSwitch(int index, {bool follow = false}) {
    _scrub = null;
    final boundary = _pagesKey.currentContext?.findRenderObject();
    if (MediaQuery.disableAnimationsOf(context) ||
        boundary is! RenderRepaintBoundary ||
        !boundary.hasSize) {
      return false;
    }
    // 換頁前的畫面不會再變，拍成一張圖給轉場用，不必兩頁同時活著。點擊
    // 與返回手勢在兩幀之間處理，分頁剛畫完，拍到的就是螢幕上的樣子。
    final image = boundary.toImageSync(
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    );
    final from = _pagePosition();
    final fade = _fadeColor(context);
    final fromIndex = from.round();
    final background = _destinations[fromIndex].backgroundOf(context);
    _follow = follow ? _Follow.dragging : _Follow.none;
    _selection.value = index;
    _tabBarDirect.value = true;
    _scene.start(
      outgoing: image,
      outgoingIndex: fromIndex,
      outgoingBackground: background,
      outgoingFade: fade,
      forward: index > from,
    );
    _pageController.jumpToPage(index);
    return true;
  }

  void _endSwitch() {
    _stopFollowingBack();
    _holdTimer?.cancel();
    _holdTimer = null;
    final outgoing = _scene.outgoing;
    if (outgoing == null) {
      _scene.hold(false);
      return;
    }
    _switch.stop();
    // 收尾不 setState：疊層自己聽 [_scene]，主頁、分頁列與各分頁不重建
    // （ADR 0037）。分頁列下次重建時自然跟回頁面（[FloatingTabBar.direct]）。
    _follow = _Follow.none;
    _tabBarDirect.value = false;
    _scene.end();
    _retireOutgoing(outgoing);
    // 跟著手勢時暫停的回頂，換頁結束後補做。
    _scrollLeftTabsToTop();
    // 換頁途中就按住島了：頁面從這裡接上手指。
    if (_lens case final lens?) _followLens(lens);
  }

  // ---------- 在其他分頁用 Android 手勢返回回書架 ----------
  //
  // 和一般頁面的預測返回一樣，拖曳中照選定的換頁動畫跟著進度走，返回與否
  // 由系統決定，放開後照 [BackSwipe] 的時長送完或彈回。

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent ||
        AppLock.instance.lockState.value.covering ||
        _currentIndex == 0 ||
        _tabBarHidden.value ||
        _scene.outgoing != null ||
        _lens != null ||
        // 頁面還在滑向剛點的分頁：不跟手，放開後照返回鍵。
        _scrub != null ||
        // 用 pageRouteOf 不用 ModalRoute.isCurrentOf：後者會讓主頁從第一次
        // 返回手勢起依賴路由狀態，之後每次推入、返回都整頁重建（ADR 0018）。
        !(pageRouteOf(context)?.isCurrent ?? true)) {
      return false;
    }
    if (!_beginSwitch(0, follow: true)) return false;
    _back
      ..clear()
      ..record(backEvent, MediaQuery.devicePixelRatioOf(context));
    _switch.value = backEvent.progress;
    _backTicker.start();
    return true;
  }

  @override
  void handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (_follow != _Follow.dragging) return;
    _back.record(backEvent, MediaQuery.devicePixelRatioOf(context));
  }

  void _stopFollowingBack() {
    if (_backTicker.isActive) _backTicker.stop();
  }

  @override
  void handleCommitBackGesture() {
    if (_follow != _Follow.dragging) return;
    _stopFollowingBack();
    setState(() => _follow = _Follow.committing);
    final distance = (1 - _switch.value) * MediaQuery.sizeOf(context).width;
    final velocity = _back.pixelsPerSecond;
    final duration = BackSwipe.finishDuration(
      distance: distance,
      velocity: velocity,
    );
    _switch
        .animateTo(
          1,
          duration: duration,
          curve: BackSwipe.releaseCurve(
            distance: distance,
            velocity: velocity,
            duration: duration,
          ),
        )
        .whenCompleteOrCancel(() {
          if (_follow == _Follow.committing) _finishSwitch();
        });
  }

  @override
  void handleCancelBackGesture() {
    if (_follow != _Follow.dragging) return;
    _stopFollowingBack();
    setState(() => _follow = _Follow.cancelling);
    _switch
        .animateBack(
          0,
          duration: BackSwipe.cancelDuration,
          curve: BackSwipe.releaseCurve(
            distance: _switch.value * MediaQuery.sizeOf(context).width,
            velocity: 0,
            duration: BackSwipe.cancelDuration,
          ),
        )
        .whenCompleteOrCancel(() {
          if (_follow != _Follow.cancelling) return;
          _pageController.jumpToPage(_scene.outgoingIndex);
          _finishSwitch();
        });
  }

  /// 頁面位置（以分頁索引為單位，滑動中是小數）。
  double _pagePosition() {
    if (_pageController.hasClients &&
        _pageController.position.hasContentDimensions) {
      return _pageController.page ?? _currentIndex.toDouble();
    }
    return _currentIndex.toDouble();
  }

  Color _fadeColor(BuildContext context) {
    if (_scene.outgoing != null) {
      return Color.lerp(
        _scene.outgoingFade,
        _destinations[_currentIndex].backgroundOf(context),
        _switch.value,
      )!;
    }
    final position = _pagePosition().clamp(
      0.0,
      (_destinations.length - 1).toDouble(),
    );
    final lower = position.floor();
    final upper = position.ceil();
    return Color.lerp(
      _destinations[lower].backgroundOf(context),
      _destinations[upper].backgroundOf(context),
      position - lower,
    )!;
  }

  /// 分頁完全滑出畫面後才捲回頂端：下次滑進來就從頂端開始，跳動不會被看到。
  void _scrollLeftTabsToTop() {
    // 返回手勢可能取消、回到原分頁，結束前不動它的捲動位置；預先建分頁時
    // 頁面只是借去一幀，目前的分頁沒有離開。
    if (_follow != _Follow.none || _prebuilding != null) return;
    final position = _pagePosition();
    _scrollToTopControllers.forEach((index, controller) {
      if ((position - index).abs() >= 1 &&
          controller.hasClients &&
          controller.offset != 0) {
        controller.jumpTo(0);
      }
    });
  }

  void _handleDoubleTap(int index) {
    final cb = widget.onDestinationDoubleTap ?? _defaultDoubleTap;
    cb(context, index);
  }

  void _defaultDoubleTap(BuildContext context, int index) {
    if (widget.destinations != null) return;
    if (index == 0) {
      context.read<BookshelfProvider>().loadBooks();
    }
  }

  /// 書架讀完書才在背景補排下載、檢查書架更新。等的是讀取本身做完
  /// （[BookshelfProvider.loaded]），不是書架的通知：讀回來的書沒變時不通知，
  /// 等通知的話這一次就永遠不會開始。
  void _refreshShelfOnceLoaded() {
    final shelf = context.read<BookshelfProvider?>();
    if (shelf == null) return;
    unawaited(_runAutomaticShelfRefresh(shelf));
  }

  Future<void> _runAutomaticShelfRefresh(BookshelfProvider shelf) async {
    try {
      await shelf.loaded;
      if (!mounted) return;
      await shelf.onAppLaunch();
    } catch (e, stack) {
      AppLog.e('Bookshelf refresh failed: $e', error: e, stackTrace: stack);
    }
  }

  Future<void> _initDeferredStartupData() async {
    try {
      await DefaultData.initDeferred();
    } catch (e, stack) {
      AppLog.e('Deferred init error: $e', error: e, stackTrace: stack);
    }
  }

  Future<void> _runAutomaticUpdateCheck() async {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (!mounted) return;
    try {
      await UpdateCheckRunner().runAutomatic(() => mounted ? context : null);
    } catch (e, stack) {
      AppLog.e('Update check failed: $e', error: e, stackTrace: stack);
    }
  }

  bool _openingSearch = false;

  /// 換頁動畫期間舊頁面還能點，連點兩下會疊兩個搜尋頁；開啟中就忽略。
  Future<void> _openSearch() async {
    if (_openingSearch) return;
    _openingSearch = true;
    try {
      await Navigator.push(
        context,
        MaterialPageRoute<void>(builder: (_) => const SearchPage()),
      );
    } finally {
      _openingSearch = false;
    }
  }

  Future<void> _handleBackIntent() async {
    // 路由會通知所有 PopScope；主頁先於分頁註冊，此時分頁仍在整頁編輯中，
    // 返回鍵留給分頁的 PopScope 退出編輯。
    if (_tabBarHidden.value) return;
    // 換頁中（含正在回書架）：回書架和點書架一樣排隊，記下的別頁跟著取消；
    // 停在書架之後才算連按退出。
    if (_currentIndex != 0 || _scene.outgoing != null) {
      _switchTo(0);
      return;
    }

    if (_exitNotice?.visible != true) {
      _exitNotice = AppNotice.of(context).show('再按一次退出');
      return;
    }

    await SystemNavigator.pop();
  }
}

typedef MainDestinationDoubleTapCallback = void Function(
  BuildContext context,
  int index,
);

class MainDestination {
  const MainDestination({
    required this.icon,
    required this.label,
    required this.page,
    this.background,
    this.scrollsToTopWhenLeft = false,
    this.prebuild,
    this.onInView,
  });

  final IconData icon;
  final String label;
  final Widget page;

  /// 不等第一次切過來，開 App 的進場播完就在畫面靜止時建好這個分頁、畫過
  /// 一幀，第一次切過來和第二次一樣直接開始換。回傳的 future 完成（分頁要
  /// 的資料讀好）才建，建起來就是內容、不是骨架。建好之後分頁不在畫面上時
  /// 動畫停著（[TickerMode]）。
  final Future<void> Function(BuildContext context)? prebuild;

  /// 這個分頁停穩在畫面上時收到 true；開始換頁、左右滑、被別的頁蓋住或 App
  /// 進到背景時收到 false。預先建的那一幀不算看得到。
  final void Function(BuildContext context, bool inView)? onInView;

  /// 離開這個分頁後捲回頂端，每次來到都從頂端開始。分頁裡沒有指定
  /// controller 的直向清單會接上主頁提供的 [PrimaryScrollController]。
  final bool scrollsToTopWhenLeft;

  /// 分頁的背景色，給分頁列後方的漸隱帶用；預設為 scaffold 背景色。
  final Color Function(BuildContext context)? background;

  Color backgroundOf(BuildContext context) =>
      background?.call(context) ?? Theme.of(context).scaffoldBackgroundColor;
}

/// 這一頁變成最上層（上面的頁、面板或對話框開始移走）或被蓋住時呼叫
/// [onChanged]。
/// 只有這一層聽路由，[child] 不跟著重建（[pageRouteOf]）。不用
/// [RouteObserver]：直接拿掉的對話框（`removeRoute`）它不通知。
class _WhenRouteCurrent extends StatefulWidget {
  const _WhenRouteCurrent({required this.onChanged, required this.child});

  final void Function({required bool current}) onChanged;
  final Widget child;

  @override
  State<_WhenRouteCurrent> createState() => _WhenRouteCurrentState();
}

class _WhenRouteCurrentState extends State<_WhenRouteCurrent> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    widget.onChanged(current: ModalRoute.isCurrentOf(context) ?? true);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
