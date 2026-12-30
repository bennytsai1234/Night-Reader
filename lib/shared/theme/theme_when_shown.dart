import 'package:flutter/cupertino.dart' show CupertinoTheme, CupertinoThemeData;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';

import '../navigation/still_work.dart';
import 'app_tokens.dart';
import 'theme_cover.dart';

/// 換配色或書名的繁簡時，看不見的頁面先留著舊的，等畫面靜止再一頁一幀補換。
///
/// 換配色會讓每個讀主題的元件重建，換繁簡會讓每個書名重新轉換、排字。被別的頁面蓋住的頁、沒在畫面上的分頁也
/// 一起重建的話，全擠在點下去的那一幀（ADR 0037 策略一：重的工作放在靜止時）。
///
/// 看不看得見只問 [TickerMode]：被不透明頁面完全蓋住的頁，Overlay 會關掉它；
/// 沒露出來的分頁由主頁關掉。頁面只要要露出來（返回、右滑返回剛開始、切分頁、
/// 左右滑動分頁），它在同一幀打開，這裡也在同一幀、畫出來之前換上現在的樣子，
/// 所以不會有一幀看到舊的。補換只是提早做，沒輪到時也是同一幀換上；差在自己
/// 漸變的元件（沒指定顏色的字、圖示鈕、開關）會從舊色漸變過來，所以上層頁有一直
/// 在播的動畫時也只等 [AppMotion.latencySettle]。
///
/// 頁面裡重的部分（書卡、清單的列）各自再包一層：輪到這一頁時只換骨幹，還看
/// 不見的裡層留著舊的、自己排隊，一幀換一塊。露出來時還沒輪到的每一層都在同一
/// 幀換上。換好的裡層也先畫好：看不見的頁面不會畫，不先畫的話，新顏色要等露
/// 出來那一幀整頁一起畫。
///
/// 看得見的頁面裡也用得到（[batch]）：換配色的蓋圖整張蓋著時，一頁分幾批換，
/// 一格一批（[ThemeCover]）。這時看不看得見只問蓋圖：圓等每一批都換完才開始
/// 暈開，沒有蓋圖就馬上換。頁面自己被蓋住時，它和其他裡層一樣排隊。
class ThemeWhenShown extends StatefulWidget {
  const ThemeWhenShown({super.key, required this.child}) : batch = null;

  /// 頁面裡的一塊，蓋圖蓋著時第 [batch] 批（從 1 起）才換。等的時候外面傳進來
  /// 的內容也是舊的，所以按了就換配色的控件要自己聽它的值（Selector），不能
  /// 靠頁面傳：剛拖完的選取塊會彈回舊的那一段，緊接著的下一次點擊也會照舊值算。
  const ThemeWhenShown.batch(int this.batch, {super.key, required this.child});

  /// 頁面自己最多分幾批；浮在頁面上的（選單）排在後面一批。
  static const int pageBatches = 3;

  final Widget child;
  final int? batch;

  /// [context] 所在頁面留著配色的那幾層的外面；沒有就是 [context] 自己。
  ///
  /// 彈出層會把打開處到 Navigator 之間的主題複製一份定住，複製到這一層的話，
  /// 開著時系統換深淺就不跟著換，所以從這裡打開（`PopupOrigin`）。
  static BuildContext outsideOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_Outside>()?.context ?? context;

  /// [context] 所在的這一塊還留著舊配色，等著輪到。自己聽設定、又只拿來畫顏色的
  /// 內容（風格卡上的強調色）等這裡變回 false 再換，才不會全擠在點下去的那一格。
  static bool waitingOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Outside>()?.waiting ?? false;

  @override
  State<ThemeWhenShown> createState() => _ThemeWhenShownState();
}

/// 記住最外面那一層 [ThemeWhenShown] 的位置，與最近的那一層是不是還留著舊配色。
class _Outside extends InheritedWidget {
  const _Outside({
    required this.context,
    required this.waiting,
    required super.child,
  });

  final BuildContext context;
  final bool waiting;

  @override
  bool updateShouldNotify(_Outside oldWidget) => waiting != oldWidget.waiting;
}

class _ThemeWhenShownState extends State<ThemeWhenShown> {
  /// 這一頁現在用的配色與內容。
  ThemeData? _theme;
  late CupertinoThemeData _cupertino;
  late DefaultSelectionStyle _selection;

  /// 這一頁現在照哪一次的繁簡（[ChineseDisplayLook]）。
  Object? _chinese;
  late Widget _child;

  /// 輪到這一頁補換（[StillWork]）。
  bool _due = false;

  void _catchUp() => setState(() => _due = true);

  /// 還留著舊的配色，等著換。
  bool _waiting = false;

  /// 這一頁看不看得見。蓋住和露出是每次換頁都有的事：手上沒有還沒換的，就只
  /// 記下來，不重建（每張書卡都包一層，一起重建會擠在換頁那一幀）。
  ValueListenable<TickerModeData>? _tickers;
  bool get _covered => !_tickers!.value.enabled;

  /// 裡層（書卡、清單的一列）所在的圖層：往外找到的第一個，書架上是整份清單的
  /// 視窗，不是書卡自己的。先畫它時，剛換好的那張跟著畫到；沒變的書卡各有自己
  /// 的圖層，不會重畫。再往外就是整頁的（或自己就是最外層）是 null：先畫它等於
  /// 每換一塊就把整頁重畫一次。
  RenderObject? get _ownLayer {
    final page = context
        .findAncestorStateOfType<_ThemeWhenShownState>()
        ?.context
        .findRenderObject();
    if (page == null) return null;
    var piece = context.findRenderObject();
    while (piece != null && piece != page && !piece.isRepaintBoundary) {
      piece = piece.parent;
    }
    return piece == page ? null : piece;
  }

  /// 這一塊在看不見時換好了：排隊先畫好，露出來那一幀直接拿來用。
  void _queuePaint(Duration _) {
    if (mounted && _ownLayer != null) {
      StillWork.instance.add(_paintAhead, settled: true);
    }
  }

  void _paintAhead() {
    // 還有東西等著排版時不能畫；已經露出來的由那一幀自己畫。
    if (SchedulerBinding.instance.hasScheduledFrame || !_covered) return;
    final layer = _ownLayer;
    if (layer == null) return;
    layer.markNeedsPaint();
    PaintingContext.repaintCompositedChild(layer, debugAlsoPaintedParent: true);
  }

  /// 上一幀這一頁看不看得見。
  bool _wasCovered = false;

  void _onCoveredChanged() {
    if (_waiting) return setState(() {});
    // 同一幀裡也換了配色的話，還要知道原本是蓋住的（[_finishFades]）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _wasCovered = _covered;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickers = TickerMode.getValuesNotifier(context);
    if (tickers == _tickers) return;
    _tickers?.removeListener(_onCoveredChanged);
    _tickers = tickers..addListener(_onCoveredChanged);
  }

  /// 這一幀剛換上，畫完會停掉整層的漸變（[_finishFades]）。
  bool _finishing = false;

  /// 外面有一層也在這一幀換上：它停漸變時連這一層一起走過，不必各走一次。
  bool get _finishedOutside {
    var outer = context.findAncestorStateOfType<_ThemeWhenShownState>();
    while (outer != null && !outer._finishing) {
      outer = outer.context.findAncestorStateOfType<_ThemeWhenShownState>();
    }
    return outer != null;
  }

  /// 自己漸變的元件（[Material] 的預設字色、圖示鈕、開關…）換了顏色才開始漸變：
  /// 看不見時補換，動畫停著、要等露出來才走；還沒補就露出來、換了配色同一格就
  /// 打開，也是從舊色走起。
  /// 補換完直接停到新色；同一個元件一起在變的大小、位置照樣慢慢變，露出來那一格
  /// 剛好改了資料時，該播的動畫都還在。外層停好之後裡面的才跟著換色、開始漸變，
  /// 所以下一幀再找一次。
  void _finishFades([int passes = 3]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _finishing = false;
      if (!mounted) return;
      var found = false;
      void visit(Element element) {
        // 補換之前就播到一半的不是在換色，照樣留著。
        if (element
            case StatefulElement(
              state: final ImplicitlyAnimatedWidgetState state &&
                  ImplicitlyAnimatedWidgetState(
                    animation: CurvedAnimation(
                      parent: final AnimationController fade,
                    ),
                  ),
            )
            when fade.isAnimating &&
                fade.value == fade.lowerBound &&
                _finishColors(state)) {
          element.markNeedsBuild();
          found = true;
        }
        element.visitChildren(visit);
      }

      context.visitChildElements(visit);
      if (found && passes > 1) _finishFades(passes - 1);
    });
  }

  /// 把 [state] 只換顏色的那幾段停到新色；有這種的才傳回 true。
  static bool _finishColors(ImplicitlyAnimatedWidgetState state) {
    var found = false;
    // 只有這裡問得到它在漸變哪些東西；原樣傳回去就什麼都沒改。
    // ignore: invalid_use_of_protected_member
    state.forEachTween((tween, _, _) {
      if (tween != null && tween.begin != tween.end && _onlyColors(tween)) {
        tween.begin = tween.end;
        found = true;
      }
      return tween;
    });
    return found;
  }

  static bool _onlyColors(Tween<dynamic> tween) => switch (tween) {
    Tween<Color?>(end: _?) || ThemeDataTween(end: _?) => true,
    TextStyleTween(:final begin?, :final end?) =>
      begin.compareTo(end) != RenderComparison.layout,
    ShapeBorderTween(
      begin: final OutlinedBorder begin,
      end: final OutlinedBorder end,
    ) =>
      begin.dimensions == end.dimensions &&
          begin.copyWith(side: end.side) == end,
    DecorationTween(
      begin: final BoxDecoration begin,
      end: final BoxDecoration end,
    ) =>
      begin.padding == end.padding &&
          begin.borderRadius == end.borderRadius &&
          begin.shape == end.shape,
    _ => false,
  };

  @override
  void dispose() {
    _tickers?.removeListener(_onCoveredChanged);
    StillWork.instance
      ..remove(_catchUp)
      ..remove(_paintAhead);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [Theme] 的 Cupertino 配色取自上一層，不一起留著的話，每個讀主題的元件還是
    // 會跟著它重建。
    final cupertino = CupertinoTheme.of(context);
    // 選字的顏色也是：每一段字都會問它，[Theme] 沒指定時沿用 App 根部的。
    final selection = DefaultSelectionStyle.of(context);
    final chinese = ChineseDisplayLook.of(context);
    final batch = widget.batch;
    // 每次都問，換到別的蓋圖、或又放行一批時才會重建。
    final cover = batch == null ? null : ThemeCoverScope.of(context);
    final covered = _covered;
    // 都沒變時內容照常更新：推入一頁也會換掉底下那頁的外殼，不必為它補一幀。
    final waiting =
        _theme != null &&
        !_due &&
        (_theme != theme || _chinese != chinese) &&
        (covered || batch != null && (cover?.holds(batch) ?? false));
    if (!waiting) {
      if (_wasCovered &&
          _theme != null &&
          _theme != theme &&
          !_finishedOutside) {
        _finishing = true;
        _finishFades();
      }
      if (covered && _theme != null && _theme != theme) {
        WidgetsBinding.instance.addPostFrameCallback(_queuePaint);
      }
      _theme = theme;
      _chinese = chinese;
      _cupertino = cupertino;
      _selection = selection;
      // 換配色時 Navigator 會叫每一個路由重新產生頁面，不是 const 的頁面整頁
      // 重建，所以連內容一起留著。
      _child = widget.child;
      StillWork.instance.remove(_catchUp);
    } else if (covered) {
      StillWork.instance.add(_catchUp, atMost: AppMotion.latencySettle);
    }
    _due = false;
    _waiting = waiting;
    _wasCovered = covered;
    final look = _chinese;
    return _Outside(
      context: ThemeWhenShown.outsideOf(context),
      waiting: waiting,
      child: CupertinoTheme(
        data: _cupertino,
        child: DefaultSelectionStyle(
          selectionColor: _selection.selectionColor,
          cursorColor: _selection.cursorColor,
          mouseCursor: _selection.mouseCursor,
          child: Theme(
            data: _theme!,
            child: look == null
                ? _child
                : ChineseDisplayLook(look: look, child: _child),
          ),
        ),
      ),
    );
  }
}
