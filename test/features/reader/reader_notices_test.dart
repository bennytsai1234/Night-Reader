import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/sync/progress_sync.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 開著的書抓到另一台的進度：照 [pulled] 給。
class _CloudSync extends SyncService {
  PulledProgress? pulled;

  @override
  Future<PulledProgress?> pullProgress(String bookUrl) async => pulled;
}

void main() {
  late _CloudSync cloud;

  /// 開書、書架上那本的第 8 章（索引 7）是付費章節。
  Future<ReaderRuntime> openBook(WidgetTester tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      final dao = getIt<ChapterDao>();
      final chapters = await dao.getByBook(kBookUrl);
      await dao.insertChapters([chapters[7]..isVip = true]);
    });
    SyncService.instance = cloud = _CloudSync();
    await pumpApp(tester);
    await openReader(tester);
    await settle(tester, const Duration(milliseconds: 600));
    return tester.widget<ReaderTextView>(find.byType(ReaderTextView)).runtime;
  }

  Future<void> emit(
    WidgetTester tester,
    ReaderRuntime runtime,
    String message, {
    int? chapterIndex,
  }) async {
    runtime.emitUserNotice(message, chapterIndex: chapterIndex);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Finder action(String label) => find.widgetWithText(SnackBarAction, label);

  group('讀到一半抓不到正文的提示旁的動作', () {
    testWidgets('離開閱讀器保留復原，取消等候的換源提示', (tester) async {
      final runtime = await openBook(tester);
      UndoNotice().show(
        tester.element(find.byType(ReaderTextView)),
        message: (_) => '已刪除書籤',
        undo: () {},
      );
      await settle(tester, const Duration(milliseconds: 450));
      await emit(tester, runtime, '付費章節', chapterIndex: 7);
      expect(action('復原'), findsOneWidget);
      expect(action('換源'), findsNothing);
      await tester.binding.handlePopRoute();
      await settle(tester, const Duration(milliseconds: 1100));
      expect(find.byType(ReaderTextView), findsNothing);
      await tester.tap(action('復原'));
      await settle(tester, const Duration(milliseconds: 700));
      expect(action('換源'), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('能借這一章：借源', (tester) async {
      final runtime = await openBook(tester);
      await emit(tester, runtime, '第 7 章暫時取不到', chapterIndex: 6);
      expect(find.text('第 7 章暫時取不到'), findsOneWidget);
      expect(action('借源'), findsOneWidget);
      expect(action('換源'), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('不能借（付費章節）而且不是本地書：換源，點了開換源清單', (tester) async {
      final runtime = await openBook(tester);
      await emit(tester, runtime, '付費章節', chapterIndex: 7);
      expect(find.text('付費章節'), findsOneWidget);
      expect(action('換源'), findsOneWidget);
      expect(action('借源'), findsNothing);

      await tester.tap(action('換源'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(ChangeSourceSheet), findsOneWidget);
      await tearDownApp(tester);
    });

    testWidgets('不是哪一章取不到的提示：沒有按鈕', (tester) async {
      final runtime = await openBook(tester);
      await emit(tester, runtime, '已到書尾');
      expect(find.text('已到書尾'), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
      await tearDownApp(tester);
    });
  });

  group('另一台讀到較新的地方', () {
    PulledProgress cloudAt(int chapter) => PulledProgress(
      SyncedProgress(
        chapterIndex: chapter,
        charOffset: 0,
        chapterTitle: kChapterTitles[chapter],
        time: 5,
      ),
      (_) async {},
    );

    Future<void> backToForeground(WidgetTester tester) async {
      TestWidgetsFlutterBinding.instance
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
        ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester, const Duration(milliseconds: 600));
    }

    final hint = '另一台讀到：${kChapterTitles[4]}';

    testWidgets('提示寫出要跳去的章名', (tester) async {
      await openBook(tester);
      cloud.pulled = cloudAt(4);
      await backToForeground(tester);

      expect(find.text(hint), findsOneWidget);
      expect(action('跳過去'), findsOneWidget);
      await tearDownApp(tester);
    });

    testWidgets('被別的提示蓋掉：那則收起後補回來', (tester) async {
      final runtime = await openBook(tester);
      cloud.pulled = cloudAt(4);
      await backToForeground(tester);
      expect(find.text(hint), findsOneWidget);

      await emit(tester, runtime, '第 7 章暫時取不到', chapterIndex: 6);
      expect(find.text(hint), findsNothing);
      expect(action('借源'), findsOneWidget);

      await settle(tester, const Duration(seconds: 5));
      expect(find.text('第 7 章暫時取不到'), findsNothing, reason: '那則已經收起');
      expect(find.text(hint), findsOneWidget);
      expect(action('跳過去'), findsOneWidget);
      await tearDownApp(tester);
    });

    testWidgets('蓋掉的那則還在時讀者叫出選單：不再補回', (tester) async {
      final runtime = await openBook(tester);
      cloud.pulled = cloudAt(4);
      await backToForeground(tester);
      await emit(tester, runtime, '第 7 章暫時取不到', chapterIndex: 6);

      await showReaderMenu(tester);
      await settle(tester, const Duration(seconds: 5));
      expect(find.text(hint), findsNothing);
      expect(action('跳過去'), findsNothing);
      await tearDownApp(tester);
    });

    testWidgets('提示自己收起後，再出別的提示：不補回', (tester) async {
      final runtime = await openBook(tester);
      cloud.pulled = cloudAt(4);
      await backToForeground(tester);
      await settle(tester, const Duration(seconds: 7));
      expect(find.text(hint), findsNothing, reason: '6 秒到了自己收起');

      await emit(tester, runtime, '第 7 章暫時取不到', chapterIndex: 6);
      await settle(tester, const Duration(seconds: 5));
      expect(find.text(hint), findsNothing);
      await tearDownApp(tester);
    });
  });
}
