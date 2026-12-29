import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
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
import 'package:night_reader/features/assistant/assistant_page.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PageService extends Fake implements AiChatClient {
  String tool = 'setting';
  Map<String, String> args = {'name': '正文字號', 'value': '20'};
  String? error;
  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async {
    if (error case final message?) throw AiServiceException(message);
    return AiReply(
      content: '',
      toolCalls: [AiToolCall(id: '1', name: tool, arguments: jsonEncode(args))],
    );
  }
}

Future<void> waitForChat(WidgetTester tester, bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
  await tester.pumpAndSettle();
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
  List<AssistantAction> extra = const [],
  File? historyFile,
}) async {
  SharedPreferences.setMockInitialValues({
    ReaderSettings.fontSize.key: 18.0,
    aiFindDescriptionKey: '原本的草稿',
  });
  final prefs = await SharedPreferences.getInstance();
  final settings = AiRepairSettings(prefs);
  await settings.save((
    baseUrl: 'https://ai.example.com',
    apiKey: '',
    model: 'reader',
    effort: '',
  ));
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
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: AssistantPage(settings: settings, client: client, session: session),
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
    await tester.tap(find.byTooltip('送出'));
    await tester.pumpAndSettle();
    expect(find.byType(AiRepairSettingsPage), findsOneWidget);
  });

  testWidgets('送出後可以按提示復原，清除對話需確認', (tester) async {
    final session = await openChat(tester, theme, PageService());
    await submit(tester, session, '把正文字號改成 20');
    expect(find.text('正文字號：18 → 20'), findsOneWidget);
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
      await tester.pump();
      expect(find.textContaining('中斷'), findsNothing);
    }
    await waitForChat(tester, () => find.text('處理中…').evaluate().isNotEmpty);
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
    final answer = tester.getRect(find.textContaining('正文字號').last);
    final field = tester.getRect(find.byType(EditableText));
    expect(first.bottom, lessThan(second.top));
    expect(second.bottom, lessThan(answer.top));
    expect(answer.bottom, lessThan(field.top));
    // 回覆的字和輸入框裡的字同一條左緣，自己說的話靠右。
    expect(answer.left, field.left);
    expect(second.left, greaterThan(answer.left));
    expect(
      tester.getSemantics(find.textContaining('正文字號').last),
      isSemantics(label: session.history.turns.last.answer),
    );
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
    await tester.pump();
    final answer = find.text('正文字號：18 → 20');
    final now = tester.getRect(answer);
    expect(find.text('處理中…'), findsNothing);
    await tester.pumpAndSettle();
    expect(tester.getRect(answer), now);
  });

  testWidgets('服務移除後留著舊對話和設定的路', (tester) async {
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
  });
}
