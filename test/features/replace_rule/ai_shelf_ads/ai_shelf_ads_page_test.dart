import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/app_providers.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_library.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_prompt.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_session.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/features/replace_rule/ai_replace_rule_suggestion_view.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_page.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_run.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/ai_shelf_ads_save.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/app_ai_shelf_ads_library.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';

import 'package:provider/provider.dart';

import '../../../support/ai_logs.dart';
import '../../../support/ai_shelf_ads_fakes.dart';
import '../../../support/app_harness.dart' hide settle;
import '../../../support/screen.dart';

const _service = '{"baseUrl":"https://ai.example/v1","apiKey":"k","model":"m"}';

typedef _Ask = Future<AiReply> Function(List<AiMessage>, CancelToken);

void main() {
  setUp(() => AiAgentKnobs.debugResendDelay = Duration.zero);
  tearDown(() => AiAgentKnobs.debugResendDelay = null);
  late AiLogs logs;
  late BackgroundWork work;
  late MemoryPausedFile file;
  late AiShelfAdsRun run;

  setUp(() {
    logs = useAiLogs();
    work = BackgroundWork(platform: QuietWorkPlatform());
    file = MemoryPausedFile();
    // 上一個測試失敗時沒收掉的那一次，不帶到這一個。
    if (aiShelfAdsRuns.current case final AiShelfAdsRun left) {
      left
        ..stop()
        ..settle();
    }
  });

  AiRepairLog newLog() => logs.shelfAds('測試');

  /// 輪流給真的時間（資料庫、isolate、寫紀錄）與假的時間（動畫、計時器）。
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    final real = Stopwatch()..start();
    for (
      var i = 0;
      !done() && real.elapsed < const Duration(seconds: 15);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(
        i < 200 ? const Duration(milliseconds: 50) : Duration.zero,
      );
    }
    expect(done(), isTrue);
    // 推入動畫播完、骨架換成內容；進行中的圖示一直轉，不能等到停。
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  bool shown(String text) => find.text(text).evaluate().isNotEmpty;

  Future<List<ReplaceRule>> rules(WidgetTester tester) async =>
      (await tester.runAsync(getIt<ReplaceRuleDao>().getAll))!;

  AiShelfAdsStart starter(_Ask ask, {_Ask? again, List<Object?>? started}) =>
      ({
        required description,
        required bookUrls,
        required preference,
        required service,
      }) {
        started?.add((description, bookUrls, preference));
        return run = AiShelfAdsRun(
          AiShelfAdsSession(
            description: description,
            bookUrls: bookUrls,
            preference: preference,
            library: FakeShelfAdsLibrary(),
            ask: ask,
            serviceLabel: 'ai.example · m',
            log: newLog(),
          ),
          progress: file,
          work: work,
          reopen: (progress, log) async => AiShelfAdsSession.restore(
            progress,
            library: FakeShelfAdsLibrary(),
            ask: again ?? ask,
            log: log,
          ),
        );
      };

  final books = [
    for (var i = 0; i < 14; i++)
      Book(
        bookUrl: 'https://a.test/$i',
        origin: 'https://a.test',
        originName: '甲站',
        name: '書 $i',
      ),
  ];

  /// 首頁上按「開」推入 [page]，和從替換規則頁進來一樣有上一頁。
  Future<void> show(
    WidgetTester tester,
    Widget Function() page, {
    Map<String, Object> prefs = const {AiRepairSettings.serviceKey: _service},
    bool open = true,
    Future<void> Function()? seed,
    Size screen = const Size(1080, 2400),
  }) async {
    useScreen(tester, screen, 3);
    await tester.runAsync(() async {
      await setUpApp(prefs: prefs);
      await seed?.call();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        // 下載佇列頁要的服務，和 App 一樣由外層給。
        builder: (context, child) =>
            MultiProvider(providers: AppProviders.providers, child: child),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => page())),
              child: const Text('開'),
            ),
          ),
        ),
      ),
    );
    if (!open) return;
    await tester.tap(find.text('開'));
    await settle(tester, () => shown(aiShelfAdsTitle));
  }

  AiShelfAdsPage pageOf(
    AiShelfAdsStart start, {
    AiShelfAdsShelf? shelf,
    String description = '',
  }) => AiShelfAdsPage(
    description: description,
    startRun: start,
    loadShelf: () async => shelf ?? (books: books, empty: null),
  );

  /// 收掉頁面與這一次，等紀錄寫完，不留到下一個測試。
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    if (aiShelfAdsRuns.current case final AiShelfAdsRun left) {
      if (left.isPaused) await tester.runAsync(left.endPaused);
      left.settle();
    }
    await tester.pump(const Duration(minutes: 1));
    await logs.leave(tester);
  }

  testWidgets('帶入描述、按開始、看會刪掉的字、勾選、儲存、復原', (tester) async {
    final started = <Object?>[];
    final asked = <int>[];
    await show(
      tester,
      () => pageOf(
        starter((messages, _) async {
          asked.add(messages.length);
          return adsReply([adsNoticeRule, adsPromoRule, adsWideRule]);
        }, started: started),
        description: '去掉閒話區',
      ),
      prefs: {
        AiRepairSettings.serviceKey: _service,
        AiTaskPreference.replaceRule.key: '保留作者的話',
      },
    );
    // 帶進來的描述只是先填好，讀者按了才開始送。
    expect(find.text('去掉閒話區'), findsOneWidget);
    expect(find.text('ai.example · m'), findsOneWidget);
    expect(started, isEmpty);
    await tester.tap(find.text('開始找'));
    await tester.tap(find.text('開始找'), warnIfMissed: false);
    await settle(tester, () => shown('套用範圍'));
    expect(started, hasLength(1));
    final (description, bookUrls, preference) =
        started.single! as (String, List<String>, String);
    expect(description, '去掉閒話區');
    expect(bookUrls, isEmpty);
    expect(preference, '保留作者的話');
    expect(asked, hasLength(2));

    // 可能誤刪的不先勾；做完也不會自己存。
    final boxes = tester.widgetList<SelectionCircle>(
      find.byType(SelectionCircle),
    );
    expect(boxes.map((box) => box.selected), [true, true, false]);
    expect(find.text('2 本 · 3 章 · 3 處'), findsOneWidget);
    expect(find.text('可能誤刪正文'), findsOneWidget);
    expect(await rules(tester), isEmpty);

    // 每條下面列一句會刪的字：一行、收在箭頭左邊；像正文的先列它。
    for (final text in [adsNotice, adsPromo, adsProse]) {
      final line = find.text(text);
      expect(line, findsOneWidget);
      expect(
        tester.getSize(line).height,
        lessThan(tester.getSize(find.text('2 本 · 3 章 · 3 處')).height * 1.5),
      );
      final row = find.ancestor(of: line, matching: find.byType(Row)).first;
      expect(
        tester.getRect(line).right,
        lessThanOrEqualTo(
          tester
              .getRect(
                find.descendant(
                  of: row,
                  matching: find.byIcon(Icons.chevron_right_rounded),
                ),
              )
              .left,
        ),
      );
    }

    // 圓勾那一欄整格按得到，念得出是哪一條、勾了沒。
    final semantics = tester.ensureSemantics();
    final check = find.bySemanticsLabel('選取規則「移除閒話區」');
    expect(tester.getSize(check).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(check).height, greaterThanOrEqualTo(44));
    expect(
      tester.getSemantics(check),
      isSemantics(
        label: '選取規則「移除閒話區」',
        hasCheckedState: true,
        isChecked: true,
        hasTapAction: true,
      ),
    );
    // 名稱、會刪的字與範圍合成一次念完。
    expect(
      find.bySemanticsLabel(RegExp('會刪掉「${RegExp.escape(adsProse)}」')),
      findsOneWidget,
    );
    semantics.dispose();

    await tester.tap(find.text('移除閒話區'));
    await tester.pumpAndSettle();
    expect(find.byType(AiReplaceRuleSuggestionView), findsOneWidget);
    expect(find.text('已試套 4 章'), findsOneWidget);
    expect(find.textContaining('《夜雨聽書》第 1 章'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AiReplaceRuleSuggestionView),
        matching: find.textContaining(adsNotice, findRichText: true),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(SelectionCircle).at(1));
    await tester.pump();
    await tester.tap(find.text('儲存 1 條'));
    await settle(tester, () => shown('已新增 1 條替換規則'));
    expect(find.byType(AiShelfAdsPage), findsNothing);
    final saved = (await rules(tester)).single;
    expect(saved.name, '移除閒話區');
    expect(saved.scope, 'https://a.test');
    expect(aiShelfAdsRuns.current?.isDone ?? true, isTrue);
    expect(file.closed, isTrue);

    await tester.tap(find.text('復原'));
    await settle(tester, () => shown('已復原'));
    expect(await rules(tester), isEmpty);
    await leave(tester);
  });

  testWidgets('找完廣告換成結果：照原樣淡入，還看不到的那幾格不先畫結果', (tester) async {
    final reply = Completer<AiReply>();
    var asked = 0;
    await show(
      tester,
      () => pageOf(
        starter((_, _) async {
          asked++;
          return reply.future;
        }),
        description: '去掉閒話區',
      ),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => asked > 0);
    await tester.pump(const Duration(seconds: 1));
    reply.complete(adsReply([adsNoticeRule, adsPromoRule]));
    for (var i = 0; i < 400 && find.text('套用範圍').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    final shown = find.text('套用範圍');
    const frame = Duration(milliseconds: 8);
    var hidden = 0;
    for (var at = Duration.zero; at < AppMotion.fade + frame; at += frame) {
      if (at > Duration.zero) await tester.pump(frame);
      final fade = tester.widget<FadeTransition>(
        find.ancestor(of: shown, matching: find.byType(FadeTransition)).first,
      );
      final planned = AppMotion.stageSwapInCurve.transform(
        math.min(1, at.inMicroseconds / AppMotion.fade.inMicroseconds),
      );
      expect(fade.opacity.value, moreOrLessEquals(planned), reason: '$at');
      if (planned > 0) continue;
      hidden++;
      // 還沒畫過：這幾格步驟還在變高變粗，再加上結果會更慢。
      expect(tester.renderObject(shown).debugNeedsPaint, isTrue);
    }
    expect(hidden, greaterThan(2));
    await leave(tester);
  });

  testWidgets('關閉動畫後預覽直接切到下一筆，翻閱按鈕有名稱也按得到', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    final semantics = tester.ensureSemantics();
    await show(
      tester,
      () => pageOf(starter((_, _) async => adsReply([adsNoticeRule]))),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('套用範圍'));
    await tester.tap(find.text('移除閒話區'));
    await tester.pumpAndSettle();
    final preview = find.byType(AiReplaceRuleSuggestionView);
    Finder excerpt(String text) => find.descendant(
      of: preview,
      matching: find.textContaining(text, findRichText: true),
    );
    expect(excerpt(adsNotice), findsOneWidget);
    final next = find.ancestor(
      of: find.byTooltip('下一筆'),
      matching: find.byType(IconButton),
    );
    final size = tester.getSize(next);
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
    expect(
      tester.getSemantics(next),
      isSemantics(tooltip: '下一筆', isButton: true, hasTapAction: true),
    );
    // 輕點圖示外圍也翻得到，驗到的是按鈕的可按區，不只圖示大小。
    await tester.tapAt(tester.getCenter(next) + const Offset(21, 0));
    await tester.pump();
    await tester.pump();
    expect(excerpt(adsNotice), findsNothing);
    expect(excerpt(adsMoreNotice), findsOneWidget);
    final at = tester.getRect(excerpt(adsMoreNotice));
    await tester.pumpAndSettle();
    expect(tester.getRect(excerpt(adsMoreNotice)), at);
    semantics.dispose();
    await leave(tester);
  });

  testWidgets('抽查哪些書和套用範圍分開：範圍三種各自存成書源、書名、不限', (tester) async {
    final started = <Object?>[];
    await show(
      tester,
      () => pageOf(
        starter(
          (_, _) async => adsReply([adsNoticeRule, adsPromoRule]),
          started: started,
        ),
      ),
      screen: const Size(1080, 6000),
    );
    await tester.tap(find.text('抽查的書'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 13; i++) {
      final row = find.text('書 $i');
      await tester.tap(row);
      await tester.pump();
    }
    expect(find.text('12 / 12 本'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('12 本'), findsOneWidget);

    Future<void> save(String label, List<String?> scopes) async {
      await tester.tap(find.text('開始找'));
      await settle(tester, () => shown('套用範圍'));
      if (!shown(label)) {
        await tester.tap(find.text('套用範圍'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }
      expect(find.text(label), findsOneWidget);
      if (label == '所有書') expect(find.text('只在抽查的書試套'), findsOneWidget);
      final before = (await rules(tester)).length;
      await tester.tap(find.text('儲存 2 條'));
      await settle(tester, () => !shown('套用範圍'));
      final saved = (await rules(tester)).skip(before);
      expect([
        for (final rule in saved)
          rule.scope?.isEmpty ?? true ? null : rule.scope,
      ], scopes);
      if (label != '所有書') {
        // 各範圍從同樣的空清單開始，本地書在前兩次都是同一個範圍。
        await tester.runAsync(
          () => getIt<ReplaceRuleDao>().deleteManyByIds(
            saved.map((rule) => rule.id),
          ),
        );
        await tester.tap(find.text('開'));
        await settle(tester, () => shown('開始找'));
      }
    }

    await save('同一書源', ['https://a.test', '舊書稿']);
    expect((started.single! as (String, List<String>, String)).$2, [
      for (var i = 0; i < 12; i++) 'https://a.test/$i',
    ]);
    await save('同名書', ['夜雨聽書;山中書鋪', '舊書稿']);
    await save('所有書', [null, null]);
    await leave(tester);
  });

  testWidgets('離開再進來還是同一份結果；重新找要先放棄，描述留著', (tester) async {
    await show(
      tester,
      () =>
          aiShelfAdsRuns.current?.page() ??
          pageOf(
            starter((_, _) async => adsReply([adsNoticeRule])),
            description: '去掉閒話區',
          ),
      // 再進來的那一頁讀真的書架。
      seed: seedLibrary,
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('套用範圍'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(file.text, isNotNull);
    await tester.tap(find.text('開'));
    await settle(tester, () => shown('移除閒話區'));
    expect(find.text('儲存 1 條'), findsOneWidget);

    await tester.tap(find.text('重新找'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('移除閒話區'), findsOneWidget);
    await tester.tap(find.text('重新找'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放棄'));
    await settle(tester, () => shown('開始找'));
    expect(find.text('去掉閒話區'), findsOneWidget);
    expect(file.closed, isTrue);
    expect(await rules(tester), isEmpty);
    await leave(tester);
  });

  testWidgets('等 AI 時暫停，讓出位置；繼續後做完；結束時不留規則', (tester) async {
    var answer = false;
    await show(
      tester,
      () => pageOf(
        starter(
          (_, token) => adsUntilCancelled(token),
          again: (_, token) async => answer
              ? adsReply([adsNoticeRule])
              : await adsUntilCancelled(token),
        ),
      ),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('看 3 本書的片段'));
    expect(work.isBusy, isTrue);
    expect(run.runningStatus.title, aiShelfAdsTitle);
    expect(find.text(aiShelfAdsDefaultDescription), findsOneWidget);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    final pause = find.ancestor(
      of: find.text('暫停'),
      matching: find.byType(PressInk),
    );
    final size = tester.getSize(pause);
    expect(size.height, greaterThanOrEqualTo(44));
    expect(size.width, greaterThanOrEqualTo(44));
    expect(
      tester.getSemantics(pause),
      isSemantics(label: '暫停', hasTapAction: true),
    );
    semantics.dispose();
    await tester.tap(find.text('暫停'));
    await settle(tester, () => run.canResume);
    expect(find.text('已暫停'), findsOneWidget);
    expect(work.isBusy, isFalse);
    answer = true;
    await tester.tap(find.text('繼續'));
    await settle(tester, () => shown('套用範圍'));
    expect(find.text('移除閒話區'), findsOneWidget);

    await tester.tap(find.text('重新找'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('放棄'));
    await settle(tester, () => shown('開始找'));
    file = MemoryPausedFile();
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('看 3 本書的片段'));
    await tester.tap(find.text('結束'));
    await settle(tester, () => shown('已結束'));
    expect(find.byType(SelectionCircle), findsNothing);
    expect(await rules(tester), isEmpty);
    expect(file.closed, isTrue);
    await leave(tester);
  });

  testWidgets('App 重開後讀回暫停的那一次；讀不懂的存檔丟掉', (tester) async {
    String? saved;
    final session = AiShelfAdsSession(
      description: '去掉閒話區',
      library: FakeShelfAdsLibrary(),
      ask: (_, _) async =>
          throw const AiServiceException('暫時連不上', retryable: true),
      log: newLog(),
    )..onCheckpoint = (text) => saved = text;
    Widget page = const SizedBox();
    await show(tester, () => page, open: false);
    unawaited(session.start());
    await settle(tester, () => session.isPaused);

    final broken = MemoryPausedFile('{"version":0}');
    await tester.runAsync(() => restorePausedAiShelfAds(file: broken));
    expect(aiShelfAdsRuns.current, isNull);
    expect(broken.closed, isTrue);

    file = MemoryPausedFile(saved);
    await tester.runAsync(
      () => restorePausedAiShelfAds(
        file: file,
        work: work,
        reopen: (progress, _) async => AiShelfAdsSession.restore(
          progress,
          library: FakeShelfAdsLibrary(),
          ask: (_, _) async => adsReply([adsNoticeRule]),
          log: newLog(),
        ),
      ),
    );
    page = aiShelfAdsRuns.current!.page();
    await tester.tap(find.text('開'));
    await settle(tester, () => shown('已暫停'));
    expect(find.text('去掉閒話區'), findsOneWidget);
    expect(find.text('AI 服務中斷，請稍後繼續或檢查服務設定'), findsOneWidget);
    await tester.tap(find.text('繼續'));
    await settle(tester, () => shown('套用範圍'));
    expect(find.text('移除閒話區'), findsOneWidget);
    session.dispose();
    await leave(tester);
  });

  testWidgets('服務要求等很久：暫停的那一列寫出幾點可以再試，不顯示服務的原話', (tester) async {
    await show(
      tester,
      () => pageOf(
        starter(
          (_, _) async => throw const AiServiceException(
            '合成帳戶說明',
            retryable: true,
            retryAfter: Duration(hours: 1),
          ),
        ),
        description: '去掉閒話區',
      ),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('已暫停'));

    expect(find.textContaining('後再試，到時再繼續，或先換別的服務'), findsOneWidget);
    expect(find.textContaining('合成帳戶說明'), findsNothing);
    expect(file.text, isNot(contains('合成帳戶說明')));
    await tester.tap(find.text('結束'));
    await settle(tester, () => shown('已結束'));
    await leave(tester);
  });

  testWidgets('沒有畫面 context 也能帶描述打開；手上有沒處理完的就回到那一次', (tester) async {
    await show(tester, () => const SizedBox(), open: false);
    final host = tester.state<NavigatorState>(find.byType(Navigator).first);
    unawaited(openAiShelfAds(description: '去掉網址', navigator: host));
    await settle(tester, () => shown(aiShelfAdsTitle));
    expect(
      tester.widget<AiShelfAdsPage>(find.byType(AiShelfAdsPage)).description,
      '去掉網址',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    run = starter((_, _) async => adsReply([adsNoticeRule]))(
      description: '去掉閒話區',
      bookUrls: const [],
      preference: '',
      service: (
        baseUrl: 'https://ai.example/v1',
        apiKey: 'k',
        model: 'm',
        effort: '',
      ),
    );
    expect(aiShelfAdsRuns.adopt(run), isTrue);
    run.start();
    await settle(tester, () => run.isFinished);
    unawaited(openAiShelfAds(description: '別的描述', navigator: host));
    await settle(tester, () => shown('移除閒話區'));
    expect(find.text('去掉閒話區'), findsOneWidget);
    expect(find.text('別的描述'), findsNothing);
    expect(find.text('已開啟上一次的找廣告，未送出新要求'), findsOneWidget);
    await leave(tester);
  });

  testWidgets('沒設定 AI 服務時引導去設定，不開始', (tester) async {
    final started = <Object?>[];
    await show(
      tester,
      () => pageOf(starter((_, _) async => adsReply([]), started: started)),
      prefs: const {},
    );
    await tester.tap(find.text('開始找'));
    await tester.pumpAndSettle();
    expect(find.text('還沒設定 AI 服務。'), findsOneWidget);
    await tester.tap(find.text('設定 AI 服務'));
    await tester.pumpAndSettle();
    expect(find.byType(AiRepairSettingsPage), findsOneWidget);
    expect(started, isEmpty);
    await leave(tester);
  });

  for (final (empty, title, action) in [
    (AiShelfAdsEmpty.noNovel, '書架還沒有小說', '回到書架'),
    (AiShelfAdsEmpty.rulesOff, '書架上的小說都關了替換規則', '回到書架'),
    (AiShelfAdsEmpty.noContent, '還沒有已下載的章節', '背景下載佇列'),
  ]) {
    testWidgets('$title：給「$action」', (tester) async {
      await show(
        tester,
        () => pageOf(
          starter((_, _) async => adsReply([])),
          shelf: (books: const [], empty: empty),
        ),
      );
      expect(find.text(title), findsOneWidget);
      expect(find.text('開始找'), findsNothing);
      await tester.tap(find.text(action));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      if (empty == AiShelfAdsEmpty.noContent) {
        expect(find.byType(DownloadManagerPage), findsOneWidget);
      } else {
        expect(find.byType(AiShelfAdsPage), findsNothing);
      }
      await leave(tester);
    });
  }

  testWidgets('讀不到書架可以重試；AI 沒找到時說沒有找到', (tester) async {
    var fail = true;
    await show(
      tester,
      () => AiShelfAdsPage(
        startRun: starter((_, _) async => adsReply([])),
        loadShelf: () async =>
            fail ? throw StateError('讀不到') : (books: books, empty: null),
      ),
    );
    expect(find.text('書架載入失敗'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('重試'));
    await settle(tester, () => shown('開始找'));
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('沒有找到'));
    // 沒有規則可放棄，直接回到開始頁，也能馬上再找。
    await tester.tap(find.text('重新找'));
    await settle(tester, () => shown('開始找'));
    expect(aiShelfAdsRuns.canStartNew, isTrue);
    await leave(tester);
  });
  testWidgets('跳過已存在的同範圍規則，復原只拿掉這次新增的', (tester) async {
    await show(
      tester,
      () => pageOf(
        starter((_, _) async => adsReply([adsNoticeRule, adsPromoRule])),
      ),
      seed: () async => getIt<ReplaceRuleDao>().upsert(
        ReplaceRule(
          name: '舊規則',
          pattern: adsNoticeRule['pattern']! as String,
          scope: 'https://a.test',
        ),
      ),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('儲存 2 條'));
    await tester.tap(find.text('儲存 2 條'));
    await settle(tester, () => shown('復原'));
    expect((await rules(tester)).map((rule) => rule.name), ['舊規則', '移除網址']);
    await tester.tap(find.text('復原'));
    await settle(tester, () => shown('已復原'));
    expect((await rules(tester)).single.name, '舊規則');
    await leave(tester);
  });

  testWidgets('書名的一部分也是另一本書名時，不誤套，能改選書源', (tester) async {
    await show(
      tester,
      () => pageOf(starter((_, _) async => adsReply([adsNoticeRule]))),
      seed: () async => getIt<BookDao>().upsertAll([
        Book(
          bookUrl: 'https://b.test/1',
          origin: 'https://b.test',
          name: '書鋪',
          isInBookshelf: true,
        ),
      ]),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('套用範圍'));
    await tester.tap(find.text('套用範圍'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同名書'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('儲存 1 條'));
    await settle(tester, () => !shown('儲存中…'));
    expect(await rules(tester), isEmpty);
    expect(find.textContaining('同名書會套到其他書'), findsOneWidget);
    await tester.tap(find.text('套用範圍'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同一書源'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('儲存 1 條'));
    await settle(tester, () => shown('復原'));
    expect((await rules(tester)).single.scope, 'https://a.test');
    await leave(tester);
  });

  testWidgets('按下儲存就返回，交易完成仍可復原', (tester) async {
    await show(
      tester,
      () => pageOf(starter((_, _) async => adsReply([adsNoticeRule]))),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('儲存 1 條'));
    final hold = Completer<void>();
    final dao = getIt<ReplaceRuleDao>();
    final busy = dao.transaction(() => hold.future);
    await tester.tap(find.text('儲存 1 條'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    hold.complete();
    await busy;
    await settle(tester, () => shown('開'));
    expect((await rules(tester)), hasLength(1));
    expect(find.text('復原'), findsOneWidget);
    await leave(tester);
  });
  testWidgets('第二條寫入失敗，第一條也不會留下，清單還在', (tester) async {
    await show(
      tester,
      () => pageOf(
        starter((_, _) async => adsReply([adsNoticeRule, adsPromoRule])),
      ),
      seed: () async => getIt<ReplaceRuleDao>().customStatement(
        "CREATE TRIGGER fail_second BEFORE INSERT ON replace_rules WHEN NEW.name = '移除網址' BEGIN SELECT RAISE(ABORT, 'failed'); END",
      ),
    );
    await tester.tap(find.text('開始找'));
    await settle(tester, () => shown('儲存 2 條'));
    await tester.tap(find.text('儲存 2 條'));
    await tester.pump();
    await settle(tester, () => shown('儲存 2 條'));
    expect(await rules(tester), isEmpty);
    expect(run.hasPendingResult, isTrue);
    await leave(tester);
  });
  test('名稱含分號、書源網址有相同開頭、空白名稱不會擴大成其他書', () async {
    await setUpApp();
    await getIt<BookDao>().upsertAll([
      Book(
        bookUrl: 'https://a.test/1',
        origin: 'https://a.test',
        name: '山中',
        isInBookshelf: true,
      ),
    ]);
    final dao = getIt<ReplaceRuleDao>();
    final save = AiShelfAdsSave(dao);
    for (final (name, scope) in [
      ('山中;書鋪', AiReplaceRuleScope.book),
      ('另一部', AiReplaceRuleScope.source),
      (' ', AiReplaceRuleScope.book),
    ]) {
      final session = AiShelfAdsSession(
        description: '',
        ask: (_, _) async => adsReply([adsNoticeRule]),
        log: newLog(),
        library: FakeShelfAdsLibrary(
          books: [
            AiShelfAdsBook(
              bookUrl: 'https://a.test/list/2',
              origin: 'https://a.test/list',
              name: name,
              sourceName: '甲',
              isLocal: false,
              chapters: sampleAdsBooks.first.chapters,
            ),
          ],
        ),
      );
      await session.start();
      expect(session.candidates.single.suggestion.isClean, isTrue);
      final result = await save.save(session, session.candidates, scope);
      expect(result.problem, contains(scope.label));
      expect(result.ids, isEmpty);
      expect(await dao.getAll(), isEmpty);
      session.dispose();
    }
  });
}
