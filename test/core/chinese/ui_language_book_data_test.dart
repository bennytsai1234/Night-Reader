import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/features/book_detail/change_cover_provider.dart';
import 'package:night_reader/features/book_detail/widgets/cover/cover_header.dart';
import 'package:night_reader/features/bookmarks/bookmarks_page.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_edit_test_panel.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';

/// 介面是簡體時，書的資料（書名、章名、摘錄）照閱讀偏好的繁簡轉換顯示，
/// 不跟著介面轉成簡體；介面字照介面語言（ADR 0066）。閱讀偏好預設是
/// 簡轉繁，簡體系統的手機裝好就是這個組合。
void main() {
  setUpAll(() {
    if (!ChineseUtils.isInitialized) {
      ChineseUtils.initializeFromDictionaryData([
        for (final path in ChineseUtils.dictionaryAssetPaths)
          File(path).readAsStringSync(),
      ]);
    }
  });
  tearDown(() => ChineseDisplay.mode.value = 0);

  Widget simplifiedApp(Widget home) => MaterialApp(
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    builder: (context, child) => UiLanguageScope(
      locale: const Locale('zh', 'CN'),
      child: ChineseDisplayScope(child: child!),
    ),
    home: home,
  );

  testWidgets('一般選單和長按預覽的遮罩用介面語言讀出關閉動作', (tester) async {
    await tester.pumpWidget(simplifiedApp(const Scaffold(body: Text('錨點'))));
    final context = tester.element(find.text('錨點'));
    const anchor = Rect.fromLTWH(30, 100, 40, 40);
    const items = [GlassMenuItem(value: 'pick', label: '選取')];
    for (final preview in [false, true]) {
      final result = preview
          ? showContextPreviewMenu(
              context: context,
              sourceRect: anchor,
              preview: const Text('預覽'),
              entries: items,
            )
          : showGlassMenu(context: context, anchor: anchor, entries: items);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('关闭选单'), findsOneWidget);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    }
  });

  // 介面語言把資料轉成簡體時的樣子。`UiText` 自己也是 `Text`，帶著轉換前的
  // 原文，所以只找原文分不出有沒有被轉，要確認轉換後的字不在畫面上。
  const converted = '灯下读过的话';

  // (閱讀偏好的繁簡轉換, 存的資料, 該顯示的樣子)
  const cases = [(0, '燈下讀過的話', '燈下讀過的話'), (1, '灯下读过的话', '燈下讀過的話')];

  group('書籤', () {
    late AppDatabase db;

    setUp(() async {
      await GetIt.instance.reset();
      SharedPreferences.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
      GetIt.instance
        ..registerSingleton<SharedPreferences>(
          await SharedPreferences.getInstance(),
        )
        ..registerSingleton<BookmarkDao>(BookmarkDao(db))
        ..registerSingleton<HighlightDao>(HighlightDao(db))
        ..registerSingleton<ChapterTraceDao>(ChapterTraceDao(db))
        ..registerSingleton<ReadRecordDao>(ReadRecordDao(db))
        ..registerSingleton<BookDao>(BookDao(db))
        ..registerSingleton<ChapterDao>(ChapterDao(db));
    });

    tearDown(() async {
      await db.close();
      await GetIt.instance.reset();
    });

    for (final (mode, stored, shown) in cases) {
      testWidgets('閱讀偏好 $mode：摘錄、章名、書名照閱讀偏好，分頁名稱是簡體', (tester) async {
        ChineseDisplay.mode.value = mode;
        final bookmark = Bookmark(
          id: 1,
          bookName: mode == 0 ? '夜雨聽書' : '夜雨听书',
          bookAuthor: '作者',
          chapterIndex: 0,
          chapterTitle: mode == 0 ? '第一章 燈下' : '第一章 灯下',
          charOffset: 0,
          excerpt: stored,
        );
        await tester.runAsync(() async {
          await GetIt.instance<BookmarkDao>().upsertAll([bookmark]);
          final now = DateTime.now();
          final dao = GetIt.instance<ReadRecordDao>();
          await dao.upsert(
            ReadRecord(
              bookName: bookmark.bookName,
              readTime: 60,
              lastRead: now.millisecondsSinceEpoch,
            ),
          );
          await dao.upsert(
            ReadRecord(
              bookName: mode == 0 ? '舊書' : '旧书',
              readTime: 90,
              lastRead: DateTime(
                now.year,
                now.month,
                now.day - 8,
              ).millisecondsSinceEpoch,
            ),
          );
        });
        await tester.pumpWidget(simplifiedApp(const BookmarksPage()));
        // 資料真的從資料庫讀，電腦忙時要等久一點。
        final ready = find.text('最近在读');
        for (var i = 0; i < 400 && ready.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('最近在读'), findsOneWidget);
        expect(find.text('夜雨聽書'), findsOneWidget);
        expect(find.text('舊書'), findsNothing);
        await tester.tap(find.text('1 周前'));
        await tester.pumpAndSettle();
        expect(find.text('舊書'), findsOneWidget);
        // 介面是簡體，切到「书签」後的書名和摘錄仍照閱讀偏好。
        await tester.tap(find.text('书签'));
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }

        expect(find.text(shown), findsOneWidget);
        expect(find.text(converted), findsNothing, reason: '沒被介面語言轉成簡體');
        expect(find.text('第一章 燈下'), findsOneWidget);
        expect(find.text('夜雨聽書'), findsOneWidget);
        expect(find.text('书签'), findsWidgets, reason: '介面字照介面語言');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 10));
      });
    }
  });

  group('更換封面的搜尋關鍵字', () {
    late AppDatabase db;

    setUp(() async {
      await GetIt.instance.reset();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      GetIt.instance
        ..registerSingleton<BookSourceDao>(BookSourceDao(db))
        ..registerSingleton<SearchBookDao>(SearchBookDao(db));
    });

    tearDown(() async {
      await db.close();
      await GetIt.instance.reset();
    });

    for (final (mode, stored, shown) in cases) {
      testWidgets('閱讀偏好 $mode：書名、作者照閱讀偏好，標籤是簡體', (tester) async {
        ChineseDisplay.mode.value = mode;
        final provider = ChangeCoverProvider();
        addTearDown(provider.dispose);
        await tester.pumpWidget(
          ChangeNotifierProvider<ChangeCoverProvider>.value(
            value: provider,
            child: simplifiedApp(
              Scaffold(
                body: CoverHeader(bookName: stored, author: stored),
              ),
            ),
          ),
        );
        expect(find.text('搜寻关键字：$shown $shown'), findsOneWidget);
        expect(
          find.text('搜寻关键字：$converted $converted'),
          findsNothing,
          reason: '書名、作者沒被介面語言轉成簡體',
        );
      });
    }
  });

  testWidgets('目錄的分卷名照閱讀偏好', (tester) async {
    for (final (mode, stored, shown) in cases) {
      ChineseDisplay.mode.value = mode;
      await tester.pumpWidget(
        simplifiedApp(
          Builder(
            builder: (context) => Scaffold(
              body: TocVolumeRow(title: context.zh(stored), count: 3),
            ),
          ),
        ),
      );
      expect(find.text(shown), findsOneWidget);
      expect(find.text(converted), findsNothing, reason: '沒被介面語言轉成簡體');
    }
  });

  testWidgets('下載佇列的書名照閱讀偏好', (tester) async {
    late DownloadService service;
    await tester.runAsync(() async {
      await setUpApp();
      service = DownloadService();
      final loaded = Completer<void>();
      void onLoaded() => loaded.complete();
      service.addListener(onLoaded);
      await loaded.future;
      service.removeListener(onLoaded);
    });
    for (final (mode, stored, shown) in cases) {
      ChineseDisplay.mode.value = mode;
      service.tasks
        ..clear()
        ..add(
          DownloadTask(
            bookUrl: 'https://books.example/1',
            bookName: stored,
            totalCount: 100,
            status: DownloadTask.statusWaiting,
          ),
        );
      service.update();
      await tester.pumpWidget(
        ChangeNotifierProvider<DownloadService>.value(
          value: service,
          child: simplifiedApp(const DownloadManagerPage()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(shown), findsOneWidget);
      expect(find.text(converted), findsNothing, reason: '沒被介面語言轉成簡體');
    }
    await tester.pumpWidget(const SizedBox.shrink());
    service.tasks.clear();
  });
  testWidgets('對話框：標題是資料時照原文，說明是介面字照介面語言', (tester) async {
    await tester.pumpWidget(
      simplifiedApp(
        const AppAlert<void>(
          title: '燈下讀過的話',
          translateTitle: false,
          message: '書源設定',
          actions: [AppAlertAction(label: '關閉', value: null)],
        ),
      ),
    );
    expect(find.text('燈下讀過的話'), findsOneWidget);
    expect(find.text(converted), findsNothing);
    expect(find.text('书源设定'), findsOneWidget);
    expect(find.text('关闭'), findsOneWidget);
  });

  testWidgets('替換規則的測試結果是規則跑出來的字，照原文', (tester) async {
    final input = TextEditingController(text: '燈下讀過的話');
    addTearDown(input.dispose);
    await tester.pumpWidget(
      simplifiedApp(
        Scaffold(
          body: Builder(
            builder: (context) => Column(
              children: replaceEditTestSections(
                context,
                testInputCtrl: input,
                testResult: '燈下讀過的話',
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text(converted), findsNothing);
    expect(find.text('测试原文'), findsOneWidget, reason: '欄位名照介面語言');
  });
}
