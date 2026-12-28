import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/book_extensions.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/book_map/book_map_camera.dart';
import 'package:night_reader/features/reader/book_map/book_map_ink.dart';
import 'package:night_reader/features/reader/book_map/book_map_layout.dart';
import 'package:night_reader/features/reader/book_map/book_map_outline.dart';
import 'package:night_reader/features/reader/book_map/book_map_pinch.dart';
import 'package:night_reader/features/reader/book_map/book_map_scene.dart';
import 'package:night_reader/features/reader/book_map/book_map_trace.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart'
    show PumpState;
import 'package:night_reader/features/reader/text_view/pump/budget_governor.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 閱讀頁用來知道地圖開著沒有、按返回時收起它。
class ReaderBookMapController {
  _ReaderBookMapState? _state;
  final ValueNotifier<bool> _open = ValueNotifier(false);

  /// 地圖蓋著正文，從開始捏合到完全收起。
  ValueListenable<bool> get open => _open;

  /// 收起地圖、回到原本的正文；本來就沒開時傳回 false。
  bool close() => _state?._handleBack() ?? false;

  void dispose() => _open.dispose();
}

/// 讀過的地圖（效能原型）：在 [child]（整個閱讀頁）上雙指捏合，正文連續縮小
/// 成整本書；再放大或點一下就跳到那裡。
///
/// 沒捏合時只多一個不搶手勢的辨識器與一層圖層，開書時不讀也不算任何東西。
/// 第一次捏合才排整本書的位置：各章長度用開書時就讀好的比例，看過與聽過的
/// 地方目前是產生的假紀錄。縮放途中只換鏡頭，附近的段落輪廓在每一幀剩下的
/// 時間裡補；選定落點才走一般的跳章，把正文排出來。
class ReaderBookMap extends StatefulWidget {
  const ReaderBookMap({
    super.key,
    required this.controller,
    required this.host,
    required this.canOpen,
    required this.showNotice,
    required this.child,
  });

  /// 原型選候選與重刷狀態用的偏好設定，正式功能不會有。
  static const String lookPreference = 'prototype_book_map_look';
  static const String rereadPreference = 'prototype_book_map_reread';

  final ReaderBookMapController controller;
  final ReaderControllerHost host;

  /// 閱讀頁上有沒有別的東西（目錄面板）佔著畫面。
  final bool Function() canOpen;
  final ValueChanged<String> showNotice;
  final Widget child;

  @override
  State<ReaderBookMap> createState() => _ReaderBookMapState();
}

class _ReaderBookMapState extends State<ReaderBookMap>
    with TickerProviderStateMixin {
  /// 手指靠近一點，畫面多縮一點：一次捏合就能從正文走到整本書。
  static const double _openingGain = 2.2;
  static const double _zoomGain = 1.7;

  /// 捏合走不到這麼遠就放手，彈回正文。
  static const double _openThreshold = .3;

  /// 放大到這麼近放手，就落在那裡。
  static const double _landingZoom = .3;

  static const Duration _flight = Duration(milliseconds: 520);
  static const Duration _uncover = Duration(milliseconds: 180);

  final GlobalKey _pageKey = GlobalKey(debugLabel: 'book-map-page');
  final BudgetGovernor _governor = BudgetGovernor();
  final _Repaint _repaint = _Repaint();

  late final AnimationController _flying = AnimationController(vsync: this)
    ..addListener(_onFlyingTick);
  late final AnimationController _cover = AnimationController(
    vsync: this,
    duration: _uncover,
    value: 1,
  );

  BookMapScene? _scene;
  BookMapTrace? _trace;

  /// 縮小前那一頁的樣子，放在它在地圖上的位置；離得遠時就放掉。
  ui.Image? _page;
  bool _pageRequested = false;

  Size _screen = Size.zero;
  late BookMapCamera _pagePose;
  late BookMapCamera _wholeBook;
  late BookMapCamera _camera;

  /// 目前的正文在地圖上的位置。
  BookMapSpot _here = (chapter: 0, fraction: 0);

  /// 第一次跳走之前在讀的地方；沒跳走時是 null。只留在這次開書。
  ({BookMapSpot spot, ReaderLocation location})? _home;

  /// 畫面上看得到地圖了（第一幀要先留住那一頁的樣子）。
  bool _visible = false;
  bool _pinching = false;

  /// 已經選定落點，接下來的手勢不理。
  bool _landing = false;
  BookMapCamera? _flightFrom;
  BookMapCamera? _flightTo;
  VoidCallback? _onArrive;

  ScrollPosition? _scrolling;
  bool _preparing = false;
  ({BookMapCamera camera, Offset world})? _gesture;
  Offset _lastFocal = Offset.zero;
  bool _zooming = false;

  ReaderRuntime? get _runtime => widget.host.runtime;

  @override
  void initState() {
    super.initState();
    widget.controller._state = this;
  }

  @override
  void didUpdateWidget(ReaderBookMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (oldWidget.controller._state == this) {
        oldWidget.controller._state = null;
      }
      widget.controller._state = this;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final screen = MediaQuery.sizeOf(context);
    if (_scene case final scene?) {
      if (screen != _screen) {
        // 轉了方向：正文會重排，地圖的位置也全變了。
        _dismiss();
      } else {
        scene.ink = BookMapInk.of(StylePalette.of(context), _look);
        _releasePage();
        _wantNearby();
      }
    }
    _screen = screen;
  }

  @override
  void dispose() {
    if (widget.controller._state == this) widget.controller._state = null;
    if (_scene case final scene?) {
      WidgetsBinding.instance.removeTimingsCallback(
        _governor.recordFrameTimings,
      );
      scene.dispose();
    }
    _page?.dispose();
    _flying.dispose();
    _cover.dispose();
    _repaint.dispose();
    super.dispose();
  }

  SharedPreferences? get _preferences => getIt.isRegistered<SharedPreferences>()
      ? getIt<SharedPreferences>()
      : null;

  BookMapLook get _look =>
      BookMapLook.values.asNameMap()[_preferences?.getString(
        ReaderBookMap.lookPreference,
      )] ??
      BookMapLook.scroll;

  // -- 打開 --

  bool _canStart() {
    final runtime = _runtime;
    return _scene == null &&
        runtime != null &&
        runtime.chapterCount > 0 &&
        runtime.state.hasStableWorld &&
        runtime.stateMachine.currentOperation == null &&
        !widget.host.menu.controlsVisible.value &&
        !(widget.host.viewportController.isTextCovered?.call() ?? false) &&
        widget.canOpen();
  }

  void _handlePinchStart(Offset focal) {
    final runtime = _runtime;
    if (runtime == null || _scene != null) return;
    // 第一指可能已經在捲正文：停在這裡，剩下的移動不再捲。
    if (_scrolling case final position?) position.jumpTo(position.pixels);
    widget.host.viewportController.dismissSelection?.call();
    widget.host.holdAutoPageWhileAway();
    final location =
        runtime.captureVisibleLocation() ?? runtime.state.visibleLocation;
    _build(runtime, location);
    _pinching = true;
    _landing = false;
    widget.controller._open.value = true;
    WidgetsBinding.instance.addTimingsCallback(_governor.recordFrameTimings);
    _capturePage();
  }

  void _handlePinchUpdate(double scale) {
    if (!_pinching || _scene == null) return;
    final t = (math.log(scale) * _openingGain / math.log(_wholeBook.zoom))
        .clamp(0.0, 1.0);
    _move(BookMapCamera.lerp(_pagePose, _wholeBook, t));
  }

  void _handlePinchEnd() {
    if (!_pinching || _scene == null) return;
    _pinching = false;
    final progress = math.log(_camera.zoom) / math.log(_wholeBook.zoom);
    if (progress < _openThreshold) {
      _returnToPage();
    } else {
      _flyTo(_wholeBook);
    }
  }

  void _build(ReaderRuntime runtime, ReaderLocation location) {
    final spec = runtime.state.layoutSpec;
    final style = spec.style;
    final cell = spec.cellWidth ?? style.fontSize;
    final BookMapMetrics metrics = (
      lineChars: math.max(4, (spec.textLayoutFrame.width / cell).floor()),
      lineExtent: style.fontSize * style.effectiveLineHeight,
      paragraphGap:
          style.fontSize * style.effectiveLineHeight * style.paragraphSpacing,
      indent: style.textIndent,
    );
    final count = runtime.chapterCount;
    final chapter = location.chapterIndex.clamp(0, count - 1);
    final outlines = BookMapOutlines(
      metrics: metrics,
      readStored: _readStored,
      onTextArrived: _prepareSoon,
    );
    double? currentHeight;
    for (final near in [chapter, chapter + 1, chapter - 1]) {
      final content = runtime.repository.cachedContent(near);
      if (content == null) continue;
      final outline = outlines.add(near, content.paragraphs);
      if (near == chapter) currentHeight = outline.height;
    }

    final padding = MediaQuery.paddingOf(context);
    final area = Rect.fromLTRB(
      20,
      padding.top + 24,
      _screen.width - 20,
      _screen.height - padding.bottom - 40,
    );
    final layout = BookMapLayout.arrange(
      look: _look,
      heights: _heights(runtime, chapter, currentHeight, metrics.lineExtent),
      chapterWidth: _screen.width,
      area: area.size,
      breaks: _volumeStarts(runtime),
    );
    final ink = BookMapInk.of(StylePalette.of(context), _look);
    final scene = _scene = BookMapScene(
      layout: layout,
      outlines: outlines,
      look: _look,
      ink: ink,
      trace: _trace ??= BookMapTrace.sample(
        chapterCount: count,
        now: chapter + _shareOf(runtime, location),
        reread: _preferences?.getBool(ReaderBookMap.rereadPreference) ?? false,
      ),
      titleOf: (index) => ChineseDisplay.convert(runtime.titleFor(index)),
      textDirection: Directionality.of(context),
      inset: spec.textPaddingLeft,
      lineExtent: metrics.lineExtent,
    );
    _here = (chapter: chapter, fraction: _shareOf(runtime, location));
    final zoom = math.min(
      .5,
      math.min(
        area.width / layout.size.width,
        area.height / layout.size.height,
      ),
    );
    _wholeBook = BookMapCamera(
      layout.size.center(Offset.zero) -
          (area.center - _screen.center(Offset.zero)) / zoom,
      zoom,
    );
    _pagePose = _poseOf(_here);
    _camera = _pagePose;
    unawaited(_markStored(runtime, scene));
  }

  /// 各章照正文大小大約多高：目前這一章照它的字數，其他章照開書時讀好的
  /// 比例推。
  List<double> _heights(
    ReaderRuntime runtime,
    int chapter,
    double? currentHeight,
    double lineExtent,
  ) {
    final count = runtime.chapterCount;
    final shares = runtime.chapterShares.value;
    final known = shares.chapterCount == count;
    final share = known ? shares.shareOf(chapter) : 0.0;
    final average = 1 / count;
    final perBook = currentHeight != null && share > average * .02
        ? currentHeight / share
        : lineExtent * 90 / average;
    return [
      for (var i = 0; i < count; i++)
        math.max(
          lineExtent * 4,
          (known ? shares.shareOf(i) : average) * perBook,
        ),
    ];
  }

  /// 每一卷的第一章；沒有分卷的書每一百章一段。分得太細時不分。
  List<int> _volumeStarts(ReaderRuntime runtime) {
    final chapters = runtime.chapters;
    final volumes = [
      for (final (i, chapter) in chapters.indexed)
        if (chapter.isVolume) i,
    ];
    if (volumes.length > 1 && volumes.length <= 40) return volumes;
    if (chapters.length <= 150) return const [];
    final step = math.max(100, (chapters.length / 1200).ceil() * 100);
    return [for (var i = step; i < chapters.length; i += step) i];
  }

  /// [location] 在那一章的什麼地方（0 到 1）。
  double _shareOf(ReaderRuntime runtime, ReaderLocation location) {
    final length =
        runtime.repository
            .cachedContent(location.chapterIndex)
            ?.displayText
            .length ??
        location.contentLength ??
        0;
    return length <= 0 ? 0 : (location.charOffset / length).clamp(0.0, 1.0);
  }

  /// 正文一樣大、[spot] 落在閱讀位置那一行時的鏡頭。
  BookMapCamera _poseOf(BookMapSpot spot) {
    final spec = _runtime!.state.layoutSpec;
    final line =
        (_screen.height - spec.viewportSize.height) / 2 +
        spec.anchorOffsetInViewport;
    return BookMapCamera(
      _scene!.layout.pointOf(spot.chapter, spot.fraction) +
          Offset(0, _screen.height / 2 - line),
      1,
    );
  }

  /// 哪些章的正文在手機裡。只查網址，不讀正文。
  Future<void> _markStored(ReaderRuntime runtime, BookMapScene scene) async {
    final book = widget.host.book;
    final dao = widget.host.dependencies.readerChapterContentDao;
    var urls = const <String>{};
    final everything = book.isLocal || dao == null;
    if (!everything) {
      try {
        urls = await dao.getStoredChapterUrls(
          origin: book.origin,
          bookUrl: book.bookUrl,
        );
      } catch (_) {
        // 查不到就都當成有，只是分不出還沒下載的。
      }
    }
    if (_scene != scene) return;
    scene.stored = [
      for (final chapter in runtime.chapters)
        everything || chapter.isVolume || urls.contains(chapter.url),
    ];
    _wantNearby();
  }

  /// 手機裡這一章的正文；不連網，也不補抓插圖。
  Future<String?> _readStored(int index) async {
    final dependencies = widget.host.dependencies;
    final dao = dependencies.readerChapterContentDao;
    final chapter = _runtime?.chapterAt(index);
    if (dao == null || chapter == null) return null;
    final entry = await ReaderChapterContentStore(
      chapterDao: dependencies.chapterDao,
      contentDao: dao,
    ).getContentEntry(book: widget.host.book, chapter: chapter);
    return entry != null && entry.isReady ? entry.content : null;
  }

  /// 留住目前這一頁的樣子。等這一幀畫完才拍得到；拍好才讓地圖蓋上去。
  void _capturePage() {
    if (_pageRequested) return;
    _pageRequested = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _pageRequested = false;
        if (!mounted || _scene == null) return;
        final page = _pageKey.currentContext?.findRenderObject();
        if (page is RenderRepaintBoundary) {
          _page?.dispose();
          _page = page.toImageSync(
            pixelRatio: MediaQuery.devicePixelRatioOf(context),
          );
        }
        if (_visible) {
          _repaint.now();
        } else {
          setState(() => _visible = true);
        }
      })
      ..ensureVisualUpdate();
  }

  void _releasePage() {
    _page?.dispose();
    _page = null;
  }

  // -- 鏡頭 --

  void _move(BookMapCamera camera) {
    final scene = _scene;
    if (scene == null) return;
    _camera = camera;
    if (camera.zoom < .3 && _page != null) _releasePage();
    _repaint.now();
    _wantNearby();
  }

  /// 看得到的章要補的輪廓與章名，在接下來幾幀剩下的時間裡做。
  void _wantNearby() {
    final scene = _scene;
    if (scene == null) return;
    scene.outlines.want(scene.chaptersToOutline(_camera, _screen));
    scene.wantTitles(_camera, _screen);
    _prepareSoon();
  }

  void _flyTo(BookMapCamera target, {VoidCallback? onArrive}) {
    _flightFrom = _camera;
    _flightTo = target;
    _onArrive = onArrive;
    _flying.duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _flight;
    unawaited(_flying.forward(from: 0));
  }

  void _onFlyingTick() {
    final from = _flightFrom;
    final to = _flightTo;
    if (from == null || to == null || _scene == null) return;
    _move(
      BookMapCamera.lerp(
        from,
        to,
        AppCurves.easeInOutCubic.transform(_flying.value),
      ),
    );
    if (!_flying.isCompleted) return;
    final arrived = _onArrive;
    _flightFrom = null;
    _flightTo = null;
    _onArrive = null;
    arrived?.call();
  }

  void _stopFlight() {
    _flying.stop();
    _flightFrom = null;
    _flightTo = null;
    _onArrive = null;
  }

  void _handleScaleStart(ScaleStartDetails details) {
    if (_landing || _pinching) return;
    _stopFlight();
    _zooming = details.pointerCount > 1;
    _lastFocal = details.localFocalPoint;
    _gesture = (
      camera: _camera,
      world: _camera.toWorld(details.localFocalPoint, _screen),
    );
  }

  void _handleScaleUpdate(ScaleUpdateDetails details) {
    final gesture = _gesture;
    if (gesture == null) return;
    _lastFocal = details.localFocalPoint;
    final zoom = (gesture.camera.zoom * math.pow(details.scale, _zoomGain))
        .clamp(_wholeBook.zoom * .85, 1.0)
        .toDouble();
    _move(
      _keepInBook(
        BookMapCamera(
          gesture.world -
              (details.localFocalPoint - _screen.center(Offset.zero)) / zoom,
          zoom,
        ),
      ),
    );
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    if (_gesture == null) return;
    _gesture = null;
    if (_camera.zoom < _wholeBook.zoom * 1.05) {
      _flyTo(_wholeBook);
    } else if (_zooming && _camera.zoom >= _landingZoom) {
      _land(_scene!.layout.nearest(_camera.toWorld(_lastFocal, _screen)));
    }
  }

  /// 書比畫面大時拖不出邊界，比畫面小時停在整本攤開的位置。
  BookMapCamera _keepInBook(BookMapCamera camera) {
    final book = _scene!.layout.size;
    double keep(double at, double whole, double length, double screen) {
      final reach = length / 2 - screen / 2 / camera.zoom + 32 / camera.zoom;
      if (reach <= 0) return whole;
      return at.clamp(length / 2 - reach, length / 2 + reach);
    }

    return BookMapCamera(
      Offset(
        keep(camera.center.dx, _wholeBook.center.dx, book.width, _screen.width),
        keep(
          camera.center.dy,
          _wholeBook.center.dy,
          book.height,
          _screen.height,
        ),
      ),
      camera.zoom,
    );
  }

  // -- 落點 --

  void _handleTapUp(TapUpDetails details) {
    final scene = _scene;
    if (scene == null || _landing || _pinching) return;
    final point = details.localPosition;
    if (_home case final home?
        when scene.hitsHome(point, _screen, _camera, home.spot)) {
      _land(home.spot, home: home.location);
      return;
    }
    final here = _camera.toScreen(
      scene.layout.pointOf(_here.chapter, _here.fraction),
      _screen,
    );
    if ((point - here).distance < 20) {
      _returnToPage();
      return;
    }
    _land(scene.layout.nearest(_camera.toWorld(point, _screen)));
  }

  /// 落在 [spot]：鏡頭飛過去的同時蓋上閱讀器自己的紙，到了才開始載入與
  /// 排版，之後和從目錄跳章一樣。[home] 是回原處時的精確位置。
  void _land(BookMapSpot spot, {ReaderLocation? home}) {
    final runtime = _runtime;
    final scene = _scene;
    if (runtime == null ||
        scene == null ||
        runtime.chapterCount != scene.layout.length) {
      _dismiss();
      return;
    }
    if (home == null &&
        spot.chapter == _here.chapter &&
        (scene.layout.rectOf(spot.chapter).height *
                    (spot.fraction - _here.fraction))
                .abs() <
            _screen.height / 3) {
      _returnToPage();
      return;
    }
    if (runtime.chapterAt(spot.chapter)?.isLocked ?? false) {
      widget.showNotice(lockedChapterNotice);
      _flyTo(_wholeBook);
      return;
    }
    _landing = true;
    final from =
        runtime.captureVisibleLocation() ?? runtime.state.visibleLocation;
    final leaving = _here;
    final arrived = Completer<void>();
    unawaited(() async {
      final landed = await runtime.jumpToLocation(
        home ?? _locationOf(runtime, scene, spot),
        settled: arrived.future,
      );
      if (!mounted || !landed) return;
      _home = home != null ? null : _home ?? (spot: leaving, location: from);
      await widget.host.tts?.followManualJump();
    }());
    _flyTo(
      _poseOf(spot),
      onArrive: () {
        arrived.complete();
        unawaited(_uncoverReader());
      },
    );
  }

  /// 落點換成正文裡的字：有輪廓的章照實際字數，沒有的照估算的長度。
  ReaderLocation _locationOf(
    ReaderRuntime runtime,
    BookMapScene scene,
    BookMapSpot spot,
  ) {
    final length =
        scene.outlines[spot.chapter]?.textLength ??
        _estimatedLength(runtime, scene, spot.chapter);
    return ReaderLocation(
      chapterIndex: spot.chapter,
      charOffset: spot.fraction < .02 ? 0 : (length * spot.fraction).round(),
      visualOffsetPx: runtime.state.layoutSpec.anchorOffsetInViewport,
    );
  }

  int _estimatedLength(ReaderRuntime runtime, BookMapScene scene, int chapter) {
    final here = scene.outlines[_here.chapter];
    if (here == null) return 0;
    final shares = runtime.chapterShares.value;
    final share = shares.shareOf(_here.chapter);
    return share <= 0
        ? here.textLength
        : (here.textLength * shares.shareOf(chapter) / share).round();
  }

  Future<void> _uncoverReader() async {
    if (MediaQuery.disableAnimationsOf(context)) {
      // 紙在下一幀才蓋上，先讓它畫好。
      await SchedulerBinding.instance.endOfFrame;
    } else {
      await _cover.reverse(from: 1);
    }
    if (mounted) _dismiss();
  }

  /// 沒有要跳：回到縮小前的那一頁，最後一格和正文一模一樣才拿掉地圖。
  void _returnToPage() {
    _landing = true;
    if (_page == null) _capturePage();
    _flyTo(_pagePose, onArrive: _dismiss);
  }

  bool _handleBack() {
    if (_scene == null) return false;
    if (!_landing) {
      _pinching = false;
      _stopFlight();
      _returnToPage();
    }
    return true;
  }

  void _dismiss() {
    final scene = _scene;
    if (scene == null) return;
    _stopFlight();
    WidgetsBinding.instance.removeTimingsCallback(_governor.recordFrameTimings);
    _scene = null;
    _pinching = false;
    _landing = false;
    _gesture = null;
    _releasePage();
    scene.dispose();
    widget.host.releaseAutoPage();
    // 可能正在建畫面（轉方向）：拿掉地圖與通知都等這一幀結束。
    void finish() {
      if (!mounted) return;
      setState(() => _visible = false);
      _cover.value = 1;
      widget.controller._open.value = false;
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => finish());
    } else {
      finish();
    }
  }

  // -- 一幀一幀補形狀 --

  void _prepareSoon() {
    if (_preparing || !(_scene?.hasWork ?? false)) return;
    _preparing = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        _preparing = false;
        _prepare();
      })
      ..ensureVisualUpdate();
  }

  void _prepare() {
    final scene = _scene;
    if (!mounted || scene == null) return;
    final moving = _pinching || _gesture != null || _flying.isAnimating;
    final budget = _governor.frameBudgetMicros(
      moving ? PumpState.ballistic : PumpState.idle,
    );
    final watch = Stopwatch()..start();
    while (scene.prepare() && watch.elapsedMicroseconds < budget) {}
    _governor.recordPumpWork(
      SchedulerBinding.instance.platformDispatcher.frameData.frameNumber,
      watch.elapsedMicroseconds,
    );
    _repaint.now();
    _prepareSoon();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RawGestureDetector(
          gestures: {
            BookMapPinchRecognizer:
                GestureRecognizerFactoryWithHandlers<BookMapPinchRecognizer>(
                  () => BookMapPinchRecognizer(debugOwner: this),
                  (recognizer) => recognizer
                    ..gestureSettings = MediaQuery.maybeGestureSettingsOf(
                      context,
                    )
                    ..canStart = _canStart
                    ..onStart = _handlePinchStart
                    ..onUpdate = _handlePinchUpdate
                    ..onEnd = _handlePinchEnd,
                ),
          },
          excludeFromSemantics: true,
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification is ScrollStartNotification) {
                _scrolling = notification.context
                    ?.findAncestorStateOfType<ScrollableState>()
                    ?.position;
              } else if (notification is ScrollEndNotification) {
                _scrolling = null;
              }
              return false;
            },
            child: RepaintBoundary(key: _pageKey, child: widget.child),
          ),
        ),
        if (_visible)
          BlockSemantics(
            child: Semantics(
              label: context.ui('讀過的地圖'),
              child: FadeTransition(
                opacity: _cover,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onScaleStart: _handleScaleStart,
                  onScaleUpdate: _handleScaleUpdate,
                  onScaleEnd: _handleScaleEnd,
                  onTapUp: _handleTapUp,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _BookMapPainter(this, _repaint),
                      isComplex: true,
                      willChange: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _paint(Canvas canvas, Size size) {
    final scene = _scene;
    if (scene == null) return;
    scene.paint(canvas, _screen, _camera);
    final near = ((_camera.zoom - .35) / .4).clamp(0.0, 1.0);
    if (_page case final page? when near > 0) {
      final topLeft = _camera.toScreen(
        _pagePose.viewOf(_screen).topLeft,
        _screen,
      );
      canvas.drawImageRect(
        page,
        Offset.zero & Size(page.width.toDouble(), page.height.toDouble()),
        topLeft & (_screen * _camera.zoom),
        Paint()
          ..filterQuality = FilterQuality.medium
          ..color = Color.fromRGBO(0, 0, 0, near),
      );
    }
    scene.paintPlaces(
      canvas,
      _screen,
      _camera,
      here: _here,
      home: _home?.spot,
      opacity: ((.45 - _camera.zoom) / .2).clamp(0.0, 1.0),
    );
  }
}

class _BookMapPainter extends CustomPainter {
  _BookMapPainter(this._map, Listenable repaint) : super(repaint: repaint);

  final _ReaderBookMapState _map;

  @override
  void paint(Canvas canvas, Size size) => _map._paint(canvas, size);

  @override
  bool shouldRepaint(_BookMapPainter oldDelegate) => true;
}

/// 鏡頭或形狀變了，只重畫地圖、不重建元件。
class _Repaint extends ChangeNotifier {
  void now() => notifyListeners();
}
