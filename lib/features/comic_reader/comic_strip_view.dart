import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        ItemExtentBuilder,
        RenderSliverVariedExtentList,
        ScrollCacheExtent,
        SliverConstraints;
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/features/reader/features/auto_page/reader_auto_page_controller.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import 'comic_chapter_transition.dart';
import 'comic_page_view.dart';
import 'comic_page_images.dart';
import 'comic_strip_model.dart';

/// 畫面頂端讀到哪：第幾話第幾張，在那張的幾成。
@immutable
class ComicLocation {
  const ComicLocation(this.chapterIndex, this.pageIndex, {this.fraction = 0});

  final int chapterIndex;
  final int pageIndex;

  /// 畫面頂端在這張圖的位置，0 是頂、1 是底。
  final double fraction;

  @override
  bool operator ==(Object other) =>
      other is ComicLocation &&
      other.chapterIndex == chapterIndex &&
      other.pageIndex == pageIndex &&
      other.fraction == fraction;

  @override
  int get hashCode => Object.hash(chapterIndex, pageIndex, fraction);

  @override
  String toString() => 'ComicLocation($chapterIndex, $pageIndex, $fraction)';
}

/// 外面對條漫下的指令：往上下捲四分之三屏、自動捲動。
class ComicStripController {
  _ComicStripViewState? _state;

  /// 往下（[forward]）或往上捲一屏的四分之三（同 Mihon）；自動捲動中先停下。
  void scrollByScreen({required bool forward}) =>
      _state?._scrollByScreen(forward: forward);

  /// 每秒往下捲幾個螢幕高；0 是停。捲到底或使用者碰了畫面時自己停下，
  /// 呼叫 [onAutoScrollStopped]。
  void setAutoScroll(double screensPerSecond) =>
      _state?._setAutoScroll(screensPerSecond);

  VoidCallback? onAutoScrollStopped;

  /// 下一幀畫完後再看一次畫面上的圖是不是都讀完了，讀完就呼叫
  /// [ComicStripView.onScreenReady]（開書、跳章等著掀紙時用）。
  void checkScreenReady() => _state?._scheduleReadyCheck();
}

/// 漫畫閱讀器的條漫：一話的圖由上往下
/// 接成一長條，撐滿寬度、圖與圖之間不留縫，換章分隔夾在兩話之間；只直向
/// 捲動，雙指 0.5–3 倍縮放，點兩下在原本大小時以點的位置放大到 2 倍、其他
/// 大小時回到原本大小（200ms）。手感照 Mihon 的 `WebtoonRecyclerView`。
///
/// 縮放的做法：捲動清單的可視高度是螢幕高 ÷ 倍率，整塊放大到螢幕高，左右
/// 用平移看放大後超出的部分；垂直不用平移，捲動本身就是。
///
/// 捲動的手勢自己處理（清單本身不收拖動），單指拖動交給捲動位置的
/// `drag`，放開照原本的物理慣性滑；雙指只縮放與平移。
class ComicStripView extends StatefulWidget {
  const ComicStripView({
    super.key,
    required this.model,
    required this.foreground,
    required this.accent,
    required this.onLocation,
    required this.onTap,
    this.onDragStart,
    required this.titleOf,
    required this.gapBetween,
    this.controller,
    this.initialFraction = 0,
    this.webUrlOpener,
    this.remedyFor,
    this.pageTint,
    this.covered = false,
    this.onScreenReady,
  });

  final ComicStripModel model;
  final Color foreground;
  final Color accent;

  /// 畫面頂端讀到的地方變了。
  final ValueChanged<ComicLocation> onLocation;

  /// 點了一下（已扣掉點兩下），參數是點在三乘三九格的哪一格（左上 0、
  /// 右下 8，照文字閱讀器的切法）。那一格做什麼由呼叫端照點擊區域決定。
  final ValueChanged<int> onTap;

  /// 只在手指開始拖動條漫時收閱讀選單，進度條定位、慣性與載圖不觸發。
  final VoidCallback? onDragStart;

  /// 第幾話的章名。
  final String Function(int chapterIndex) titleOf;

  /// 從第 from 話接到第 to 話中間缺幾話。
  final int Function(int from, int to) gapBetween;
  final ComicStripController? controller;

  /// 開書時錨點那張圖捲到幾成。
  final double initialFraction;

  /// 載入失敗的「用網頁開啟」。
  final void Function(String url)? webUrlOpener;

  /// 載入失敗時能解決它的那一步（登入、前往驗證）；沒有時是 null。
  final SourceFailureRemedy? Function(Object error)? remedyFor;

  /// 每張圖乘上的紙色（[ComicPageView.tint]）；null 照原色。
  final Color? pageTint;

  /// 閱讀器的紙整張蓋在條漫上（開書、跳章等圖）：到的圖不淡入、直接畫，
  /// 骨架不呼吸，紙底下看不到的東西不每幀重畫。
  final bool covered;

  /// 畫面上的圖都讀完了（解碼好或載不到），或錨點那一話整話載不下來：
  /// 閱讀器照它掀紙。內容變了、圖到了、高度變了之後的那一幀畫完時檢查，
  /// 讀完時可能呼叫不只一次。
  final VoidCallback? onScreenReady;

  static const double minScale = 0.5;
  static const double maxScale = 3;
  static const double doubleTapScale = 2;
  static const Duration zoomDuration = Duration(milliseconds: 200);

  /// 失敗的那一張佔螢幕高的比例。
  static const double failedPageHeight = 0.8;

  /// 畫面上下各這麼遠（點）以內的圖先讀好、解碼好，範圍外的放掉；同文字
  /// 閱讀器的 `AdmissionController.guaranteedWindow`。
  static const double preloadExtent = 3000;

  @override
  State<ComicStripView> createState() => _ComicStripViewState();
}

class _ComicStripViewState extends State<ComicStripView>
    with TickerProviderStateMixin {
  final GlobalKey _centerKey = GlobalKey(debugLabel: 'comic-anchor');
  _ComicScrollController? _scrollController;
  int _generation = -1;
  double? _pendingFraction;

  Size _screen = Size.zero;
  double _scale = 1;
  double _tx = 0;

  // 每一塊的高度，往下與往上各一份累計（[_after] 第 i 塊從 _afterTops[i]
  // 開始；[_before] 第 i 塊往上佔 _beforeEnds[i] 到 _beforeEnds[i + 1]）。
  List<double> _afterTops = const [0];
  List<double> _beforeEnds = const [0];

  /// [_afterTops]、[_beforeEnds] 是照哪一份內容量的：條漫內容在同一幀裡
  /// 變了好幾次時，重建前高度表還是舊的。
  List<ComicStripItem>? _measuredAfter;
  List<ComicStripItem>? _measuredBefore;

  /// 高度表和現在的內容對得上；對不上時重建已經排好，重建完會再捲一次
  /// [_onScroll]。
  bool get _measured =>
      identical(_measuredAfter, _model.after) &&
      identical(_measuredBefore, _model.before);
  final Map<ComicTransitionItem, (Object, double)> _transitionExtents = {};
  final Map<ComicPageItem, bool> _failedPages = {};

  Drag? _drag;
  int _pointers = 0;
  double _baseScale = 1;
  Offset _focalContent = Offset.zero;
  bool _tapStoppedScroll = false;
  Offset? _doubleTapAt;
  AnimationController? _zoomAnimation;
  AnimationController? _panAnimation;
  Ticker? _autoScroll;
  double _autoScrollSpeed = 0;
  Duration _autoScrollLast = Duration.zero;
  ComicLocation? _lastLocation;

  /// 解碼好的圖；換一個條漫內容（[ComicStripModel]）就換一份。
  late ComicPageImages _images = _createImages();

  /// 上次交給 [_images] 的範圍內的圖，圖解碼好回報比例時找回是哪一塊。
  Map<ComicImageKey, ComicPageItem> _windowItems = const {};
  Object? _windowSignature;

  /// 退到背景就停自動捲動（同文字閱讀器）：回來時不從背景的那段時間接著捲。
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onHide: _stopAutoScroll);
    widget.controller?._state = this;
    widget.model.addListener(_onModel);
    _resetScroll(widget.initialFraction);
  }

  ComicPageImages _createImages() => ComicPageImages(
    source: widget.model.source,
    onSize: _onImageSize,
    onSettled: (_) => _scheduleReadyCheck(),
    offline: widget.model.offline,
  );

  bool _readyCheckScheduled = false;

  /// 這一幀畫完後檢查畫面上的圖讀完了沒（[ComicStripView.onScreenReady]）。
  void _scheduleReadyCheck() {
    if (widget.onScreenReady == null || _readyCheckScheduled) return;
    _readyCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _readyCheckScheduled = false;
      if (mounted && _screenReady()) widget.onScreenReady?.call();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// 畫面上的每張圖都讀完了；錨點那一話還沒放上條漫時，只有整話載不下來
  /// 才算（畫面上是原因與「重試」）。
  bool _screenReady() {
    final after = _model.after;
    if (after.isEmpty) return false;
    if (after.first case final ComicChapterPlaceholderItem placeholder) {
      return _model.stateOf(placeholder.chapterIndex) is ComicChapterFailed;
    }
    if (_pendingFraction != null ||
        !_measured ||
        _screen.isEmpty ||
        !_scroll.hasClients) {
      return false;
    }
    final pixels = _scroll.position.pixels;
    final (first, _) = _itemAt(pixels);
    // 剛好從畫面下緣開始的那一塊不在畫面上。
    final (last, _) = _itemAt(pixels + _viewportHeight - 0.5);
    for (var g = first; g <= last; g++) {
      if (_itemOf(g) case final ComicPageItem item) {
        if (_failedPages[item] == true) continue;
        if (!_images.isSettled(_imageKeyOf(item))) return false;
      }
    }
    return true;
  }

  @override
  void didUpdateWidget(ComicStripView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._state = null;
      widget.controller?._state = this;
    }
    if (!identical(oldWidget.model, widget.model)) {
      oldWidget.model.removeListener(_onModel);
      widget.model.addListener(_onModel);
      _images.dispose();
      _images = _createImages();
      _windowItems = const {};
      _windowSignature = null;
      _lastLocation = null;
      _resetScroll(widget.initialFraction);
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    // 換一份內容時新的條漫先建好、舊的才拆：控制器已經交給新的就不放掉。
    if (identical(widget.controller?._state, this)) {
      widget.controller?._state = null;
    }
    widget.model.removeListener(_onModel);
    _zoomAnimation?.dispose();
    _panAnimation?.dispose();
    _autoScroll?.dispose();
    _scroll.dispose();
    _images.dispose();
    super.dispose();
  }

  ComicStripModel get _model => widget.model;

  _ComicScrollController get _scroll => _scrollController!;

  /// 跳章後換一個捲動位置（條漫整個換了內容），舊的等這一幀畫完再丟。
  void _resetScroll(double fraction) {
    _generation = _model.generation;
    _restoring = null;
    _pendingFraction = fraction > 0 ? fraction : null;
    final old = _scrollController;
    _scrollController = _ComicScrollController()..addListener(_onScroll);
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  void _onModel() {
    if (!mounted) return;
    if (_model.generation != _generation) {
      _stopAutoScroll();
      _resetScroll(0);
    }
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _applyPendingFraction();
      _onScroll();
    });
    _scheduleReadyCheck();
  }

  // ─── 高度 ───────────────────────────────────────────────────────────

  double get _width => _screen.width;

  /// 捲動清單的可視高度：螢幕高 ÷ 倍率。
  double get _viewportHeight => _screen.height / _scale;

  double _extentOf(ComicStripItem item) {
    switch (item) {
      case ComicPageItem():
        if (_failedPages[item] == true) {
          return _screen.height * ComicStripView.failedPageHeight;
        }
        return _width * _model.aspectRatioOf(item);
      case ComicChapterPlaceholderItem():
        return _model.stateOf(item.chapterIndex) is ComicChapterFailed
            ? _screen.height
            : _width * ComicStripModel.defaultAspectRatio;
      case ComicTransitionItem():
        final content = _transitionContent(item);
        final signature = Object.hash(
          content.fromTitle,
          content.toTitle,
          content.gap,
          content.status.runtimeType,
          content.status is ComicTransitionFailed
              ? (content.status as ComicTransitionFailed).message
              : null,
          _width,
          MediaQuery.textScalerOf(context),
        );
        final cached = _transitionExtents[item];
        if (cached != null && cached.$1 == signature) return cached.$2;
        final extent = ComicChapterTransition.extentOf(
          content,
          width: _width,
          textScaler: MediaQuery.textScalerOf(context),
          base: DefaultTextStyle.of(context).style,
        );
        _transitionExtents[item] = (signature, extent);
        return extent;
    }
  }

  ComicTransitionContent _transitionContent(ComicTransitionItem item) {
    final pending = _model.pendingChapterOf(item);
    final ComicTransitionStatus status = switch (pending == null
        ? const ComicChapterReady([])
        : _model.stateOf(pending)) {
      ComicChapterFailed(:final error) => _chapterFailed(pending!, error),
      ComicChapterReady() => const ComicTransitionIdle(),
      // 還沒開始載或正在載。
      _ => const ComicTransitionLoading(),
    };
    final from = item.from;
    final to = item.to;
    return ComicTransitionContent(
      fromTitle: from == null ? null : _titleOf(from),
      toTitle: to == null ? null : _titleOf(to),
      gap: from != null && to != null ? _gapOf(from, to) : 0,
      status: status,
    );
  }

  /// 第 [chapterIndex] 話載不下來的原因，畫面與高度都照它。
  ComicTransitionFailed _chapterFailed(int chapterIndex, Object error) =>
      ComicTransitionFailed(
        _model.offline?.isOffline(chapterIndex) ?? false
            ? offlineNotice
            : ComicLoadError.describe(error),
      );

  /// 等著的那一話是因為手機沒有網路載不下來時，連上後替讀者重試。
  Widget _offlineRetry(Key key, int? chapterIndex, Widget child) =>
      OfflineRetry(
        key: key,
        failures: _model.offline,
        place: chapterIndex,
        onRetry: () => _model.retry(chapterIndex!),
        builder: (_, _) => child,
      );

  String _titleOf(int index) => widget.titleOf(index);

  int _gapOf(int from, int to) => widget.gapBetween(from, to);

  void _measure() {
    var top = 0.0;
    final tops = <double>[0];
    for (final item in _model.after) {
      top += _extentOf(item);
      tops.add(top);
    }
    var end = 0.0;
    final ends = <double>[0];
    for (final item in _model.before) {
      end += _extentOf(item);
      ends.add(end);
    }
    _afterTops = tops;
    _beforeEnds = ends;
    _measuredAfter = _model.after;
    _measuredBefore = _model.before;
  }

  // ─── 位置 ───────────────────────────────────────────────────────────

  void _applyPendingFraction() {
    final fraction = _pendingFraction;
    if (fraction == null || !_scroll.hasClients) return;
    final after = _model.after;
    if (after.isEmpty) return;
    final first = after.first;
    if (first is! ComicPageItem) return;
    _pendingFraction = null;
    // 圖的高度還是骨架的比例時，圖到了再照新高度接回同一成（[_resize]）。
    _restoring = (item: first, fraction: fraction);
    final target = fraction * (_afterTops[1] - _afterTops[0]);
    _scroll.jumpTo(_scroll.comicPosition.clampOffset(target));
  }

  /// 開書接回的那一張與那一成：那張的高度在讀者動手之前變了，照新高度接回
  /// 同一成，不照「上面的圖變高、補整張的差」算。讀者一碰畫面就不算了。
  ({ComicPageItem item, double fraction})? _restoring;

  /// 捲動位置 [pixels]（畫面頂端）落在哪一塊，以及在那塊裡的距離。用整數
  /// 位置 g：g >= 0 是往下第 g 塊，g < 0 是往上第 -g-1 塊。
  /// 上面沒有內容時，落在上面的位置算第 0 塊。
  (int, double) _itemAt(double pixels) {
    if (pixels >= 0 || _model.before.isEmpty) {
      final i = _countBelow(_afterTops, pixels, orEqual: true) - 1;
      final index = i.clamp(0, math.max(0, _model.after.length - 1)).toInt();
      return (index, pixels - _afterTops[index]);
    }
    final distance = -pixels;
    final k = (_countBelow(_beforeEnds, distance) - 1)
        .clamp(0, math.max(0, _model.before.length - 1))
        .toInt();
    return (-k - 1, _beforeEnds[k + 1] - distance);
  }

  ComicStripItem? _itemOf(int g) {
    if (g >= 0) return g < _model.after.length ? _model.after[g] : null;
    final k = -g - 1;
    return k < _model.before.length ? _model.before[k] : null;
  }

  double _topOf(int g) => g >= 0 ? _afterTops[g] : -_beforeEnds[-g];

  ComicLocation? _locationAt(double pixels) {
    if (_model.after.isEmpty) return null;
    final (g, within) = _itemAt(pixels);
    final item = _itemOf(g);
    if (item is ComicPageItem) {
      final extent = _extentOf(item);
      return ComicLocation(
        item.chapterIndex,
        item.pageIndex,
        fraction: extent <= 0 ? 0 : (within / extent).clamp(0.0, 1.0),
      );
    }
    if (item is ComicChapterPlaceholderItem) return null;
    // 換章分隔：算下面那一張的開頭，沒有的話上面那一張的結尾。
    if (_itemOf(g + 1) case final ComicPageItem page) {
      return ComicLocation(page.chapterIndex, page.pageIndex);
    }
    if (_itemOf(g - 1) case final ComicPageItem page) {
      return ComicLocation(page.chapterIndex, page.pageIndex, fraction: 1);
    }
    return null;
  }

  void _onScroll() {
    if (!_scroll.hasClients || _screen.isEmpty || !_measured) return;
    final position = _scroll.position;
    final pixels = position.pixels;
    // 圖內位置尚未還原時，不把暫時顯示的圖頂記成新進度。
    final location = _pendingFraction == null ? _locationAt(pixels) : null;
    if (location != null && location != _lastLocation) {
      if (location.chapterIndex != _lastLocation?.chapterIndex) {
        _model.prefetchAround(location.chapterIndex);
      }
      _lastLocation = location;
      widget.onLocation(location);
    }
    // 預載範圍伸到已放上的內容外面就接上下一話、上一話。
    const reach = ComicStripView.preloadExtent;
    if (_afterTops.last - (pixels + _viewportHeight) < reach) {
      _model.loadNext();
    }
    if (_beforeEnds.last + pixels < reach) _model.loadPrevious();
    _demandImages(pixels);
  }

  int get _decodeWidth =>
      (_width * MediaQuery.devicePixelRatioOf(context)).ceil();

  ComicImageKey _imageKeyOf(ComicPageItem item) =>
      ComicImageKey(item.chapterIndex, item.page, _decodeWidth);

  /// 畫面上下 [ComicStripView.preloadExtent] 以內的圖交給 [_images]：看得到
  /// 的先，接著往下的（近的先），最後往上的。
  void _demandImages(double pixels) {
    if (_model.after.isEmpty) return;
    final (first, _) = _itemAt(pixels - ComicStripView.preloadExtent);
    final (last, _) = _itemAt(
      pixels + _viewportHeight + ComicStripView.preloadExtent,
    );
    final (visibleFirst, _) = _itemAt(pixels);
    final (visibleLast, _) = _itemAt(pixels + _viewportHeight);
    final signature = Object.hash(
      identityHashCode(_afterTops),
      identityHashCode(_beforeEnds),
      first,
      last,
      visibleFirst,
      visibleLast,
      _decodeWidth,
    );
    if (signature == _windowSignature) return;
    _windowSignature = signature;
    final items = <ComicImageKey, ComicPageItem>{};
    void add(int g) {
      if (_itemOf(g) case final ComicPageItem item) {
        items[_imageKeyOf(item)] = item;
      }
    }

    for (var g = visibleFirst; g <= visibleLast; g++) {
      add(g);
    }
    final visibleCount = items.length;
    for (var g = visibleLast + 1; g <= last; g++) {
      add(g);
    }
    for (var g = visibleFirst - 1; g >= first; g--) {
      add(g);
    }
    _windowItems = items;
    _images.demand(
      items.keys.toList(growable: false),
      visibleCount: visibleCount,
    );
  }

  /// 一張圖解碼好了：量到的比例和現在畫的不同就改高度（畫面上看到的不動）。
  void _onImageSize(ComicImageKey key, double ratio) {
    if (!mounted) return;
    final item = _windowItems[key];
    if (item != null) _onAspectRatio(item, ratio);
  }

  /// 圖到了、或載入失敗改成八成螢幕高：高度變了。畫面頂端看到的內容不動：
  /// 變的那一塊在畫面頂端上面（往下那一側），或在畫面頂端下面（往上那一
  /// 側），捲動位置跟著補回去。開書接回的那一張（[_restoring]）照新高度停
  /// 在同一成。
  void _resize(ComicPageItem item, void Function() change) {
    final g = _indexOf(item);
    final before = _extentOf(item);
    change();
    final after = _extentOf(item);
    final delta = after - before;
    if (g == null || delta.abs() < 0.5 || !_scroll.hasClients) {
      setState(() {});
      return;
    }
    final position = _scroll.comicPosition;
    final pixels = position.pixels;
    double? correction;
    // 書末的骨架可能太短，當時只能捲到底。照那時能到的位置判斷讀者有沒有
    // 捲走，圖到了仍用原本的成數；自動捲動捲走了就照一般的補法。
    if (_restoring case (item: final restored, :final fraction)
        when restored == item &&
            g >= 0 &&
            (pixels - position.clampOffset(_topOf(g) + fraction * before))
                    .abs() <
                0.5) {
      setState(() {});
      position.shiftBy(_topOf(g) + fraction * after - pixels);
      return;
    }
    if (g >= 0 && _topOf(g) < pixels - 0.5) correction = delta;
    if (g < 0 && _topOf(g) + before > pixels + 0.5) correction = -delta;
    setState(() {});
    if (correction != null) position.shiftBy(correction);
  }

  /// 畫面頂端這一塊與在那一塊的幾成：轉螢幕、改視窗寬度時記下，量好新
  /// 尺寸再照它接回。換章分隔也算一塊：頂端是分隔時停在分隔，不會被當成
  /// 下一話的開頭。
  ({ComicStripItem item, double fraction})? _topAnchor() {
    if (!_scroll.hasClients) return null;
    final pixels = _scroll.position.pixels;
    final (g, within) = _itemAt(pixels);
    final item = _itemOf(g);
    if (item == null) return null;
    final extent = _extentOf(item);
    return (
      item: item,
      fraction: extent <= 0 ? 0.0 : (within / extent).clamp(0.0, 1.0),
    );
  }

  /// 轉螢幕、改視窗寬度後這一幀：位置已經照新尺寸換算好，慣性滑動一起
  /// 停下，停在轉之前頂端看到的地方，不接著滑到別張；換算後超出新的捲動
  /// 範圍時照範圍停下。
  void _stopScrollingAfterResize() {
    if (!_scroll.hasClients) return;
    final position = _scroll.comicPosition;
    position.stopBallistic();
    final target = position.clampOffset(position.pixels);
    if ((target - position.pixels).abs() > 0.5) position.jumpTo(target);
  }

  /// 捲動位置換到 [anchor]（照現在的高度表），畫面還沒照新尺寸排之前呼叫。
  void _keepAnchor(({ComicStripItem item, double fraction}) anchor) {
    final g = _indexOf(anchor.item);
    if (g == null) return;
    _scroll.position.correctPixels(
      _topOf(g) + anchor.fraction * _extentOf(anchor.item),
    );
  }

  int? _indexOf(ComicStripItem item) {
    final a = _model.after.indexOf(item);
    if (a >= 0) return a;
    final b = _model.before.indexOf(item);
    return b >= 0 ? -b - 1 : null;
  }

  void _onAspectRatio(ComicPageItem item, double ratio) {
    if (_failedPages[item] != true &&
        (_model.aspectRatioOf(item) - ratio).abs() < 0.001) {
      return;
    }
    _resize(item, () {
      _failedPages.remove(item);
      _model.setAspectRatio(item, ratio);
    });
  }

  void _onPageFailed(ComicPageItem item, bool failed) {
    if ((_failedPages[item] == true) == failed) return;
    _resize(item, () => _failedPages[item] = failed);
    _scheduleReadyCheck();
  }

  // ─── 手勢 ───────────────────────────────────────────────────────────

  void _onPointerDown(PointerDownEvent event) {
    _restoring = null;
    // 慣性滑動或自動捲動中按下去只停下來，不算點擊（同 Mihon）：點擊區域
    // 是「自動翻頁」時，停了不會放開時又開回來。
    _tapStoppedScroll = false;
    if (_scroll.hasClients && _scroll.position.isScrollingNotifier.value) {
      _tapStoppedScroll = true;
      if (_drag == null) _scroll.comicPosition.goIdle();
    }
    if (_autoScroll?.isActive ?? false) {
      _tapStoppedScroll = true;
      _stopAutoScroll();
    }
  }

  void _onScaleStart(ScaleStartDetails details) {
    if (details.pointerCount == 1) widget.onDragStart?.call();
    _zoomAnimation?.stop();
    _panAnimation?.stop();
    _pointers = details.pointerCount;
    _beginGesture(details.localFocalPoint, details.focalPoint);
  }

  void _beginGesture(Offset localFocal, Offset globalFocal) {
    _baseScale = _scale;
    if (_pointers >= 2) {
      _drag?.cancel();
      _drag = null;
      _focalContent = _contentAt(localFocal);
    } else if (_scroll.hasClients) {
      _drag = _scroll.position.drag(
        DragStartDetails(
          globalPosition: globalFocal,
          localPosition: localFocal,
        ),
        () => _drag = null,
      );
    }
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (details.pointerCount != _pointers) {
      _pointers = details.pointerCount;
      _beginGesture(details.localFocalPoint, details.focalPoint);
      return;
    }
    if (_pointers >= 2) {
      final scale = (_baseScale * details.scale)
          .clamp(ComicStripView.minScale, ComicStripView.maxScale)
          .toDouble();
      _zoomTo(scale, details.localFocalPoint, _focalContent);
      return;
    }
    final delta = details.focalPointDelta;
    if (_scale > 1 && delta.dx != 0) {
      setState(() => _tx = _clampTx(_tx + delta.dx, _scale));
    }
    _drag?.update(
      DragUpdateDetails(
        globalPosition: details.focalPoint,
        localPosition: details.localFocalPoint,
        delta: Offset(0, delta.dy / _scale),
        primaryDelta: delta.dy / _scale,
      ),
    );
  }

  void _onScaleEnd(ScaleEndDetails details) {
    // 觸控被系統收走時停在原地，不當成甩出去。
    final release = TouchRelease.current;
    final velocity = release?.canceled ?? false
        ? Offset.zero
        : details.velocity.pixelsPerSecond;
    final drag = _drag;
    _drag = null;
    if (drag != null) {
      // 清單自己不收拖動，由這裡告訴放開的是它。
      release?.scrollable = _scroll.position.context.storageContext;
      final vy = velocity.dy / _scale;
      drag.end(
        DragEndDetails(
          velocity: Velocity(pixelsPerSecond: Offset(0, vy)),
          primaryVelocity: vy,
        ),
      );
    }
    if (_scale > 1 && velocity.dx.abs() > 50 && _pointers < 2) {
      // 放大時左右甩：照 Mihon 的 zoomFling，0.4 × 速度 ÷ 2、400ms 減速。
      final from = _tx;
      final to = _clampTx(_tx + 0.4 * velocity.dx / 2, _scale);
      final animation = _panAnimation ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 400),
      );
      _decelerate(
        animation,
        (t) => setState(() => _tx = from + (to - from) * t),
      );
    }
    _pointers = 0;
  }

  void _onTapUp(TapUpDetails details) {
    if (_tapStoppedScroll) return;
    final at = details.localPosition;
    final row = (at.dy / (_screen.height / 3)).floor().clamp(0, 2);
    final column = (at.dx / (_screen.width / 3)).floor().clamp(0, 2);
    widget.onTap(row * 3 + column);
  }

  void _onDoubleTap() {
    final at = _doubleTapAt;
    if (at == null || (_zoomAnimation?.isAnimating ?? false)) return;
    if ((_scale - 1).abs() > 0.001) {
      // 回到原本大小，畫面中間的內容留在中間。
      final center = Offset(_screen.width / 2, _screen.height / 2);
      _animateZoom(1, center, _contentAt(center));
    } else {
      _animateZoom(ComicStripView.doubleTapScale, at, _contentAt(at));
    }
  }

  void _animateZoom(double target, Offset focal, Offset content) {
    final from = _scale;
    final animation = _zoomAnimation ??= AnimationController(
      vsync: this,
      duration: ComicStripView.zoomDuration,
    );
    _decelerate(
      animation,
      (t) => _zoomTo(from + (target - from) * t, focal, content),
    );
  }

  /// [animation] 從頭減速播一次，每一幀把進度交給 [tick]。
  static void _decelerate(
    AnimationController animation,
    void Function(double t) tick,
  ) {
    final curve = CurvedAnimation(parent: animation, curve: Curves.decelerate);
    void onTick() => tick(curve.value);
    animation
      ..stop()
      ..value = 0;
    animation.addListener(onTick);
    animation.forward().whenCompleteOrCancel(() {
      animation.removeListener(onTick);
      curve.dispose();
    });
  }

  /// 畫面上 [screen] 這一點對到條漫（未縮放）的哪裡：x 是條漫寬度內的位置，
  /// y 是捲動座標。
  Offset _contentAt(Offset screen) {
    final pixels = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    return Offset((screen.dx - _tx) / _scale, pixels + screen.dy / _scale);
  }

  /// 縮放到 [scale]，條漫上的 [content] 這一點留在畫面上的 [focal]。
  void _zoomTo(double scale, Offset focal, Offset content) {
    final tx = _clampTx(focal.dx - content.dx * scale, scale);
    if (_scroll.hasClients) {
      _scroll.position.jumpTo(content.dy - focal.dy / scale);
    }
    setState(() {
      _scale = scale;
      _tx = tx;
    });
  }

  double _clampTx(double tx, double scale) {
    final width = _screen.width;
    if (scale <= 1) return (width - width * scale) / 2;
    return tx.clamp(width - width * scale, 0.0).toDouble();
  }

  void _scrollByScreen({required bool forward}) {
    if (!_scroll.hasClients) return;
    // 音量鍵不經過按下，自動捲動要在這裡停，不然它會蓋掉這一捲。
    _stopAutoScroll();
    final distance = _screen.height * 0.75 / _scale;
    final position = _scroll.comicPosition;
    final target = position.clampOffset(
      position.pixels + (forward ? distance : -distance),
    );
    unawaited(
      position.animateTo(
        target,
        duration: AppMotion.scroll,
        curve: AppMotion.scrollCurve,
      ),
    );
  }

  // ─── 自動捲動 ───────────────────────────────────────────────────────

  void _setAutoScroll(double screensPerSecond) {
    if (screensPerSecond <= 0) {
      _stopAutoScroll();
      return;
    }
    _autoScrollSpeed = screensPerSecond;
    final ticker = _autoScroll ??= createTicker(_onAutoScrollTick);
    if (!ticker.isActive) {
      _autoScrollLast = Duration.zero;
      ticker.start();
    }
  }

  void _onAutoScrollTick(Duration elapsed) {
    // 一幀最多推進 [ReaderAutoPageController.maxFrameSeconds] 的量：停很久的
    // 那一幀（卡頓、沒畫幀的期間）不一口氣補上。
    final dt = math.min(
      (elapsed - _autoScrollLast).inMicroseconds / 1e6,
      ReaderAutoPageController.maxFrameSeconds,
    );
    _autoScrollLast = elapsed;
    if (!_scroll.hasClients || dt <= 0) return;
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent &&
        _model.after.last is ComicTransitionItem &&
        (_model.after.last as ComicTransitionItem).to == null) {
      _stopAutoScroll();
      return;
    }
    position.jumpTo(
      math.min(
        position.maxScrollExtent,
        position.pixels + _autoScrollSpeed * _screen.height * dt / _scale,
      ),
    );
  }

  void _stopAutoScroll() {
    final ticker = _autoScroll;
    if (ticker == null || !ticker.isActive) return;
    ticker.stop();
    widget.controller?.onAutoScrollStopped?.call();
  }

  // ─── 畫面 ───────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final screen = constraints.biggest;
        ({ComicStripItem item, double fraction})? keep;
        if (screen != _screen) {
          // 轉螢幕、改視窗寬度：圖照新寬度變高，捲動位置照新的高度換算成
          // 頂端那一塊的同一成，不留著原本的像素距離。
          if (!_screen.isEmpty && _measured && _scroll.hasClients) {
            keep = _topAnchor();
          }
          _screen = screen;
          _tx = _clampTx(_tx, _scale);
          // 寬度變了，解碼寬度與範圍跟著換。第一次排好時接回開書的那一成：
          // 圖片清單可能在畫面建好之前就讀好了，之後不一定再有通知。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (keep != null) _stopScrollingAfterResize();
            _applyPendingFraction();
            _onScroll();
          });
          _scheduleReadyCheck();
        }
        _measure();
        if (keep != null) _keepAnchor(keep);
        return Listener(
          onPointerDown: _onPointerDown,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: _onTapUp,
            onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
            onDoubleTap: _onDoubleTap,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            // 紙蓋著時骨架不呼吸：看不到的東西不每幀重畫。
            child: TickerMode(
              enabled: !widget.covered,
              child: ClipRect(child: _buildTransformed()),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTransformed() {
    final width = _screen.width;
    final height = _viewportHeight;
    return OverflowBox(
      alignment: Alignment.topLeft,
      minWidth: width,
      maxWidth: width,
      minHeight: height,
      maxHeight: height,
      child: Transform(
        transform: Matrix4.identity()
          ..translateByDouble(_tx, 0, 0, 1)
          ..scaleByDouble(_scale, _scale, 1, 1),
        child: Skeleton(child: _buildScrollView(height)),
      ),
    );
  }

  Widget _buildScrollView(double viewportHeight) {
    final before = _model.before;
    final after = _model.after;
    return CustomScrollView(
      key: ValueKey(_generation),
      controller: _scroll,
      physics: const _ComicScrollPhysics(),
      center: _centerKey,
      // 上下各多排一個螢幕高（Mihon 的 extraLayoutSpace 是四分之三）；
      // 圖本身由 [_demandImages] 在更遠的地方就先解碼好。
      scrollCacheExtent: const ScrollCacheExtent.viewport(1),
      slivers: [
        _MeasuredSliverList(
          offsets: _beforeEnds,
          delegate: SliverChildBuilderDelegate(
            (context, index) => _buildItem(before[index]),
            childCount: before.length,
            findChildIndexCallback: (key) => _indexByKey(before, key),
          ),
        ),
        _MeasuredSliverList(
          key: _centerKey,
          offsets: _afterTops,
          delegate: SliverChildBuilderDelegate(
            (context, index) => _buildItem(after[index]),
            childCount: after.length,
            findChildIndexCallback: (key) => _indexByKey(after, key),
          ),
        ),
      ],
    );
  }

  static int? _indexByKey(List<ComicStripItem> items, Key key) {
    if (key is! ValueKey<ComicStripItem>) return null;
    final index = items.indexOf(key.value);
    return index < 0 ? null : index;
  }

  /// 第 [chapterIndex] 話載入失敗、有解法（登入、前往驗證）時的那一步；
  /// 其他是 null。
  SourceFailureRemedy? _remedyOf(int chapterIndex) =>
      switch (_model.stateOf(chapterIndex)) {
        ComicChapterFailed(:final error) => widget.remedyFor?.call(error),
        _ => null,
      };

  Widget _buildItem(ComicStripItem item) {
    final key = ValueKey<ComicStripItem>(item);
    switch (item) {
      case ComicPageItem():
        final url = _model.source.webUrlOf(item.chapterIndex, item.page);
        final opener = widget.webUrlOpener;
        return ComicPageView(
          key: key,
          images: _images,
          imageKey: _imageKeyOf(item),
          width: _width,
          height: _extentOf(item),
          onFailed: (failed) => _onPageFailed(item, failed),
          onOpenWeb: url == null || opener == null ? null : () => opener(url),
          remedyFor: widget.remedyFor,
          tint: widget.pageTint,
          fades: !widget.covered,
        );
      case ComicTransitionItem():
        final pending = _model.pendingChapterOf(item);
        return _offlineRetry(
          key,
          pending,
          ComicChapterTransition(
            content: _transitionContent(item),
            foreground: widget.foreground,
            accent: widget.accent,
            onRetry: pending == null ? null : () => _model.retry(pending),
            remedy: pending == null ? null : _remedyOf(pending),
          ),
        );
      case ComicChapterPlaceholderItem():
        final state = _model.stateOf(item.chapterIndex);
        if (state is ComicChapterFailed) {
          return _offlineRetry(
            key,
            item.chapterIndex,
            ComicChapterTransition(
              content: ComicTransitionContent(
                fromTitle: null,
                toTitle: _titleOf(item.chapterIndex),
                status: _chapterFailed(item.chapterIndex, state.error),
              ),
              foreground: widget.foreground,
              accent: widget.accent,
              onRetry: () => _model.retry(item.chapterIndex),
              remedy: _remedyOf(item.chapterIndex),
            ),
          );
        }
        return SkeletonBox(
          key: key,
          width: _width,
          height: _extentOf(item),
          borderRadius: BorderRadius.zero,
          color: Skeleton.readerColorOf(context),
        );
    }
  }
}

/// 由小到大的 [values] 裡有幾個比 [target] 小（[orEqual] 時一樣大的也算）。
int _countBelow(List<double> values, double target, {bool orEqual = false}) {
  var lo = 0;
  var hi = values.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (values[mid] < target || (orEqual && values[mid] == target)) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// 每一塊的高度已經量好、累計好的清單。[SliverVariedExtentList] 每次排版都從
/// 第一塊往下加，連續讀很多話時越後面越慢；這裡直接查累計表。
class _MeasuredSliverList extends SliverMultiBoxAdaptorWidget {
  const _MeasuredSliverList({
    super.key,
    required this.offsets,
    required super.delegate,
  });

  /// 第 i 塊從 offsets[i] 開始，最後一個是總高。
  final List<double> offsets;

  @override
  _RenderMeasuredSliverList createRenderObject(BuildContext context) =>
      _RenderMeasuredSliverList(
        childManager: context as SliverMultiBoxAdaptorElement,
        offsets: offsets,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderMeasuredSliverList renderObject,
  ) => renderObject.offsets = offsets;
}

class _RenderMeasuredSliverList extends RenderSliverVariedExtentList {
  _RenderMeasuredSliverList({
    required super.childManager,
    required this._offsets,
  }) : super(itemExtentBuilder: (_, _) => null);

  List<double> _offsets;
  set offsets(List<double> value) {
    if (identical(value, _offsets)) return;
    _offsets = value;
    markNeedsLayout();
  }

  int get _count => _offsets.length - 1;

  @override
  ItemExtentBuilder get itemExtentBuilder =>
      (index, _) =>
          index < _count ? _offsets[index + 1] - _offsets[index] : null;

  @override
  double indexToLayoutOffset(double itemExtent, int index) =>
      _offsets[math.min(index, _count)];

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _indexAt(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _indexAt(scrollOffset);

  int _indexAt(double scrollOffset) => (_countBelow(_offsets, scrollOffset) - 1)
      .clamp(0, math.max(0, _count - 1));

  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => _offsets.last;
}

/// 條漫的捲動物理：清單本身不收拖動（手勢由 [ComicStripView] 處理後交給
/// 捲動位置的 `drag`），放開後照 Android 的慣性滑與邊界。
class _ComicScrollPhysics extends ClampingScrollPhysics with ReleaseFling {
  const _ComicScrollPhysics({super.parent});

  @override
  _ComicScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _ComicScrollPhysics(parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) => false;
}

class _ComicScrollController extends ScrollController {
  _ComicScrollPosition get comicPosition => position as _ComicScrollPosition;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ComicScrollPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
  );
}

class _ComicScrollPosition extends ScrollPositionWithSingleContext {
  _ComicScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  double clampOffset(double target) =>
      target.clamp(minScrollExtent, maxScrollExtent).toDouble();

  /// 上面的內容高度變了 [delta]：捲動位置跟著補，畫面上看到的不動。拖動
  /// 中直接改位置、拖動接著算；慣性滑動中從補過的位置照原本的速度接著滑。
  void shiftBy(double delta) {
    final current = activity;
    if (current is DragScrollActivity) {
      correctBy(delta);
      return;
    }
    final velocity = current is BallisticScrollActivity
        ? current.velocity
        : 0.0;
    jumpTo(pixels + delta);
    if (velocity != 0) goBallistic(velocity);
  }

  /// 慣性滑動停在現在的位置：轉螢幕、改視窗寬度時不接著滑到別張。
  void stopBallistic() {
    if (activity is BallisticScrollActivity) goIdle();
  }
}
