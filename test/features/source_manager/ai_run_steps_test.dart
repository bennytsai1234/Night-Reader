// AI 工作的步驟（[AiRunSteps]）與做完換成結果（[AiRunList]）：找廣告、找書、
// 修書源與建立書源共用。

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_step.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_run_steps.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../../support/result_fade.dart';

const _done = AiRepairStepState.done;
const _running = AiRepairStepState.running;
const _waiting = AiRepairStepState.waiting;
const _failed = AiRepairStepState.failed;

void main() {
  Future<void> show(
    WidgetTester tester, {
    required List<AiRunStep> steps,
    bool finished = false,
    bool still = false,
    bool history = false,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: still),
        child: child!,
      ),
      home: Scaffold(
        body: AiRunList(
          stage: finished,
          fixed: [
            GroupedSection(children: const [GroupedRow(title: '找出重複的宣傳文字')]),
            if (history)
              GroupedSection(children: const [GroupedRow(title: '經過')]),
          ],
          sections: [
            if (finished)
              GroupedSection(children: const [GroupedRow(title: '套用範圍')])
            else
              GroupedSection(children: [AiRunSteps(steps)]),
          ],
        ),
      ),
    ),
  );

  List<AiRunStep> steps(List<AiRepairStepState> states) => [
    for (final (i, state) in states.indexed)
      (
        state: state,
        title: ['讀已存的章節', 'AI 找廣告', '試套規則'][i],
        detail: state == _done ? '3 本書，共 24 章' : null,
      ),
  ];

  testWidgets('一步一步往下走，標題留在原位；讀屏念得出做到哪裡', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, steps: steps([_running, _waiting, _waiting]));
    final first = tester.getTopLeft(find.text('讀已存的章節'));
    expect(find.bySemanticsLabel(RegExp('^進行中[^]*讀已存的章節')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^還沒開始')), findsNWidgets(2));
    await show(tester, steps: steps([_done, _running, _waiting]));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getTopLeft(find.text('讀已存的章節')).dx, first.dx);
    }
    expect(find.text('3 本書，共 24 章'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^做完[^]*讀已存的章節')), findsOneWidget);
    await show(tester, steps: steps([_done, _failed, _waiting]));
    await tester.pump(const Duration(seconds: 1));
    expect(find.bySemanticsLabel(RegExp('^失敗[^]*AI 找廣告')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('換步驟時字的粗細只停在固定幾種，不會每一格都要系統重找字型', (tester) async {
    await show(tester, steps: steps([_running, _waiting]));
    await tester.pump(const Duration(seconds: 1));
    await show(tester, steps: steps([_done, _running]));
    final weights = {'讀已存的章節': <int>[], 'AI 找廣告': <int>[]};
    // 系統挑字型在 400、500 之上各換一次，到 600 才自己加粗：換過去的時間點要
    // 和逐格漸變一樣。
    (bool, bool, bool) look(int weight) =>
        (weight > 400, weight > 500, weight >= 600);
    for (var i = 0; i < 40; i++) {
      for (final MapEntry(key: title, value: seen) in weights.entries) {
        final text = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.text(title),
            matching: find.byType(RichText),
          ),
        );
        final weight = text.text.style!.fontWeight!.value;
        if (seen.lastOrNull != weight) seen.add(weight);
        final planned = tester
            .widget<DefaultTextStyle>(
              find
                  .descendant(
                    of: find
                        .ancestor(
                          of: find.text(title),
                          matching: find.byType(AnimatedDefaultTextStyle),
                        )
                        .first,
                    matching: find.byType(DefaultTextStyle),
                  )
                  .first,
            )
            .style
            .fontWeight!
            .value;
        expect(look(weight), look(planned), reason: '第 $i 格，漸變到 $planned');
      }
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(weights['讀已存的章節'], [600, 550, 500, 400]);
    expect(weights['AI 找廣告'], [400, 500, 550, 600]);
  });

  testWidgets('多了細節時，下一步從原位往下讓開', (tester) async {
    await show(tester, steps: steps([_running, _waiting]));
    await tester.pump(const Duration(seconds: 1));
    double top() => tester.getTopLeft(find.text('AI 找廣告')).dy;
    final start = top();
    await show(tester, steps: steps([_done, _running]));
    expect(top(), start);
    await tester.pump(AppMotion.fade ~/ 2);
    final midway = top();
    await tester.pump(AppMotion.fade);
    expect(midway, inExclusiveRange(start, top()));
  });

  testWidgets('步驟事先不知道有幾步也照樣接上', (tester) async {
    await show(tester, steps: steps([_running]));
    await show(tester, steps: steps([_done, _running]));
    await tester.pump(const Duration(seconds: 1));
    await show(tester, steps: const []);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('做完換成結果：最上面不動，中間沒有整片空白的一格', (tester) async {
    await show(tester, steps: steps([_done, _done, _running]));
    await tester.pump(const Duration(seconds: 1));
    final top = tester.getRect(find.text('找出重複的宣傳文字'));
    await show(tester, steps: const [], finished: true);
    double shownOf(String text) => tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text(text),
            matching: find.byType(FadeTransition),
          ),
        )
        .fold(1, (shown, fade) => shown * fade.opacity.value);
    for (var i = 0; i < 20; i++) {
      await tester.pump(AppMotion.fade ~/ 20);
      final left = find.text('試套規則').evaluate().isEmpty ? 0.0 : shownOf('試套規則');
      expect(left + shownOf('套用範圍'), greaterThan(0.3), reason: '第 $i 格');
      expect(tester.getRect(find.text('找出重複的宣傳文字')), top);
    }
    await tester.pumpAndSettle();
    expect(find.text('試套規則'), findsNothing);
    expect(shownOf('套用範圍'), 1);
  });

  testWidgets('做完換成結果：還看不到時就先畫好，淡入的樣子與時長照舊，看得到了才念得到、按得到', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester, steps: steps([_done, _done, _running]));
    await tester.pump(const Duration(seconds: 1));
    await show(tester, steps: const [], finished: true);
    await expectResultFadesIn(tester, result: '套用範圍', old: '試套規則');
    semantics.dispose();
  });

  testWidgets('做完時上面多出一張卡片，底下照樣淡換', (tester) async {
    await show(tester, steps: steps([_done, _running]));
    await tester.pump(const Duration(seconds: 1));
    await show(tester, steps: const [], finished: true, history: true);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.text('經過'), findsOneWidget);
    expect(find.text('AI 找廣告'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('AI 找廣告'), findsNothing);
    expect(find.text('套用範圍'), findsOneWidget);
  });

  testWidgets('系統關閉動畫時直接到位', (tester) async {
    await show(tester, steps: steps([_done, _running]), still: true);
    await tester.pump();
    await show(tester, steps: const [], finished: true, still: true);
    await tester.pump();
    await tester.pump();
    expect(find.text('試套規則'), findsNothing);
    expect(find.text('AI 找廣告'), findsNothing);
    expect(find.text('套用範圍').hitTestable(), findsOneWidget);
  });

  testWidgets('進場骨架和換上的步驟一樣高', (tester) async {
    final rows = AiRunSteps(steps([_done, _failed, _waiting]));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 360, child: rows),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    final shape = rows.skeletonShape(
      tester.element(find.byType(AiRunSteps)),
      width: 360,
    );
    expect(
      tester.getSize(find.byType(AiRunSteps)).height,
      moreOrLessEquals(shape.height, epsilon: 0.5),
    );
  });
}
