import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_page.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_select_bar.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/bar_text_button.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../support/drag_reorder.dart';
import '../../../../support/haptics.dart';
import '../../../../support/tap_reach.dart';
import '../../../../support/settle_io.dart';
import '../../../../support/clipboard.dart';
import '../../../../support/screen.dart';

void main() {
  late AppDatabase db;
  late ReplaceRuleDao dao;

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = ReplaceRuleDao(db);
    GetIt.instance.registerSingleton<ReplaceRuleDao>(dao);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> openPage(
    WidgetTester tester, {
    Size screen = const Size(1080, 2400),
  }) async {
    useScreen(tester, screen, 3);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const ReaderReplaceRulePage(),
      ),
    );
  }

  void expectCountFits(WidgetTester tester, String label, String reason) {
    final text = find.descendant(
      of: find.text(label),
      matching: find.byType(RichText),
      matchRoot: true,
    );
    expect(text, findsOneWidget, reason: reason);
    expect(
      tester
          .renderObject<RenderParagraph>(text)
          .getMaxIntrinsicWidth(double.infinity),
      lessThanOrEqualTo(tester.getSize(find.byType(SelectionCount)).width),
      reason: reason,
    );
  }

  Future<List<String>> namesInOrder(WidgetTester tester) async {
    final rules = (await tester.runAsync(dao.getAll))!;
    return [for (final rule in rules) rule.name];
  }

  Future<void> addRules(WidgetTester tester) async {
    await tester.runAsync(() async {
      await dao.upsert(
        ReplaceRule(id: 1, name: '去廣告', pattern: 'ad', order: 0),
      );
      await dao.upsert(ReplaceRule(id: 2, name: '修標點', pattern: ',', order: 1));
      await dao.upsert(
        ReplaceRule(id: 3, name: '去空白', pattern: r'\s+', order: 2),
      );
    });
  }

  testWidgets('長按選單可以把一條規則置頂或置底', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);

    await tester.longPress(find.text('去空白'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('置頂'));
    await settleIo(tester);
    expect(await namesInOrder(tester), ['去空白', '去廣告', '修標點']);
    // 等各列滑到定位。
    await tester.pumpAndSettle();

    await tester.longPress(find.text('去廣告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('置底'));
    await settleIo(tester);
    expect(await namesInOrder(tester), ['去空白', '修標點', '去廣告']);
  });

  group('頁首', () {
    testWidgets('「更多」裡的「AI 找廣告」打開開始頁；別頁存進來、復原的規則清單跟著換', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final semantics = tester.ensureSemantics();
      await addRules(tester);
      await tester.runAsync(() async {
        GetIt.instance
          ..registerSingleton<BookDao>(BookDao(db))
          ..registerSingleton<ChapterDao>(ChapterDao(db))
          ..registerSingleton<ReaderChapterContentDao>(
            ReaderChapterContentDao(db),
          )
          ..registerSingleton<BookSourceDao>(BookSourceDao(db));
      });
      await openPage(tester);
      await settleIo(tester);
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      final button = find.text('AI 找廣告');
      expect(find.bySemanticsLabel('AI 找廣告'), findsWidgets);
      expect(
        tester.getCenter(button).dy,
        greaterThan(tester.getCenter(find.text('新增規則')).dy),
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      for (var i = 0; i < 10; i++) {
        await settleIo(tester);
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(AiShelfAdsPage), findsOneWidget);
      expect(find.text('書架還沒有小說'), findsOneWidget);

      final added = (await tester.runAsync(
        () => dao.append(ReplaceRule(name: '去閒話區', pattern: '閒話')),
      ))!;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await settleIo(tester);
      expect(find.text('去閒話區'), findsOneWidget);
      await tester.runAsync(() => dao.deleteManyByIds([added]));
      await settleIo(tester);
      expect(find.text('去閒話區'), findsNothing);
      expect(find.text('去廣告'), findsOneWidget);
      semantics.dispose();
    });

    testWidgets('只有一行：返回、搜尋框、更多；320 寬、最大字級時不溢出', (tester) async {
      await addRules(tester);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openPage(tester, screen: const Size(960, 2400));
      await settleIo(tester);
      final field = tester.getRect(find.byType(SearchField));
      final more = tester.getRect(find.byTooltip('更多'));
      expect(field.height, more.height);
      expect(field.top, more.top);
      expect(more.left - field.right, AppSpacing.md);
      expect(more.right, 320 - AppGrouped.margin);
      expect(tester.takeException(), isNull);
    });
  });

  group('長按直接拖著排', () {
    Offset rowOf(WidgetTester tester, String name) =>
        tester.getCenter(find.text(name));

    testWidgets('拖到後面、拖到前面，寫回整份順序', (tester) async {
      await addRules(tester);
      await openPage(tester);
      await settleIo(tester);
      await dragToReorder(
        tester,
        rowOf(tester, '去廣告'),
        rowOf(tester, '去空白') + const Offset(0, 8),
      );
      await tester.pump(AppMotion.spring);
      await settleIo(tester);
      expect(await namesInOrder(tester), ['修標點', '去空白', '去廣告']);
      await dragToReorder(
        tester,
        rowOf(tester, '去空白'),
        rowOf(tester, '修標點') - const Offset(0, 8),
      );
      await tester.pump(AppMotion.spring);
      await settleIo(tester);
      expect(await namesInOrder(tester), ['去空白', '修標點', '去廣告']);
      expect(rowOf(tester, '去空白').dy, lessThan(rowOf(tester, '修標點').dy));
      final rules = (await tester.runAsync(dao.getAll))!;
      expect([for (final rule in rules) rule.order], [0, 1, 2]);
    });

    testWidgets('搜尋中只看到一部分時，沒列出來的留在原位', (tester) async {
      await addRules(tester);
      await tester.runAsync(
        () =>
            dao.upsert(ReplaceRule(id: 4, name: '去換行', pattern: 'n', order: 3)),
      );
      await openPage(tester);
      await settleIo(tester);
      await tester.enterText(find.byType(TextField), '去');
      await tester.pumpAndSettle();
      expect(find.text('修標點'), findsNothing);
      await dragToReorder(
        tester,
        rowOf(tester, '去換行'),
        rowOf(tester, '去空白') - const Offset(0, 8),
      );
      await settleIo(tester);
      expect(await namesInOrder(tester), ['去廣告', '修標點', '去換行', '去空白']);
    });

    testWidgets('沒移動就放開，開和書源一樣的浮起預覽選單', (tester) async {
      await addRules(tester);
      await openPage(tester);
      await settleIo(tester);
      final gesture = await pickUp(tester, rowOf(tester, '修標點'));
      expect(find.text('置頂'), findsNothing, reason: '還按著');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('置頂'), findsOneWidget);
      expect(find.text('修標點'), findsNWidgets(2), reason: '清單一份、預覽一份');
    });

    testWidgets('多選時不能拖，讀屏照樣能移', (tester) async {
      final semantics = tester.ensureSemantics();
      await addRules(tester);
      await openPage(tester);
      await settleIo(tester);
      await tester.longPress(find.text('修標點'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('選取'));
      await tester.pumpAndSettle();
      await dragToReorder(
        tester,
        rowOf(tester, '去廣告'),
        rowOf(tester, '去空白') + const Offset(0, 8),
      );
      await settleIo(tester);
      expect(await namesInOrder(tester), ['去廣告', '修標點', '去空白']);

      moveDownBySemantics(tester, find.text('去廣告'));
      await settleIo(tester);
      expect(await namesInOrder(tester), ['修標點', '去廣告', '去空白']);
      semantics.dispose();
    });

    testWidgets('左滑刪除照舊', (tester) async {
      await addRules(tester);
      await openPage(tester);
      await settleIo(tester);
      final before = rowOf(tester, '修標點');
      await tester.drag(find.text('修標點'), const Offset(-120, 0));
      await tester.pumpAndSettle();
      expect(rowOf(tester, '修標點').dx, lessThan(before.dx - 40));
    });

    testWidgets('規則很多時拖到下緣會自動捲', (tester) async {
      await tester.runAsync(
        () => dao.upsertAll([
          for (var i = 0; i < 60; i++)
            ReplaceRule(id: i + 1, name: '規則$i', pattern: '$i', order: i),
        ]),
      );
      await openPage(tester);
      await settleIo(tester);
      final from = rowOf(tester, '規則0');
      final gesture = await pickUp(tester, from);
      await moveFinger(tester, gesture, from, const Offset(180, 780));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump(AppMotion.spring);
      await settleIo(tester);
      expect((await namesInOrder(tester)).indexOf('規則0'), greaterThan(12));
    });
  });

  testWidgets('規則列尾的開關左右都多 2 點得到（列尾外面那 2 也算），補到 44 寬', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);
    final target = find.byType(GroupedSwitch).first;
    final rect = tester.getRect(target);
    expect(rect.size, const Size(40, 24));

    final far = reach(tester, rect, target, max: 8);
    expect(far.left, closeTo(2, 0.5));
    expect(far.right, closeTo(2, 0.5));
  });

  testWidgets('收起規則編輯面板後保留篩選，搜尋框不會再叫出鍵盤', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);
    await tester.enterText(find.byType(TextField), '廣告');
    await tester.pumpAndSettle();
    tester.testTextInput.hide();
    await tester.tap(find.text('去廣告'));
    // 只等面板進場，規則試跑還沒完成時也可以返回。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('編輯規則'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await settleIo(tester);
    expect(find.text('編輯規則'), findsNothing);
    expect(find.text('廣告'), findsOneWidget);
    expect(find.text('修標點'), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
  });

  testWidgets('搜尋框比對規則名稱與分組，找不到時可以清除', (tester) async {
    await tester.runAsync(() async {
      await dao.upsert(
        ReplaceRule(id: 1, name: '去廣告', group: '廣告', pattern: 'ad', order: 0),
      );
      await dao.upsert(
        ReplaceRule(id: 2, name: '修標點', group: '標點修復', pattern: ',', order: 1),
      );
      await dao.upsert(
        ReplaceRule(id: 3, name: '去空白', pattern: r'\s+', order: 2),
      );
    });
    await openPage(tester);
    await settleIo(tester);

    await tester.enterText(find.byType(TextField), '廣告');
    await settleIo(tester);
    expect(find.text('去廣告'), findsOneWidget);
    expect(find.text('修標點'), findsNothing);
    expect(find.text('去空白'), findsNothing);

    await tester.enterText(find.byType(TextField), '修復');
    await settleIo(tester);
    expect(find.text('去廣告'), findsNothing);
    expect(find.text('修標點'), findsOneWidget);
    expect(find.text('去空白'), findsNothing);

    await tester.enterText(find.byType(TextField), '沒有這條');
    await settleIo(tester);
    expect(find.text('找不到符合條件的規則'), findsOneWidget);

    await tester.tap(find.text('清除搜尋'));
    await settleIo(tester);
    expect(find.text('去廣告'), findsOneWidget);
    expect(find.text('修標點'), findsOneWidget);
    expect(find.text('去空白'), findsOneWidget);
  });

  testWidgets('多選工具列從畫面外滑進，離開時滑出去', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);
    expect(find.byType(ReaderReplaceRuleSelectBar), findsNothing);

    await tester.longPress(find.text('去廣告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pump();

    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final start = tester.getRect(find.byType(ReaderReplaceRuleSelectBar));
    expect(start.top, greaterThanOrEqualTo(screenHeight), reason: '第一幀還在畫面外');

    await tester.pump(AppMotion.menu * 0.5);
    final midway = tester.getRect(find.byType(ReaderReplaceRuleSelectBar));
    expect(midway.top, lessThan(start.top));
    expect(midway.top, greaterThan(0));

    await tester.pump(AppMotion.menu);
    final resting = tester.getRect(find.byType(ReaderReplaceRuleSelectBar));
    expect(resting.top, lessThan(midway.top));
    expect(resting.bottom, lessThanOrEqualTo(screenHeight));
    expect(resting.bottom, greaterThan(screenHeight - 100));

    await tester.tap(find.text('完成'));
    await tester.pump();
    final leavingStart = tester.getRect(
      find.byType(ReaderReplaceRuleSelectBar),
    );
    expect(leavingStart.top, greaterThanOrEqualTo(resting.top));

    await tester.pump(AppMotion.menu * 0.5);
    final leaving = tester.getRect(find.byType(ReaderReplaceRuleSelectBar));
    expect(leaving.top, greaterThan(resting.top));

    await tester.pumpAndSettle();
    expect(find.byType(ReaderReplaceRuleSelectBar), findsNothing);
  });

  testWidgets('系統關閉動畫時進出多選：直接換好，不出錯', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);
    await tester.longPress(find.text('去廣告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderReplaceRuleSelectBar), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderReplaceRuleSelectBar), findsNothing);
  });

  testWidgets('多選後一起停用選中的規則', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);

    await tester.longPress(find.text('去廣告'));
    await tester.pumpAndSettle();
    final vibrations = recordHaptics(tester);
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    expect(find.text('1/3'), findsOneWidget);

    await tester.tap(find.text('去空白'));
    await settleIo(tester);
    expect(find.text('2/3'), findsOneWidget);
    expect(vibrations, List.filled(2, 'HapticFeedbackType.selectionClick'));
    expect(find.text('編輯規則'), findsNothing);

    await tester.tap(find.text('停用'));
    await settleIo(tester);

    final rules = (await tester.runAsync(dao.getAll))!;
    expect(
      {for (final rule in rules) rule.name: rule.isEnabled},
      {'去廣告': false, '修標點': true, '去空白': false},
    );

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderReplaceRuleSelectBar), findsNothing);
    expect(find.byType(SearchField), findsOneWidget);
  });

  testWidgets('多選途中可以換關鍵字接著勾，先前勾的還在', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);
    await tester.longPress(find.text('去廣告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '標點');
    await tester.pumpAndSettle();
    expect(find.text('去廣告'), findsNothing);
    expect(find.text('0/1，另選 1 個'), findsOneWidget);
    await tester.tap(find.text('全選'));
    await tester.pumpAndSettle();
    expect(find.text('1/1，另選 1 個'), findsOneWidget);

    // 「全不選」只取消看得到的，被搜尋藏起來的留著。
    await tester.tap(find.text('全不選'));
    await tester.pumpAndSettle();
    expect(find.text('0/1，另選 1 個'), findsOneWidget);
    await tester.tap(find.text('全選'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsOneWidget);
    await tester.tap(find.text('停用'));
    await settleIo(tester);
    final rules = (await tester.runAsync(dao.getAll))!;
    expect(
      {for (final rule in rules) rule.name: rule.isEnabled},
      {'去廣告': false, '修標點': false, '去空白': true},
    );
  });

  testWidgets('字放大、螢幕窄時，多選的頁首與工具列都放得下', (tester) async {
    await addRules(tester);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    for (final (width, scale) in [
      (360.0, 1.0),
      (320.0, 1.0),
      (360.0, 1.5),
      (320.0, 2.0),
    ]) {
      final reason = '寬 $width、字級 $scale';
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await openPage(tester, screen: Size(width * 3, 2400));
      await settleIo(tester);
      await tester.longPress(find.text('去廣告'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('選取'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '去空白');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: reason);

      final text = tester.getRect(find.byType(EditableText));
      expect(text.width, greaterThanOrEqualTo(15 * scale * 3), reason: reason);
      // 另外還選了幾個要看得全；字放大後動作都收了還不夠寬，才用拖的。
      if (scale == 1) expectCountFits(tester, '0/1，另選 1 個', reason);
      final buttons = find.byType(GlassMorph);
      for (final button in [buttons.first, buttons.last]) {
        expect(tester.getSize(button).height, AppGlass.buttonSize);
        expect(
          tester.getSize(button).width,
          greaterThanOrEqualTo(AppGlass.buttonSize),
        );
      }
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      expect(find.text('匯出選中'), findsOneWidget, reason: reason);
      // 啟用、停用不是在工具列上，就是在選單裡。
      expect(
        find.text('停用').evaluate().length + find.text('停用選中').evaluate().length,
        1,
        reason: reason,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
  });

  testWidgets('沒有藏起來的勾選時，360 寬的工具列直接看得到啟用、停用', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);
    await tester.longPress(find.text('去廣告'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    expectCountFits(tester, '1/3', '全部看得到');
    expect(find.text('啟用'), findsOneWidget);
    expect(find.text('停用'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '找不到的字');
    await tester.pumpAndSettle();
    expectCountFits(tester, '已選 1 個（目前篩選無項目）', '篩選後沒有項目');
  });

  testWidgets('刪除一條規則後提示已刪除', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);

    await tester.longPress(find.text('修標點'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除規則'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除').last);
    await tester.pumpAndSettle();
    await settleIo(tester);

    expect(await namesInOrder(tester), ['去廣告', '去空白']);
    expect(find.text('已刪除規則'), findsOneWidget);
  });

  testWidgets('多選後一起刪除選中的規則，先確認', (tester) async {
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);

    await tester.longPress(find.text('修標點'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去廣告'));
    await settleIo(tester);

    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(find.text('刪除 2 個規則？'), findsOneWidget);
    expect(find.text('無法復原'), findsOneWidget);

    await tester.tap(find.text('刪除').last);
    await tester.pumpAndSettle();

    expect(await namesInOrder(tester), ['去空白']);
    expect(find.text('0/1'), findsOneWidget);

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.byType(SearchField), findsOneWidget);
  });
  testWidgets('多選後匯出選中的規則：照套用順序複製成 Legado 讀得懂的 JSON', (tester) async {
    final clipboard = useClipboard(tester);
    await addRules(tester);
    await openPage(tester);
    await settleIo(tester);

    await tester.longPress(find.text('去空白'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去廣告'));
    await settleIo(tester);

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(find.text('分享選中'), findsOneWidget);
    await tester.tap(find.text('匯出選中'));
    await settleIo(tester);

    final exported = jsonDecode(clipboard.text!) as List<dynamic>;
    expect(
      [for (final rule in exported) (rule as Map)['name']],
      ['去廣告', '去空白'],
    );
    expect((exported.first as Map)['isEnabled'], isTrue);
    expect((exported.first as Map)['isRegex'], isTrue);
    expect(find.text('已複製替換規則'), findsOneWidget);
  });
}
