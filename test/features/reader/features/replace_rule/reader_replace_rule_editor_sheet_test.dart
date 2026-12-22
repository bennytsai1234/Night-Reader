import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_edit_form.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_editor_sheet.dart';
import 'package:night_reader/features/reader/features/replace_rule/replace_rule_drafts.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_edit_test_panel.dart';
import 'package:night_reader/shared/localization/app_localizations.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';

/// 打開編輯畫面後等第一次試跑跑完（試跑在另一個 isolate，結果區在那之前是
/// 呼吸中的骨架），再等畫面靜止。
Future<void> settleWithFirstPreview(WidgetTester tester) async {
  await tester.pump();
  final pending = find.byType(SkeletonText);
  for (var i = 0; i < 200 && pending.evaluate().isNotEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    // 規則的執行期限照測試的時鐘走，跟著推進。
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(pending, findsNothing, reason: '第一次試跑沒有跑完');
  await tester.pumpAndSettle();
}

void main() {
  setUp(ReplaceRuleDrafts.instance.clear);

  testWidgets('打開時試跑還沒跑完：結果區畫骨架、不寫「(無結果)」；跑完才換上結果', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ReaderReplaceRuleEditorSheet.show(
                context,
                rule: ReplaceRule(name: '去廣告', pattern: r'junk\d+'),
                testSample: '甲junk123乙',
                onSave: (_) async {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('(無結果)'), findsNothing);
    expect(find.byType(SkeletonText), findsOneWidget);

    await settleWithFirstPreview(tester);
    expect(find.text('甲乙'), findsOneWidget);
    expect(find.text('(無結果)'), findsNothing);
  });

  group('ReplaceEditTestPanel', () {
    Future<void> pumpPanel(WidgetTester tester, String? result) async {
      final input = TextEditingController(text: '甲乙');
      addTearDown(input.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReplaceEditTestPanel(
                testInputCtrl: input,
                testResult: result,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('規則把字全刪光時才寫「(無結果)」', (tester) async {
      await pumpPanel(tester, '');
      expect(find.text('(無結果)'), findsOneWidget);
      expect(find.byType(SkeletonText), findsNothing);
    });

    testWidgets('試跑結果可以選取，長按有中文工具列、複製得到整段字', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied =
                (call.arguments as Map<Object?, Object?>)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final input = TextEditingController(text: '甲乙');
      addTearDown(input.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppMaterialLocalizations.delegate],
          home: Scaffold(
            body: SingleChildScrollView(
              child: ReplaceEditTestPanel(
                testInputCtrl: input,
                testResult: '甲乙丙丁',
              ),
            ),
          ),
        ),
      );

      await tester.longPress(find.text('甲乙丙丁'));
      await tester.pumpAndSettle();
      expect(find.text('複製'), findsOneWidget, reason: '中文的系統選字工具列');
      await tester.tap(find.text('複製'));
      await tester.pump();
      expect(copied, isNotNull);
      expect(copied, isNotEmpty);
      expect('甲乙丙丁', contains(copied!));
    });
  });

  testWidgets('a rule filled in from the selection opens as a new rule with '
      'the text and the paragraph to test on; saving keeps it plain text for '
      'every book', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    ReplaceRule? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ReaderReplaceRuleEditorSheet.show(
                context,
                rule: ReplaceRule(
                  name: '城門',
                  group: '選字替換',
                  pattern: '城門',
                  isRegex: false,
                ),
                testSample: '天色漸暗，城門即將關閉。',
                onSave: (rule) async => saved = rule,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleWithFirstPreview(tester);

    expect(find.text('新增規則'), findsOneWidget);
    expect(find.text('天色漸暗，城門即將關閉。'), findsOneWidget);
    final replacement = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.controller?.text == '' &&
          widget.enabled != false,
    );
    expect(replacement, findsWidgets);

    await tester.tap(find.text('儲存'));
    await tester.pumpAndSettle();
    expect(saved?.pattern, '城門');
    expect(saved?.group, '選字替換');
    expect(saved?.isRegex, isFalse);
    expect(saved?.scope ?? '', isEmpty, reason: '套用到所有書');
  });

  testWidgets('save stays grey without a name or a pattern; a pattern made '
      'only of full-width spaces is one', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ReaderReplaceRuleEditorSheet.show(
                context,
                rule: ReplaceRule(name: '', pattern: '　　'),
                onSave: (_) async {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleWithFirstPreview(tester);
    bool enabled() =>
        tester
            .widget<GlassTextButton>(find.widgetWithText(GlassTextButton, '儲存'))
            .onPressed !=
        null;
    final form = tester.widget<ReplaceEditForm>(find.byType(ReplaceEditForm));
    expect(enabled(), isFalse, reason: '沒有名稱');

    form.nameCtrl.text = '移除縮排';
    await tester.pump();
    expect(enabled(), isTrue);

    form.patternCtrl.text = '';
    await tester.pump();
    expect(enabled(), isFalse, reason: '沒有替換內容');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('a rule that backtracks for a long time is stopped at its time '
      'limit without freezing the sheet, and the next edit replaces the '
      'result', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final sample = '${'a' * 30}!';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ReaderReplaceRuleEditorSheet.show(
                context,
                rule: ReplaceRule(
                  name: '回溯',
                  pattern: r'^(a+)+$',
                  replacement: 'x',
                  timeoutMillisecond: 200,
                ),
                testSample: sample,
                onSave: (_) async {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleWithFirstPreview(tester);

    // 試跑在另一個 isolate：等它開始套用規則，再讓期限到。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.text('規則「回溯」執行超過 200 毫秒，已停止'), findsOneWidget);

    // 改逾時：還在跑的那次作廢，照新的期限重跑。
    final timeout = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.controller?.text == '200',
    );
    await tester.enterText(timeout, '100');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(find.text('規則「回溯」執行超過 100 毫秒，已停止'), findsOneWidget);

    final input = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.controller?.text == sample,
    );
    await tester.enterText(input, 'aaa');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    // 替換內容的輸入框也是 x，只看結果區的字。
    expect(
      find.byWidgetPredicate((widget) => widget is Text && widget.data == 'x'),
      findsOneWidget,
    );
    expect(find.text('規則「回溯」執行超過 200 毫秒，已停止'), findsNothing);
  });

  testWidgets('按了儲存、還沒存好就關掉編輯畫面：存好之後呼叫的一方才收到結果', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final writing = Completer<void>();
    var saved = false;
    bool? savedWhenClosed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                // 同閱讀器的「新增規則」：關掉之後看存了沒，存了才重載正文。
                await ReaderReplaceRuleEditorSheet.show(
                  context,
                  rule: ReplaceRule(name: '城門', pattern: '城門', isRegex: false),
                  onSave: (rule) async {
                    await writing.future;
                    saved = true;
                  },
                );
                savedWhenClosed = saved;
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleWithFirstPreview(tester);
    await tester.tap(find.text('儲存'));
    await tester.pump();

    // 資料庫還在寫：按返回關掉編輯畫面。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('新增規則'), findsNothing);
    expect(savedWhenClosed, isNull, reason: '還沒存好，呼叫的一方還在等');

    writing.complete();
    await tester.pumpAndSettle();
    expect(savedWhenClosed, isTrue);
  });

  group('複製、貼上一條規則', () {
    late String? clipboard;

    Future<void> openEditor(
      WidgetTester tester, {
      required ReplaceRule rule,
      required Future<void> Function(ReplaceRule rule) onSave,
    }) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          switch (call.method) {
            case 'Clipboard.setData':
              clipboard = (call.arguments as Map)['text'] as String?;
            case 'Clipboard.getData':
              return clipboard == null ? null : {'text': clipboard};
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => ReaderReplaceRuleEditorSheet.show(
                  context,
                  rule: rule,
                  onSave: onSave,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
    }

    Future<void> tapRow(WidgetTester tester, String label) async {
      await tester.scrollUntilVisible(
        find.text(label),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    testWidgets('複製規則：畫面上的這條寫成 Legado 讀得懂的 JSON', (tester) async {
      clipboard = null;
      await openEditor(
        tester,
        rule: ReplaceRule(
          id: 1700000000001,
          name: '去廣告',
          pattern: '廣告',
          scopeTitle: true,
          order: 3,
        ),
        onSave: (_) async {},
      );
      await tapRow(tester, '複製規則');

      final copied = jsonDecode(clipboard!) as Map<String, dynamic>;
      expect(copied['id'], 1700000000001);
      expect(copied['name'], '去廣告');
      expect(copied['pattern'], '廣告');
      expect(copied['scopeTitle'], isTrue);
      expect(copied['isRegex'], isTrue);
      expect(shownNotices('已複製替換規則'), 1);
    });

    testWidgets('貼上規則：欄位換成剪貼簿那一條，編號與順序留著這一條的', (tester) async {
      clipboard = jsonEncode({
        'id': 99,
        'name': '貼來的',
        'group': '淨化',
        'pattern': r'\d+',
        'replacement': '#',
        'scopeTitle': 1,
        'scopeContent': 0,
        'isRegex': true,
        'isEnabled': false,
        'timeoutMillisecond': 1234,
        'order': 50,
      });
      ReplaceRule? saved;
      await openEditor(
        tester,
        rule: ReplaceRule(id: 7, name: '原本的', pattern: 'a', order: 3),
        onSave: (rule) async => saved = rule,
      );
      await tapRow(tester, '貼上規則');
      await tester.tap(find.text('儲存'));
      await tester.pumpAndSettle();

      expect(saved?.id, 7);
      expect(saved?.order, 3);
      expect(saved?.name, '貼來的');
      expect(saved?.group, '淨化');
      expect(saved?.pattern, r'\d+');
      expect(saved?.replacement, '#');
      expect(saved?.scopeTitle, isTrue);
      expect(saved?.scopeContent, isFalse);
      expect(saved?.isEnabled, isFalse);
      expect(saved?.timeoutMillisecond, 1234);
    });

    testWidgets('剪貼簿裡不是規則時提示，欄位不動', (tester) async {
      clipboard = 'hello';
      ReplaceRule? saved;
      await openEditor(
        tester,
        rule: ReplaceRule(id: 7, name: '原本的', pattern: 'a'),
        onSave: (rule) async => saved = rule,
      );
      await tapRow(tester, '貼上規則');
      expect(shownNotices('剪貼簿裡不是替換規則'), 1);
      // 提示浮在面板上面，點得到的是提示本身。
      final hit = tester.hitTestOnBinding(
        tester.getCenter(find.text('剪貼簿裡不是替換規則').hitTestable()),
      );
      expect(
        hit.path.any(
          (e) => e.target.runtimeType.toString() == '_RenderNoticeFrame',
        ),
        isTrue,
      );
      await tester.tap(find.text('儲存'));
      await tester.pumpAndSettle();
      expect(saved?.name, '原本的');
    });
  });

  group('沒存的內容留成草稿', () {
    Future<void> open(
      WidgetTester tester, {
      ReplaceRule? rule,
      Future<void> Function(ReplaceRule rule)? onSave,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => ReaderReplaceRuleEditorSheet.show(
                  context,
                  rule: rule,
                  onSave: onSave ?? (_) async {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
    }

    String textOf(WidgetTester tester, int index) => tester
        .widget<TextField>(find.byType(TextField).at(index))
        .controller!
        .text;

    void bigScreen(WidgetTester tester) {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
    }

    testWidgets('新增規則寫到一半收起來，再開「新增規則」還在', (tester) async {
      bigScreen(tester);
      await open(tester);
      await tester.enterText(find.byType(TextField).at(0), '去廣告測試');
      await tester.enterText(find.byType(TextField).at(3), '本章完');
      await tester.pump();

      // 點遮罩收起：不問、不擋。
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('新增規則'), findsNothing);

      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
      expect(textOf(tester, 0), '去廣告測試');
      expect(textOf(tester, 3), '本章完');
    });

    testWidgets('返回與往下拉收起也留住', (tester) async {
      bigScreen(tester);
      await open(tester);
      await tester.enterText(find.byType(TextField).at(3), '本章完');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
      expect(textOf(tester, 3), '本章完');

      await tester.enterText(find.byType(TextField).at(0), '甲');
      await tester.pump();
      await tester.fling(find.text('新增規則'), const Offset(0, 600), 2000);
      await tester.pumpAndSettle();
      expect(find.text('新增規則'), findsNothing);
      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
      expect(textOf(tester, 0), '甲');
      expect(textOf(tester, 3), '本章完');
    });

    testWidgets('存好之後草稿清掉，下次開是空的', (tester) async {
      bigScreen(tester);
      ReplaceRule? saved;
      await open(tester, onSave: (rule) async => saved = rule);
      await tester.enterText(find.byType(TextField).at(0), '去廣告測試');
      await tester.enterText(find.byType(TextField).at(3), '本章完');
      await tester.pump();
      await tester.tap(find.text('儲存'));
      await tester.pumpAndSettle();
      expect(saved?.pattern, '本章完');

      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
      expect(textOf(tester, 0), '');
      expect(textOf(tester, 3), '');
    });

    testWidgets('改回原樣就不留；打開時的內容不同（選字替換）也不套草稿', (tester) async {
      bigScreen(tester);
      await open(tester);
      await tester.enterText(find.byType(TextField).at(3), '本章完');
      await tester.pump();
      await tester.enterText(find.byType(TextField).at(3), '');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
      expect(textOf(tester, 3), '');
      await tester.enterText(find.byType(TextField).at(3), '本章完');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 同一個編號 0，但這次是選字替換先填好的另一條：不拿上一份草稿蓋它。
      await open(
        tester,
        rule: ReplaceRule(name: '城門', pattern: '城門', isRegex: false),
      );
      expect(textOf(tester, 0), '城門');
      expect(textOf(tester, 3), '城門');
    });

    testWidgets('修改既有規則的草稿各留各的', (tester) async {
      bigScreen(tester);
      final rule = ReplaceRule(id: 7, name: '甲', pattern: 'a');
      await open(tester, rule: rule);
      await tester.enterText(find.byType(TextField).at(0), '甲改');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      await tester.tap(find.text('open'));
      await settleWithFirstPreview(tester);
      expect(textOf(tester, 0), '甲改');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      // 另一條規則、新增規則都不受影響。
      await open(
        tester,
        rule: ReplaceRule(id: 8, name: '乙', pattern: 'b'),
      );
      expect(textOf(tester, 0), '乙');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await open(tester);
      expect(textOf(tester, 0), '');
    });
  });

  testWidgets('打著字（鍵盤開著）慢慢往下拉，看得到的部分過一半就收起', (tester) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => ReaderReplaceRuleEditorSheet.show(
                context,
                onSave: (_) async {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settleWithFirstPreview(tester);

    // 點名稱欄打字，鍵盤升起，面板墊高到鍵盤上面（墊高的那截在鍵盤後面）。
    const keyboard = 300.0;
    await tester.showKeyboard(find.byType(TextField).first);
    tester.view.viewInsets = const FakeViewPadding(bottom: keyboard * 3);
    await tester.pumpAndSettle();
    final start = tester.getTopLeft(find.byType(BottomSheet)).dy;
    final visible = 800 - keyboard - start;
    expect(visible, greaterThan(200));

    // 從標題慢慢往下拉：過了看得到的一半，還沒過整個面板（連鍵盤後面那截）
    // 的一半。手指越過拖曳門檻的那一段面板不動，多拉一點補上。
    final distance = 18 + visible / 2 + keyboard / 4;
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('新增規則')),
    );
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(Offset(0, distance / 10));
      await tester.pump(const Duration(milliseconds: 100));
    }
    final moved = tester.getTopLeft(find.byType(BottomSheet)).dy - start;
    expect(moved, greaterThan(visible / 2));
    expect(moved, lessThan((visible + keyboard) / 2));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('新增規則'), findsNothing);
  });
}

// 面板上與頁面上各有一份提示，只算實際畫出來的那幾份。
int shownNotices(String text) => find
    .ancestor(
      of: find.text(text),
      matching: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_NoticeFramePaint',
      ),
    )
    .evaluate()
    .where((e) => (e.renderObject! as dynamic).shown as bool)
    .length;
