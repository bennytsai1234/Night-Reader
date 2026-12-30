import 'package:flutter/cupertino.dart' show CupertinoTheme, CupertinoThemeData;
import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';

import '../navigation/still_work.dart';
import 'app_tokens.dart';

/// 換配色或書名的繁簡時，看不見的頁面先留著舊的，等畫面靜止再一頁一幀補換。
///
/// 換配色會讓每個讀主題的元件重建，換繁簡會讓每個書名重新轉換、排字。被別的頁面蓋住的頁、沒在畫面上的分頁也
/// 一起重建的話，全擠在點下去的那一幀（ADR 0037 策略一：重的工作放在靜止時）。
///
/// 看不看得見只問 [TickerMode]：被不透明頁面完全蓋住的頁，Overlay 會關掉它；
/// 沒露出來的分頁由主頁關掉。頁面只要要露出來（返回、右滑返回剛開始、切分頁、
/// 左右滑動分頁），它在同一幀打開，這裡也在同一幀、畫出來之前換上現在的樣子，
/// 所以不會有一幀看到舊的。補換只是提早做，沒輪到時也是同一幀換上；差在沒指定
/// 顏色的字會從舊色漸變過來（[Material] 的預設字色），所以上層頁有一直在播的
/// 動畫時也只等 [AppMotion.latencySettle]。
class ThemeWhenShown extends StatefulWidget {
  const ThemeWhenShown({super.key, required this.child});

  final Widget child;

  /// [context] 所在頁面留著配色的那幾層的外面；沒有就是 [context] 自己。
  ///
  /// 彈出層會把打開處到 Navigator 之間的主題複製一份定住，複製到這一層的話，
  /// 開著時系統換深淺就不跟著換，所以從這裡打開（`PopupOrigin`）。
  static BuildContext outsideOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_Outside>()?.context ?? context;

  @override
  State<ThemeWhenShown> createState() => _ThemeWhenShownState();
}

/// 記住最外面那一層 [ThemeWhenShown] 的位置。
class _Outside extends InheritedWidget {
  const _Outside({required this.context, required super.child});

  final BuildContext context;

  @override
  bool updateShouldNotify(_Outside oldWidget) => false;
}

class _ThemeWhenShownState extends State<ThemeWhenShown> {
  /// 這一頁現在用的配色與內容。
  ThemeData? _theme;
  late CupertinoThemeData _cupertino;

  /// 這一頁現在照哪一次的繁簡（[ChineseDisplayLook]）。
  Object? _chinese;
  late Widget _child;

  /// 輪到這一頁補換（[StillWork]）。
  bool _due = false;

  void _catchUp() {
    setState(() => _due = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.visitChildElements(_finishTextFade);
    });
  }

  /// [Material] 的預設字色換了會漸變，看不見的頁面動畫停著、要等露出來才算：
  /// 返回的第一幀會是舊色。趁看不見先停到新色。
  static void _finishTextFade(Element element) {
    if (element
        case StatefulElement(
          widget: AnimatedDefaultTextStyle(),
          state: ImplicitlyAnimatedWidgetState(
            animation: CurvedAnimation(parent: final AnimationController fade),
          ),
        )
        when fade.isAnimating) {
      fade.value = fade.upperBound;
    }
    element.visitChildren(_finishTextFade);
  }

  @override
  void dispose() {
    StillWork.instance.remove(_catchUp);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // [Theme] 的 Cupertino 配色取自上一層，不一起留著的話，每個讀主題的元件還是
    // 會跟著它重建。
    final cupertino = CupertinoTheme.of(context);
    final chinese = ChineseDisplayLook.of(context);
    final shown = TickerMode.valuesOf(context).enabled;
    // 都沒變時內容照常更新：推入一頁也會換掉底下那頁的外殼，不必為它補一幀。
    if (_theme == null ||
        shown ||
        _due ||
        (_theme == theme && _chinese == chinese)) {
      _theme = theme;
      _chinese = chinese;
      _cupertino = cupertino;
      // 換配色時 Navigator 會叫每一個路由重新產生頁面，不是 const 的頁面整頁
      // 重建，所以連內容一起留著。
      _child = widget.child;
      StillWork.instance.remove(_catchUp);
    } else {
      StillWork.instance.add(_catchUp, atMost: AppMotion.latencySettle);
    }
    _due = false;
    final look = _chinese;
    return _Outside(
      context: ThemeWhenShown.outsideOf(context),
      child: CupertinoTheme(
        data: _cupertino,
        child: Theme(
          data: _theme!,
          child: look == null
              ? _child
              : ChineseDisplayLook(look: look, child: _child),
        ),
      ),
    );
  }
}
