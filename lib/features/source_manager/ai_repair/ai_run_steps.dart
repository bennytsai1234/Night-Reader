import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_shapes.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// AI 工作（修書源、建立書源、找書、找廣告）的一步。
typedef AiRunStep = ({AiRepairStepState state, String title, String? detail});

/// 照先後排的步驟，圖示之間一條細線：走過的一段填成做完的顏色，做到哪裡
/// 看線就知道。
class AiRunSteps extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const AiRunSteps(this.steps, {super.key});

  final List<AiRunStep> steps;

  /// 每一步的字從哪裡開始，和列首同樣大圖示的列對齊。
  static const double textInset =
      AppGrouped.rowPadding + _icon + AppGrouped.iconGap;

  @override
  bool get hasLeading => true;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final marks = <SkeletonShape>[];
    var height = 0.0;
    for (final step in steps) {
      final shape = GroupedRow(
        leading: Icon(Icons.circle_outlined, size: _icon),
        title: step.title,
        maxTitleLines: 3,
        subtitle: step.detail,
        showChevron: false,
      ).skeletonShape(context, width: width);
      marks.addAll(shape.marksAt(Offset(0, height)));
      height += shape.height;
    }
    return GroupedItemShape(height, marks: marks);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final (i, step) in steps.indexed)
        _LinedStep(
          step: step,
          above: i == 0 ? null : steps[i - 1].state,
          last: i == steps.length - 1,
        ),
    ],
  );
}

/// 圖示的大小，和同一張卡片其他列首圖示一樣，字才對得齊。
const double _icon = 22;
const _stepPadding = EdgeInsets.symmetric(
  horizontal: AppGrouped.rowPadding,
  vertical: AppGrouped.rowInset,
);

class _LinedStep extends StatelessWidget {
  const _LinedStep({
    required this.step,
    required this.above,
    required this.last,
  });

  final AiRunStep step;

  /// 上一步的狀態；第一步是 null。
  final AiRepairStepState? above;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    double passed(AiRepairStepState? state) =>
        state == AiRepairStepState.done ? 1 : 0;
    return MergeSemantics(
      child: TweenAnimationBuilder<Offset>(
        // dx 是上半段、dy 是下半段填了多少；上一步做完，線先走到底，再走進
        // 這一步，兩段接成一筆。
        tween: Tween(end: Offset(passed(above), passed(step.state))),
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : AppMotion.spring,
        builder: (context, filled, child) => CustomPaint(
          painter: _StepLinePainter(
            above: above == null
                ? null
                : AppMotion.stepLineInCurve.transform(filled.dx),
            below: last
                ? null
                : AppMotion.stepLineOutCurve.transform(filled.dy),
            track: chrome.separator,
            ink: context.success.withValues(alpha: 0.55),
          ),
          child: child,
        ),
        child: Padding(
          padding: _stepPadding,
          child: Row(
            spacing: AppGrouped.iconGap,
            children: [
              _StepMark(state: step.state),
              Expanded(child: _StepText(step: step)),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepLinePainter extends CustomPainter {
  const _StepLinePainter({
    required this.above,
    required this.below,
    required this.track,
    required this.ink,
  });

  final double? above;
  final double? below;
  final Color track;
  final Color ink;

  /// 線離圖示多遠。
  static const double _gap = 4;

  @override
  void paint(Canvas canvas, Size size) {
    const x = AppGrouped.rowPadding + _icon / 2;
    final paint = Paint()
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    void segment(double top, double bottom, double filled) {
      if (bottom <= top) return;
      canvas.drawLine(Offset(x, top), Offset(x, bottom), paint..color = track);
      if (filled > 0) {
        canvas.drawLine(
          Offset(x, top),
          Offset(x, top + (bottom - top) * filled),
          paint..color = ink,
        );
      }
    }

    final middle = size.height / 2;
    if (above case final filled?) {
      segment(0, middle - _icon / 2 - _gap, filled);
    }
    if (below case final filled?) {
      segment(middle + _icon / 2 + _gap, size.height, filled);
    }
  }

  @override
  bool shouldRepaint(_StepLinePainter old) =>
      old.above != above ||
      old.below != below ||
      old.track != track ||
      old.ink != ink;
}

/// 一步的圖示：換狀態時原地淡換，還沒輪到的是小圓點。
class _StepMark extends StatelessWidget {
  const _StepMark({required this.state});

  final AiRepairStepState state;

  @override
  Widget build(BuildContext context) => Semantics(
    excludeSemantics: true,
    label: context.ui(switch (state) {
      AiRepairStepState.done => '做完',
      AiRepairStepState.failed => '失敗',
      AiRepairStepState.running => '進行中',
      AiRepairStepState.waiting => '還沒開始',
    }),
    child: SizedBox.square(
      dimension: _icon,
      child: SwapSwitcher(
        value: state,
        decorative: true,
        child: switch (state) {
          AiRepairStepState.done => Icon(
            Icons.check_circle_rounded,
            size: _icon,
            color: context.success,
          ),
          AiRepairStepState.failed => Icon(
            Icons.cancel_rounded,
            size: _icon,
            color: context.danger,
          ),
          AiRepairStepState.running => LoadingSpinner(
            size: _icon - 4,
            strokeWidth: 2,
            color: Theme.of(context).colorScheme.primary,
          ),
          AiRepairStepState.waiting => SizedBox.square(
            dimension: 8,
            child: DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppChrome.of(context).sectionText.withValues(alpha: 0.4),
              ),
            ),
          ),
        },
      ),
    ),
  );
}

/// 步驟名與細節：正在做的粗一點，還沒輪到的用次要字色；字換掉時淡換。
class _StepText extends StatelessWidget {
  const _StepText({required this.step});

  final AiRunStep step;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final waiting = step.state == AiRepairStepState.waiting;
    final running = step.state == AiRepairStepState.running;
    final detail = step.detail;
    final still = MediaQuery.disableAnimationsOf(context);
    final title = AnimatedDefaultTextStyle(
      duration: still ? Duration.zero : AppMotion.fade,
      curve: AppMotion.fadeCurve,
      // 這裡整個換掉預設字樣，字族要自己接回來。
      style: DefaultTextStyle.of(context).style.merge(
        AppTextStyles.bodyBase.copyWith(
          height: 1.3,
          color: waiting ? chrome.sectionText : scheme.onSurface,
          fontWeight: running ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      child: _SteppedWeight(
        child: DragOverflowText(child: UiText(step.title, maxLines: 3)),
      ),
    );
    final about = detail == null || detail.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 2),
            child: DragOverflowText(
              child: UiText(
                detail,
                maxLines: 2,
                style: AppTextStyles.bodySm.copyWith(
                  height: 1.3,
                  color: chrome.sectionText,
                ),
              ),
            ),
          );
    // 把列的最小高度也算進動畫，否則細節還沒長出來，下一列就先跳下去。
    // 進度數字變了但仍在同一步時直接改字。
    final minHeight = detail?.isNotEmpty ?? false
        ? AppGrouped.rowTallMinHeight
        : AppGrouped.rowMinHeight;
    final text = ConstrainedBox(
      constraints: BoxConstraints(minHeight: minHeight - _stepPadding.vertical),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          title,
          SwapSwitcher(
            value: (step.state, detail == null),
            inCurve: AppMotion.textSwapInCurve,
            outCurve: AppMotion.textSwapOutCurve,
            alignment: Alignment.topLeft,
            stretch: true,
            child: about,
          ),
        ],
      ),
    );
    if (still) return text;
    return AnimatedSize(
      duration: AppMotion.fade,
      curve: AppMotion.menuCurve,
      alignment: Alignment.topLeft,
      child: text,
    );
  }
}

/// AI 工作的頁面：上面幾張卡片（[fixed]：要求、步驟）一直在原位，做完時底下
/// 的 [sections] 換成結果，舊的退到一半新的就進來（[AppMotion.stageSwapInCurve]）。
///
/// 推入的途中照一般的清單給，骨架才排得出每一張卡片（ADR 0029）；進場播完
/// 才把會換的那幾張收成一塊。
class AiRunList extends StatefulWidget {
  const AiRunList({
    super.key,
    required this.stage,
    required this.fixed,
    required this.sections,
    this.paintAhead = true,
  });

  /// 第一筆紀錄出現時把底下的卡片往下推，原本的操作仍能按。
  static Widget history(BuildContext context, GroupedSection? section) {
    final child = section ?? const SizedBox.shrink();
    return _Stage(
      sections: [?section],
      child: MediaQuery.disableAnimationsOf(context)
          ? child
          : AnimatedSize(
              duration: AppMotion.sheetIn,
              curve: AppMotion.menuCurve,
              alignment: Alignment.topCenter,
              child: child,
            ),
    );
  }

  /// 換了就換場；做到哪一步不算。
  final Object stage;
  final List<Widget> fixed;
  final List<Widget> sections;

  /// 結果還看不到的那幾格就先把字畫好。那幾格本來就忙的頁面關掉，不再加工作。
  final bool paintAhead;

  @override
  State<AiRunList> createState() => _AiRunListState();
}

class _AiRunListState extends State<AiRunList> {
  bool? _entered;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entered != null) return;
    final route = pageRouteOf(context);
    _entered =
        route == null ||
        (!route.offstage && (route.animation?.isCompleted ?? true));
    if (_entered!) return;
    TransitionSettled.entered(context).then((_) {
      if (mounted) setState(() => _entered = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: widget.sections,
    );
    return GroupedListView(
      children: [
        ...widget.fixed,
        if (_entered!)
          _Stage(
            // 整批修復的結果陸續列出時，底下的操作仍接續同一塊。
            key: const ValueKey('stage'),
            sections: widget.sections,
            child: SwapSwitcher(
              value: widget.stage,
              inCurve: widget.paintAhead
                  ? const _PaintedAhead(AppMotion.stageSwapInCurve)
                  : AppMotion.stageSwapInCurve,
              outCurve: AppMotion.stageSwapOutCurve,
              alignment: Alignment.topCenter,
              stretch: true,
              child: widget.paintAhead
                  ? _InertUntilSeen(child: column)
                  : column,
            ),
          )
        else
          ...widget.sections,
      ],
    );
  }
}

/// 照 [curve] 淡入，還全透明的那幾格改成看不出來的一點點（[unseen]）：全透明的
/// 內容不會畫，字第一次畫要的時間就全擠在開始看得到的那一格。
class _PaintedAhead extends Curve {
  const _PaintedAhead(this.curve);

  /// 到這個不透明度為止都當成還看不到。
  static const double unseen = 1 / 255;

  final Curve curve;

  @override
  double transformInternal(double t) => math.max(unseen, curve.transform(t));
}

/// 淡入到看得見之前（[_PaintedAhead.unseen]），讀屏念不到、也按不到 [child]。
class _InertUntilSeen extends SingleChildRenderObjectWidget {
  const _InertUntilSeen({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderInertUntilSeen();
}

class _RenderInertUntilSeen extends RenderProxyBox {
  Animation<double>? _fade;
  bool _seen = true;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? above = parent;
    while (above != null && above is! RenderAnimatedOpacity) {
      above = above.parent;
    }
    _fade = (above as RenderAnimatedOpacity?)?.opacity?..addListener(_look);
    _look();
  }

  @override
  void detach() {
    _fade?.removeListener(_look);
    _fade = null;
    super.detach();
  }

  void _look() {
    final seen = (_fade?.value ?? 1) > _PaintedAhead.unseen;
    if (seen == _seen) return;
    _seen = seen;
    markNeedsSemanticsUpdate();
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _seen && super.hitTest(result, position: position);

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    if (_seen) super.visitChildrenForSemantics(visitor);
  }
}

/// 會換場的那幾張卡片收成的一塊。清單換好內容後項目數變了還會再問一次
/// 大小，照裡面每一張疊起來答。
class _Stage extends StatelessWidget implements GroupedSkeletonItem {
  const _Stage({super.key, required this.sections, required this.child});

  final List<Widget> sections;
  final Widget child;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    var height = 0.0;
    final marks = <SkeletonShape>[];
    for (final section in sections) {
      final shape = GroupedItemShape.of(
        section,
        context: context,
        width: width,
      );
      marks.addAll(shape.marksAt(Offset(0, height)));
      height += shape.height;
    }
    return GroupedItemShape(height, marks: marks);
  }

  @override
  Widget build(BuildContext context) => child;
}

/// 粗細漸變途中只停在幾種粗細（600、550、500、400）。漸變每一格給一個新的數字
/// （587、563……），系統每次都要重新找一次字型，第一次換時每一格多好幾毫秒。
///
/// 停在哪幾種照系統挑字型的規則，換過去的時間點才和逐格漸變一樣：往上取整百；
/// 501～599 停在 550，因為 600 是假粗體的門檻，字型只有一般粗細時，到 600
/// 系統才自己加粗。
class _SteppedWeight extends StatelessWidget {
  const _SteppedWeight({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final weight = DefaultTextStyle.of(context).style.fontWeight?.value ?? 400;
    final step = weight > 500 && weight < 600
        ? 550
        : (weight / 100).ceil() * 100;
    return DefaultTextStyle.merge(
      style: TextStyle(fontWeight: FontWeight(step)),
      child: child,
    );
  }
}
