import 'package:flutter/material.dart';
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
import 'package:night_reader/shared/widgets/text/ui_text.dart';

bool _still(BuildContext context) => MediaQuery.disableAnimationsOf(context);

/// 對話：最新的在最下面、貼著輸入框，往上捲看以前的。只建畫面附近的幾則。
class AssistantConversation extends StatefulWidget {
  const AssistantConversation({
    super.key,
    required this.turns,
    required this.isRunning,
  });

  final List<AssistantTurn> turns;
  final bool Function(int index) isRunning;

  @override
  State<AssistantConversation> createState() => _AssistantConversationState();
}

class _AssistantConversationState extends State<AssistantConversation> {
  /// 打開頁面時就有的那幾則直接畫；之後送出的才有進場。
  late int _known = widget.turns.length;

  @override
  void didUpdateWidget(AssistantConversation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.turns.length < _known) _known = widget.turns.length;
  }

  @override
  Widget build(BuildContext context) {
    final turns = widget.turns;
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
              reverse: true,
              padding:
                  EdgeInsets.only(top: top, bottom: AppSpacing.xl) +
                  ReadableWidth.cardInsetOf(context),
              itemCount: turns.length + 1,
              findChildIndexCallback: (key) =>
                  key is ValueKey<int> ? turns.length - key.value : 0,
              itemBuilder: (context, at) {
                if (at == 0) return const _NoticeRoom(key: ValueKey('notice'));
                final i = turns.length - at;
                return _TurnEntrance(
                  key: ValueKey(i),
                  enters: i >= _known,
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
    builder: (context, shown, _) => shown == null
        ? const SizedBox.shrink()
        : SizeTransition(
            sizeFactor: shown.animation.drive(
              CurveTween(curve: AppMotion.menuCurve),
            ),
            child: SizedBox(height: shown.height + AppSpacing.sm),
          ),
  );
}

/// 新的一則從輸入框上緣長出來，原本的對話往上讓；字淡入。
class _TurnEntrance extends StatefulWidget {
  const _TurnEntrance({
    super.key,
    required this.enters,
    required this.gap,
    required this.child,
  });

  final bool enters;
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
        child: RepaintBoundary(child: widget.child),
      ),
    ),
  );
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
        const SizedBox(height: AppSpacing.lg),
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

/// 處理中的呼吸：濃淡和骨架的呼吸同一個節奏，停下時淡回全濃。
class _Breath extends StatefulWidget {
  const _Breath({required this.active, required this.child});

  final bool active;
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

  void _sync() {
    if (widget.active && !_still(context)) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true, min: 0.35, max: 1);
    } else {
      _pulse.animateTo(1, duration: AppMotion.fade, curve: AppMotion.fadeCurve);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(_Breath oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _sync();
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
    final still = _still(context);
    final answer = widget.answer;
    return AnimatedSize(
      duration: still ? Duration.zero : AppMotion.fade,
      curve: AppMotion.menuCurve,
      alignment: Alignment.topLeft,
      child: SwapSwitcher(
        value: answer,
        duration: _writing ? AppMotion.skeletonReveal : AppMotion.fade,
        reverseDuration: AppMotion.menu,
        inCurve: _writing ? AppMotion.sweepProgress : AppMotion.textSwapInCurve,
        outCurve: AppMotion.textSwapOutCurve,
        transition: _writing
            ? (child, progress) => _WrittenIn(progress: progress, child: child)
            : null,
        alignment: Alignment.topLeft,
        stretch: true,
        child: SizedBox(
          width: double.infinity,
          child: answer == null
              ? _Breath(
                  active: true,
                  child: UiText(
                    '處理中…',
                    style: widget.style.copyWith(
                      color: AppChrome.of(context).sectionText,
                    ),
                  ),
                )
              : UiText(answer, style: widget.style),
        ),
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
  const AssistantDock({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final media = MediaQuery.of(context);
    final keyboard = media.viewInsets.bottom;
    return ColoredBox(
      color: chrome.groupedBackground,
      child: Padding(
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
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ),
    );
  }
}

/// 停在畫面底部的輸入框：一張卡片，上面打字、下面一行寫送到哪裡，右下一顆
/// 圓鈕，送出、停止與處理中都是它。
class AssistantComposer extends StatelessWidget {
  const AssistantComposer({
    super.key,
    required this.controller,
    required this.service,
    required this.phase,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;

  /// 送到哪個服務；還沒讀出來時是 null，那一行先空著。
  final String? service;
  final ComposerPhase phase;
  final VoidCallback? onSend;
  final VoidCallback? onStop;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    return AssistantDock(
      children: [
        GroupedTextFieldRow(
          controller: controller,
          hintText: '想做什麼',
          keyboardType: TextInputType.multiline,
          minLines: 1,
          maxLines: 5,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppGrouped.rowPadding,
            0,
            AppSpacing.sm - _ComposerButton.reach,
            AppSpacing.sm - _ComposerButton.reach,
          ),
          child: Row(
            children: [
              Expanded(
                // 字放大時換行，不切掉：要送到哪裡得看得完。
                child: UiText(
                  service == null ? '' : '${context.ui('送到')} $service',
                  translate: false,
                  maxLines: 4,
                  style: AppTextStyles.bodySm.copyWith(
                    color: chrome.sectionText,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              _ComposerButton(phase: phase, onSend: onSend, onStop: onStop),
            ],
          ),
        ),
      ],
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
