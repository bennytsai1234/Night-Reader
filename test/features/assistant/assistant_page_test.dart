import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_session.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_page.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_run.dart';

import '../../support/ai_shelf_ads_fakes.dart';
import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/core/assistant/assistant_action.dart';
import 'package:night_reader/core/assistant/assistant_history.dart';
import 'package:night_reader/core/assistant/assistant_preference.dart';
import 'package:night_reader/core/assistant/assistant_session.dart';
import 'package:night_reader/features/assistant/assistant_conversation.dart';
import 'package:night_reader/features/assistant/assistant_page.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PageService extends Fake implements AiChatClient {
  String tool = 'setting';
  Map<String, String> args = {'name': '正文字號', 'value': '20'};
  String? error;
  bool waitForStop = false;
  Completer<void>? pending;
  bool called = false;
  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    called = true;
    if (waitForStop) throw await cancelToken!.whenCancel;
    if (pending case final gate?) await gate.future;
    if (error case final message?) throw AiServiceException(message);
    return AiReply(
      content: '',
      toolCalls: [AiToolCall(id: '1', name: tool, arguments: jsonEncode(args))],
    );
  }
}

Future<void> waitForChat(
  WidgetTester tester,
  bool Function() ready, {
  bool settle = true,
}) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(settle ? const Duration(milliseconds: 10) : null);
  }
  expect(ready(), isTrue);
  if (!settle) return;
  // 「處理中…」一直在呼吸，不等它停；其他的動畫一秒內播完。
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

File newChatFile() {
  final dir = Directory.systemTemp.createTempSync('assistant-page-');
  addTearDown(() => dir.deleteSync(recursive: true));
  return File('${dir.path}/assistant.json');
}

Future<AssistantSession> openChat(
  WidgetTester tester,
  ThemeData theme,
  PageService client, {
  double scale = 1,
  bool canPop = false,
  AiService service = const (
    baseUrl: 'https://ai.example.com',
    apiKey: '',
    model: 'reader',
    effort: '',
  ),
  List<AssistantAction> extra = const [],
  File? historyFile,
}) async {
  SharedPreferences.setMockInitialValues({
    ReaderSettings.fontSize.key: 18.0,
    aiFindDescriptionKey: '原本的草稿',
  });
  final prefs = await SharedPreferences.getInstance();
  final settings = AiRepairSettings(prefs);
  await settings.save(service);
  final session = AssistantSession(
    AssistantHistory(historyFile ?? newChatFile()),
    [
      ...preferenceActions([
        AssistantPreference<double>(
          ReaderSettings.fontSize.key,
          '正文字號',
          () => ReaderSettings.fontSize.read(prefs),
          (v) => const ReaderPrefsRepository().save(ReaderSettings.fontSize, v),
          numberRange(14.0, 40.0, 0.5),
        ),
      ]),
      ...assistantHandoffs(AssistantTask.values.toSet()),
      ...extra,
    ],
  );
  final page = AssistantPage(
    settings: settings,
    client: client,
    session: session,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: canPop ? const Scaffold() : page,
      initialRoute: canPop ? '/assistant' : null,
      routes: {if (canPop) '/assistant': (_) => page},
    ),
  );
  await tester.pumpAndSettle();
  return session;
}

Future<void> submit(
  WidgetTester tester,
  AssistantSession session,
  String text,
) async {
  final index = session.history.turns.length;
  await tester.enterText(find.byType(EditableText), text);
  await tester.pump();
  await tester.tap(find.byTooltip('送出'));
  await waitForChat(
    tester,
    () => !session.busy && session.history.turns.length > index,
  );
}

void main() {
  final theme = buildAppTheme(AppStyle.kraft, Brightness.light);
  testWidgets('服務頁填妥服務才顯示對話入口，沒有設定可從對話回服務頁', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = AiRepairSettings(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: AiRepairSettingsPage(settings: settings),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('對話助手'), findsNothing);
    await settings.save((
      baseUrl: 'https://ai.test',
      apiKey: '',
      model: 'demo',
      effort: '',
    ));
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: theme,
        home: AiRepairSettingsPage(settings: settings),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: theme,
        home: AiRepairSettingsPage(settings: settings, showAssistant: false),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('對話助手'), findsNothing);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: theme,
        home: AiRepairSettingsPage(settings: settings),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('對話助手'));
    await waitForChat(tester, () => find.byTooltip('送出').evaluate().isNotEmpty);
    expect(find.byType(AssistantPage), findsOneWidget);
    await settings.save((baseUrl: '', apiKey: '', model: '', effort: ''));
    await tester.enterText(find.byType(EditableText).last, '開書');
    await tester.pump();
    // 對話紀錄從檔案讀好之前，送出是停用的。
    await waitForChat(
      tester,
      () =>
          tester
              .widget<AssistantComposer>(find.byType(AssistantComposer))
              .onSend !=
          null,
    );
    await tester.tap(find.byTooltip('送出'));
    await tester.pumpAndSettle();
    expect(find.byType(AiRepairSettingsPage), findsOneWidget);
  });

  testWidgets('量一行多高時疊的內文字樣和列裡實際畫的一樣', (tester) async {
    await openChat(
      tester,
      theme,
      PageService(),
      service: (baseUrl: '', apiKey: '', model: '', effort: ''),
    );
    final title = find.text('設定 AI 服務');
    expect(title, findsOneWidget);
    final measured = DefaultTextStyle.of(
      tester.element(
        find
            .descendant(
              of: find.byType(AssistantPage),
              matching: find.byType(LayoutBuilder),
            )
            .first,
      ),
    ).style;
    expect(
      measured.fontFamily,
      theme.textTheme.bodyMedium!.fontFamily,
      reason: '最外層的錯誤字樣是等寬字',
    );
    final row = find.ancestor(of: title, matching: find.byType(GroupedRow));
    expect(measured, DefaultTextStyle.of(tester.element(row)).style);
  });

  testWidgets('按清除對話時，確認框出來的那一格不重建整段對話', (tester) async {
    final session = await openChat(tester, theme, PageService());
    await submit(tester, session, '把正文字號改成 20');
    var rebuilt = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is AssistantConversation) rebuilt++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final button = find.byTooltip('清除對話');
    await tester.tap(button);
    await tester.pump();
    final inFirstFrame = rebuilt;
    await tester.pump(const Duration(milliseconds: 8));
    debugOnRebuildDirtyWidget = null;
    expect(find.textContaining('無法復原'), findsWidgets);
    expect(inFirstFrame, 0);
    // 下一格就換成不能按的樣子。
    expect(rebuilt, 1);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.textContaining('無法復原'), findsWidgets);
    // 等「已套用」的提示收掉。
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });

  testWidgets('送出後可以按提示復原，清除對話需確認', (tester) async {
    final session = await openChat(tester, theme, PageService());
    await submit(tester, session, '把正文字號改成 20');
    expect(find.text('正文字號：18 → 20'), findsOneWidget);
    final answer = tester.getRect(find.text('正文字號：18 → 20'));
    final undo = tester.getRect(find.text('復原'));
    final input = tester.getRect(find.byType(EditableText));
    expect(answer.bottom, lessThan(undo.top));
    expect(undo.bottom, lessThan(input.top));
    await tester.tap(find.text('復原'));
    await waitForChat(
      tester,
      () => find.textContaining('已復原').evaluate().isNotEmpty,
    );
    await tester.tap(find.byTooltip('清除對話'));
    await tester.pumpAndSettle();
    expect(find.textContaining('無法復原'), findsWidgets);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(session.history.turns, isNotEmpty);
    await tester.tap(find.byTooltip('清除對話'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除對話').last);
    await waitForChat(tester, () => session.history.turns.isEmpty);
    expect(find.textContaining('已復原'), findsNothing);
  });

  testWidgets('窄螢幕大字級，交給找書時保留另一份草稿，建立書源會帶入網址和樣本', (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final client = PageService()
      ..tool = 'handoff_find'
      ..args = {'description': '想讀海邊的故事'};
    final session = await openChat(tester, theme, client, scale: 2);
    await submit(tester, session, '找書');
    expect(find.byType(AiFindPage), findsOneWidget);
    expect(session.history.turns.last.answer, contains('才會開始'));
    expect(find.text('想讀海邊的故事'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '換一個條件');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString(aiFindDescriptionKey),
      '原本的草稿',
    );
    client
      ..tool = 'handoff_create'
      ..args = {
        'description': '用這本書當樣本',
        'url': 'https://demo.test',
        'sample': '海風',
      };
    await submit(tester, session, '建立書源');
    expect(find.byType(AiCreateSourcePage), findsOneWidget);
    expect(find.text('海風'), findsOneWidget);
    expect(find.text('https://demo.test'), findsOneWidget);
    expect(find.text('用這本書當樣本'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final back in [false, true]) {
    testWidgets(
      back
          ? '交給找書、新頁還在滑進來就往回：底下的對話是做完的樣子，還能再送出'
          : '交給找書時，新頁滑到定位前底下的對話不重建，到了才更新',
      (tester) async {
        final gate = Completer<void>();
        final client = PageService()
          ..tool = 'handoff_find'
          ..args = {'description': '想讀海邊的故事'}
          ..pending = gate;
        final session = await openChat(tester, theme, client);
        await tester.enterText(find.byType(EditableText), '找書');
        await tester.pump();
        await tester.tap(find.byTooltip('送出'));
        await waitForChat(tester, () => client.called);
        var rebuilt = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, _) {
          if (element.widget is AssistantPage) rebuilt++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);
        gate.complete();
        final page = find.byType(AiFindPage, skipOffstage: false);
        await waitForChat(
          tester,
          () => page.evaluate().isNotEmpty,
          settle: false,
        );
        rebuilt = 0;
        await waitForChat(tester, () => !session.busy, settle: false);
        final route = ModalRoute.of(tester.element(page))!;
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 8));
        }
        expect(route.animation!.isCompleted, isFalse);
        expect(rebuilt, 0, reason: '新頁還在滑');
        if (back) {
          Navigator.of(tester.element(page)).pop();
          await tester.pump();
          await tester.pump();
          expect(route.animation!.isDismissed, isFalse, reason: '還在往回滑');
        } else {
          await waitForChat(tester, () => route.animation!.isCompleted);
        }
        expect(rebuilt, greaterThan(0));
        debugOnRebuildDirtyWidget = previous;
        Finder answer() => find.textContaining('才會開始', skipOffstage: false);
        expect(answer(), findsOneWidget);
        await tester.pumpAndSettle();
        if (!back) return;
        client.called = false;
        await tester.enterText(find.byType(EditableText), '換一批');
        await tester.pump();
        await tester.tap(find.byTooltip('送出'));
        await waitForChat(tester, () => client.called);
      },
    );
  }

  testWidgets('服務出錯時原文還在輸入框，可以直接再送', (tester) async {
    final service = PageService()..error = '請求太頻繁或額度用完';
    final session = await openChat(tester, theme, service);
    await submit(tester, session, '把正文字號改成 20');
    expect(find.text('請求太頻繁或額度用完'), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      '把正文字號改成 20',
    );
    service.error = null;
    await tester.tap(find.byTooltip('送出'));
    await waitForChat(
      tester,
      () => !session.busy && session.history.turns.length == 2,
    );
    expect(find.text('正文字號：18 → 20'), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
  });

  for (final scale in [1.3, 2.0]) {
    testWidgets('上千本的確認框先看得到本數、影響和無法復原，字級 $scale 按得到取消', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var removed = 0;
      final service = PageService()
        ..tool = 'remove'
        ..args = {};
      final session = await openChat(
        tester,
        theme,
        service,
        scale: scale,
        extra: [
          AssistantAction(
            'remove',
            '移出書架',
            const {},
            (_) => AssistantPlan(
              () async {
                removed++;
                return const AssistantResult('已移出');
              },
              impact: AssistantImpact(
                action: '移出書架',
                message: '1200 本書\n會刪除下載。',
                irreversible: true,
                items: [for (var i = 0; i < 1200; i++) '《第 $i 部》小禾（小說）'],
              ),
            ),
          ),
        ],
      );
      await tester.enterText(find.byType(EditableText), '清空書架');
      await tester.pump();
      await tester.ensureVisible(find.byTooltip('送出'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('送出'));
      await waitForChat(tester, () => find.text('取消').evaluate().isNotEmpty);
      final screen = Offset.zero & const Size(320, 640);
      for (final text in ['1200 本書', '無法復原']) {
        final box = tester.getRect(find.textContaining(text).first);
        expect(screen.contains(box.topLeft), isTrue, reason: '$text $box');
        expect(screen.contains(box.bottomRight), isTrue, reason: '$text $box');
      }
      // 按鈕上下排時整框一起捲，捲一兩下就要到。
      await tester.drag(find.textContaining('1200 本書'), const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(find.text('移出書架').hitTestable(), findsOneWidget);
      await tester.tap(find.text('取消'));
      await waitForChat(tester, () => !session.busy);
      expect(removed, 0);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('離開後重開，還在做的顯示處理中，做完才換成結果', (tester) async {
    final gate = Completer<void>();
    final service = PageService()
      ..tool = 'slow'
      ..args = {};
    final file = newChatFile();
    final session = await openChat(
      tester,
      theme,
      service,
      historyFile: file,
      extra: [
        AssistantAction(
          'slow',
          '慢慢做',
          const {},
          (_) => AssistantPlan(() async {
            await gate.future;
            return const AssistantResult('做完了');
          }),
        ),
      ],
    );
    await tester.enterText(find.byType(EditableText), '慢慢做');
    await tester.pump();
    await tester.tap(find.byTooltip('送出'));
    var turns = 0;
    final elapsed = Stopwatch()..start();
    while (!(session.busy && !session.canCancel && turns > 0) &&
        elapsed.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
      turns = session.history.turns.length;
    }
    final settings = AiRepairSettings(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: theme,
        home: AssistantPage(
          settings: settings,
          client: service,
          session: AssistantSession(session.history, const []),
        ),
      ),
    );
    await waitForChat(tester, () => find.text('慢慢做').evaluate().isNotEmpty);
    expect(find.text('處理中…'), findsOneWidget);
    expect(find.textContaining('中斷'), findsNothing);
    gate.complete();
    // 重開的頁面先收到結果，原本的工作還要把對話寫完才能清理暫存資料。
    await waitForChat(
      tester,
      () => !session.busy && find.text('做完了').evaluate().isNotEmpty,
    );
    final fresh = AssistantHistory(file);
    await tester.runAsync(fresh.load);
    expect(fresh.turns.single.answer, '做完了');
  });

  for (final existing in [false, true]) {
    testWidgets('去廣告交接，${existing ? "回到上次工作並告知沒有帶入描述" : "只填好新描述，不代按開始"}', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await setUpApp();
        await seedLibrary();
      });
      const description = '找出整個書架裡重複的宣傳文字';
      final client = PageService()
        ..tool = 'handoff_removeAds'
        ..args = {'description': description};
      final session = await openChat(tester, theme, client);
      if (existing) {
        final paused = AiShelfAdsRun.paused(
          AiShelfAdsSession(
            description: '上次的要求',
            library: FakeShelfAdsLibrary(),
            ask: (_, _) => throw StateError('不可啟動 AI'),
          ),
          progress: '{}',
          file: MemoryPausedFile(),
        );
        expect(aiShelfAdsRuns.adopt(paused), isTrue);
        addTearDown(paused.end);
      }
      await submit(tester, session, description);
      await waitForChat(
        tester,
        () => find.byType(AiShelfAdsPage).evaluate().isNotEmpty,
      );
      if (existing) {
        expect(session.history.turns.last.answer, aiShelfAdsKept);
        // 找廣告頁自己的提示是同一句，不說成已經填好。
        expect(find.text(aiShelfAdsKept), findsOneWidget);
        expect(find.text('上次的要求'), findsOneWidget);
        expect(aiShelfAdsRuns.current?.isPaused, isTrue);
      } else {
        expect(session.history.turns.last.answer, contains('才會開始'));
        expect(find.text(description), findsOneWidget);
        expect(aiShelfAdsRuns.current, isNull);
      }
      await tearDownApp(tester);
    });
  }

  testWidgets('助手不接手會取代暫停中修復的建立書源要求', (tester) async {
    final service = PageService()
      ..tool = 'handoff_create'
      ..args = {'description': '建立書源', 'url': 'https://new.test'};
    final session = await openChat(tester, theme, service);
    final paused = SingleRepairRun.paused(
      AiRepairSession(
        source: BookSource(
          bookSourceUrl: 'https://paused.test',
          bookSourceName: '暫停書閣',
        ),
        service: null,
      ),
      file: PausedWorkFile('assistant_test_paused'),
    );
    expect(RepairRuns.instance.adopt(paused), isTrue);
    addTearDown(paused.end);
    await submit(tester, session, '建立書源');
    expect(session.history.turns.last.answer, '已有工作，請先回到原任務');
    expect(RepairRuns.instance.current, same(paused));
    expect(find.byType(AiCreateSourcePage), findsNothing);
  });

  testWidgets('送出後一路是「處理中…」，不先閃一下「上次操作中斷」', (tester) async {
    final gate = Completer<void>();
    addTearDown(() => gate.isCompleted ? null : gate.complete());
    final session = await openChat(
      tester,
      theme,
      PageService()
        ..tool = 'slow'
        ..args = {},
      extra: [
        AssistantAction(
          'slow',
          '慢慢做',
          const {},
          (_) => AssistantPlan(() async {
            await gate.future;
            return const AssistantResult('做完了');
          }),
        ),
      ],
    );
    await tester.enterText(find.byType(EditableText), '慢慢做');
    await tester.pump();
    await tester.tap(find.byTooltip('送出'));
    // 對話存進檔案的那幾格，頁面因為別的事重畫。
    final elapsed = Stopwatch()..start();
    while (!(session.busy && !session.canCancel) &&
        elapsed.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      tester.element(find.byType(AssistantPage)).markNeedsBuild();
      await tester.pump(const Duration(milliseconds: 16));
      // 剛長出來時還沒有高度，也要算在內。
      expect(find.textContaining('中斷', skipOffstage: false), findsNothing);
    }
    expect(find.text('處理中…'), findsOneWidget);
    gate.complete();
    await waitForChat(tester, () => find.text('做完了').evaluate().isNotEmpty);
    await waitForChat(tester, () => !session.busy);
  });

  testWidgets('對話由上而下照先後排，最新的貼著輸入框；結果是一整段一次念完', (tester) async {
    final semantics = tester.ensureSemantics();
    final session = await openChat(tester, theme, PageService());
    expect(find.text('沒有對話'), findsOneWidget);
    await submit(tester, session, '第一次');
    await submit(tester, session, '第二次');
    expect(find.text('沒有對話'), findsNothing);
    final first = tester.getRect(find.text('第一次'));
    final second = tester.getRect(find.text('第二次'));
    // 清單從最新的一則排起，第一個找到的就是最新的。
    final answer = tester.getRect(find.textContaining('正文字號').first);
    final field = tester.getRect(find.byType(EditableText));
    expect(first.bottom, lessThan(second.top));
    expect(second.bottom, lessThan(answer.top));
    expect(answer.bottom, lessThan(field.top));
    // 回覆的字和輸入框裡的字同一條左緣，自己說的話靠右。
    expect(answer.left, field.left);
    expect(second.left, greaterThan(answer.left));
    expect(
      tester.getSemantics(find.textContaining('正文字號').first),
      isSemantics(label: session.history.turns.last.answer),
    );
    // 第二次點送出時，上一則復原提示還留著一段合併時間。
    await tester.pump(AppNotice.duration);
    await tester.pumpAndSettle();
    semantics.dispose();
  });

  testWidgets('窄螢幕最大字級開鍵盤輸入五行，輸入框不會蓋住頁首或把送出擠走', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 640)
      ..padding = const FakeViewPadding(top: 32);
    addTearDown(tester.view.reset);
    await openChat(tester, theme, PageService(), scale: 2);
    final input = find.byType(EditableText);
    await tester.tap(input);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    const request = '第一行\n第二行\n第三行\n第四行\n第五行';
    await tester.enterText(input, request);
    await tester.pumpAndSettle();
    final clear = tester.getRect(find.byTooltip('清除對話'));
    final send = tester.getRect(find.byTooltip('送出').hitTestable());
    final field = tester.getRect(input);
    expect(field.top, greaterThan(clear.bottom));
    expect(field.bottom, lessThanOrEqualTo(send.top));
    expect(send.bottom, lessThanOrEqualTo(340));
    expect(tester.widget<EditableText>(input).controller.text, request);
    final editable = tester.state<EditableTextState>(input).renderEditable;
    final end = editable.getLocalRectForCaret(
      const TextPosition(offset: request.length),
    );
    expect(field.contains(editable.localToGlobal(end.center)), isTrue);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.getSize(input).height, greaterThan(field.height));
    expect(tester.widget<EditableText>(input).controller.text, request);
  });

  void expectVisibleLine(WidgetTester tester, String text) {
    final input = find.byType(EditableText);
    final edit = tester.state<EditableTextState>(input).renderEditable;
    final caret = edit
        .getLocalRectForCaret(TextPosition(offset: text.length))
        .shift(edit.localToGlobal(Offset.zero));
    final field = tester.getRect(input.hitTestable());
    expect(field.height, greaterThanOrEqualTo(caret.height));
    expect(field.contains(caret.center), isTrue);
    expect(caret.top, greaterThanOrEqualTo(field.top - 0.5));
    expect(caret.bottom, lessThanOrEqualTo(field.bottom + 0.5));
    expect(tester.widget<EditableText>(input).controller.text, text);
    expect(tester.testTextInput.isVisible, isTrue);
  }

  for (final (scale, text) in [
    (1.0, '請調整字級'),
    (2.0, '請調整字級'),
    (2.0, '第一行\n第二行\n第三行\n第四行\n請調整字級'),
  ]) {
    testWidgets('橫向開關鍵盤，字級 $scale 輸入 ${text.split('\n').length} 行仍看得到游標所在整行', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(800, 360)
        ..padding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);
      await openChat(tester, theme, PageService(), scale: scale);
      final input = find.byType(EditableText);
      await tester.enterText(input, text);
      for (final inset in [190.0, 210.0, 0.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: inset);
        await tester.pumpAndSettle();
        expectVisibleLine(tester, text);
        final button = tester.getRect(find.byTooltip('送出').hitTestable());
        final area = tester.getRect(find.byType(TextField));
        expect(area.overlaps(button), isFalse);
        for (final box in [area, button]) {
          expect(box.shortestSide, greaterThanOrEqualTo(44));
          expect(
            box.top,
            greaterThan(tester.getBottomLeft(find.byTooltip('清除對話')).dy),
          );
          expect(box.bottom, lessThanOrEqualTo(360 - inset));
        }
      }
    });
  }

  for (final scale in [1.0, 2.0]) {
    testWidgets('窄螢幕橫向字級 $scale，鍵盤升起後點清除和返回原位都不送出', (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(320, 640)
        ..padding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);
      final client = PageService()..args = {'name': '正文字號'};
      final session = await openChat(
        tester,
        theme,
        client,
        scale: scale,
        canPop: true,
      );
      await submit(tester, session, '原本的問題');
      client.called = false;
      final input = find.byType(EditableText);
      const draft = '第一行\n第二行\n尚未送出的草稿';
      await tester.enterText(input, draft);
      final field = tester.state<EditableTextState>(input);
      tester.view.physicalSize = const Size(640, 320);
      await tester.pumpAndSettle();
      final back = find.byTooltip('返回');
      final clear = find.byTooltip('清除對話');
      final left = tester.getRect(back.hitTestable());
      final right = tester.getRect(clear.hitTestable());
      expect(left.shortestSide, greaterThanOrEqualTo(44));
      expect(right.shortestSide, greaterThanOrEqualTo(44));
      for (final height in [190.0, 210.0, 0.0, 210.0]) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pumpAndSettle();
        expect(tester.state<EditableTextState>(input), same(field));
        expectVisibleLine(tester, draft);
        expect(tester.getRect(back.hitTestable()), left);
        expect(tester.getRect(clear.hitTestable()), right);
        final area = tester.getRect(find.byType(TextField).hitTestable());
        final send = tester.getRect(find.byTooltip('送出').hitTestable());
        expect(area.overlaps(send), isFalse);
        if (height > 0) {
          final service = tester.getRect(
            find
                .descendant(
                  of: find.byType(AssistantComposer),
                  matching: find.byType(DragOverflowText),
                )
                .hitTestable(),
          );
          expect(area.left, greaterThanOrEqualTo(left.right));
          expect(service.left, greaterThanOrEqualTo(area.right));
          expect(service.right, lessThanOrEqualTo(send.left));
          expect(send.right, lessThanOrEqualTo(right.left));
          expect(send.center.dy, closeTo(right.center.dy, 0.5));
        }
        for (final box in [area, send]) {
          expect(box.shortestSide, greaterThanOrEqualTo(44));
          expect(box.overlaps(left) || box.overlaps(right), isFalse);
          expect(box.bottom, lessThanOrEqualTo(320 - height));
        }
      }
      await tester.tapAt(right.center);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text('清除對話？').hitTestable(), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(input).controller.text, draft);
      tester.view.viewInsets = const FakeViewPadding(bottom: 210);
      await tester.pump();
      await tester.tapAt(left.center);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.byType(AssistantPage), findsNothing);
      expect(client.called, isFalse);
      expect(session.history.turns, hasLength(1));
    });
  }

  testWidgets('窄螢幕橫向換排時放開不誤送，新位置才能送出和停止', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(640, 320)
      ..padding = const FakeViewPadding(top: 24)
      ..viewInsets = const FakeViewPadding(bottom: 160);
    addTearDown(tester.view.reset);
    final client = PageService();
    final session = await openChat(
      tester,
      theme,
      client,
      scale: 2,
      canPop: true,
    );
    final input = find.byType(EditableText);
    final send = find.byTooltip('送出');
    const draft = '查看字級';
    await tester.enterText(input, draft);
    await tester.pumpAndSettle();
    final press = await tester.startGesture(tester.getCenter(send));
    tester.view.viewInsets = const FakeViewPadding(bottom: 210);
    await tester.pump();
    await press.up();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    expect(client.called, isFalse);
    expect(session.history.turns, isEmpty);

    client.waitForStop = true;
    final button = tester.getRect(send.hitTestable());
    await tester.tapAt(button.center);
    await waitForChat(tester, () => client.called);
    expect(tester.getRect(find.byTooltip('停止').hitTestable()), button);
    // 卡片的圓角也不能吃掉停止鈕的可按範圍。
    await tester.tapAt(button.topRight + const Offset(-1, 1));
    await waitForChat(tester, () => !session.busy);
    expect(session.history.turns.single.answer, '已停止');
    expect(tester.widget<EditableText>(input).controller.text, draft);
  });

  testWidgets('窄螢幕大字級，服務和模型全名讀屏一次，末行能拖到日期結尾', (tester) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(320, 640)
      ..padding = const FakeViewPadding(top: 32);
    addTearDown(tester.view.reset);
    const model = 'example/reader-instruct-2026-12-29';
    await openChat(
      tester,
      theme,
      PageService(),
      scale: 2,
      service: (
        baseUrl: 'https://router.example.com',
        apiKey: '',
        model: model,
        effort: '',
      ),
    );
    await tester.enterText(find.byType(EditableText), '請調整字級');
    final line = find.descendant(
      of: find.byType(DragOverflowText),
      matching: find.byType(SingleChildScrollView),
    );
    final tail = find.descendant(of: line, matching: find.byType(RichText));
    for (final inset in [300.0, 0.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: inset);
      await tester.pumpAndSettle();
      expect(line.hitTestable(), findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(tail);
      expect(paragraph.text.toPlainText(), endsWith('2026-12-29'));
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(
        find.bySemanticsLabel('送到 router.example.com · $model'),
        findsOneWidget,
      );
      expect(
        tester.getRect(tail).right,
        greaterThan(tester.getRect(line).right),
      );
      await tester.drag(line, const Offset(-1200, 0));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(tail).right,
        closeTo(tester.getRect(line).right, 0.1),
      );
      expect(find.byTooltip('送出').hitTestable(), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      await tester.drag(line, const Offset(1200, 0));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('處理中按停止，原文回到輸入框，按鈕大小和讀屏名稱都跟得上', (tester) async {
    final semantics = tester.ensureSemantics();
    final service = PageService()..waitForStop = true;
    final session = await openChat(tester, theme, service);
    const request = '幫我看一下字號';
    final input = find.byType(EditableText);
    await tester.enterText(input, request);
    await tester.pump();
    await tester.tap(find.byTooltip('送出'));
    final stop = find.byTooltip('停止');
    await waitForChat(tester, () => service.called);
    expect(find.text('處理中…'), findsOneWidget);
    expect(tester.widget<EditableText>(input).controller.text, isEmpty);
    expect(
      tester.getSemantics(stop),
      isSemantics(label: '停止', isButton: true, hasTapAction: true),
    );
    final rect = tester.getRect(stop);
    expect(rect.width, greaterThanOrEqualTo(44));
    expect(rect.height, greaterThanOrEqualTo(44));
    await tester.tapAt(rect.topLeft + const Offset(2, 2));
    await waitForChat(tester, () => !session.busy);
    expect(find.text('已停止'), findsOneWidget);
    expect(tester.widget<EditableText>(input).controller.text, request);
    expect(find.byTooltip('送出').hitTestable(), findsOneWidget);
    semantics.dispose();
  });

  group('回看舊對話再送出', () {
    const request = '把正文字號調到 24';
    const answer = '正文字號：18 → 24';
    final paragraph = List.filled(8, '這是一行回覆。').join('\n');
    final list = find.byType(ListView);
    late PageService client;
    late AssistantSession session;
    late ScrollPosition position;

    Future<void> review(WidgetTester tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(393, 852);
      addTearDown(tester.view.reset);
      client = PageService()..args = {'name': '正文字號'};
      session = await openChat(
        tester,
        theme,
        client,
        extra: [
          AssistantAction(
            'long',
            '長回覆',
            const {},
            (_) => AssistantPlan.answer(AssistantResult(paragraph)),
          ),
        ],
      );
      // 第一筆由正常送出建立服務紀錄，其餘只補足一頁能回看的對話。
      await submit(tester, session, '第 1 次確認正文字號');
      session.history.turns.addAll([
        for (var i = 2; i <= 12; i++)
          (request: '第 $i 次確認正文字號', answer: '正文字號：18', receipt: '回答'),
      ]);
      await tester.enterText(find.byType(EditableText), request);
      await tester.pumpAndSettle();
      await tester.drag(list, const Offset(0, 510));
      await tester.pumpAndSettle();
      position = tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          )
          .position;
      expect(position.pixels, closeTo(510, 0.1));
      client
        ..called = false
        ..args = {'name': '正文字號', 'value': '24'};
    }

    for (final still in [false, true]) {
      testWidgets(still ? '關閉動畫時新問題立即到位' : '顯示最新問題和短回答，復原提示不遮住結果', (
        tester,
      ) async {
        if (still) {
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
          );
        }
        await review(tester);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('送出'));
        tester.view.resetViewInsets();
        await waitForChat(
          tester,
          () => client.called && !session.busy,
          settle: !still,
        );
        // 提示顯示與量高度各需一幀，關閉動畫時不推進時鐘。
        await tester.pump();
        await tester.pump();
        expect(position.pixels, 0);
        final question = tester.getRect(find.text(request).hitTestable());
        final result = tester.getRect(find.text(answer).hitTestable());
        expect(
          question.top,
          greaterThan(tester.getBottomLeft(find.byTooltip('清除對話')).dy),
        );
        expect(question.bottom, lessThan(result.top));
        expect(result.bottom, lessThan(tester.getTopLeft(find.text('復原')).dy));
        await tester.pump(AppNotice.duration);
        await tester.pumpAndSettle();
        expect(find.text(request).hitTestable(), findsOneWidget);
        expect(find.text(answer).hitTestable(), findsOneWidget);
      });
    }

    testWidgets('提示換成下一則時，對話讓出的位置不縮回再撐開', (tester) async {
      final session = await openChat(tester, theme, PageService());
      await submit(tester, session, '調整字號');
      await tester.pump(AppNotice.duration * 2);
      await tester.pumpAndSettle();
      final text = find.textContaining('正文字號').first;
      final rest = tester.getRect(text).bottom;
      final notices = AppNotice.of(tester.element(text));
      notices.show('第一則');
      await tester.pumpAndSettle();
      final lifted = tester.getRect(text).bottom;
      expect(lifted, lessThan(rest));
      notices.show('第二則');
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(microseconds: 8333));
        expect(tester.getRect(text).bottom, lifted, reason: '$i');
      }
      await tester.pump(AppNotice.duration);
      await tester.pumpAndSettle();
      expect(tester.getRect(text).bottom, rest);
    });

    testWidgets('回看最早一筆時橫向開關鍵盤，輸入框換排不推走舊訊息', (tester) async {
      await review(tester);
      tester.view
        ..physicalSize = const Size(640, 320)
        ..padding = const FakeViewPadding(top: 24);
      await tester.pumpAndSettle();
      await tester.drag(list, const Offset(0, 1500));
      await tester.pumpAndSettle();
      final first = find.text('第 1 次確認正文字號').hitTestable();
      final anchor = tester.getRect(first);
      tester.view.viewInsets = const FakeViewPadding(bottom: 210);
      await tester.pumpAndSettle();
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(tester.getRect(first), anchor);
      expect(client.called, isFalse);
    });

    testWidgets('從最早一筆送出，鍵盤收起改變清單範圍也會回到新問題', (tester) async {
      await review(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      await tester.drag(list, const Offset(0, 900));
      await tester.pumpAndSettle();
      final oldest = position.pixels;
      expect(oldest, position.maxScrollExtent);
      await tester.tap(find.byTooltip('送出'));
      tester.view.resetViewInsets();
      await tester.pump();
      expect(position.maxScrollExtent, lessThan(oldest));
      await waitForChat(tester, () => client.called && !session.busy);
      expect(position.pixels, 0);
      expect(find.text(request).hitTestable(), findsOneWidget);
      expect(find.text(answer).hitTestable(), findsOneWidget);
    });

    testWidgets('按下送出後已經開始往回讀，存好提問也不再捲動', (tester) async {
      await review(tester);
      await tester.tap(find.byTooltip('送出'));
      await tester.pump();
      await tester.drag(list, const Offset(0, -90));
      await tester.pump();
      final reading = position.pixels;
      expect(reading, closeTo(420, 0.1));
      await waitForChat(tester, () => client.called && !session.busy);
      expect(position.pixels, reading);
    });

    testWidgets('回到最新一筆途中不會倒退再往前跳', (tester) async {
      await review(tester);
      await tester.tap(find.byTooltip('送出'));
      await waitForChat(tester, () => client.called, settle: false);
      final previous = find.text('第 8 次確認正文字號');
      var here = tester.getTopLeft(previous).dy;
      const frame = Duration(microseconds: 16667);
      for (var time = Duration.zero; time < AppMotion.scroll; time += frame) {
        await tester.pump(frame);
        final next = tester.getTopLeft(previous).dy;
        expect(next, lessThanOrEqualTo(here));
        here = next;
      }
      await waitForChat(tester, () => !session.busy);
      expect(position.pixels, 0);
    });

    for (final (distance, long) in [
      (160.0, false),
      (510.0, false),
      (160.0, true),
    ]) {
      final reply = long ? '長回覆' : '短答和復原提示';
      testWidgets('等待時再捲回 $distance，$reply不把畫面拉走', (tester) async {
        await review(tester);
        if (long) {
          client
            ..tool = 'long'
            ..args = {};
        }
        final gate = client.pending = Completer<void>();
        addTearDown(() => gate.isCompleted ? null : gate.complete());
        await tester.tap(find.byTooltip('送出'));
        await waitForChat(tester, () => client.called);
        expect(position.pixels, 0);
        expect(find.text(request).hitTestable(), findsOneWidget);
        await tester.drag(list, Offset(0, distance));
        await tester.pump();
        final reading = position.pixels;
        expect(reading, closeTo(distance, 0.1));
        final previous = find.text('第 8 次確認正文字號').hitTestable();
        final here = tester.getRect(previous);
        gate.complete();
        await waitForChat(tester, () => !session.busy);
        expect(tester.getRect(previous), here);
        if (long) {
          expect(session.history.turns.last.answer, paragraph);
          await tester.drag(list, const Offset(0, -580));
          await tester.pumpAndSettle();
          expect(position.pixels, 0);
          expect(find.text(paragraph).hitTestable(), findsOneWidget);
          return;
        }
        expect(session.history.turns.last.answer, answer);
        expect(find.text('復原'), findsOneWidget);
        expect(position.pixels, reading);
        await tester.pump(AppNotice.duration);
        await tester.pumpAndSettle();
        expect(position.pixels, reading);
        expect(tester.getRect(previous), here);
      });
    }

    testWidgets('取消切換服務或要求未通過檢查都留在原處', (tester) async {
      await review(tester);
      final settings = tester
          .widget<AssistantPage>(find.byType(AssistantPage))
          .settings;
      await settings.save((
        baseUrl: 'https://other.test',
        apiKey: '',
        model: 'reader',
        effort: '',
      ));
      final reading = position.pixels;
      await tester.tap(find.byTooltip('送出'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(position.pixels, reading);
      await tester.enterText(find.byType(EditableText), '登入資料：合成測試');
      await tester.pump();
      await tester.tap(find.byTooltip('送出'));
      await tester.pumpAndSettle();
      expect(find.text('請移除帳密或登入資料再送出'), findsOneWidget);
      expect(position.pixels, reading);
      expect(client.called, isFalse);
      expect(session.history.turns, hasLength(12));
    });
  });

  testWidgets('捲回新的對話時不重播進場，清空後也不再念先前的內容', (tester) async {
    final semantics = tester.ensureSemantics();
    final turns = [
      for (var i = 0; i < 40; i++)
        (request: '提問$i', answer: '回答$i', receipt: '回答'),
    ];
    Widget page() => MaterialApp(
      theme: theme,
      home: Scaffold(
        body: AssistantConversation(turns: turns, isRunning: (_) => false),
      ),
    );
    await tester.pumpWidget(page());
    turns.add((request: '新的提問', answer: '新的回答', receipt: '回答'));
    await tester.pumpWidget(page());
    await tester.pumpAndSettle();
    final latest = find.text('新的回答');
    final box = tester.getRect(latest.hitTestable());
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(latest, findsNothing);
    position.jumpTo(0);
    await tester.pump();
    expect(tester.getRect(latest.hitTestable()), box);
    expect(find.semantics.byLabel('新的回答').evaluate(), hasLength(1));
    turns.clear();
    await tester.pumpWidget(page());
    await tester.pump(const Duration(milliseconds: 16));
    // 退場的字還在畫。只看讀屏此刻能走到的節點。
    expect(find.semantics.byLabel('新的回答').evaluate(), isEmpty);
    await tester.pumpAndSettle();
    expect(find.text('沒有對話'), findsOneWidget);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('長回覆開始寫時就能一次讀完整段，寫完和短回覆一樣久', (tester) async {
    final semantics = tester.ensureSemantics();
    final answer = List.filled(30, '這是一段跨行的回覆。').join();
    Widget page(bool running) => MaterialApp(
      theme: theme,
      home: Scaffold(
        body: AssistantConversation(
          turns: [(request: '慢慢說', answer: answer, receipt: '回答')],
          isRunning: (_) => running,
        ),
      ),
    );
    await tester.pumpWidget(page(true));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(page(false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.bySemanticsLabel(answer), findsOneWidget);
    expect(find.bySemanticsLabel('處理中…'), findsNothing);
    await tester.pump(AppMotion.skeletonReveal);
    await tester.pump();
    final written = tester.getRect(find.text(answer));
    expect(find.bySemanticsLabel(answer), findsOneWidget);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.getRect(find.text(answer)), written);
    semantics.dispose();
  });

  testWidgets('圓鈕：空白時不能按，打了字按得到 44 見方，念得出名稱', (tester) async {
    final semantics = tester.ensureSemantics();
    await openChat(tester, theme, PageService());
    final button = find.byTooltip('送出');
    expect(
      tester.getSemantics(button),
      isSemantics(label: '送出', isButton: true, isEnabled: false),
    );
    await tester.enterText(find.byType(EditableText), '調大一點\n再亮一點\n謝謝');
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(button),
      isSemantics(
        label: '送出',
        isButton: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    expect(tester.getSize(button).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
    semantics.dispose();
  });

  testWidgets('系統關閉動畫時，送出與結果直接到位', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final session = await openChat(tester, theme, PageService());
    await tester.enterText(find.byType(EditableText), '調大');
    await tester.pump();
    await tester.tap(find.byTooltip('送出'));
    final elapsed = Stopwatch()..start();
    while ((session.busy || session.history.turns.isEmpty) &&
        elapsed.elapsed < const Duration(seconds: 10)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    // 「已套用」浮出來、量到它多高，各要一格。
    for (var i = 0; i < 3; i++) {
      await tester.pump();
    }
    final answer = find.text('正文字號：18 → 20');
    final now = tester.getRect(answer);
    expect(find.text('處理中…'), findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getRect(answer), now);
  });

  testWidgets('服務移除後留著舊對話和設定的路', (tester) async {
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final settings = AiRepairSettings(await SharedPreferences.getInstance());
    final history = AssistantHistory(newChatFile());
    await tester.runAsync(() async {
      final turn = await history.begin('以前說的話', '');
      await history.finish(turn, const AssistantResult('以前做好的事'));
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: AssistantPage(
          settings: settings,
          session: AssistantSession(history, const []),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('以前說的話'), findsOneWidget);
    expect(find.text('以前做好的事'), findsOneWidget);
    expect(find.byType(EditableText), findsNothing);
    expect(find.text('設定 AI 服務').hitTestable(), findsOneWidget);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(640, 320)
      ..padding = const FakeViewPadding(top: 24)
      ..viewInsets = const FakeViewPadding(bottom: 210);
    await tester.pumpAndSettle();
    expect(find.byTooltip('清除對話').hitTestable(), findsOneWidget);
    await tester.tap(find.text('設定 AI 服務'));
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(find.byType(AiRepairSettingsPage), findsOneWidget);
  });
}
