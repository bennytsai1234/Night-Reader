import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderRepaintBoundary, ScrollDirection;
import 'package:night_reader/core/assistant/assistant_history.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

bool _still(BuildContext context) => MediaQuery.disableAnimationsOf(context);

/// 送出時只跟到新問題一次。鍵盤收起也會改變位置，只認讀者主動的捲動。
class AssistantConversationController extends ScrollController {
  bool _reading = false;

  void startSend() => _reading = false;

  void showLatest({required bool still}) {
    final position = positions.singleOrNull;
    if (_reading ||
        position == null ||
        !position.hasContentDimensions ||
        position.extentBefore == 0) {
      return;
    }
    // 清單由下往上排，起點就是最新一筆。動畫中手指可以直接接手。
    if (still) {
      position.jumpTo(position.minScrollExtent);
    } else {
      unawaited(
        position.animateTo(
          position.minScrollExtent,
          duration: AppMotion.scroll,
          curve: AppMotion.scrollCurve,
        ),
      );
    }
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _ConversationPosition(
    this,
    physics: physics,
    context: context,
    oldPosition: oldPosition,
  );
}

class _ConversationPosition extends ScrollPositionWithSingleContext {
  _ConversationPosition(
    this.owner, {
    required super.physics,
    required super.context,
    super.oldPosition,
  });

  final AssistantConversationController owner;
  double? _target;
  double? _last;
  double _anchor = 0;

  void keepReading(double before, double after) {
    if (!owner._reading || pixels <= 0 || after <= before) return;
    // 以讀者最後停下的地方為準，每一幀都從這裡算，不累加位移。
    if (_last != pixels) _anchor = pixels - before;
    _target = _anchor + after;
  }

  @override
  void updateUserScrollDirection(ScrollDirection value) {
    if (value != ScrollDirection.idle) {
      owner._reading = true;
      _last = null;
    }
    super.updateUserScrollDirection(value);
  }

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = _target;
    _target = null;
    // 讀者已回頭看時，底下的回答多長多少就把原處往回留多少。
    // 交給同一幀的清單排版，不另發起捲動，也不攔截手勢。
    if (target != null && target != pixels) {
      correctBy(target - pixels);
      _last = pixels;
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}

/// 對話：最新的在最下面、貼著輸入框，往上捲看以前的。只建畫面附近的幾則。
class AssistantConversation extends StatefulWidget {
  const AssistantConversation({
    super.key,
    this.controller,
    required this.turns,
    required this.isRunning,
  });

  final AssistantConversationController? controller;
  final List<AssistantTurn> turns;
  final bool Function(int index) isRunning;

  @override
  State<AssistantConversation> createState() => _AssistantConversationState();
}

class _AssistantConversationState extends State<AssistantConversation> {
  /// 打開頁面時就有的直接畫。新送出的也只進場一次，捲出再回來不重播。
  late int _known;

  @override
  void initState() {
    super.initState();
    _known = widget.turns.length;
  }

  @override
  void didUpdateWidget(AssistantConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 回看時由整份清單捲回來。等新的一則捲進畫面才從零展開，
    // 會讓清單在捲動途中重新估算高度、往反方向跳。
    final offset = widget.controller?.positions.singleOrNull?.pixels ?? 0;
    if (widget.turns.length < _known || offset > 0) {
      _known = widget.turns.length;
    }
  }

  @override
  Widget build(BuildContext context) {
    final turns = widget.turns;
    final count = turns.length;
    final top = MediaQuery.paddingOf(context).top;
    return SwapSwitcher(
      value: turns.isEmpty,
      child: turns.isEmpty
          ? Padding(
              padding: EdgeInsets.only(top: top),
              child: const AppStateView(
                icon: Icons.forum_outlined,
                title: '沒有對話',
              ),
            )
          : ListView.builder(
              controller: widget.controller,
              reverse: true,
              padding:
                  EdgeInsets.only(top: top, bottom: AppSpacing.xl) +
                  ReadableWidth.cardInsetOf(context),
              itemCount: count + 1,
              findChildIndexCallback: (key) =>
                  key is ValueKey<int> ? count - key.value : 0,
              itemBuilder: (context, at) {
                if (at == 0) return const _NoticeRoom(key: ValueKey('notice'));
                final i = count - at;
                // 清除後舊的清單還在退場，不能再去拿已清掉的對話。
                if (i >= turns.length) return null;
                final enters = i >= _known;
                if (enters) _known = i + 1;
                return _TurnEntrance(
                  key: ValueKey(i),
                  enters: enters,
                  latest: at == 1,
                  gap: i == 0 ? 0 : AppSpacing.xl,
                  child: _Turn(
                    request: turns[i].request,
                    answer: widget.isRunning(i) ? null : turns[i].answer,
                    stopped: const {'未執行', '操作中斷'}.contains(turns[i].receipt),
                  ),
                );
              },
            ),
    );
  }
}

/// 「已套用・復原」浮在輸入框上方時，對話跟著它一起往上讓，剛做完的結果不被
/// 蓋住；提示收掉時一起退回來。
class _NoticeRoom extends StatelessWidget {
  const _NoticeRoom({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: AppNotice.of(context).presence,
    builder: (context, shown, _) {
      if (shown == null) return const SizedBox.shrink();
      final height = shown.height + AppSpacing.sm;
      final position = Scrollable.of(context).position;
      final still = _still(context);
      // 回看時不要為畫面外的最新訊息挪動舊對話。捲回底端時才
      // 逐步讓出還差的空間，提示仍在時也能看見完整回答。
      return ListenableBuilder(
        listenable: Listenable.merge([position, if (!still) shown.animation]),
        builder: (context, _) {
          final progress = still
              ? 1.0
              : AppMotion.menuCurve.transform(shown.animation.value);
          final room = height * progress - math.max(0, position.pixels);
          return SizedBox(height: math.max(0, room));
        },
      );
    },
  );
}

/// 新的一則從輸入框上緣長出來，原本的對話往上讓；字淡入。
class _TurnEntrance extends StatefulWidget {
  const _TurnEntrance({
    super.key,
    required this.enters,
    required this.latest,
    required this.gap,
    required this.child,
  });

  final bool enters;
  final bool latest;
  final double gap;
  final Widget child;

  @override
  State<_TurnEntrance> createState() => _TurnEntranceState();
}

class _TurnEntranceState extends State<_TurnEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: AppMotion.sheetIn,
    value: widget.enters ? 0 : 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller.value == 1 || _controller.isAnimating) return;
    if (_still(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizeTransition(
    sizeFactor: _controller.drive(CurveTween(curve: AppMotion.menuCurve)),
    alignment: AlignmentDirectional.topStart,
    child: FadeTransition(
      opacity: _controller.drive(CurveTween(curve: AppMotion.fadeCurve)),
      child: Padding(
        padding: EdgeInsets.only(top: widget.gap),
        child: _TurnBoundary(latest: widget.latest, child: widget.child),
      ),
    ),
  );
}

/// 沿用每一則原有的重畫邊界，只量最新一則實際長高多少。
class _TurnBoundary extends RepaintBoundary {
  const _TurnBoundary({required this.latest, required super.child});

  final bool latest;

  @override
  _RenderTurnBoundary createRenderObject(BuildContext context) =>
      _RenderTurnBoundary()
        ..position = latest ? Scrollable.of(context).position : null;

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderTurnBoundary renderObject,
  ) {
    renderObject.position = latest ? Scrollable.of(context).position : null;
  }
}

class _RenderTurnBoundary extends RenderRepaintBoundary {
  ScrollPosition? position;

  @override
  void performLayout() {
    final before = hasSize ? size : null;
    super.performLayout();
    if (before == null || before.width != size.width) return;
    if (position case final _ConversationPosition scroll) {
      scroll.keepReading(before.height, size.height);
    }
  }
}

class _Turn extends StatelessWidget {
  const _Turn({
    required this.request,
    required this.answer,
    required this.stopped,
  });

  final String request;

  /// null 是還在處理。
  final String? answer;

  /// 沒有做成：取消、停止、服務出錯、做到一半中斷。字用次要的顏色。
  final bool stopped;

  static const double _corner = 18;
  static const double _tail = 6;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = AppTextStyles.bodyBase.copyWith(color: scheme.onSurface);
    return Column(
      spacing: AppSpacing.lg,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FractionallySizedBox(
          alignment: Alignment.centerRight,
          widthFactor: 0.82,
          child: Align(
            alignment: Alignment.centerRight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: AppChrome.of(context).groupedSurface,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(_corner),
                  topRight: Radius.circular(_corner),
                  bottomLeft: Radius.circular(_corner),
                  bottomRight: Radius.circular(_tail),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: UiText(request, translate: false, style: style),
              ),
            ),
          ),
        ),
        // 回覆像正文直接寫在紙上，左緣和輸入框裡的字對齊。
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppGrouped.rowPadding,
          ),
          child: _Answer(
            answer: answer,
            style: style.copyWith(
              height: 1.65,
              color: stopped ? AppChrome.of(context).sectionText : null,
            ),
          ),
        ),
      ],
    );
  }
}

/// 處理中的呼吸和骨架同一個節奏。正在看確認框時，底下那頁先停著。
class _Breath extends StatefulWidget {
  const _Breath({required this.child});

  final Widget child;

  @override
  State<_Breath> createState() => _BreathState();
}

class _BreathState extends State<_Breath> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: AppMotion.skeletonPulse,
    value: 1,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_still(context)) {
      _pulse.value = 1;
    } else if (ModalRoute.isCurrentOf(context) == false) {
      _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true, min: 0.35, max: 1);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _pulse.drive(CurveTween(curve: AppMotion.fadeCurve)),
    child: RepaintBoundary(child: widget.child),
  );
}

/// 回覆的字：處理中時呼吸，做完時結果由左而右寫出來（同骨架換場，不論長短
/// 都一樣久），高度跟著長到位；之後改字（已復原）淡換。
class _Answer extends StatefulWidget {
  const _Answer({required this.answer, required this.style});

  final String? answer;
  final TextStyle style;

  @override
  State<_Answer> createState() => _AnswerState();
}

class _AnswerState extends State<_Answer> {
  /// 上一次換字是「處理中 → 結果」：這次的字用寫的。
  bool _writing = false;

  @override
  void didUpdateWidget(_Answer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.answer != widget.answer) {
      _writing = oldWidget.answer == null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final answer = widget.answer;
    // 讀屏只拿當下的完整回覆。提問和退場中的「處理中」都不混進來。
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: context.ui(answer ?? '處理中…'),
      liveRegion: _writing,
      child: SwapSwitcher(
        value: answer,
        decorative: true,
        duration: _writing ? AppMotion.skeletonReveal : AppMotion.fade,
        reverseDuration: AppMotion.menu,
        inCurve: _writing ? AppMotion.sweepProgress : AppMotion.textSwapInCurve,
        outCurve: AppMotion.textSwapOutCurve,
        transition: _writing
            ? (child, progress) => _WrittenIn(progress: progress, child: child)
            : null,
        alignment: Alignment.topLeft,
        stretch: true,
        resize: true,
        child: answer == null
            ? _Breath(
                child: UiText(
                  '處理中…',
                  style: widget.style.copyWith(
                    color: AppChrome.of(context).sectionText,
                  ),
                ),
              )
            : UiText(answer, style: widget.style),
      ),
    );
  }
}

/// 由左而右顯出來，右緣比左緣晚三成開始（同骨架換場，ADR 0025）。
class _WrittenIn extends StatelessWidget {
  const _WrittenIn({required this.progress, required this.child});

  final Animation<double> progress;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: progress,
    child: child,
    builder: (context, child) {
      const lag = AppMotion.skeletonSweepLag;
      double alphaAt(double x) => AppMotion.fadeCurve.transform(
        ((progress.value - lag * x) / (1 - lag)).clamp(0.0, 1.0),
      );
      const stops = [0.0, 0.25, 0.5, 0.75, 1.0];
      return ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (rect) => LinearGradient(
          stops: stops,
          colors: [
            for (final x in stops)
              const Color(0xFF000000).withValues(alpha: alphaAt(x)),
          ],
        ).createShader(rect),
        child: child,
      );
    },
  );
}

/// 停在畫面底部、鍵盤上方的一張卡片：輸入框，或還沒設定時的「設定 AI 服務」。
class AssistantDock extends StatelessWidget {
  const AssistantDock({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    return Padding(
      padding:
          ReadableWidth.cardInsetOf(context) +
          EdgeInsets.only(
            bottom: keyboard > 0
                ? keyboard + AppSpacing.sm
                : media.viewPadding.bottom + AppSpacing.md,
          ),
      child: Material(
        color: chrome.groupedSurface,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

/// 停在畫面底部的輸入框：一張卡片，上面打字、下面一行寫送到哪裡，右下一顆
/// 圓鈕，送出、停止與處理中都是它。
class AssistantComposer extends StatelessWidget {
  const AssistantComposer({
    super.key,
    required this.headerHeight,
    required this.field,
    required this.service,
    required this.phase,
    required this.onSend,
    required this.onStop,
  });

  final double headerHeight;
  final Widget field;

  /// 送到哪個服務；還沒讀出來時是 null，那一行先空著。
  final String? service;
  final ComposerPhase phase;
  final VoidCallback? onSend;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) =>
      AssistantDock(child: LayoutBuilder(builder: _layout));

  Widget _layout(BuildContext context, BoxConstraints constraints) {
    // 鍵盤和底部留白已由外層扣掉。先留一整行輸入，最擠時才借用頁首下的留白。
    final oneLine = const GroupedTextFieldRow(minLines: 1)
        .skeletonShape(context, width: constraints.maxWidth)
        .height;
    // 視窗剛好等於行高時，Flutter 會把多行的游標當作超高內容置中，
    // 鍵盤再升高時會只剩半行。多留一個實體像素，讓它照游標邊緣捲動。
    final inputHeight = oneLine + 1 / MediaQuery.devicePixelRatioOf(context);
    final height = math.max(inputHeight, constraints.maxHeight - headerHeight);
    const edge = AppSpacing.sm - _ComposerButton.reach;
    final room = height - inputHeight - edge;
    final line = AppTextStyles.lineHeightOf(
      context,
      AppTextStyles.bodySm,
    ).ceil();
    final lines = ((room - AppSpacing.sm * 2) / line).floor().clamp(0, 4);
    final compact = room < AppGlass.buttonSize || lines == 0;
    final controls = Padding(
      padding: EdgeInsets.fromLTRB(
        compact ? 0 : AppGrouped.rowPadding,
        0,
        edge,
        compact ? 0 : edge,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        spacing: AppSpacing.md,
        children: [
          Flexible(
            child: Padding(
              padding: EdgeInsets.symmetric(
                vertical: compact ? 0 : AppSpacing.sm,
              ),
              child: DragOverflowText(
                wholeGlyphEdge: true,
                child: UiText(
                  service == null ? '' : '${context.ui('送到')} $service',
                  translate: false,
                  maxLines: compact ? 1 : lines,
                  style: AppTextStyles.bodySm.copyWith(
                    color: AppChrome.of(context).sectionText,
                  ),
                ),
              ),
            ),
          ),
          _ComposerButton(phase: phase, onSend: onSend, onStop: onStop),
        ],
      ),
    );
    // 同一個輸入框跟著轉向，鍵盤進出時不中斷輸入或丟掉選取範圍。
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: height),
      child: Flex(
        direction: compact ? Axis.horizontal : Axis.vertical,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: compact
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.stretch,
        children: [
          Flexible(fit: compact ? FlexFit.tight : FlexFit.loose, child: field),
          if (compact) Expanded(child: controls) else controls,
        ],
      ),
    );
  }
}

enum ComposerPhase { idle, stoppable, applying }

class _ComposerButton extends StatelessWidget {
  const _ComposerButton({
    required this.phase,
    required this.onSend,
    required this.onStop,
  });

  final ComposerPhase phase;
  final VoidCallback? onSend;
  final VoidCallback? onStop;

  static const double _size = 34;

  /// 圓鈕四邊按得到的留白，整顆按得到 [AppGlass.buttonSize]。
  static const double reach = (AppGlass.buttonSize - _size) / 2;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final (onTap, label) = switch (phase) {
      ComposerPhase.idle => (onSend, '送出'),
      ComposerPhase.stoppable => (onStop, '停止'),
      ComposerPhase.applying => (null, '處理中…'),
    };
    final filled = phase == ComposerPhase.idle && onSend != null;
    final still = _still(context);
    final ink = filled ? scheme.onPrimary : chrome.sectionText;
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: context.ui(label),
      child: Tooltip(
        message: context.ui(label),
        excludeFromSemantics: true,
        child: PressScale(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(reach),
            child: AnimatedContainer(
              duration: still ? Duration.zero : AppMotion.menu,
              curve: AppMotion.menuCurve,
              width: _size,
              height: _size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // 沒有字時是底色淡淡的一圈，打了字才上主色。
                color: filled
                    ? scheme.primary
                    : chrome.sectionText.withValues(alpha: 0.14),
              ),
              child: SwapSwitcher(
                value: (phase, filled),
                decorative: true,
                duration: AppMotion.menu,
                child: switch (phase) {
                  ComposerPhase.idle => Icon(
                    Icons.arrow_upward_rounded,
                    size: 20,
                    color: ink,
                  ),
                  ComposerPhase.stoppable => Icon(
                    Icons.stop_rounded,
                    size: 20,
                    color: scheme.onSurface,
                  ),
                  ComposerPhase.applying => LoadingSpinner(
                    size: 16,
                    strokeWidth: 2,
                    color: chrome.sectionText,
                  ),
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
