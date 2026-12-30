import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/core/source/source_debug_service.dart';

import 'source_debug_provider.dart';

import 'package:night_reader/core/chinese/ui_language.dart';

enum _DebugAction { copy, restart }

class SourceDebugPage extends StatefulWidget {
  final BookSource source;
  final String debugKey;

  /// 測試換成不真的跑書源的；不給就照 [source] 與 [debugKey] 自己建。
  @visibleForTesting
  final SourceDebugProvider? provider;

  const SourceDebugPage({
    super.key,
    required this.source,
    required this.debugKey,
    @visibleForTesting this.provider,
  });

  @override
  State<SourceDebugPage> createState() => _SourceDebugPageState();
}

class _SourceDebugPageState extends State<SourceDebugPage> {
  late final _provider =
      widget.provider ?? SourceDebugProvider(widget.source, widget.debugKey);

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  /// 換頁播完才開始：日誌一行行進來，每一行都要排版（ADR 0018）。
  Future<void> _start() async {
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted) return;
    await TransitionSettled.entered(context);
    if (mounted) await _provider.startDebug();
  }

  Future<void> _copyFullLog(String fullLog) async {
    try {
      await Clipboard.setData(ClipboardData(text: fullLog));
      if (!mounted) return;
      AppNotice.of(context).show('已複製完整日誌');
    } catch (error) {
      if (!mounted) return;
      AppNotice.of(context).show(failureMessage('複製日誌', error));
    }
  }

  static bool _busy(SourceDebugProvider p) => p.isRunning || !p.isFinished;

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _provider,
      child: Scaffold(
        appBar: GlassNavHeader(
          // 除錯日誌照整個畫面寬，長網址少換行。
          readable: false,
          title: '${context.ui('除錯：')}${widget.source.bookSourceName}',
          translateTitle: false,
          // 頁首右邊只有一顆，動作都收進「更多」；除錯中由頁首下緣的進度線表示。
          actions: [
            // 兩項都不能按時整顆停用（ADR 0059）。
            Selector<SourceDebugProvider, bool>(
              selector: (_, p) => p.hasLogs || !_busy(p),
              builder: (_, enabled, _) => GlassMenuButton<_DebugAction>(
                enabled: enabled,
                entriesBuilder: (_) => [
                  GlassMenuItem(
                    value: _DebugAction.copy,
                    label: '複製完整日誌',
                    icon: Icons.copy_rounded,
                    enabled: _provider.hasLogs,
                  ),
                  GlassMenuItem(
                    value: _DebugAction.restart,
                    label: '重新除錯',
                    icon: Icons.refresh_rounded,
                    enabled: !_busy(_provider),
                  ),
                ],
                onSelected: (action) => switch (action) {
                  _DebugAction.copy => _copyFullLog(_provider.shareText),
                  _DebugAction.restart => _provider.startDebug(),
                },
              ),
            ),
          ],
        ),
        body: Stack(
          children: [
            Positioned.fill(
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppGrouped.margin,
                    AppSpacing.xs,
                    AppGrouped.margin,
                    AppGrouped.margin,
                  ),
                  child: _DebugConsole(_provider),
                ),
              ),
            ),
            // 除錯中頁首下緣一條載入進度線，同登入用的瀏覽器頁。
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: Selector<SourceDebugProvider, bool>(
                selector: (_, p) => _busy(p),
                builder: (context, busy, _) => busy
                    ? Semantics(
                        label: context.ui('除錯中'),
                        liveRegion: true,
                        child: LinearProgressIndicator(
                          minHeight: 2,
                          color: Theme.of(context).colorScheme.primary,
                          backgroundColor: Colors.transparent,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _provider.dispose();
    super.dispose();
  }
}

/// 除錯日誌主控台：固定夜墨底的圓角卡片，等寬字，依步驟上色。
class _DebugConsole extends StatefulWidget {
  const _DebugConsole(this.provider);

  final SourceDebugProvider provider;

  @override
  State<_DebugConsole> createState() => _DebugConsoleState();
}

class _DebugConsoleState extends State<_DebugConsole> {
  /// 一口氣進來很多行時一幀補一批：平常一批一行，落後太多就多補幾行，
  /// 這麼多幀內補完。
  static const int _catchUpFrames = 60;

  final ScrollController _controller = ScrollController();

  /// 現在這一輪的日誌；[_lines] 是已經放上來的行。行的內容不會變，
  /// 留著同一份，多一行時前面的不重建。
  List<DebugLog> _logs = const [];
  final List<_LogLine> _lines = [];
  bool _finished = false;
  bool _waiting = false;

  /// 一批好幾行時先畫一般的字，補完再一格換幾行成可以選取的。
  final _PlainLines _plain = _PlainLines();

  /// 這一次補行，一批幾行。補到一半又進來更多只會加快，不會越補越慢。
  int _batch = 1;

  /// 新的一行進來時跟到最底。只有讀者自己捲才會改：停在底部附近（不到約
  /// 兩行）就跟，往上捲著看前面的日誌時不打斷。補行時不看位置：一口氣進來
  /// 很多行，還沒跟上的那幾格離底部本來就遠。
  bool _follow = true;

  /// 讀者正在捲（手指拖著，或放手後還在滑）。
  bool _reading = false;

  /// 按在日誌上的手指，還沒移動也算：這時自動捲動會取消手勢，之後怎麼拖都
  /// 沒反應，想按住停下來看也停不住。
  final Set<int> _fingers = {};

  /// 讀者碰著畫面時有新的行沒跟到：放手停下後補到最底。
  bool _owed = false;

  /// 現在可以自動捲到底：要跟，而且讀者沒碰著畫面。
  bool get _free =>
      mounted &&
      _follow &&
      !_reading &&
      _fingers.isEmpty &&
      _controller.hasClients;

  @override
  void initState() {
    super.initState();
    _read();
    widget.provider.addListener(_changed);
  }

  @override
  void dispose() {
    widget.provider.removeListener(_changed);
    _controller.dispose();
    _plain.dispose();
    super.dispose();
  }

  void _read() {
    _logs = widget.provider.logs;
    _finished = widget.provider.isFinished;
    // 重新除錯整份清掉重來：同一行換了內容就是新的一輪。
    if (_lines.isNotEmpty &&
        (_logs.isEmpty || !identical(_lines.first.log, _logs.first))) {
      _lines.clear();
      _follow = true;
      _owed = false;
    }
  }

  void _changed() {
    final wasEmpty = _logs.isEmpty;
    final wasFinished = _finished;
    final shown = _lines.length;
    _read();
    // 整份清掉重來，或一行都沒有時換說明文字。
    if (_lines.length != shown || (_logs.isEmpty && wasFinished != _finished)) {
      setState(() {});
    }
    if (_lines.length < _logs.length && !_waiting) {
      _waiting = true;
      if (wasEmpty) {
        _more();
      } else {
        _nextFrame();
      }
    }
  }

  void _nextFrame() {
    SchedulerBinding.instance.addPostFrameCallback((_) => _more());
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 多放一批，畫好後跟到最底，同一幀再排下一批：一幀一批。
  void _more() {
    if (!mounted) return;
    final behind = _logs.length - _lines.length;
    if (behind <= 0) {
      _waiting = false;
      _batch = 1;
      _plain.release();
      return;
    }
    _batch = math.max(_batch, (behind / _catchUpFrames).ceil());
    // 讀者按著或往上捲著看時，補好的行不會再被推走，先換成可以選取的。
    if (_batch > 1 && _follow && !_reading && _fingers.isEmpty) {
      _plain.hold();
    } else {
      _plain.release();
    }
    final next = _logs.skip(_lines.length).take(_batch);
    setState(
      () => _lines.addAll([for (final log in next) _LogLine(log, _plain)]),
    );
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_free) {
        // 一批接一批地補時直接停在最底；每幀重開一次捲動動畫會越落越後面。
        _toEnd(animated: behind == 1);
      } else if (_follow) {
        _owed = true;
      }
      _more();
    });
  }

  void _toEnd({required bool animated}) {
    _owed = false;
    final position = _controller.position;
    // 差超過一個畫面就不播：一路捲過去要把中間每一行都排一次。
    if (!animated || position.extentAfter > position.viewportDimension) {
      _controller.jumpTo(position.maxScrollExtent);
      SchedulerBinding.instance.addPostFrameCallback((_) => _reachEnd());
      return;
    }
    unawaited(
      _controller
          .animateTo(
            position.maxScrollExtent,
            duration: AppMotion.scroll,
            curve: AppMotion.scrollCurve,
          )
          .whenComplete(_reachEnd),
    );
  }

  /// 沒看過的行高度是估的，捲到了才知道真正的底：還差一點就補上。動畫是被
  /// 手指按停的話留在原處，放手再補。
  void _reachEnd() {
    if (!mounted || !_controller.hasClients) return;
    final position = _controller.position;
    if (position.extentAfter <= 0) return;
    if (!_free) {
      if (_follow) _owed = true;
    } else if (!position.isScrollingNotifier.value) {
      _toEnd(animated: false);
    }
  }

  /// 讀者放手、慣性也停了：碰著的時候沒跟到的補到最底。等這一幀畫完再看，
  /// 放手接著滑的這時已經在捲。
  void _resume() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (_owed && _free && _controller.position.extentAfter > 0) {
        _toEnd(animated: true);
      }
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  void _lift(PointerEvent event) {
    _fingers.remove(event.pointer);
    if (_owed && _fingers.isEmpty) _resume();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    switch (notification) {
      case UserScrollNotification(:final direction):
        _reading = direction != ScrollDirection.idle;
        if (!_reading && _owed) _resume();
      case ScrollUpdateNotification(:final metrics) when _reading:
        _follow = metrics.extentAfter < _nearEnd;
        if (!_follow) _owed = false;
      case _:
    }
    return false;
  }

  static const double _nearEnd = 48;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: AppGrouped.cardRadius,
      child: Listener(
        onPointerDown: (event) {
          _fingers.add(event.pointer);
          _plain.release();
        },
        onPointerUp: _lift,
        onPointerCancel: _lift,
        child: ColoredBox(
          color: AppPalette.ink700,
          child: SizedBox.expand(
            child: _logs.isEmpty
                ? Center(
                    child: UiText(
                      _finished ? '沒有除錯日誌' : '準備除錯…',
                      style: AppTextStyles.bodySm.copyWith(
                        color: AppPalette.ink100,
                      ),
                    ),
                  )
                : NotificationListener<ScrollNotification>(
                    onNotification: _onScroll,
                    child: ListView.builder(
                      controller: _controller,
                      padding: const EdgeInsets.all(AppSpacing.md),
                      itemCount: _lines.length,
                      itemBuilder: (context, index) => _lines[index],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 一口氣補很多行時，還是一般文字的那幾行。可以選取的文字建一行要好幾倍的
/// 時間，補行途中每一行只露臉一下就被推上去，不必做成可以選取的。讀者一碰畫面
/// 就不再往下推，這時開始換。
class _PlainLines {
  /// 補完後一格換幾行。
  static const int _perFrame = 2;

  final Set<_LogLineState> _lines = {};

  /// 正建著的每一行，含已經可以選取的。
  final Set<_LogLineState> _shown = {};
  bool _held = false;
  bool _scheduled = false;

  void hold() => _held = true;

  void release() {
    _held = false;
    _next();
  }

  void _next() {
    if (_held || _scheduled || _lines.isEmpty) return;
    _scheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (_held) return;
      for (final line in _lines.take(_perFrame).toList()) {
        line._makeSelectable();
      }
      _next();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  /// 手指按下時還是一般文字，按著的時候才換成可以選取的；換上的文字收不到已經
  /// 按下的手指，這一次長按由這裡接手，選字、拖著多選與放開後的選單和
  /// [SelectableText] 一樣。按下的那一格清單可能正好再往上推一批，所以選的是長按
  /// 成立時手指底下的那一行。
  late final LongPressGestureRecognizer _press =
      LongPressGestureRecognizer(
          debugOwner: this,
          supportedDevices: {PointerDeviceKind.touch},
        )
        ..onLongPressStart = _selectAt
        ..onLongPressMoveUpdate = _selectTo
        ..onLongPressEnd = _selected
        ..onLongPressCancel = _hideMagnifier;

  EditableTextState? _pressed;

  EditableTextState? _under(Offset position) {
    for (final line in _shown) {
      final text = line._editable;
      if (text == null) continue;
      final box = text.renderEditable;
      if (box.size.contains(box.globalToLocal(position))) return text;
    }
    return null;
  }

  void _selectAt(LongPressStartDetails details) {
    final text = _pressed = _under(details.globalPosition);
    if (text == null) return;
    text.renderEditable.selectWordsInRange(
      from: details.globalPosition,
      cause: SelectionChangedCause.longPress,
    );
    unawaited(Feedback.forLongPress(text.context));
    text.showMagnifier(details.globalPosition);
  }

  void _selectTo(LongPressMoveUpdateDetails details) {
    final text = _pressed;
    if (text == null || !text.mounted) return;
    text.renderEditable.selectWordsInRange(
      from: details.globalPosition - details.offsetFromOrigin,
      to: details.globalPosition,
      cause: SelectionChangedCause.longPress,
    );
    text.showMagnifier(details.globalPosition);
  }

  void _selected(LongPressEndDetails details) {
    final text = _hideMagnifier();
    text?.showToolbar();
  }

  EditableTextState? _hideMagnifier() {
    final text = _pressed;
    _pressed = null;
    if (text == null || !text.mounted) return null;
    text.hideMagnifier();
    return text;
  }

  void dispose() => _press.dispose();
}

/// 一行日誌：時間加內容，依步驟上色。
class _LogLine extends StatefulWidget {
  const _LogLine(this.log, this.plain);

  final DebugLog log;
  final _PlainLines plain;

  @override
  State<_LogLine> createState() => _LogLineState();
}

class _LogLineState extends State<_LogLine> {
  late bool _selectable = !widget.plain._held;

  @override
  void initState() {
    super.initState();
    widget.plain._shown.add(this);
    if (!_selectable) widget.plain._lines.add(this);
  }

  @override
  void dispose() {
    widget.plain._shown.remove(this);
    widget.plain._lines.remove(this);
    super.dispose();
  }

  void _makeSelectable() {
    widget.plain._lines.remove(this);
    setState(() => _selectable = true);
  }

  final GlobalKey _text = GlobalKey();

  EditableTextState? get _editable => switch (_text.currentState) {
    final TextSelectionGestureDetectorBuilderDelegate text =>
      text.editableTextKey.currentState,
    _ => null,
  };

  /// 可以選取的文字右邊固定留給游標的寬度：1 加上游標寬 2。
  static const double _caret = 3;

  @override
  Widget build(BuildContext context) {
    final log = widget.log;
    final color = switch (log.state) {
      -1 => AppPalette.rustDark,
      1000 => AppPalette.mossDark,
      >= 10 && <= 40 => AppPalette.azuriteDark,
      _ => AppPalette.ink50,
    };
    final text = TextSpan(
      children: [
        TextSpan(
          text: '${log.formattedTime} ',
          style: AppTextStyles.labelXs.copyWith(
            color: AppPalette.ink200,
            fontFamily: 'monospace',
          ),
        ),
        TextSpan(
          text: log.message,
          style: AppTextStyles.labelSm.copyWith(
            color: color,
            fontFamily: 'monospace',
          ),
        ),
      ],
    );
    return Listener(
      onPointerDown: _selectable ? null : widget.plain._press.addPointer,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: _selectable
            ? SelectableText.rich(text, key: _text)
            // 換行與行高和可以選取的一樣，換過去時字不動。
            : Padding(
                padding: const EdgeInsets.only(right: _caret),
                child: Text.rich(
                  text,
                  strutStyle: const StrutStyle().inheritFromTextStyle(
                    DefaultTextStyle.of(context).style,
                  ),
                ),
              ),
      ),
    );
  }
}
