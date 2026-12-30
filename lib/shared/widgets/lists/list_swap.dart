import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter/gestures.dart' show Drag;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/input/native_touch.dart';
import 'package:night_reader/shared/widgets/lists/render_restarting_list.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';

/// 長清單換一種看法（搜尋、篩選、排序）時，新的清單先在舊的底下一幀建一列，畫面
/// 上的列都建好才整份換上去。整份在選下去的那一幀一起建的話，畫面要停好幾
/// 幀才有反應（ADR 0018、0037 策略一）。
///
/// 每一列自己包 [CoverRevealSlot]；清單進場時已經另外排隊的，包 [ListSwapSlot]。
/// [view] 沒變（開關一筆、刪除、拖動排序）時照舊直接更新畫面上這一份。
/// 新的那份還沒建好又換了看法，建到一半的作廢，只建最後要看的。最久備
/// [longestWait]，到了剩下的一次建完；一直打字時從第一次換看法算起，舊的清單
/// 不會一直留著。
///
/// 捲下去之後，新的那份從原本捲到的地方開始排（[ListRowExtent]），結果變少就
/// 排在新的底；換上的那一幀就停在那裡，不往回滑一段。備著的時候清單還有慣性
/// 或手指正在拖，新的那份跟著一起捲，換上後接著滑完、接著跟手指走。
class ListSwap extends StatefulWidget {
  const ListSwap({
    super.key,
    required this.view,
    this.order,
    this.fromBlank = false,
    this.onSwapped,
    required this.builder,
  });

  /// 現在是哪一種看法；照值比較。
  final Object view;

  /// 同一種看法裡的順序（選單的置頂、置底）；照值比較。停在頂端時和換看法
  /// 一樣先排好再換；捲下去之後直接更新，其他列滑到新位置。
  final Object? order;

  /// 第一份也先在底下排好：畫面動著時才掛上的清單（第一次切到的分頁）給
  /// true，排好前留白。平常第一份直接建，進場的排隊由頁面自己管。
  final bool fromBlank;

  /// 底下排好的那一份換上了。
  final VoidCallback? onSwapped;

  /// 照現在的清單建，捲動用給的 controller。
  final Widget Function(BuildContext context, ScrollController controller)
  builder;

  /// 換看法後最久備多久；到了下一幀補完、再下一幀換上。
  static const Duration longestWait = Duration(milliseconds: 150);

  @override
  State<ListSwap> createState() => _ListSwapState();
}

/// 一份清單。[reveal] 給一幀一列地排隊；一開始就在畫面上的那份沒有。
class _Layer {
  _Layer(this.view, {this.reveal, this.from = 0, double rowExtent = 0})
    : controller = _LayerController(from),
      rowExtent = ListRowExtent(
        value: rowExtent,
        rough: reveal != null && from == 0,
      );

  /// 看法與順序。
  (Object, Object?) view;
  final CoverReveal? reveal;

  /// 從哪裡開始排。
  final double from;
  final _LayerController controller;
  final ListRowExtent rowExtent;
  final Key key = UniqueKey();
  late Widget child;

  void dispose() {
    controller.dispose();
    rowExtent.dispose();
  }
}

/// 還沒有清單時的看法，和哪一種都不一樣。
class _Blank {
  const _Blank();
}

/// 一份清單自己的捲動。畫面上的那份同時掛在頁面的 [PrimaryScrollController]，
/// iOS 點狀態列照樣捲回頂端。
class _LayerController extends ScrollController {
  _LayerController(double from) : super(initialScrollOffset: from);

  /// 還在底下備著。
  bool preparing = true;

  ScrollController? _primary;

  /// 換到 [value] 底下；null 是不掛。
  set primary(ScrollController? value) {
    if (identical(_primary, value)) return;
    for (final position in positions) {
      _primary?.detach(position);
      value?.attach(position);
    }
    _primary = value;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _LayerPosition(
    physics: physics,
    context: context,
    initialPixels: initialScrollOffset,
    keepScrollOffset: keepScrollOffset,
    oldPosition: oldPosition,
    debugLabel: debugLabel,
    controller: this,
  );

  @override
  void attach(ScrollPosition position) {
    super.attach(position);
    _primary?.attach(position);
  }

  @override
  void detach(ScrollPosition position) {
    _primary?.detach(position);
    super.detach(position);
  }
}

/// 在底下備著時超過底就直接停在底，列一一建好、總長變了也跟著貼住底。平常的
/// 捲動會當成捲過頭，再慢慢彈回來。
///
/// 清單校正列的位置時（[RenderRestartingList]），捲動的數字跟著變、畫面不動：
/// 程式正在播的捲動改從新的數字接著走，跳到某個位置的照樣停在那裡。
class _LayerPosition extends ScrollPositionWithSingleContext
    implements RestartingOffset {
  _LayerPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
    required this.controller,
  });

  final _LayerController controller;
  bool _atEnd = false;

  @override
  bool jumped = false;

  @override
  bool get headingToTop => switch (activity) {
    _Driven(:final toTop) => toTop,
    _ => false,
  };

  @override
  bool get carried => switch (activity) {
    DragScrollActivity() ||
    BallisticScrollActivity() ||
    HoldScrollActivity() => true,
    _ => false,
  };

  /// 這一格換成比較短的清單，超過底就停在新的底（[stopAtEnd]）。
  bool _stopsAtEnd = false;
  bool _stopped = false;

  /// 手指按著時直接換清單：新的比較短、超過底的話，同一格就停在新的底，手指照樣
  /// 拖得動。不停的話整個畫面是空的，放開才慢慢彈回來。慣性到這裡為止。
  void stopAtEnd() {
    if (outOfRange) return;
    _stopsAtEnd = true;
    _stopped = false;
    WidgetsBinding.instance.addPostFrameCallback((_) => _stopsAtEnd = false);
  }

  @override
  void applyNewDimensions() {
    final stopped = _stopped;
    _stopped = false;
    if (stopped && activity is BallisticScrollActivity) goIdle();
    super.applyNewDimensions();
  }

  @override
  void jumpTo(double value) {
    // 落在最上面，或超過一個畫面遠，才和原本的畫面不相連；讀屏把鄰列移進畫面、
    // 拖到邊緣自動捲這種只挪一點的照平常捲，看到的列不換掉。已經在那裡就不會
    // 重新排版，不能留著等下一次。
    jumped =
        value != pixels &&
        (value <= minScrollExtent ||
            (value - pixels).abs() > viewportDimension);
    super.jumpTo(value);
  }

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if ((to - pixels).abs() < physics.toleranceFor(this).distance) {
      jumpTo(to);
      return Future.value();
    }
    final activity = _Driven(
      this,
      from: pixels,
      to: to,
      duration: duration,
      curve: curve,
      vsync: context.vsync,
      onTop: () => jumped = true,
    );
    beginActivity(activity);
    return activity.done;
  }

  /// 清單校正位置時數字變了多少，畫面沒有動。
  double _corrected = 0;

  /// 畫面真的捲過的距離，拉過頭的不算。
  double get travelled => math.max(0.0, pixels) - _corrected;

  /// 正照慣性滑：沒有手指按著，也不是程式在捲，沒有捲過頭。
  bool get coasting => activity is BallisticScrollActivity && !outOfRange;

  /// 在底下備著，畫面上那份捲了 [delta]，跟著捲。
  void follow(double delta) {
    if (_atEnd || delta == 0) return;
    final target = math.max(0.0, pixels + delta);
    if (hasContentDimensions) {
      forcePixels(target);
    } else {
      correctPixels(target);
    }
  }

  /// 手指正在拖，沒有捲過頭。
  bool get dragged =>
      activity is DragScrollActivity && _drag != null && !outOfRange;

  /// 正在拖這份清單的手勢。
  ScrollDragController? _drag;

  /// [_drag] 是從別份接過來的：手勢由那一份的 [Scrollable] 接著，結束時由這裡
  /// 收掉。
  bool _dragTaken = false;

  /// 接著 [other] 的動作：慣性繼續滑，已經停在底的不動；手指正在拖的話換成拖
  /// 這一份，手勢不中斷、放開的速度照算。
  void carryOn(_LayerPosition other) {
    if (other.dragged) {
      final drag = other._drag!..updateDelegate(this);
      other._drag = null;
      beginActivity(_TakenDrag(this, drag));
      _drag = drag;
      _dragTaken = true;
      return;
    }
    final speed = other.activity?.velocity ?? 0;
    if (!_atEnd && speed != 0) goBallistic(speed);
  }

  @override
  Drag drag(DragStartDetails details, VoidCallback dragCancelCallback) =>
      _drag = super.drag(details, dragCancelCallback) as ScrollDragController;

  @override
  void beginActivity(ScrollActivity? newActivity) {
    super.beginActivity(newActivity);
    if (newActivity != null) _endDrag();
  }

  @override
  void goBallistic(double velocity) {
    // 放手的是舊的那份接著的手指，告訴它現在是這一份接著滑：補上手指最後一次
    // 移動到這一格的時間，不先停一格（[ReleaseFling]）。
    if (_dragTaken) {
      TouchRelease.current?.scrollable = context.storageContext;
    }
    super.goBallistic(velocity);
  }

  void _endDrag() {
    final drag = _drag;
    _drag = null;
    if (_dragTaken) drag?.dispose();
    _dragTaken = false;
  }

  @override
  void dispose() {
    _endDrag();
    super.dispose();
  }

  @override
  void correctBy(double correction) {
    // 跳過去的和原本的畫面不相連，停在指定的位置就好；一格跨過最上面時停在
    // 最上面，不當成捲過頭。
    if (jumped) return super.correctBy(0);
    final before = pixels;
    final target = math.max(math.min(pixels, 0.0), pixels + correction);
    if (activity case final _Driven driven) {
      if (!driven.shift(pixels, target)) return super.correctBy(0);
    }
    super.correctBy(target - pixels);
    _corrected += pixels - before;
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    jumped = false;
    if (controller.preparing) {
      _atEnd = _atEnd || pixels > maxScrollExtent;
      if (_atEnd && pixels != maxScrollExtent) {
        correctPixels(math.max(minScrollExtent, maxScrollExtent));
        return false;
      }
    }
    if (_stopsAtEnd && pixels > math.max(minScrollExtent, maxScrollExtent)) {
      _stopped = true;
      final end = math.max(minScrollExtent, maxScrollExtent);
      if (activity case final _Driven driven) driven.shift(pixels, end);
      correctPixels(end);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// 從別份清單接過來、拖到一半的手勢（[_LayerPosition.carryOn]）。
class _TakenDrag extends DragScrollActivity {
  _TakenDrag(super.delegate, super.controller) : _from = controller.lastDetails;

  /// 接手時手指在哪裡；[DragScrollActivity] 只認剛開始拖的。
  final Object? _from;

  @override
  void dispatchScrollStartNotification(
    ScrollMetrics metrics,
    BuildContext? context,
  ) {
    ScrollStartNotification(
      metrics: metrics,
      context: context,
      dragDetails: switch (_from) {
        final DragStartDetails start => start,
        final DragUpdateDetails update => DragStartDetails(
          sourceTimeStamp: update.sourceTimeStamp,
          globalPosition: update.globalPosition,
          localPosition: update.localPosition,
          kind: update.kind,
        ),
        _ => null,
      },
    ).dispatch(context);
  }
}

/// 程式播的捲動，途中位置校正時接得下去（[_LayerPosition.correctBy]）。
class _Driven extends DrivenScrollActivity {
  _Driven(
    super.delegate, {
    required super.from,
    required super.to,
    required super.duration,
    required super.curve,
    required super.vsync,
    required this.onTop,
  }) : _to = to,
       _target = to;

  /// 要去最上面的到了：上面還有沒排到的列，就直接從第一列排。
  final VoidCallback onTop;

  /// 原本的終點，與校正後的終點。
  final double _to;
  double _target;

  /// 剩下的路比原本長幾倍。
  double _scale = 1;

  bool get toTop => _to <= 0;

  /// 捲到 [from] 時位置改成 [to]，之後從那裡接著走。要去最上面的終點不變，剩下
  /// 的路跟著變長變短；要去別的地方的，終點一起挪。已經到了就不挪，回傳
  /// false。
  bool shift(double from, double to) {
    if (!toTop) {
      _target += to - from;
      return true;
    }
    if ((from - _target).abs() < precisionErrorTolerance) return false;
    _scale *= (to - _target) / (from - _target);
    return true;
  }

  @override
  bool applyMoveTo(double value) {
    if (toTop && value <= _to) onTop();
    return super.applyMoveTo(_target + (value - _to) * _scale);
  }
}

class _ListSwapState extends State<ListSwap> {
  late _Layer _shown;

  /// 正在底下建的那一份。
  _Layer? _next;

  /// 換掉了、手指還按在上面的：拖動的手勢由它們接，手指離開才拿掉。
  final List<_Layer> _held = [];

  /// 手指正在拖的手勢由換掉的哪一份接著。
  _Layer? _grip;

  /// 碰到畫面時由哪一份接。拖到一半換了清單，第二根手指也要交給原本那個手勢，
  /// 不然會被當成重新開始拖，原本的拖動就斷了。看的是接過來的拖動還在不在：
  /// 原本的手指放開、清單滑出去之後，別的手指還沒離開也歸畫面上這一份。
  _Layer get _touchable =>
      (_position?._dragTaken ?? false) ? _grip ?? _shown : _shown;

  ScrollController? _primary;

  (Object, Object?) get _view => (widget.view, widget.order);

  @override
  void initState() {
    super.initState();
    if (widget.fromBlank) {
      _shown = _Layer((const _Blank(), null))..child = const SizedBox.shrink();
      _prepare();
    } else {
      _shown = _build(_Layer(_view))..controller.preparing = false;
    }
    _shown.controller.addListener(_follow);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _primary = PrimaryScrollController.maybeOf(context);
    _shown.controller.primary = _primary;
  }

  @override
  void didUpdateWidget(ListSwap oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 還沒掛上的，掛的時候才照那時的清單建。
    if (_later != _Later.none) return;
    final latest = _next ?? _shown;
    final (view, order) = latest.view;
    if (view == widget.view &&
        (order == widget.order || _next == null && _offset > 0)) {
      // 沒換看法，資料自己變短（整理、刪除、同步進來的）也一樣不能留白。
      if (identical(latest, _shown)) _position?.stopAtEnd();
      _build(latest..view = _view);
    } else if (_next != null ||
        _shown.view.$1 is _Blank ||
        (_position?.isScrollingNotifier.value ?? false)) {
      // 清單還在動：接下來每一格都要建露出來的列，延後只會多擠一份進去。
      _prepare();
    } else {
      _prepareLater();
    }
  }

  /// 畫面上那份捲到哪裡。
  double get _offset {
    final controller = _shown.controller;
    return controller.hasClients ? controller.offset : 0;
  }

  _LayerPosition? get _position => _positionOf(_shown);

  static _LayerPosition? _positionOf(_Layer layer) {
    final controller = layer.controller;
    return controller.hasClients ? controller.position as _LayerPosition : null;
  }

  /// 底下備著的那份跟著捲到這裡（[_LayerPosition.travelled]）。
  double _followed = 0;

  /// 畫面上那份捲動時，底下備著的跟著捲：換上的那一刻就在它捲到的地方。
  void _follow() {
    final next = _next;
    final travelled = _position?.travelled;
    if (next == null || travelled == null || travelled == _followed) return;
    if (next.from == 0) next.rowExtent.measure();
    _positionOf(next)?.follow(travelled - _followed);
    _followed = travelled;
  }

  /// 按著清單的手指有幾根。
  int _touches = 0;

  /// 這一格有手指放開。
  bool _lifted = false;

  void _lift() {
    if (!_lifted) {
      _lifted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _lifted = false);
    }
    if (--_touches > 0 || _held.isEmpty) return;
    // 這一次放開還要傳給拖動的手勢，傳完才拿掉。
    scheduleMicrotask(() {
      if (!mounted || _touches > 0) return;
      setState(() {
        _held
          ..forEach(_retire)
          ..clear();
        _grip = null;
      });
    });
  }

  /// 不另外排，畫面上這一份直接換成現在的看法。
  void _update() {
    _retire(_next);
    _next = null;
    _position?.stopAtEnd();
    _build(_shown..view = _view);
  }

  _Later _later = _Later.none;

  /// 換看法的這一格頁面自己也要重建（篩選、頁首、清除鈕），底下那份下一格建畫面時
  /// 才掛：那時這一格捲到哪裡已經算好。最久等多久還是從這一格算起。已經在備的
  /// （一直打字）馬上重排，不再往後延。
  void _prepareLater() {
    _later = _Later.waiting;
    final since = SchedulerBinding.instance.currentFrameTimeStamp;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _later != _Later.waiting) return;
      setState(() => _later = _Later.due);
      _since = since;
    });
  }

  /// 哪一格換的看法（[_prepareLater]）。
  Duration? _since;

  /// 在底下排好現在的看法，排好就換上。
  void _prepare() {
    final since = _next?.reveal?.since ?? _since;
    _later = _Later.none;
    _since = null;
    _retire(_next);
    final from = math.max(0.0, _offset);
    _followed = _position?.travelled ?? 0;
    final reveal = CoverReveal(
      CoverWait.brief,
      perFrame: from > 0 ? 2 : 1,
      // 第一份留白，沒有舊的可以看，照一幀一列建完。
      within: _shown.view.$1 is _Blank ? null : ListSwap.longestWait,
      since: since,
    );
    final next = _next = _build(
      _Layer(
        _view,
        reveal: reveal,
        from: from,
        rowExtent: _shown.rowExtent.value,
      ),
    );
    unawaited(reveal.settle().whenComplete(() => _swapNextFrame(next)));
  }

  /// 等到下一格、慣性先走完這一格才換，接過去的速度中間不停一格。
  ///
  /// 剛好在那一格放手的話再晚一格：清單這一格才開始滑，還沒走就換掉，等於停了
  /// 一格。畫完才排下一格的，排在它的慣性後面。
  void _swapNextFrame(_Layer next) {
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      if (!mounted || !identical(_next, next)) return;
      if (!_lifted) return _swapTo(next);
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _swapNextFrame(next),
      );
    });
  }

  void _swapTo(_Layer next) {
    final position = _position;
    setState(() {
      // 手指按著還沒拖（可能正要長按、滑開那一列），或程式正在捲：換掉整份會
      // 斷掉，留在捲到的地方直接更新。
      final dragged = _touches > 0 && (position?.dragged ?? false);
      if (!dragged &&
          (_touches > 0 ||
              position != null &&
                  position.isScrollingNotifier.value &&
                  !position.coasting)) {
        return _update();
      }
      if (dragged) {
        _grip = _touchable;
        _shown.controller
          ..primary = null
          ..removeListener(_follow);
        _held.add(_shown);
      } else {
        _retire(_shown);
      }
      _shown = next;
      next.controller
        ..preparing = false
        ..primary = _primary
        ..addListener(_follow);
      _next = null;
      if (position != null) _positionOf(next)?.carryOn(position);
    });
    widget.onSwapped?.call();
  }

  _Layer _build(_Layer layer) {
    final builder = widget.builder;
    final content = Builder(
      builder: (context) => builder(context, layer.controller),
    );
    final reveal = layer.reveal;
    layer.child = ListRowExtentScope(
      rowExtent: layer.rowExtent,
      child: _Paced(
        paced: reveal != null,
        child: reveal == null
            ? content
            : CoverRevealScope(reveal: reveal, child: content),
      ),
    );
    return layer;
  }

  /// 清單從畫面上拿掉之後才放掉它的 controller。
  void _retire(_Layer? layer) {
    if (layer == null) return;
    layer.controller
      ..primary = null
      ..removeListener(_follow);
    WidgetsBinding.instance.addPostFrameCallback((_) => layer.dispose());
  }

  @override
  void dispose() {
    for (final layer in [_shown, ?_next, ..._held]) {
      layer.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_later == _Later.due) _prepare();
    return Listener(
      onPointerDown: (_) => _touches++,
      onPointerUp: (_) => _lift(),
      onPointerCancel: (_) => _lift(),
      child: Stack(
        fit: StackFit.expand,
        children: [
          for (final layer in [?_next, ..._held, _shown])
            _TouchedWhen(
              key: layer.key,
              touched: () => identical(layer, _touchable),
              child: ExcludeSemantics(
                excluding: !identical(layer, _shown),
                child: PaintedWhen(
                  shown: identical(layer, _shown),
                  child: layer.child,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 底下那份什麼時候掛（`_prepareLater`）。
enum _Later { none, waiting, due }

/// 手指碰到的那一刻才問 [touched]，接不接這根手指。
class _TouchedWhen extends SingleChildRenderObjectWidget {
  const _TouchedWhen({super.key, required this.touched, required super.child});

  final ValueGetter<bool> touched;

  @override
  _RenderTouchedWhen createRenderObject(BuildContext context) =>
      _RenderTouchedWhen(touched);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTouchedWhen renderObject,
  ) {
    renderObject.touched = touched;
  }
}

class _RenderTouchedWhen extends RenderProxyBox {
  _RenderTouchedWhen(this.touched);

  ValueGetter<bool> touched;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      touched() && super.hitTest(result, position: position);
}

/// 這一份是不是先在底下一幀一列地建。
class _Paced extends InheritedWidget {
  const _Paced({required this.paced, required super.child});

  final bool paced;

  @override
  bool updateShouldNotify(_Paced oldWidget) => paced != oldWidget.paced;
}

/// 清單進場時已經逐列排隊的列（`GroupedListView`）：進場照原本的排，只有換
/// 看法時才在這裡排隊。
class ListSwapSlot extends StatelessWidget {
  const ListSwapSlot({
    super.key,
    required this.placeholderBuilder,
    required this.child,
  });

  /// 還沒輪到、高度要準時佔位（[CoverRevealSlot.placeholderBuilder]）。
  final WidgetBuilder placeholderBuilder;
  final Widget child;

  /// 還沒輪到的列的佔位。換看法時能不能照原本那一份的平均列高佔，看
  /// [ListRowExtent.rough]：這一份還在底下，每一列都建好才換上，照字排出真正的
  /// 高度，第一格要把整個畫面的列都排過一遍。其餘照 [exact] 佔真正的高度。
  static Widget placeholder(BuildContext context, WidgetBuilder exact) {
    final rowExtent = ListRowExtent.maybeOf(context);
    if (rowExtent == null || !rowExtent.rough || rowExtent.value <= 0) {
      return exact(context);
    }
    final height = rowExtent.value;
    return ListenableBuilder(
      listenable: rowExtent,
      builder: (context, _) =>
          rowExtent.rough ? SizedBox(height: height) : exact(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    final paced =
        context.dependOnInheritedWidgetOfExactType<_Paced>()?.paced ?? false;
    if (!paced) return child;
    return CoverRevealSlot(
      placeholderBuilder: (context) => placeholder(context, placeholderBuilder),
      child: child,
    );
  }
}
