import 'dart:async';
import 'dart:collection';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../theme/app_tokens.dart';

/// 換場前怎麼等封面（[SkeletonSwitcher.waitForCovers]）。
enum CoverWait {
  /// 畫面上的封面（網路的也算）最多等 [AppMotion.revealCoverWait]，還沒好的
  /// 換場後各自淡入：發現的書單、分組清單、書源管理。
  brief,

  /// 手機裡已經有的封面全部畫得出來才換場，不設時間上限；要上網抓的網路
  /// 封面不等：開 App 的書架（ADR 0031）。
  onDevice,
}

/// 骨架換成內容前，等內容建好、裡面的封面畫得出來（[SkeletonSwitcher.waitForCovers]）。
///
/// 內容先在骨架底下以全透明建好。較重的一塊（一張書卡，[CoverRevealSlot]）
/// 排隊，一幀只建一塊：整頁擠在同一幀建完，骨架的呼吸會頓一下（ADR 0018）。
/// 裡面的封面（`BookCoverWidget`）解碼前 [add]、解碼好、失敗或不再顯示時
/// [remove]（[CoverWait.onDevice] 時要上網抓的封面不登記）。[settle] 等排隊的
/// 都建好，再照 [wait] 等登記的封面，整頁連同封面一次換場。
/// [CoverWait.onDevice] 不設時間上限：每一個登記都一定會以解碼好、失敗或
/// 拆掉結束。等待中解碼好的封面直接顯示，不另外淡入。
///
/// [paced] 為 false 時不排隊，每一塊一出現就建：畫面靜止時用（開 App 的
/// 書架在骨架收住呼吸之後準備，ADR 0031），那幾格多重都看不出來，不必分到
/// 動畫的每一格。
///
/// 等待結束時不通知底下的元件：各自下次重建（例如封面解碼好）時才看到
/// 已經不在等待中，結果一樣；一起通知會讓整頁的書卡與封面擠在同一幀重建。
class CoverReveal {
  CoverReveal(
    this.wait, {
    this.paced = true,
    this.perFrame = 1,
    this.within,
    this.since,
  });

  final CoverWait wait;

  /// 一幀只建一塊，見 [CoverReveal]。
  final bool paced;

  /// 一幀建幾塊，見 [SkeletonSwitcher.slotsPerFrame]。
  final int perFrame;

  /// 從 [since] 起排隊最久多久，到了就把剩下的在同一幀建完；null 是不限。
  final Duration? within;

  /// [within] 到了：之後才排進來的（清單還在捲）直接建，不然永遠等不完。
  bool _late = false;

  /// 從哪一幀開始算 [within]；沒給就是第一塊排進來的那一幀。
  Duration? since;

  final Set<Object> _pending = {};
  Completer<void>? _drained;
  bool _waiting = true;

  /// 排隊等著建的塊，照排進來的順序；還沒輪到就不再需要的（捲遠了被清單回收）
  /// 直接拿掉，不佔一幀。
  final LinkedHashMap<Object, VoidCallback> _steps = LinkedHashMap();

  /// 已經登記在這一幀畫完時放行。
  bool _granting = false;

  /// 排進來、還沒真的建好的塊數，包括已經放行、下一幀才建的。
  int _unbuilt = 0;
  Completer<void>? _allBuilt;

  /// 還在等封面；結束後新解碼的封面照常各自淡入。
  bool get waiting => _waiting;

  /// 登記一張還畫不出來的封面；[cover] 是那一張封面自己（同一張重複登記
  /// 只算一次，同一個來源的兩張封面各算各的）。
  void add(Object cover) {
    if (_waiting) _pending.add(cover);
  }

  /// [cover] 畫得出來了、失敗了，或不再顯示。
  void remove(Object cover) {
    if (!_pending.remove(cover) || _pending.isNotEmpty) return;
    _drained?.complete();
    _drained = null;
  }

  /// 排 [slot] 這一塊等著建，輪到時呼叫 [build]（之後那一幀才真的建）；建好
  /// 或不再需要時由它呼叫 [_slotDone]。
  void _queueBuild(Object slot, VoidCallback build) {
    _unbuilt++;
    _steps[slot] = build;
    _grantNext();
  }

  void _slotDone(Object slot) {
    _steps.remove(slot);
    if (_unbuilt == 0) return;
    _unbuilt--;
    if (_unbuilt > 0) return;
    _allBuilt?.complete();
    _allBuilt = null;
  }

  /// 每一幀畫完放行 [perFrame] 塊，預設一塊：一塊書卡在電腦的 debug 模式
  /// 約 3ms，一幀一塊放得下；整頁一起建要 40ms 以上（`test/frame_budget/`）。
  void _grantNext() {
    if (_granting) return;
    _granting = true;
    SchedulerBinding.instance.addPostFrameCallback((now) {
      _granting = false;
      final start = since ??= now;
      _late = within != null && now - start >= within!;
      for (final slot
          in _steps.keys.take(_late ? _steps.length : perFrame).toList()) {
        _steps.remove(slot)?.call();
      }
      if (_steps.isNotEmpty) _grantNext();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 等這一幀建好內容；排隊的一塊塊建完、封面都登記過，再等到登記的封面
  /// 都畫得出來（或失敗、拆掉）；[CoverWait.brief] 最多等
  /// [AppMotion.revealCoverWait]。排隊的不算在逾時裡：沒建完就換場會露出
  /// 空格。
  Future<void> settle() async {
    await SchedulerBinding.instance.endOfFrame;
    // 看的是「還沒建好」而不是「還在排隊」：最後一塊放行後下一幀才建，它的
    // 封面那時才登記。這一塊建好的那一幀，封面在同一個 build 裡登記，接下
    // 來的封面等待照樣等它。塊裡還有塊（清單裡的書卡）時，外層建好的瞬間
    // 數到零，裡面的塊在同一個 build 裡才排進來：醒來再數一次。
    while (_unbuilt > 0) {
      await (_allBuilt ??= Completer<void>()).future;
    }
    if (_pending.isNotEmpty) {
      final drained = (_drained = Completer<void>()).future;
      await switch (wait) {
        CoverWait.brief => drained.timeout(
          AppMotion.revealCoverWait,
          onTimeout: () {},
        ),
        CoverWait.onDevice => drained,
      };
    }
    _waiting = false;
    _pending.clear();
  }
}

/// 把 [CoverReveal] 交給底下的封面。
class CoverRevealScope extends InheritedWidget {
  const CoverRevealScope({
    super.key,
    required this.reveal,
    required super.child,
  });

  final CoverReveal reveal;

  /// 還在等待中的 [CoverReveal]；不在等待中或不在範圍內時為 null。換了一輪
  /// 等待時依賴的元件會重建；等待結束不會（見 [CoverReveal]）。
  static CoverReveal? waitingOf(BuildContext context) {
    final reveal = context
        .dependOnInheritedWidgetOfExactType<CoverRevealScope>()
        ?.reveal;
    return reveal != null && reveal.waiting ? reveal : null;
  }

  @override
  bool updateShouldNotify(CoverRevealScope oldWidget) =>
      !identical(reveal, oldWidget.reveal);
}

/// 骨架底下等著換場的內容裡較重的一塊（一張書卡）：輪到才建 [child]，之前
/// 畫 [placeholder]（和 [child] 一樣大，版面不變）。不在等待中（換場之後、
/// 捲動時才建的）直接建。
class CoverRevealSlot extends StatefulWidget {
  const CoverRevealSlot({
    super.key,
    this.placeholder = const SizedBox.shrink(),
    this.placeholderBuilder,
    required this.child,
  });

  final Widget placeholder;

  /// 給了就用它畫 [placeholder]：只有還沒輪到、真的要畫佔位的那一格才呼叫。
  /// 佔位的大小要排版才算得出來（照真實內容算列高）時用它，已經建好的列、
  /// 整頁重建時都不用再算一次（ADR 0018）。
  final WidgetBuilder? placeholderBuilder;

  final Widget child;

  @override
  State<CoverRevealSlot> createState() => _CoverRevealSlotState();
}

class _CoverRevealSlotState extends State<CoverRevealSlot> {
  bool _granted = false;
  CoverReveal? _queuedOn;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_granted) return;
    final reveal = CoverRevealScope.waitingOf(context);
    if (reveal != null && identical(_queuedOn, reveal)) return;
    // 換了一輪等待（重新載入）或等待結束：舊的那一輪不再等這一塊，它排著的
    // 這一塊一律作廢（建之前都核對還是不是這一輪的）。
    _release();
    if (reveal == null || !reveal.paced || reveal._late) {
      _granted = true;
      return;
    }
    _queuedOn = reveal;
    reveal._queueBuild(this, () {
      if (mounted && identical(_queuedOn, reveal)) {
        setState(() => _granted = true);
      }
    });
  }

  /// 告訴排隊的那一輪這一塊建好了，或不再需要。
  void _release() {
    final reveal = _queuedOn;
    _queuedOn = null;
    reveal?._slotDone(this);
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_granted) {
      return widget.placeholderBuilder?.call(context) ?? widget.placeholder;
    }
    _release();
    return widget.child;
  }
}
