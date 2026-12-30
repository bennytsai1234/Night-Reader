import 'dart:async';
import 'dart:io' as io;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/site_check.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/source_check_job.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/widgets/source_check_status_bar.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/path_providers.dart';
import '../../support/tap_reach.dart';

/// 存在記憶體裡的暫停存檔。
class _MemoryFile extends PausedWorkFile {
  _MemoryFile() : super('test');
  bool closed = false;

  @override
  bool get isClosed => closed;
  @override
  Future<String?> read() async => null;
  @override
  void save(String text) {}
  @override
  void saveLater(String Function() encode) {}
  @override
  Future<void> flush() async {}
  @override
  Future<void> close() async => closed = true;
}

/// 校驗按了暫停或結束、還沒停好的那一段，書源管理的狀態列與校驗詳情寫的要和
/// 實際一致（ADR 0058）。照真的頁面畫：狀態列只在它聽的值變了時重畫。
void main() {
  late AppDatabase db;
  late CheckSourceService service;

  /// 按了停止也要等它完成才停得下來。
  late Completer<void> release;

  /// 正在跑的那次校驗。
  late Future<void> running;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    final previous = PathProviderPlatform.instance;
    final dir = io.Directory.systemTemp.createTempSync('source-check-ending-');
    PathProviderPlatform.instance = SinglePath(dir.path);
    addTearDown(() {
      PathProviderPlatform.instance = previous;
      dir.deleteSync(recursive: true);
    });
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final dao = BookSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    release = Completer<void>();
    service = CheckSourceService(
      spawn: (source, config, timeout) async => SourceCheckIsolateHandle(
        result: release.future.then((_) => null),
        abort: () {},
      ),
    );
    GetIt.instance.registerSingleton<CheckSourceService>(service);
    await dao.upsertAll([for (var i = 0; i < 3; i++) _source(i)]);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  /// 資料庫要真的時間，畫面要測試的時間：輪流推進。
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SourceManagerPage(),
      ),
    );
    await settle(tester);
  }

  Finder inBar(Finder finder) =>
      find.descendant(of: find.byType(SourceCheckStatusBar), matching: finder);

  Future<void> startCheck(WidgetTester tester) async {
    // 在測試的時間裡開始：校驗服務與頁面合併通知的計時才推得動。
    running = SourceCheckJob.of(
      service,
      SourceCheckPlan([for (var i = 0; i < 3; i++) _source(i).bookSourceUrl]),
      file: _MemoryFile(),
    ).run();
    await settle(tester);
  }

  /// 放行，等 [work] 停好、清單重讀完。
  Future<void> finish(WidgetTester tester, Future<void> work) async {
    release.complete();
    var done = false;
    unawaited(work.whenComplete(() => done = true));
    for (var i = 0; i < 10 && !done; i++) {
      await settle(tester);
    }
    expect(done, isTrue, reason: '停不下來');
    await settle(tester);
  }

  // 第一個書源很快就輪到，字可能已經換成它的名稱。
  final started = RegExp('準備校驗|正在校驗');

  testWidgets('開始校驗時狀態列從搜尋框下面拉開，清單一路讓開；停下後一直在', (tester) async {
    await pumpPage(tester);
    final bar = find.byType(SourceCheckStatusBar);
    double header() => tester.getSize(find.byType(GlassNavHeader)).height;
    double row() => tester.getTopLeft(find.text('書源0')).dy;
    expect(bar, findsNothing);
    final oneRow = AppGlass.headerBottomOf(0);
    expect(header(), oneRow);
    final first = row();

    running = SourceCheckJob.of(
      service,
      SourceCheckPlan([for (var i = 0; i < 3; i++) _source(i).bookSourceUrl]),
      file: _MemoryFile(),
    ).run();
    // 按下去就開始拉開，不等校驗服務合併過的通知（快一秒）。通知先送到，
    // 畫面本來靜止時下一格才排得到。
    await tester.idle();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(bar, findsOneWidget);
    expect(inBar(find.textContaining(started)), findsOneWidget);
    final top = tester.getTopLeft(bar).dy;
    var last = row();
    expect(last, greaterThanOrEqualTo(first));
    for (var i = 0; i < 8; i++) {
      await tester.pump(AppMotion.sheetIn ~/ 8);
      expect(tester.getTopLeft(bar).dy, moreOrLessEquals(top), reason: '停在原位');
      expect(row(), greaterThanOrEqualTo(last));
      expect(row() - first, moreOrLessEquals(header() - oneRow, epsilon: 0.01));
      last = row();
    }
    await settle(tester);
    const full = AppGlass.headerGap + SourceCheckStatusBar.height;
    expect(header(), moreOrLessEquals(oneRow + full));
    expect(row() - first, moreOrLessEquals(full, epsilon: 0.01));

    // 40 高，上下各補到 44，「暫停」「結束」也是。
    final rect = tester.getRect(bar);
    expect(rect.height, SourceCheckStatusBar.height);
    final far = reach(tester, rect, bar, max: 8);
    expect(far.top, closeTo(2, 0.5));
    expect(far.bottom, closeTo(2, 0.5));

    await tester.tap(inBar(find.text('結束')));
    await finish(tester, running);
    expect(bar, findsOneWidget);
    expect(header(), moreOrLessEquals(oneRow + full));
  });

  testWidgets('按下校驗的下一格狀態列就開始拉開，不等合併過的通知', (tester) async {
    await pumpPage(tester);
    final bar = find.byType(SourceCheckStatusBar);
    expect(bar, findsNothing);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    )..selectAll();
    await tester.pump();
    double header() => tester.getSize(find.byType(GlassNavHeader)).height;
    final before = header();
    final pressed = provider.checkSelectedSources();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    // 先拉開和搜尋框之間的空隙，接著列才露出來。
    expect(header(), greaterThan(before));
    await tester.pump(AppMotion.sheetIn ~/ 2);
    expect(bar, findsOneWidget);
    expect(inBar(find.textContaining(started)), findsOneWidget);
    expect(inBar(find.text('還沒校驗過')), findsNothing);
    await settle(tester);
    expect(inBar(find.textContaining('正在校驗')), findsOneWidget);

    await tester.tap(inBar(find.text('結束')));
    await finish(tester, pressed);
    expect(bar, findsOneWidget);
  });

  testWidgets('end pressed while pausing turns the bar to ending', (
    tester,
  ) async {
    await pumpPage(tester);
    await startCheck(tester);

    await tester.tap(inBar(find.text('暫停')));
    await tester.pump();
    expect(inBar(find.textContaining('正在暫停…')), findsOneWidget);

    await tester.tap(inBar(find.text('結束')));
    await tester.pump();
    expect(inBar(find.textContaining('正在結束…')), findsOneWidget);
    expect(inBar(find.textContaining('正在暫停…')), findsNothing);

    await finish(tester, running);
    expect(inBar(find.textContaining('已結束，校驗了')), findsOneWidget);
  });

  testWidgets('while settling the bar still opens the details, which say '
      'pausing, then ending, never done', (tester) async {
    await pumpPage(tester);
    await startCheck(tester);

    await tester.tap(inBar(find.text('暫停')));
    await tester.pump();
    await tester.tap(inBar(find.textContaining('正在暫停…')));
    await settle(tester);
    final sheet = find.byType(GlassTextButton);
    expect(find.text('校驗詳情'), findsOneWidget);
    expect(find.text('正在暫停…'), findsOneWidget);
    expect(find.text('已完成'), findsNothing);

    // 正在暫停時還能按結束，按了就不能再按。
    await tester.tap(find.text('結束校驗'));
    await tester.pump();
    expect(find.text('正在結束…'), findsOneWidget);
    expect(find.text('已完成'), findsNothing);
    expect(tester.widget<GlassTextButton>(sheet).onPressed, isNull);

    await finish(tester, running);
    expect(find.text('已結束'), findsOneWidget);
    expect(find.text('結束校驗'), findsNothing);
  });

  testWidgets('paused for good, the open details say so and can still end it', (
    tester,
  ) async {
    await pumpPage(tester);
    await startCheck(tester);
    await tester.tap(inBar(find.text('暫停')));
    await tester.pump();
    await tester.tap(inBar(find.textContaining('正在暫停…')));
    await settle(tester);

    await finish(tester, running);
    expect(find.textContaining('已暫停，校驗了 0／3 個'), findsWidgets);
    await tester.tap(find.text('結束校驗'));
    await settle(tester);
    expect(PausedSourceCheck.instance.isPaused, isFalse);
    expect(find.text('已結束'), findsOneWidget);
  });

  testWidgets('done with broken sources, the bar shows only those, and once '
      'they are shown opens the details', (tester) async {
    await pumpPage(tester);
    await startCheck(tester);
    await finish(tester, running);

    await tester.tap(inBar(find.textContaining('上次校驗摘要')));
    await settle(tester);
    expect(find.text('校驗詳情'), findsNothing);
    await tester.tap(inBar(find.textContaining('上次校驗摘要')));
    await settle(tester);
    expect(find.text('校驗詳情'), findsOneWidget);
    expect(find.text('複製診斷'), findsOneWidget);
  });

  group('a repair batch checking its sources again', () {
    Future<(BatchRepairRun, List<String>)> startBatch(
      WidgetTester tester,
    ) async {
      final sites = <String>[];
      final run = BatchRepairRun(
        SourceRepairBatch(
          sources: [_source(0), _source(1)],
          service: (
            baseUrl: 'https://ai.example/v1',
            apiKey: 'k',
            model: 'm',
            effort: '',
          ),
          checkSite: (source) async {
            sites.add(source.bookSourceUrl);
            return const SiteCheck(SiteVerdict.gone, '網域查不到');
          },
        ),
        title: abnormalRepairTitle,
        progress: _MemoryFile(),
        navigator: () => null,
      );
      expect(RepairRuns.instance.adopt(run), isTrue);
      run.start();
      await settle(tester);
      // 看過結果、頁面關了才收得掉。
      addTearDown(() async {
        run
          ..attach('頁面')
          ..detach('頁面');
        await Future<void>.delayed(Duration.zero);
      });
      return (run, sites);
    }

    testWidgets('ends as a whole when end is pressed on the bar', (
      tester,
    ) async {
      await pumpPage(tester);
      final (run, sites) = await startBatch(tester);
      expect(run.batch.stage, RepairStage.checking);
      expect(service.isChecking, isTrue);

      await tester.tap(inBar(find.text('結束')));
      await tester.pump();
      expect(run.status.text, '正在結束…');
      expect(inBar(find.textContaining('正在結束…')), findsOneWidget);

      await finish(tester, run.batch.completion);
      expect(run.isFinished, isTrue);
      expect(sites, isEmpty, reason: '後面的步驟都不做');
      expect(run.batch.items.map((item) => item.detail), everyElement('已結束'));
      expect(run.batch.stoppedStage, RepairStage.checking);
    });

    testWidgets('ended on its own page while pausing, the bar says so too', (
      tester,
    ) async {
      await pumpPage(tester);
      final (run, _) = await startBatch(tester);
      run.pauseNow();
      await tester.pump();
      expect(inBar(find.textContaining('正在暫停…')), findsOneWidget);
      unawaited(run.end());
      await tester.pump();
      expect(inBar(find.textContaining('正在結束…')), findsOneWidget);
      await finish(tester, run.batch.completion);
      expect(run.isFinished, isTrue);
    });

    testWidgets('ends as a whole while it is pausing, and a check paused '
        'before it is left alone', (tester) async {
      await pumpPage(tester);
      final paused = _MemoryFile();
      PausedSourceCheck.instance.hold(
        SourceCheckPlan([_source(2).bookSourceUrl]),
        paused,
      );
      addTearDown(PausedSourceCheck.instance.end);
      final (run, _) = await startBatch(tester);
      run.pauseNow();
      await tester.pump();
      expect(inBar(find.textContaining('正在暫停…')), findsOneWidget);

      await tester.tap(inBar(find.text('結束')));
      await tester.pump();
      expect(inBar(find.textContaining('正在結束…')), findsOneWidget);
      await finish(tester, run.batch.completion);
      expect(run.isFinished, isTrue);
      expect(PausedSourceCheck.instance.isPaused, isTrue);
      expect(paused.closed, isFalse);
    });
  });
}

BookSource _source(int i) => BookSource(
  bookSourceUrl: 'https://s$i.example',
  bookSourceName: '書源$i',
  searchUrl: '/s?q={{key}}',
  customOrder: i,
);
