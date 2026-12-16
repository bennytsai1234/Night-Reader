import 'dart:async';
import 'dart:math' as math;

import 'package:clock/clock.dart';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

typedef NoticeAction = ({String label, VoidCallback onPressed});

/// 一個 ScaffoldMessenger 只有一條提示。換頁沿用同一份，另開的視窗各自獨立。
final class AppNotice {
  AppNotice._(this._host);

  static final _hosts = Expando<AppNotice>();
  static const duration = Duration(seconds: 4);
  static const _progressLimit = Duration(seconds: 30);
  static const _syncDuration = Duration(seconds: 6);

  static AppNotice of(BuildContext context) =>
      _for(ScaffoldMessenger.of(context));
  static AppNotice? maybeOf(BuildContext context) {
    final host = ScaffoldMessenger.maybeOf(context);
    return host == null ? null : _for(host);
  }

  static AppNotice _for(ScaffoldMessengerState host) =>
      _hosts[host] ??= AppNotice._(host);

  final ScaffoldMessengerState _host;
  NoticeHandle? _current;
  // 提示顯示後才按下、沒拖動就放開的指頭，放開時收起按下那時的提示。
  final _taps = <int, ({NoticeHandle notice, Offset down, Duration at})>{};
  // 畫在畫面上的提示有幾份；有才聽指頭，跟著提示元件掛上、拆掉。
  int _frameCount = 0;
  // 不同來源的復原都要能按到。等候中的一般訊息只留最新一則。
  final _undos = <NoticeHandle>[];
  NoticeHandle? _waiting;
  NoticeHandle? _resume;

  NoticeHandle show(String message, {NoticeAction? action}) =>
      _offer(NoticeHandle._(this, message, action: action));

  /// ADR 0039：文字、漫畫還在原處才補回「跳過去」。移動時由頁面關掉這一則。
  NoticeHandle syncHint(
    String message, {
    required NoticeAction action,
    required bool resume,
  }) => _offer(
    NoticeHandle._(this, message, action: action, sync: true, resume: resume),
  );

  ProgressNotice progress(String message) {
    final notice = ProgressNotice._(this, message);
    _offer(notice);
    return notice;
  }

  NoticeHandle _offer(NoticeHandle next) {
    if (!_host.mounted) return next;
    final current = _current;
    if (current?.undo != null && current!.undo != next.undo) {
      if (next.undo != null) {
        _undos.add(next);
      } else {
        _defer(_waiting);
        _waiting = next;
      }
      return next;
    }
    _defer(current);
    if (current != null) _host.removeCurrentSnackBar();
    _present(next);
    return next;
  }

  void _defer(NoticeHandle? notice) {
    if (notice != null &&
        notice.resume &&
        !notice._closing &&
        (notice == _waiting || notice.visible)) {
      _resume = notice;
    }
  }

  void _present(NoticeHandle notice) {
    notice._animation = null;
    _current = notice;
    final progress = notice is ProgressNotice;
    final controller = _host.showSnackBar(
      SnackBar(
        padding: EdgeInsets.zero,
        // 底色由 [_NoticeFrame] 照提示浮在哪一層上畫，圓角照長條的外形裁。
        backgroundColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        content: Builder(
          builder: (context) {
            // 原生逾時會先退場，closed 要到動畫結束才通知。
            notice._animation = context
                .findAncestorWidgetOfExactType<SnackBar>()
                ?.animation;
            return _NoticeFrame(
              notice: notice,
              child: progress
                  ? _ProgressText(notice)
                  : _NoticeContent(notice, notice.message, notice.action),
            );
          },
        ),
        persist: false,
        dismissDirection: DismissDirection.down,
        // 原生倒數不能在換字時重設。留足最後一刻回來的結果也能看完的時間。
        duration: progress
            ? _progressLimit + duration
            : notice.sync
            ? _syncDuration
            : duration,
      ),
    );
    unawaited(
      controller.closed.then((_) {
        if (_current != notice || notice._controller != controller) return;
        _current = null;
        notice._animation = null;
        notice.undo?._release(notice);
        if (!_host.mounted) return;
        if (_undos.isNotEmpty) {
          _present(_undos.removeAt(0));
        } else if (_waiting case final pending?) {
          _waiting = null;
          _present(pending);
        } else if (_resume case final hint?) {
          _resume = null;
          _present(hint);
        }
      }),
    );
    notice._controller = controller;
  }

  void _frameAttached() {
    if (_frameCount++ == 0) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    }
  }

  void _frameDetached() {
    if (--_frameCount == 0) {
      _taps.clear();
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    }
  }

  /// 點提示以外的地方就收起。只看原始的指頭事件，那一下照常交給底下的頁面；
  /// 拖動（門檻照裝置）、捲動與長按不算。只算提示已經畫出來之後的按下：讓
  /// 提示出現的那一下（含按下當刻就叫出的）不會收掉它。
  void _onPointer(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        final notice = _current;
        if (notice == null ||
            !notice.visible ||
            notice._frames.isEmpty ||
            _hitsNotice(event)) {
          return;
        }
        _taps[event.pointer] = (
          notice: notice,
          down: event.position,
          at: event.timeStamp,
        );
      case PointerMoveEvent():
        final tap = _taps[event.pointer];
        if (tap != null && _moved(event, tap.down)) _taps.remove(event.pointer);
      case PointerUpEvent():
        final tap = _taps.remove(event.pointer);
        if (tap == null ||
            _moved(event, tap.down) ||
            event.timeStamp - tap.at >= kLongPressTimeout) {
          return;
        }
        // 等那一下的點擊回呼跑完再收：連續刪除時新的「復原」先接上同一則，
        // 收掉的是按下時那一則（被換掉、等著補回的也不再補回）。
        scheduleMicrotask(() {
          if (_current == tap.notice) tap.notice.undo?._tappedAway(tap.notice);
          tap.notice.close();
        });
      case PointerCancelEvent():
        _taps.remove(event.pointer);
      default:
    }
  }

  static bool _moved(PointerEvent event, Offset down) {
    final view = WidgetsBinding.instance.platformDispatcher.view(
      id: event.viewId,
    );
    final settings = view == null ? null : DeviceGestureSettings.fromView(view);
    return (event.position - down).distance >
        computeHitSlop(event.kind, settings);
  }

  static bool _hitsNotice(PointerEvent event) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, event.position, event.viewId);
    return result.path.any((entry) => entry.target is _RenderNoticeFrame);
  }

  static SnackBarAction _button(
    NoticeHandle notice,
    NoticeAction action,
    Color color,
  ) => SnackBarAction(
    label: action.label,
    textColor: color,
    // Flutter 在按鈕回呼之後才收起舊提示。先讓它收，避免誤收回呼開的新提示。
    onPressed: () {
      if (!notice.visible) return;
      notice._closing = true;
      scheduleMicrotask(action.onPressed);
    },
  );

  void _close(NoticeHandle notice) {
    if (notice._closing) return;
    notice._closing = true;
    if (_resume == notice) _resume = null;
    if (_waiting == notice) _waiting = null;
    _undos.remove(notice);
    if (_current != notice) return;
    void hide() {
      if (_host.mounted && _current == notice) _host.hideCurrentSnackBar();
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      scheduleMicrotask(hide);
    } else {
      hide();
    }
  }
}

/// 只控制自己送出的提示，過期的回呼不會收掉後來的提示。
class NoticeHandle {
  NoticeHandle._(
    this._owner,
    this.message, {
    this.action,
    this.undo,
    this.sync = false,
    this.resume = false,
  });

  final AppNotice _owner;
  final String message;
  final NoticeAction? action;
  final UndoNotice? undo;
  final bool sync;
  final bool resume;
  bool _closing = false;
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _controller;

  Animation<double>? _animation;

  // 同一則提示畫在每個登記的 Scaffold 上（頁面、底部面板上的那一層）。
  final _frames = <_NoticeFrameState>{};

  bool get visible =>
      !_closing &&
      _owner._current == this &&
      (_animation?.isForwardOrCompleted ?? true);
  void close() => _owner._close(this);
}

/// 同一個來源連續做的動作，一次從最後一筆開始收回。
final class UndoNotice {
  NoticeHandle? _shown;
  DateTime? _mergeUntil;
  final _actions = <FutureOr<void> Function()>[];

  void show(
    BuildContext context, {
    required String Function(int count) message,
    required FutureOr<void> Function() undo,
  }) {
    final owner = AppNotice.maybeOf(context);
    if (owner == null) return;
    final previous = _shown;
    final waiting = previous == null ? -1 : owner._undos.indexOf(previous);
    final merging =
        previous != null &&
        (previous.visible ||
            waiting >= 0 ||
            (_mergeUntil?.isAfter(clock.now()) ?? false));
    _mergeUntil = null;
    if (!merging) _actions.clear();
    _actions.add(undo);
    final next = NoticeHandle._(
      owner,
      message(_actions.length),
      undo: this,
      action: (
        label: context.ui('復原'),
        onPressed: () => unawaited(_undo(owner)),
      ),
    );
    _shown = next;
    if (waiting >= 0) {
      owner._undos[waiting] = next;
    } else {
      owner._offer(next);
    }
  }

  void dismiss() {
    _shown?.close();
    _shown = null;
    _mergeUntil = null;
    _actions.clear();
  }

  /// 點別處收起時，原本還會留著的時間內同一個來源再做一次，仍合併進這一則
  /// 的「復原」（例如滑開下一列按刪除，存好才出提示）。
  void _tappedAway(NoticeHandle notice) {
    if (_shown == notice) _mergeUntil = clock.now().add(AppNotice.duration);
  }

  void _release(NoticeHandle notice) {
    if (_shown != notice || _mergeUntil != null) return;
    _shown = null;
    _actions.clear();
  }

  Future<void> _undo(AppNotice owner) async {
    final actions = _actions.reversed.toList();
    _shown = null;
    _mergeUntil = null;
    _actions.clear();
    for (final action in actions) {
      try {
        await action();
      } catch (error, stackTrace) {
        owner.show(failureMessage('復原', error, stackTrace));
      }
    }
  }
}

final class ProgressNotice extends NoticeHandle {
  ProgressNotice._(super.owner, super.message) : super._();
  final _result = ValueNotifier<({String message, NoticeAction? action})?>(
    null,
  );

  NoticeHandle? _replacement;

  @override
  void close() {
    super.close();
    _replacement?.close();
  }

  void finish(String message, {NoticeAction? action}) {
    if (_result.value != null) return;
    _result.value = (message: message, action: action);
    if (visible) return;
    if (_owner._waiting == this) _owner._waiting = null;
    _replacement = _owner.show(message, action: action);
  }
}

/// 進行中和結果各有自己的倒數。提示被換掉或頁面拆掉時跟著取消。
class _ProgressText extends StatefulWidget {
  const _ProgressText(this.notice);
  final ProgressNotice notice;

  @override
  State<_ProgressText> createState() => _ProgressTextState();
}

class _ProgressTextState extends State<_ProgressText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.notice._result.addListener(_finish);
    _startTimer();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer(
      widget.notice._result.value == null
          ? AppNotice._progressLimit
          : AppNotice.duration,
      widget.notice.close,
    );
  }

  void _finish() {
    _startTimer();
    setState(() {});
  }

  @override
  void dispose() {
    widget.notice._result.removeListener(_finish);
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.notice._result.value;
    final text = result?.message ?? widget.notice.message;
    return AnimatedSwitcher(
      duration: AppMotion.fade,
      switchInCurve: AppMotion.fadeCurve,
      switchOutCurve: AppMotion.fadeCurve,
      child: _NoticeContent(
        widget.notice,
        text,
        result?.action,
        key: ValueKey(result),
      ),
    );
  }
}

/// 一般、進行中與結果共用同一種長條。動作和訊息一起換，只有帶動作才畫分隔線。
class _NoticeContent extends StatelessWidget {
  const _NoticeContent(this.notice, this.message, this.action, {super.key});

  final NoticeHandle notice;
  final String message;
  final NoticeAction? action;

  static final _latin = RegExp(r'[A-Za-z]+');
  static final _han = RegExp(r'[㐀-鿿]');

  // 中英混排時把英文字母收小一級，計數和標點沿用中文大小。
  Widget _message() {
    if (!_han.hasMatch(message) || !_latin.hasMatch(message)) {
      return UiText(message);
    }
    final spans = <TextSpan>[];
    var start = 0;
    for (final word in _latin.allMatches(message)) {
      if (word.start > start) {
        spans.add(TextSpan(text: message.substring(start, word.start)));
      }
      spans.add(TextSpan(text: word[0], style: const TextStyle(fontSize: 14)));
      start = word.end;
    }
    if (start < message.length) {
      spans.add(TextSpan(text: message.substring(start)));
    }
    return UiText.rich(TextSpan(children: spans));
  }

  Widget _withAction(BuildContext context, Widget body, NoticeAction button) {
    final colors = NoticeSurface.of(context);
    final text = DefaultTextStyle.of(context).style;
    final separator = Color.alphaBlend(
      colors.foreground.withValues(alpha: 0.32),
      colors.background,
    );
    final style = TextButton.styleFrom(
      minimumSize: const Size(56, 44),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      textStyle: text.copyWith(
        fontSize: 14,
        height: 1.25,
        fontWeight: FontWeight.w600,
      ),
      // 只校正按鈕裡的字，整個點擊區仍對齊分隔線。
      foregroundBuilder: (_, _, child) => InkCentered(child: child!),
    );
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          Expanded(child: body),
          const SizedBox(width: AppSpacing.md),
          ColoredBox(
            color: separator,
            child: const SizedBox(width: 1, height: 18),
          ),
          // 放大字級時按鈕最多佔一半，兩邊各自換行。
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth / 2),
            child: TextButtonTheme(
              data: TextButtonThemeData(style: style),
              child: AppNotice._button(notice, button, colors.action),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: _message(),
    );
    final button = action;
    return Container(
      constraints: const BoxConstraints(minHeight: 46),
      alignment: AlignmentDirectional.centerStart,
      padding: EdgeInsetsDirectional.only(
        start: AppGrouped.margin,
        end: button == null ? AppGrouped.margin : AppSpacing.sm,
      ),
      child: button == null ? body : _withAction(context, body, button),
    );
  }
}

/// 底部提示浮在這一層上時的配色；沒有這一層、或 [colors] 是 null 時照 App
/// 主題（[AppChrome.notice]）。放在 [Scaffold] 外面，只影響這個 Scaffold
/// 畫的提示，不跟著打開的彈出層複製（不是 [InheritedTheme]）。
class NoticeSurface extends InheritedWidget {
  const NoticeSurface({super.key, required this.colors, required super.child});

  final NoticeColors? colors;

  static NoticeColors of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<NoticeSurface>()?.colors ??
      AppChrome.of(context).notice;

  @override
  bool updateShouldNotify(NoticeSurface oldWidget) =>
      colors != oldWidget.colors;
}

/// 底部面板上面那一層提示：路由裡蓋一個透明的 [Scaffold]，和頁面共用同一個
/// [ScaffoldMessenger]，提示畫在面板上面、位置與避開鍵盤照頁面。只有提示
/// 本身接得到點擊，其他地方穿過去給面板與遮罩。
///
/// [surfaceTheme] 是面板那一層的主題怎麼從外面的主題算出來；淺色時提示照它
/// 的頁面底色暗一階（深色照 App）。
class NoticeLayer extends StatefulWidget {
  const NoticeLayer({super.key, this.surfaceTheme});

  final ThemeData Function(ThemeData theme)? surfaceTheme;

  @override
  State<NoticeLayer> createState() => _NoticeLayerState();
}

class _NoticeLayerState extends State<NoticeLayer> {
  // 後開的面板在上面。
  static int _opened = 0;
  final int _rank = ++_opened;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final derive = widget.surfaceTheme;
    final colors = theme.brightness == Brightness.light && derive != null
        ? AppChrome.ofTheme(derive(theme)).notice
        : null;
    return _NoticeHitsOnly(
      child: _NoticeLayerScope(
        rank: _rank,
        child: NoticeSurface(
          colors: colors,
          child: const Scaffold(
            backgroundColor: Colors.transparent,
            body: SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}

class _NoticeLayerScope extends InheritedWidget {
  const _NoticeLayerScope({required this.rank, required super.child});

  final int rank;

  @override
  bool updateShouldNotify(_NoticeLayerScope oldWidget) =>
      rank != oldWidget.rank;
}

class _NoticeHitsOnly extends SingleChildRenderObjectWidget {
  const _NoticeHitsOnly({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNoticeHitsOnly();
}

class _RenderNoticeHitsOnly extends RenderProxyBox {
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final probe = BoxHitTestResult();
    if (!super.hitTest(probe, position: position)) return false;
    final onNotice = probe.path.any(
      (entry) => entry.target is _RenderNoticeFrame,
    );
    return onNotice && super.hitTest(result, position: position);
  }
}

/// 提示長條的底色與字色，照它浮在哪一層上（[NoticeSurface]）。同一則提示畫在
/// 每個登記的 Scaffold 上（頁面、面板上的那一層）時只留一份：面板開著時是
/// 最後打開、還沒退場完的那個面板上的（收起途中也是它，不被滑走的面板蓋住；
/// 上面再開提示框也不變）；沒有面板時是路由在最上面的頁面那份，都不在最上面
/// （例如提示框開著）時每一份照舊顯示。
class _NoticeFrame extends StatefulWidget {
  const _NoticeFrame({required this.notice, required this.child});

  final NoticeHandle notice;
  final Widget child;

  @override
  State<_NoticeFrame> createState() => _NoticeFrameState();
}

class _NoticeFrameState extends State<_NoticeFrame> {
  bool _current = false;

  /// 所在面板的先後（[_NoticeLayerState]）；頁面上的是 0。
  int _rank = 0;

  NoticeHandle get _notice => widget.notice;

  @override
  void initState() {
    super.initState();
    _notice._frames.add(this);
    _notice._owner._frameAttached();
  }

  @override
  void dispose() {
    _notice._frames.remove(this);
    _notice._owner._frameDetached();
    _others();
    super.dispose();
  }

  // 別份在建構中不能直接重建，等這一幀建完再照新的狀態重畫。
  void _others() => scheduleMicrotask(() {
    for (final frame in _notice._frames) {
      if (frame != this && frame.mounted) frame.setState(() {});
    }
  });

  bool get _shown {
    final frames = _notice._frames;
    final top = frames.fold(0, (top, frame) => math.max(top, frame._rank));
    if (_rank < top) return false;
    if (top > 0) return true;
    return _current || !frames.any((frame) => frame._current);
  }

  @override
  Widget build(BuildContext context) {
    final current = ModalRoute.isCurrentOf(context) ?? true;
    final rank =
        context.dependOnInheritedWidgetOfExactType<_NoticeLayerScope>()?.rank ??
        0;
    if (current != _current || rank != _rank) {
      _current = current;
      _rank = rank;
      _others();
    }
    final colors = NoticeSurface.of(context);
    return Offstage(
      offstage: !_shown,
      child: _NoticeFramePaint(
        color: colors.background,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: colors.foreground),
          child: widget.child,
        ),
      ),
    );
  }
}

class _NoticeFramePaint extends SingleChildRenderObjectWidget {
  const _NoticeFramePaint({required this.color, required super.child});

  final Color color;

  @override
  _RenderNoticeFrame createRenderObject(BuildContext context) =>
      _RenderNoticeFrame(color);

  @override
  void updateRenderObject(BuildContext context, _RenderNoticeFrame render) {
    render.color = color;
  }
}

class _RenderNoticeFrame extends RenderProxyBox {
  _RenderNoticeFrame(this._color);

  Color _color;
  set color(Color value) {
    if (_color == value) return;
    _color = value;
    markNeedsPaint();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void paint(PaintingContext context, Offset offset) {
    context.canvas.drawRect(offset & size, Paint()..color = _color);
    super.paint(context, offset);
  }
}
