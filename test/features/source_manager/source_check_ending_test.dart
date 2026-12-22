import 'dart:async';
import 'dart:io' as io;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/features/source_manager/source_check_job.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/widgets/source_check_status_bar.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OwnPathProvider extends PathProviderPlatform {
  _OwnPathProvider(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getApplicationCachePath() async => path;
}

/// 存在記憶體裡的暫停存檔。
class _MemoryFile extends PausedWorkFile {
  _MemoryFile() : super('test');
  bool closed = false;

  @override
  bool get isClosed => closed;
  @override
  Future<String?> read() async => null;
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
    PathProviderPlatform.instance = _OwnPathProvider(dir.path);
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
}

BookSource _source(int i) => BookSource(
  bookSourceUrl: 'https://s$i.example',
  bookSourceName: '書源$i',
  searchUrl: '/s?q={{key}}',
  customOrder: i,
);
