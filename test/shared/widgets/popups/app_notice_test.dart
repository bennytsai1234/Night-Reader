import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

void main() {
  late BuildContext context;
  late AppNotice notices;
  final bar = find.byType(SnackBar);
  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    notices = AppNotice.of(context);
  }

  testWidgets('連續發出提示，只顯示最後一條，舊操作不能關掉新提示', (tester) async {
    await open(tester);
    final old = notices.show('第一條');
    await tester.pumpAndSettle();
    notices.show('第二條');
    notices.show('第三條');
    old.close();
    await tester.pump();
    expect(find.text('第一條'), findsNothing);
    expect(find.text('第二條'), findsNothing);
    expect(find.text('第三條'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('有按鈕也只停四秒', (tester) async {
    await open(tester);
    notices.show('需要登入', action: (label: '登入', onPressed: () {}));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 3800));
    expect(find.text('登入'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('向下滑會收起提示，不執行按鈕', (tester) async {
    await open(tester);
    var acted = false;
    notices.show('需要登入', action: (label: '登入', onPressed: () => acted = true));
    await tester.pumpAndSettle();
    await tester.drag(find.text('需要登入'), const Offset(0, 140));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(acted, isFalse);
  });

  testWidgets('復原保有完整四秒，等待中的普通訊息只顯示最新一則', (tester) async {
    await open(tester);
    UndoNotice().show(context, message: (_) => '已刪除', undo: () => fail('未按復原'));
    await tester.pumpAndSettle();
    notices.show('舊訊息');
    notices.show('新訊息');
    await tester.pump(const Duration(milliseconds: 3800));
    expect(find.text('復原'), findsOneWidget);
    expect(find.text('新訊息'), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsNothing);
    expect(find.text('舊訊息'), findsNothing);
    expect(find.text('新訊息'), findsOneWidget);
  });

  testWidgets('最後一秒才收到的結果在同一條淡換，還能看足四秒', (tester) async {
    await open(tester);
    final progress = notices.progress('正在檢查');
    await tester.pumpAndSettle();
    final original = tester.element(bar);
    await tester.pump(const Duration(seconds: 29));
    progress.finish('更新完成');
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    expect(tester.element(bar), same(original));
    for (final label in ['正在檢查', '更新完成']) {
      final fades = tester.widgetList<FadeTransition>(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(
        fades.any((f) => f.opacity.value > 0 && f.opacity.value < 1),
        isTrue,
        reason: label,
      );
    }
    await tester.pump(AppMotion.fade);
    expect(find.text('正在檢查'), findsNothing);
    await tester.pump(const Duration(milliseconds: 3650) - AppMotion.fade);
    expect(find.text('更新完成'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('進行中超過三十秒收起，晚回的結果仍有可用按鈕', (tester) async {
    await open(tester);
    final progress = notices.progress('正在讀取');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 29));
    expect(find.text('正在讀取'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    var called = 0;
    progress.finish('無法讀取', action: (label: '登入', onPressed: () => called++));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登入'));
    await tester.pumpAndSettle();
    expect(called, 1);
    expect(bar, findsNothing);
  });

  testWidgets('進行中被新提示取代後，結果當成新提示', (tester) async {
    await open(tester);
    final progress = notices.progress('正在檢查');
    await tester.pumpAndSettle();
    notices.show('已複製');
    await tester.pumpAndSettle();
    expect(find.text('已複製'), findsOneWidget);
    progress.finish('有更新');
    await tester.pumpAndSettle();
    expect(find.text('有更新'), findsOneWidget);
    expect(find.text('正在檢查'), findsNothing);
    expect(find.text('已複製'), findsNothing);
  });

  testWidgets('按復原時才顯示已完成的結果，不再閃過進行中', (tester) async {
    await open(tester);
    var count = 0;
    UndoNotice().show(context, message: (_) => '已刪除', undo: () => count++);
    await tester.pumpAndSettle();
    notices.progress('進行中').finish('完成');
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(count, 1);
    expect(find.text('進行中'), findsNothing);
    expect(find.text('完成'), findsOneWidget);
  });

  testWidgets('按下動作後立刻出現的新提示不會被一起收掉', (tester) async {
    await open(tester);
    notices.show(
      '需要登入',
      action: (label: '登入', onPressed: () => notices.show('已登入')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('登入'));
    await tester.pumpAndSettle();
    expect(find.text('已登入'), findsOneWidget);
  });
  for (final tap in [true, false]) {
    testWidgets('同步提示${tap ? "按下跳過去" : "六秒到期"}後被取代，不重播', (tester) async {
      await open(tester);
      notices.syncHint(
        '雲端進度',
        action: (label: '跳過去', onPressed: () => notices.show('載入失敗')),
        resume: true,
      );
      await tester.pumpAndSettle();
      if (tap) {
        await tester.tap(find.text('跳過去'));
      } else {
        await tester.pump(const Duration(milliseconds: 6050));
        await tester.pump(const Duration(milliseconds: 50));
        notices.show('下載完成');
      }
      await tester.pumpAndSettle();
      expect(find.text(tap ? '載入失敗' : '下載完成'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('雲端進度'), findsNothing);
    });
  }

  testWidgets('進行中的工作被取代，離頁可收回延後顯示的結果', (tester) async {
    await open(tester);
    final progress = notices.progress('正在重新取得本章');
    await tester.pumpAndSettle();
    UndoNotice().show(context, message: (_) => '已加入書籤', undo: () {});
    progress.finish(
      '未取得本章',
      action: (label: '換源', onPressed: () => fail('離頁後不再換源')),
    );
    progress.close();
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });
}
