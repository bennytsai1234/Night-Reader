import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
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
        content: Builder(
          builder: (context) {
            // 原生逾時會先退場，closed 要到動畫結束才通知。
            notice._animation = context
                .findAncestorWidgetOfExactType<SnackBar>()
                ?.animation;
            return progress
                ? _ProgressText(notice)
                : _NoticeContent(notice, notice.message, notice.action);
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

  static SnackBarAction _button(NoticeHandle notice, NoticeAction action) =>
      SnackBarAction(
        label: action.label,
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

  bool get visible =>
      !_closing &&
      _owner._current == this &&
      (_animation?.isForwardOrCompleted ?? true);
  void close() => _owner._close(this);
}

/// 同一個來源連續做的動作，一次從最後一筆開始收回。
final class UndoNotice {
  NoticeHandle? _shown;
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
    if (previous == null || (!previous.visible && waiting < 0)) {
      _actions.clear();
    }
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
    _actions.clear();
  }

  void _release(NoticeHandle notice) {
    if (_shown != notice) return;
    _shown = null;
    _actions.clear();
  }

  Future<void> _undo(AppNotice owner) async {
    final actions = _actions.reversed.toList();
    _shown = null;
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
    final theme = Theme.of(context);
    final text = DefaultTextStyle.of(context).style;
    final separator = Color.alphaBlend(
      (text.color ?? theme.colorScheme.onInverseSurface).withValues(
        alpha: 0.32,
      ),
      theme.snackBarTheme.backgroundColor ?? theme.colorScheme.inverseSurface,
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
              child: AppNotice._button(notice, button),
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
