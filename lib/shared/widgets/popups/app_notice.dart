import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

typedef NoticeAction = ({String label, VoidCallback onPressed});

/// 一個 ScaffoldMessenger 只有一條提示。換頁沿用同一份，另開的視窗各自獨立。
final class AppNotice {
  AppNotice._(this._host);

  static final _hosts = Expando<AppNotice>();
  static const duration = Duration(seconds: 4);
  static const _progressLimit = Duration(seconds: 30);
  static const _syncDuration = Duration(seconds: 6);
  static const _doneDuration = Duration(seconds: 1);
  static const _animationStyle = AnimationStyle(
    duration: AppMotion.spring,
    reverseDuration: AppMotion.fade,
  );

  static AppNotice of(BuildContext context) =>
      _for(ScaffoldMessenger.of(context));
  static AppNotice? maybeOf(BuildContext context) {
    final host = ScaffoldMessenger.maybeOf(context);
    return host == null ? null : _for(host);
  }

  static AppNotice _for(ScaffoldMessengerState host) =>
      _hosts[host] ??= AppNotice._(host);

  final ScaffoldMessengerState _host;

  /// 正在顯示的提示：佔住位置的進度（0 到 1）與它佔的高度。內容貼著畫面底部的
  /// 頁面（對話）照它讓出位置，不被提示蓋住剛出來的那一則。換下一則時長條留在
  /// 原位，進度也接著走，不先歸零。
  final presence =
      ValueNotifier<({Animation<double> animation, double height})?>(null);
  NoticeHandle? _current;
  // 提示顯示後才按下、沒拖動就放開的指頭，放開時收起按下那時的提示。
  final _taps = <int, ({NoticeHandle notice, Offset down, Duration at})>{};
  // 按在提示上（拖訊息、按住不放）還沒放開的指頭與當時那一則；按著時不計時。
  final _holds = <int, NoticeHandle>{};
  // 建好的提示有幾份；有才聽指頭，跟著提示元件掛上、拆掉。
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
    _present(next, over: current);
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

  /// [over] 是正被換下的那一則，新的從它當下的樣子接著動。
  void _present(NoticeHandle notice, {NoticeHandle? over}) {
    notice._startFrom(over);
    if (over != null) _host.removeCurrentSnackBar();
    notice._animation = null;
    notice._life = notice is ProgressNotice
        ? (notice._result.value == null ? _progressLimit : duration)
        : notice.sync
        ? _syncDuration
        : duration;
    _current = notice;
    final progress = notice is ProgressNotice;
    final controller = _host.showSnackBar(
      _NoticeBar(
        notice: notice,
        padding: EdgeInsets.zero,
        // 底色由 [_NoticeFrame] 照提示浮在哪一層上畫，圓角由 [_NoticeMotion] 裁：
        // 長條會上下移動，留在原位的外形不能裁它。
        backgroundColor: Colors.transparent,
        clipBehavior: Clip.none,
        content: Builder(
          builder: (context) {
            // 收起時先退場，closed 要到動畫結束才通知；退場中就不算看得到。
            final bar = context.findAncestorWidgetOfExactType<SnackBar>();
            final animation = switch (bar?.animation) {
              _InPlace(:final parent) => parent,
              final other => other,
            };
            notice._animation = animation;
            if (animation != null) {
              notice._listen(animation);
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (_current != notice || !context.mounted) return;
                // 剛被整頁蓋住的那一頁不排版，量不到高度。
                final box = context.findRenderObject();
                if (box is! RenderBox || !box.hasSize) return;
                presence.value = (
                  animation: notice._room!,
                  height: box.size.height,
                );
              });
            }
            final content = progress ? _ProgressText(notice) : notice._content;
            final below = notice._below;
            return _NoticeFrame(
              notice: notice,
              child: below == null || animation == null
                  ? content
                  : _NoticeDissolve(
                      below: below,
                      opacity: MediaQuery.accessibleNavigationOf(context)
                          ? kAlwaysCompleteAnimation
                          : _NoticeValue(animation, notice._textAt),
                      child: content,
                    ),
            );
          },
        ),
        // 原生倒數停不下來，收起由 [_tick] 的倒數決定。
        persist: true,
        dismissDirection: DismissDirection.down,
      ),
      snackBarAnimationStyle: _animationStyle,
    );
    // 換下的那一則進度已經歸零，同一幀就改看新的，讓出的位置才不會縮一下。
    if (presence.value case (animation: _, :final height)? when over != null) {
      presence.value = (animation: notice._room!, height: height);
    }
    unawaited(
      controller.closed.then((_) {
        if (notice._controller != controller) return;
        notice._unlisten();
        _tick(notice);
        if (_current != notice) return;
        _current = null;
        presence.value = null;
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

  /// 自己收起的倒數：是目前這一則、進場動畫跑完、至少畫出一份、沒有指頭
  /// 按在上面時才走。暫藏（被彈出層蓋住）或被按住時停下，再露出、放開時重給
  /// 完整時間。
  void _tick(NoticeHandle notice) {
    final run =
        _current == notice &&
        !notice._closing &&
        (notice._listened?.isCompleted ?? false) &&
        notice._frames.any((frame) => frame.shown) &&
        !_holds.containsValue(notice);
    if (!run) {
      notice._stopClock();
    } else {
      notice._clock ??= Timer(notice._life, () {
        notice._clock = null;
        if (_current == notice) notice.close();
      });
    }
  }

  void _frameAttached() {
    if (_frameCount++ == 0) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    }
  }

  void _frameDetached() {
    if (--_frameCount == 0) {
      _taps.clear();
      _holds.clear();
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    }
  }

  /// 點提示以外的地方就收起。只看原始的指頭事件，那一下照常交給底下的頁面；
  /// 拖動（門檻照裝置）、捲動與長按不算。只算提示已經畫出來之後的按下：讓
  /// 提示出現的那一下（含按下當刻就叫出的）不會收掉它。按在提示上的指頭
  /// 放開前停止倒數。
  void _onPointer(PointerEvent event) {
    switch (event) {
      case PointerDownEvent():
        final notice = _current;
        // 提示框這類彈出層在前景、提示暫藏時，點它們不算點別處。
        if (notice == null || !notice.visible || !notice._onScreen) return;
        if (_noticeAt(event) case final hit?) {
          // 另一個視窗的提示各自計時。
          if (hit != notice) return;
          _holds[event.pointer] = notice;
          _tick(notice);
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
        _release(event.pointer);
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
        _release(event.pointer);
        _taps.remove(event.pointer);
      default:
    }
  }

  void _release(int pointer) {
    if (_holds.remove(pointer) case final notice?) _tick(notice);
  }

  static bool _moved(PointerEvent event, Offset down) {
    final view = WidgetsBinding.instance.platformDispatcher.view(
      id: event.viewId,
    );
    final settings = view == null ? null : DeviceGestureSettings.fromView(view);
    return (event.position - down).distance >
        computeHitSlop(event.kind, settings);
  }

  static NoticeHandle? _noticeAt(PointerEvent event) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, event.position, event.viewId);
    for (final entry in result.path) {
      if (entry.target case final _RenderNoticeFrame frame) return frame.notice;
    }
    return null;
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
    notice._stopClock();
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

/// 長條當下的樣子：多濃、比定位低多少、佔住位置的進度（[AppNotice.presence]）。
typedef _NoticePose = ({double opacity, double drop, double room});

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

  // 佔住位置的進度，交給 [AppNotice.presence]。
  Animation<double>? _room;

  static const _NoticePose _hidden = (
    opacity: 0,
    drop: AppMotion.noticeRise,
    room: 0,
  );

  // 進場從哪個樣子開始；換上來時，換下的那一則畫在底下讓字交疊過去。
  _NoticePose _start = _hidden;
  Widget? _below;
  // 開始收起時動畫的進度與當下的樣子；還沒收起是 null。
  ({double at, _NoticePose pose})? _leave;

  /// 沒有 [old] 就從下方浮上來。有的話長條接著它當下的樣子動，只換裡面的字；
  /// [old] 還沒畫出來時，接它原本要接的那一則。
  void _startFrom(NoticeHandle? old) {
    _leave = null;
    if (old == null) {
      _start = _hidden;
      _below = null;
    } else if (old._animation case final animation?) {
      _start = old._poseAt(animation.value);
      _below = old._frozenAt(animation.value);
    } else {
      _start = old._start;
      _below = old._below;
    }
  }

  /// 進場與收起是兩種動法，收起從開始那一刻的樣子接著走，中途反悔也不跳。
  _NoticePose _poseAt(double value) {
    if (_leave case (:final at, :final pose)) {
      final rest = at == 0 ? 0.0 : (value / at).clamp(0.0, 1.0);
      final left = AppMotion.fadeCurve.transform(rest);
      return (
        opacity: pose.opacity * left,
        drop: pose.drop + AppMotion.noticeSink * (1 - left),
        room: pose.room * rest,
      );
    }
    final shown = AppMotion.noticeFadeInCurve.transform(value);
    return (
      opacity: _start.opacity + (1 - _start.opacity) * shown,
      drop: _start.drop * (1 - AppMotion.springCurve.transform(value)),
      room: _start.room + (1 - _start.room) * value,
    );
  }

  /// 換上來的字蓋過底下那一則多少。收起時停在開始收的那一刻，不倒回舊的字。
  double _textAt(double value) => _below == null
      ? 1
      : AppMotion.noticeTextCurve.transform(_leave?.at ?? value);

  Widget get _content => _NoticeContent(this, message, action);

  /// 被換下那一刻的內容，不再變動。
  Widget _frozenAt(double value) {
    final below = _below;
    final shown = _textAt(value);
    if (below == null || shown >= 1) return _content;
    return _NoticeDissolve(
      below: below,
      opacity: AlwaysStoppedAnimation(shown),
      child: _content,
    );
  }

  Duration _life = AppNotice.duration;
  Timer? _clock;
  Animation<double>? _listened;
  bool _checking = false;

  void _stopClock() {
    _clock?.cancel();
    _clock = null;
  }

  /// 畫面上哪幾份畫出來是畫完那一幀才定，整幀排好之後再看要不要計時。
  void _check() {
    if (_checking) return;
    _checking = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _checking = false;
      _owner._tick(this);
    });
  }

  // 進場動畫跑完才開始計時；換掉或收起時立刻停。
  void _listen(Animation<double> animation) {
    if (_listened == animation) return;
    _unlisten();
    _listened = animation..addStatusListener(_animationChanged);
  }

  void _unlisten() {
    _listened?.removeStatusListener(_animationChanged);
    _listened = null;
  }

  void _animationChanged(AnimationStatus status) {
    if (status == AnimationStatus.reverse) {
      final at = _listened!.value;
      _leave ??= (at: at, pose: _poseAt(at));
    }
    if (!status.isCompleted) _stopClock();
    _check();
  }

  // 同一則提示排在每個登記的 Scaffold 上（頁面、底部面板上的那一層），由
  // [_RenderNoticeFrame] 決定哪幾份畫出來、哪一份接得到點擊。
  final _frames = <_RenderNoticeFrame>{};

  /// 被整頁蓋住、還沒建提示的那幾頁（[_CoverableSnackBar]），由下到上。
  final _covered = <_CoverableSnackBarState>[];
  bool _filling = false;

  /// 蓋住的頁從下一格起一格補一份，最上面的先：右滑返回一開始，底下那一頁就要
  /// 有一份，提示才會停在原處（Hero），不跟著頁面滑走。
  void _fillCovered() {
    if (_filling) return;
    _filling = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _filling = false;
      if (_covered.isEmpty) return;
      _covered.last._build();
      if (_covered.isNotEmpty) _fillCovered();
    });
  }

  /// 有一份畫在最上層、點得到。
  bool get _onScreen => _frames.any((frame) => frame.hittable);

  bool get visible =>
      !_closing &&
      _owner._current == this &&
      (_animation?.isForwardOrCompleted ?? true);
  void close() => _owner._close(this);
}

/// 同一個來源連續做的動作，一次從最後一筆開始收回。
final class UndoNotice {
  NoticeHandle? _shown;
  // 點別處收起後，原本還會留著的那段時間；到期就放掉這一批復原動作。
  Timer? _merge;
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
        (previous.visible || waiting >= 0 || (_merge?.isActive ?? false));
    _stopMerge();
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
    _stopMerge();
    _actions.clear();
  }

  void _stopMerge() {
    _merge?.cancel();
    _merge = null;
  }

  /// 點別處收起時，原本還會留著的時間內同一個來源再做一次，仍合併進這一則
  /// 的「復原」（例如滑開下一列按刪除，存好才出提示）。
  void _tappedAway(NoticeHandle notice) {
    if (_shown != notice) return;
    _stopMerge();
    _merge = Timer(AppNotice.duration, () {
      _merge = null;
      _release(notice);
    });
  }

  void _release(NoticeHandle notice) {
    if (_shown != notice || _merge != null) return;
    _shown = null;
    _actions.clear();
  }

  Future<void> _undo(AppNotice owner) async {
    final actions = _actions.reversed.toList();
    _shown = null;
    _stopMerge();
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
  final _result =
      ValueNotifier<({String message, NoticeAction? action, bool done})?>(null);

  NoticeHandle? _replacement;

  @override
  Widget get _content {
    final result = _result.value;
    return _NoticeContent(
      this,
      result?.message ?? message,
      result?.action,
      done: result?.done ?? false,
      key: ValueKey(result),
    );
  }

  @override
  void close() {
    super.close();
    _replacement?.close();
  }

  void finish(String message, {NoticeAction? action}) {
    if (_result.value != null) return;
    _settle(message, action: action, life: AppNotice.duration);
    if (visible) return;
    if (_owner._waiting == this) _owner._waiting = null;
    _replacement = _owner.show(message, action: action);
  }

  /// 做完了，沒有別的要交代：原處換成 [message]、右邊打勾，停一下就收起。
  /// 提示已經收掉（往下滑、點別處、到了時限）或被別則取代時不再跳出來。
  void done(String message) {
    if (_result.value != null) return;
    if (!visible) return close();
    _settle(message, done: true, life: AppNotice._doneDuration);
  }

  // 結果在原處換字，從這時起再留一段完整時間。
  void _settle(
    String message, {
    NoticeAction? action,
    bool done = false,
    required Duration life,
  }) {
    _result.value = (message: message, action: action, done: done);
    _life = life;
    if (_clock != null) {
      _stopClock();
      _owner._tick(this);
    }
  }
}

/// 進行中和結果共用同一條，結果回來時原處淡換。
class _ProgressText extends StatelessWidget {
  const _ProgressText(this.notice);
  final ProgressNotice notice;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: notice._result,
      builder: (context, _, _) => AnimatedSwitcher(
        duration: AppMotion.fade,
        switchInCurve: AppMotion.fadeCurve,
        switchOutCurve: AppMotion.fadeCurve,
        child: notice._content,
      ),
    );
  }
}

/// 一般、進行中與結果共用同一種長條。動作和訊息一起換，只有帶動作才畫分隔線。
class _NoticeContent extends StatelessWidget {
  const _NoticeContent(
    this.notice,
    this.message,
    this.action, {
    super.key,
    this.done = false,
  });

  final NoticeHandle notice;
  final String message;
  final NoticeAction? action;

  /// 右邊打勾，見 [ProgressNotice.done]。
  final bool done;

  static final _latin = RegExp(r'[A-Za-z]+');
  static final _han = RegExp(r'[㐀-鿿]');

  // 只排一行，提示條高度固定；放不下時那一行可以拖，剛出現時不切在半個字上。
  Widget _message() => Align(
    alignment: AlignmentDirectional.centerStart,
    child: DragOverflowText(wholeGlyphEdge: true, child: _text()),
  );

  // 中英混排時把英文字母收小一級，計數和標點沿用中文大小。
  Text _text() {
    if (!_han.hasMatch(message) || !_latin.hasMatch(message)) {
      return UiText(message, maxLines: 1);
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
    return UiText.rich(TextSpan(children: spans), maxLines: 1);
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
      // 只校正按鈕裡的字，整個點擊區仍對齊分隔線。按鈕的字只排一行。
      foregroundBuilder: (_, _, child) => DefaultTextStyle.merge(
        maxLines: 1,
        softWrap: false,
        child: InkCentered(child: child!),
      ),
    );
    // 按鈕照字的寬度排，訊息用剩下的寬度。
    return Row(
      children: [
        Expanded(child: body),
        const SizedBox(width: AppSpacing.md),
        ColoredBox(
          color: separator,
          child: const SizedBox(width: 1, height: 18),
        ),
        TextButtonTheme(
          data: TextButtonThemeData(style: style),
          child: AppNotice._button(notice, button, colors.action),
        ),
      ],
    );
  }

  // 勾比一行字矮，提示條不會因為它變高。綠色照提示的底色挑深淺：提示也會
  // 浮在和 App 明暗不同的紙上。
  Widget _withCheck(BuildContext context, Widget body) {
    final background = NoticeSurface.of(context).background;
    final dark =
        ThemeData.estimateBrightnessForColor(background) == Brightness.dark;
    return Row(
      children: [
        Expanded(child: body),
        const SizedBox(width: AppSpacing.md),
        Icon(
          Icons.check_rounded,
          size: 20,
          color: dark ? AppPalette.mossDark : AppPalette.moss,
        ),
      ],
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
      child: button != null
          ? _withAction(context, body, button)
          : done
          ? _withCheck(context, body)
          : body,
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
/// [ScaffoldMessenger]，提示畫在面板上面。位置對齊頁面上那一份實際排好的
/// 位置（底列、「繼續閱讀」與避開鍵盤都照頁面），打開面板的第一幀就換到這
/// 一層。只有提示本身接得到點擊，其他地方穿過去給面板與遮罩。
///
/// [surfaceTheme] 是面板那一層的主題怎麼從外面的主題算出來；淺色時提示照它
/// 的頁面底色暗一階（深色照 App）。
class NoticeLayer extends StatelessWidget {
  const NoticeLayer({super.key, this.surfaceTheme});

  final ThemeData Function(ThemeData theme)? surfaceTheme;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final derive = surfaceTheme;
    final colors = theme.brightness == Brightness.light && derive != null
        ? AppChrome.ofTheme(derive(theme)).notice
        : null;
    return _NoticeLayerBox(
      child: NoticeSurface(
        colors: colors,
        child: const Scaffold(
          backgroundColor: Colors.transparent,
          body: SizedBox.shrink(),
        ),
      ),
    );
  }
}

/// 只有提示長條接得到點擊，兩旁空著的地方穿過去給底下的頁面。
class _NoticeHitArea extends SingleChildRenderObjectWidget {
  const _NoticeHitArea({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNoticeHitArea();
}

class _RenderNoticeHitArea extends RenderProxyBox {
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

class _NoticeLayerBox extends SingleChildRenderObjectWidget {
  const _NoticeLayerBox({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderNoticeLayer();
}

/// 面板上那一層：整層平移到頁面上那一份的位置，只讓提示本身接點擊。
class _RenderNoticeLayer extends _RenderNoticeHitArea {
  Offset _shift = Offset.zero;
  final _frames = <_RenderNoticeFrame>{};

  // 排版都排好之後才量得到頁面上那一份的位置，所以在畫的時候對齊；點擊
  // 照最後畫出來的位置。
  Offset _alignToPage() {
    for (final frame in _frames) {
      final anchor = frame._anchor;
      if (anchor == null) continue;
      final natural =
          MatrixUtils.transformPoint(frame.getTransformTo(this), Offset.zero) -
          _shift;
      return globalToLocal(anchor.localToGlobal(Offset.zero)) - natural;
    }
    return Offset.zero;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _shift = _alignToPage();
    final child = this.child;
    if (child != null) context.paintChild(child, offset + _shift);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(_shift.dx, _shift.dy, 0, 1);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintOffset(
      offset: _shift,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }
}

/// SnackBar 內建的淡入擠在整段的 40% 到 60%，曲線又陡，畫面上是一幀跳到
/// 不透明。這裡讓它從頭就在原位、不透明，浮上來與收起由內容外面的
/// [_NoticeMotion] 走完整段。
class _NoticeBar extends SnackBar {
  const _NoticeBar({
    required this.notice,
    required super.content,
    super.padding,
    super.backgroundColor,
    super.clipBehavior,
    super.persist,
    super.dismissDirection,
  });

  final NoticeHandle notice;

  // 換頁時 Hero 只把 SnackBar 裡面那一段搬到浮層重建，往上找不到 SnackBar，
  // 所以動畫直接交給內容，飛的那一份才會跟著動。
  @override
  SnackBar withAnimation(Animation<double> newAnimation, {Key? fallbackKey}) {
    notice._room = _NoticeValue(newAnimation, (v) => notice._poseAt(v).room);
    return _CoverableSnackBar(
      key: key ?? fallbackKey,
      notice: notice,
      padding: padding,
      backgroundColor: backgroundColor,
      clipBehavior: clipBehavior,
      persist: persist,
      dismissDirection: dismissDirection,
      animation: _InPlace(newAnimation),
      content: _NoticeMotion(
        notice: notice,
        animation: newAnimation,
        child: content,
      ),
    );
  }
}

/// 每一頁的 [Scaffold] 都會收到同一則提示。被整頁蓋住的那幾頁看不到，不和看得
/// 到的那一份擠在同一格建，之後一格補一份（[NoticeHandle._fillCovered]）；還沒
/// 補到就露出來時，露出來的那一格建。
class _CoverableSnackBar extends SnackBar {
  const _CoverableSnackBar({
    super.key,
    required this.notice,
    required super.content,
    super.padding,
    super.backgroundColor,
    super.clipBehavior,
    super.persist,
    super.dismissDirection,
    super.animation,
  });

  final NoticeHandle notice;

  @override
  State<SnackBar> createState() => _CoverableSnackBarState();
}

class _CoverableSnackBarState extends State<SnackBar> {
  bool _built = false;

  NoticeHandle get _notice => (widget as _CoverableSnackBar).notice;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_built) return;
    // 被不透明的路由蓋住的那一層停了計時，和 [_NoticeFrame] 看的是同一件事。
    if (TickerMode.valuesOf(context).enabled) {
      _fill();
    } else if (!_notice._covered.contains(this)) {
      _notice
        .._covered.add(this)
        .._fillCovered();
    }
  }

  void _build() => setState(_fill);

  void _fill() {
    _notice._covered.remove(this);
    _built = true;
  }

  @override
  void dispose() {
    _notice._covered.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_built) return const SizedBox.shrink();
    final system = MediaQuery.paddingOf(context);
    return _NoticeHitArea(
      child: SnackBar(
        padding: widget.padding,
        backgroundColor: widget.backgroundColor,
        clipBehavior: widget.clipBehavior,
        persist: widget.persist,
        dismissDirection: widget.dismissDirection,
        animation: widget.animation,
        content: _NoticeColumn(
          shift: (system.right - system.left) / 2,
          child: widget.content,
        ),
      ),
    );
  }
}

/// 平板上把長條收在內容欄裡，和卡片、分頁列左右切齊。放在換頁時會飛的那一段
/// 裡面，照當下排得到的寬度算：飛的途中轉向或改視窗大小也不會被擠掉。
/// （不用 [LayoutBuilder]：裡面每一格的動畫會讓它連著底下整頁重畫。）
class _NoticeColumn extends SingleChildRenderObjectWidget {
  const _NoticeColumn({required this.shift, required super.child});

  /// 系統區兩側不一樣寬（橫拿的瀏海）時，SnackBar 讓出系統區後的中央離畫面
  /// 中央多遠；放得下就移回畫面中央，不超出讓好的範圍。
  final double shift;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderNoticeColumn(shift);

  @override
  void updateRenderObject(BuildContext context, _RenderNoticeColumn render) =>
      render.shift = shift;
}

class _RenderNoticeColumn extends RenderShiftedBox {
  _RenderNoticeColumn(this._shift) : super(null);

  static const double _maxWidth =
      ReadableWidth.maxWidth - AppGrouped.margin * 2;

  double _shift;
  set shift(double value) {
    if (value == _shift) return;
    _shift = value;
    markNeedsLayout();
  }

  // 外面給的是固定寬度，先放寬才收得窄。
  BoxConstraints _inner(BoxConstraints box) =>
      box.loosen().tighten(width: math.min(box.maxWidth, _maxWidth));

  @override
  Size computeDryLayout(BoxConstraints constraints) => Size(
    constraints.maxWidth,
    child!.getDryLayout(_inner(constraints)).height,
  );

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(_inner(constraints), parentUsesSize: true);
    size = constraints.constrain(Size(constraints.maxWidth, child.size.height));
    final spare = size.width - child.size.width;
    (child.parentData! as BoxParentData).offset = Offset(
      (spare / 2 + _shift).clamp(0.0, spare),
      0,
    );
  }
}

/// 長條的進退場：從下方不遠處浮到定位並淡入，收起時微微沉下去淡出。畫面上
/// 每一份都讀 [notice] 的同一個樣子。無障礙導覽時照 SnackBar 直接出現。
class _NoticeMotion extends StatelessWidget {
  const _NoticeMotion({
    required this.notice,
    required this.animation,
    required this.child,
  });

  final NoticeHandle notice;
  final Animation<double> animation;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.accessibleNavigationOf(context);
    final shape = Theme.of(context).snackBarTheme.shape;
    // 移動時只重畫這一條，不牽動底下整頁。
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, still ? 0 : notice._poseAt(animation.value).drop),
          child: child,
        ),
        child: FadeTransition(
          opacity: still
              ? kAlwaysCompleteAnimation
              : _NoticeValue(animation, (v) => notice._poseAt(v).opacity),
          child: ClipRRect(
            borderRadius: shape is RoundedRectangleBorder
                ? shape.borderRadius
                : BorderRadius.zero,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 換下一則時長條不動，新的內容帶著底色蓋過舊的：兩則一樣的字（「復原」）
/// 看起來完全沒變。蓋滿後舊的就拿掉。新的蓋過一半才按得到，不會看著舊的字
/// 按到新的動作。
class _NoticeDissolve extends StatelessWidget {
  const _NoticeDissolve({
    required this.below,
    required this.opacity,
    required this.child,
  });

  final Widget below;
  final Animation<double> opacity;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: opacity,
    builder: (context, child) => Stack(
      fit: StackFit.passthrough,
      children: [
        if (opacity.value < 1)
          Positioned.fill(
            child: ExcludeFocus(
              child: ExcludeSemantics(child: IgnorePointer(child: below)),
            ),
          ),
        IgnorePointer(
          key: const ValueKey('換上來的內容'),
          ignoring: opacity.value < 0.5,
          child: child,
        ),
      ],
    ),
    child: FadeTransition(
      opacity: opacity,
      child: ColoredBox(
        color: NoticeSurface.of(context).background,
        child: child,
      ),
    ),
  );
}

/// 照 [parent] 的進度算出來的值。
class _NoticeValue extends Animation<double>
    with AnimationWithParentMixin<double> {
  _NoticeValue(this.parent, this._read);

  @override
  final Animation<double> parent;
  final double Function(double value) _read;

  @override
  double get value => _read(parent.value);
}

/// 進度一直是走完的樣子，狀態照 [parent]。
class _InPlace extends Animation<double> with AnimationWithParentMixin<double> {
  _InPlace(this.parent);

  @override
  final Animation<double> parent;

  @override
  double get value => 1;
}

/// 提示長條的底色與字色，照它浮在哪一層上（[NoticeSurface]）。
class _NoticeFrame extends StatefulWidget {
  const _NoticeFrame({required this.notice, required this.child});

  final NoticeHandle notice;
  final Widget child;

  @override
  State<_NoticeFrame> createState() => _NoticeFrameState();
}

class _NoticeFrameState extends State<_NoticeFrame> {
  @override
  void initState() {
    super.initState();
    widget.notice._owner._frameAttached();
  }

  @override
  void dispose() {
    widget.notice._owner._frameDetached();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 推入或關掉路由的那一幀就跟著重建（isCurrent 改變）。
    final route = ModalRoute.of(context);
    final colors = NoticeSurface.of(context);
    return _NoticeFramePaint(
      notice: widget.notice,
      route: route,
      current: route?.isCurrent ?? true,
      leaving: route != null && !route.isActive,
      // 被不透明的路由蓋住的那一層停了計時（Overlay 的 TickerMode）；剛推入
      // 的整頁第一幀在 offstage 給 Hero 量位置。
      onstage:
          TickerMode.valuesOf(context).enabled && !(route?.offstage ?? false),
      color: colors.background,
      child: DefaultTextStyle.merge(
        style: TextStyle(color: colors.foreground),
        child: widget.child,
      ),
    );
  }
}

class _NoticeFramePaint extends SingleChildRenderObjectWidget {
  const _NoticeFramePaint({
    required this.notice,
    required this.route,
    required this.current,
    required this.leaving,
    required this.onstage,
    required this.color,
    required super.child,
  });

  final NoticeHandle notice;
  final ModalRoute<Object?>? route;
  final bool current;
  final bool leaving;
  final bool onstage;
  final Color color;

  @override
  _RenderNoticeFrame createRenderObject(BuildContext context) =>
      _RenderNoticeFrame(notice)
        ..route = route
        ..current = current
        ..leaving = leaving
        ..onstage = onstage
        ..color = color;

  @override
  void updateRenderObject(BuildContext context, _RenderNoticeFrame render) {
    render
      ..route = route
      ..current = current
      ..leaving = leaving
      ..onstage = onstage
      ..color = color;
  }
}

/// 同一則提示在每個 Scaffold 上各排一份，這裡決定哪幾份畫出來：
///
/// - 最上層的路由上那一份畫出來、接點擊；那個路由裡有面板上那一層時讓給它。
///   面板打開的第一幀就換成面板上那一份。推入整頁的第一幀新頁還在 offstage，
///   這一幀照畫原本最上層那一份，下一幀起換成新頁那一份。
/// - 整頁換整頁時 Flutter 讓提示飛到下一頁（SnackBar 的 Hero），飛的那一份
///   不屬於任何路由，照畫但接不到點擊，點它也不算點別處。
/// - 面板收起時，面板上那一份照畫到路由拆掉，疊在頁面那一份上面（位置對齊）；
///   點擊穿過收起中的面板交給頁面那一份，交回不空一幀。整頁返回的
///   第一幀，離開的那一頁還蓋滿畫面，改由它那一份畫。其他正在關掉的路由上的
///   不畫。
/// - 最上層是提示框、選單這類沒有提示的彈出層時，提示暫藏，計時停下；關掉
///   後再出現，重給完整時間（[AppNotice._tick]）。
///
/// 決定放在畫與點擊的時候，路由狀態當下去讀，同一幀裡每一份看到的是同一組
/// 狀態；元件傳進來的狀態只用來在改變時通知每一份重畫。
class _RenderNoticeFrame extends RenderProxyBox {
  _RenderNoticeFrame(this.notice);

  final NoticeHandle notice;
  _RenderNoticeLayer? _layer;

  ModalRoute<Object?>? _route;
  set route(ModalRoute<Object?>? value) {
    if (_route == value) return;
    _route = value;
    _restage();
  }

  bool _current = true;
  set current(bool value) {
    if (_current == value) return;
    _current = value;
    _restage();
  }

  bool _leaving = false;
  set leaving(bool value) {
    if (_leaving == value) return;
    _leaving = value;
    _restage();
  }

  bool _onstage = true;
  set onstage(bool value) {
    if (_onstage == value) return;
    _onstage = value;
    _restage();
  }

  Color _color = Colors.transparent;
  set color(Color value) {
    if (_color == value) return;
    _color = value;
    markNeedsPaint();
  }

  // 關掉路由時底下那一頁先成為最上層，離開的那一頁未必同一幀重建，所以當下
  // 去讀路由。
  bool get _top => _route?.isCurrent ?? true;
  bool get _gone => _route != null && !_route!.isActive;
  bool get _flying => _route == null;

  /// 最上層、看得到的那一份（含飛行中的）。
  bool get _front {
    if (!attached || !_top || !_onstage) return false;
    if (_layer != null) return true;
    return !notice._frames.any(
      (frame) => frame._layer != null && frame._top && frame._route == _route,
    );
  }

  /// 接得到點擊的那一份。
  bool get hittable => _front && !_flying;

  /// 畫出來的那幾份。
  bool get shown =>
      (_front && !notice._frames.any((frame) => frame._leavingCover)) ||
      _handingBack ||
      _leavingCover ||
      _standIn;

  // 面板收起途中，面板上那一份疊在接手的頁面那一份上面。
  bool get _handingBack =>
      attached &&
      _gone &&
      _layer != null &&
      notice._frames.any((frame) => frame.hittable);

  // 整頁返回的第一幀，離開的那一頁還蓋滿畫面，接手的那一份被它蓋住，由離開
  // 的這一份照畫；下一幀起 Hero 接手，這一份隨之拿掉。
  bool get _leavingCover {
    final route = _route;
    return attached &&
        _gone &&
        _layer == null &&
        route is PageRoute &&
        route.animation?.value == 1 &&
        notice._frames.any(
          (frame) =>
              frame.hittable &&
              frame._layer == null &&
              frame._route is PageRoute,
        );
  }

  // 換頁的第一幀，最上層那一份還沒露出來：推入的新頁在 offstage 給 Hero
  // 量位置，返回時底下那一頁還被離開的那一頁蓋著。這一幀由還看得到的那一份
  // （面板上那一層優先）照畫，下一幀起 Hero 接手。
  bool get _standIn {
    if (!_visibleBelow) return false;
    final frames = notice._frames;
    if (!frames.any((frame) => frame._top && !frame._onstage)) return false;
    return _layer != null ||
        !frames.any((frame) => frame._visibleBelow && frame._layer != null);
  }

  bool get _visibleBelow => attached && !_top && _onstage;

  /// 面板上那一份要對齊的頁面那一份：沒被蓋住、還在的頁面上排好的提示。
  _RenderNoticeFrame? get _anchor => notice._frames
      .where(
        (frame) =>
            frame._layer == null &&
            frame.attached &&
            frame._onstage &&
            !frame._gone &&
            !frame._flying,
      )
      .lastOrNull;

  // 任何一份改變都可能換掉該畫哪一份，每一份與面板那一層都重畫。
  void _restage() {
    notice._check();
    for (final frame in notice._frames) {
      frame
        ..markNeedsPaint()
        ..markNeedsSemanticsUpdate();
      frame._layer?.markNeedsPaint();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? node = parent;
    while (node != null && node is! _RenderNoticeLayer) {
      node = node.parent;
    }
    _layer = node as _RenderNoticeLayer?;
    _layer?._frames.add(this);
    notice._frames.add(this);
    _restage();
  }

  @override
  void detach() {
    notice._frames.remove(this);
    _layer?._frames.remove(this);
    _layer?.markNeedsPaint();
    _layer = null;
    _restage();
    super.detach();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hittable && super.hitTest(result, position: position);

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (hittable) super.visitChildrenForSemantics(visitor);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!shown) return;
    context.canvas.drawRect(offset & size, Paint()..color = _color);
    super.paint(context, offset);
  }
}
