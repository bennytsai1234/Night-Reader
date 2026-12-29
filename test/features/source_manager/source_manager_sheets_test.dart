import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/source_check/source_check_verdict.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/features/source_manager/widgets/source_manager_dialogs.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/opener.dart';

/// 書源管理裡原本塞在提示框的表單，改成底部面板之後的行為。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    GetIt.instance.registerLazySingleton<CheckSourceService>(
      CheckSourceService.new,
    );
    await dao.upsertAll([
      BookSource(bookSourceUrl: 'https://novel.test', bookSourceName: '小說甲'),
      BookSource(
        bookSourceUrl: 'https://comic.test',
        bookSourceName: '漫畫甲',
        bookSourceType: 2,
        bookSourceGroup: '常用',
      ),
      BookSource(
        bookSourceUrl: 'https://novel2.test',
        bookSourceName: '小說乙',
        bookSourceGroup: '常用',
      ),
    ]);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<SourceManagerProvider> loadedProvider(WidgetTester tester) async {
    final provider = (await tester.runAsync(() async {
      final provider = SourceManagerProvider(entrance: Future<void>.value());
      while (provider.isLoading || provider.totalSourceCount == 0) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      return provider;
    }))!;
    addTearDown(provider.dispose);
    return provider;
  }

  Future<void> open(
    WidgetTester tester,
    Future<void> Function(BuildContext context) show,
  ) async {
    await pumpOpener(
      tester,
      (context) => show(context),
      label: '開',
      theme: buildAppTheme(AppStyle.kraft, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
  }

  Future<void> leaveAndStay(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  }

  testWidgets('按標籤刪除：勾了才能刪，按了再確認一次無法復原', (tester) async {
    final provider = await loadedProvider(tester);
    SourceTagDeletion? picked;
    await open(tester, (context) async {
      picked = await pickSourceTagsToDelete(context, provider);
    });

    expect(find.byType(GroupedSection), findsOneWidget, reason: '標籤在同一張卡片裡');

    // 還沒勾：頁首的「刪除」按不了。
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(find.text('無法復原'), findsNothing);

    await tester.tap(find.text('常用：2 個'));
    await tester.pumpAndSettle();
    await leaveAndStay(tester);
    await tester.tap(find.text('刪除 2 個'));
    await tester.pumpAndSettle();
    expect(find.text('刪除 2 個書源？'), findsOneWidget);
    expect(find.text('無法復原'), findsOneWidget);

    await tester.tap(find.text('刪除').last);
    await tester.pumpAndSettle();
    expect(picked!.tags, {(kind: null, group: '常用')});
    expect(picked!.urls, hasLength(2));
  });

  testWidgets('校驗設定：詳情關掉時，目錄與正文藏起來', (tester) async {
    final provider = await loadedProvider(tester);
    await open(
      tester,
      (context) => SourceManagerDialogs.showCheckConfigDialog(
        context,
        provider,
        checkAll: true,
      ),
    );
    expect(find.text('校驗全部 3 個書源'), findsOneWidget);
    expect(find.text('目錄'), findsOneWidget);

    await tester.tap(find.text('詳情'));
    await tester.pumpAndSettle();
    await leaveAndStay(tester);
    expect(find.text('目錄'), findsNothing);
    expect(find.text('正文'), findsNothing);
  });

  testWidgets('校驗詳情：沒在校驗、也沒有出問題的書源時，頁首右邊沒有動作', (tester) async {
    final provider = await loadedProvider(tester);
    await open(tester, (context) async {
      SourceManagerDialogs.showCheckLog(context, provider);
    });
    expect(find.text('校驗詳情'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('目前還沒有校驗日誌'), findsOneWidget);
    expect(find.text('結束校驗'), findsNothing);
    expect(find.text('複製診斷'), findsNothing);
  });

  SourceCheckEntry checked(
    String name,
    BookSourceKind? kind, {
    bool healthy = true,
  }) => SourceCheckEntry(
    sourceUrl: 'https://$name.test',
    sourceName: name,
    stage: healthy ? 'done' : 'search',
    message: healthy ? '校驗成功' : '搜尋結果為空',
    health: healthy ? SourceRuntimeHealth.healthy : searchRuleBrokenHealth,
    kind: kind,
  );

  Future<SourceManagerProvider> openStopped(
    WidgetTester tester,
    List<SourceCheckEntry> entries,
  ) async {
    final provider = await loadedProvider(tester);
    provider.checkService.showStoppedReport(entries, 10);
    await open(tester, (context) async {
      SourceManagerDialogs.showCheckLog(context, provider);
    });
    return provider;
  }

  testWidgets('校驗詳情：校驗過不只一類時，每一類各寫幾個可用、幾個異常', (tester) async {
    await openStopped(tester, [
      checked('小說甲', BookSourceKind.novel),
      checked('小說乙', BookSourceKind.novel, healthy: false),
      checked('漫畫甲', BookSourceKind.comic),
      checked('有聲甲', BookSourceKind.audio, healthy: false),
    ]);
    expect(
      find.text(
        '已結束，校驗了 4/10 個：可用 2 / 異常 2 / 建議清理 0\n'
        '小說源 2 個：可用 1 / 異常 1\n'
        '漫畫源 1 個：可用 1 / 異常 0\n'
        '有聲源 1 個：可用 0 / 異常 1',
      ),
      findsOneWidget,
    );
    // App 重開過才結束的：每個書源的結果照樣查得到，通過的也列。
    expect(find.text('  ✓ [漫畫甲] 校驗成功'), findsOneWidget);
    expect(find.text('  ✕ [小說乙] 搜尋失效: 搜尋結果為空'), findsOneWidget);
  });

  testWidgets('校驗詳情：只有一類，或有不知道類別的，就不分', (tester) async {
    await openStopped(tester, [
      checked('漫畫甲', BookSourceKind.comic),
      checked('漫畫乙', BookSourceKind.comic, healthy: false),
    ]);
    expect(find.textContaining('漫畫源'), findsNothing);
    expect(
      SourceCheckReport([
        checked('小說甲', BookSourceKind.novel),
        checked('漫畫甲', BookSourceKind.comic),
        checked('舊存檔的', null),
      ]).byKind,
      isEmpty,
    );
  });

  testWidgets('匯入預覽：關掉的類型不匯入', (tester) async {
    final novel = BookSource(bookSourceUrl: 'https://n.test');
    final comic = BookSource(
      bookSourceUrl: 'https://c.test',
      bookSourceType: 2,
    );
    final updated = BookSource(bookSourceUrl: 'https://novel.test');
    List<BookSource>? chosen;
    await open(tester, (context) async {
      chosen = await showImportPreviewSheet(
        context,
        ImportPreviewResult(
          newSources: [novel, comic],
          updatedSources: [updated],
          unchangedSources: const [],
        ),
      );
    });
    expect(find.text('匯入 3 個'), findsOneWidget);

    await tester.tap(find.text('漫畫源 1 個'));
    await tester.pumpAndSettle();
    await leaveAndStay(tester);
    await tester.tap(find.text('匯入 2 個'));
    await tester.pumpAndSettle();
    expect(chosen, [novel, updated]);
  });

  testWidgets('匯入預覽：檔案裡比這台舊的預設不匯入，打開才覆蓋', (tester) async {
    final updated = BookSource(bookSourceUrl: 'https://new.test');
    final older = BookSource(bookSourceUrl: 'https://old.test');
    List<BookSource>? chosen;
    await open(tester, (context) async {
      chosen = await showImportPreviewSheet(
        context,
        ImportPreviewResult(
          newSources: const [],
          updatedSources: [updated],
          olderSources: [older],
          unchangedSources: const [],
        ),
      );
    });
    expect(find.text('匯入 2 個書源'), findsOneWidget);
    expect(find.text('匯入 1 個'), findsOneWidget);

    await tester.tap(find.text('換成檔案裡較舊的 1 個'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('匯入 2 個'));
    await tester.pumpAndSettle();
    expect(chosen, [updated, older]);
  });
}
