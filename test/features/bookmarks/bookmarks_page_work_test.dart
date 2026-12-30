import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/bookmarks/bookmarks_page.dart';
import 'package:night_reader/shared/navigation/app_route_observer.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/screen.dart';
import '../../support/settle_io.dart';

/// 閱讀紀錄的書籤與標註，每一幀建幾列（ADR 0037）。
void main() {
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
      ..registerSingleton<ReadRecordDao>(ReadRecordDao(db))
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db));
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> openPage(WidgetTester tester, {int count = 60}) async {
    await tester.runAsync(() async {
      await GetIt.instance<BookmarkDao>().upsertAll([
        for (var i = 0; i < count; i++)
          Bookmark(
            id: i + 1,
            bookName: '夜雨聽書',
            chapterIndex: i,
            chapterTitle: '第${i + 1}章',
            excerpt: '書籤$i號',
          ),
      ]);
      await GetIt.instance<HighlightDao>().upsertAll([
        for (var i = 0; i < count; i++)
          Highlight(
            id: i + 1,
            bookName: '夜雨聽書',
            chapterIndex: i,
            chapterTitle: '第${i + 1}章',
            quote: '標註$i號',
          ),
      ]);
    });
    useScreen(tester, const Size(1080, 2400), 3);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        navigatorObservers: [appRouteObserver],
        home: const BookmarksPage(),
      ),
    );
    await settleIo(tester);
  }

  /// 做 [action] 推到停下，每一幀建了幾列書籤或標註。
  Future<List<int>> rowsPerFrame(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final frames = <int>[];
    var rows = 0;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget case GroupedRow(:final title)
          when title.endsWith('號')) {
        rows++;
      }
    };
    try {
      await action();
      for (var i = 0; i < 120; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        rows = 0;
        await tester.pump(const Duration(milliseconds: 8));
        frames.add(rows);
      }
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return frames;
  }

  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('第一次切到書籤一幀最多建一列，另一份清單接著先建好', (tester) async {
    await openPage(tester);
    final first = await rowsPerFrame(tester, () => tester.tap(find.text('書籤')));
    expect(first, everyElement(lessThanOrEqualTo(1)));
    expect(find.text('書籤0號').hitTestable(), findsOneWidget);
    final second = await rowsPerFrame(
      tester,
      () => tester.tap(find.text('標註')),
    );
    expect(second, everyElement(0));
    expect(find.text('標註0號').hitTestable(), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('書籤排好前就切到標註，照樣一幀最多建兩份各一列', (tester) async {
    await openPage(tester);
    final rows = await rowsPerFrame(tester, () async {
      await tester.tap(find.text('書籤'));
      await tester.pump(const Duration(milliseconds: 8));
      await tester.tap(find.text('標註'));
    });
    expect(rows, everyElement(lessThanOrEqualTo(2)));
    expect(find.text('標註0號').hitTestable(), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('刪掉一筆，沒變的列不重建；接著刪的是那一筆', (tester) async {
    await openPage(tester);
    await tester.tap(find.text('書籤'));
    await settleIo(tester);
    await tester.pumpAndSettle();
    final rows = await rowsPerFrame(
      tester,
      () => tester.drag(find.text('書籤2號'), const Offset(-900, 0)),
    );
    // 往上補進來的列。
    expect(rows.reduce((a, b) => a + b), lessThanOrEqualTo(2));
    expect(find.text('書籤2號'), findsNothing);

    // 同一筆在別處改了章名（另一台同步過來）：畫面跟著換。
    await tester.runAsync(
      () => GetIt.instance<BookmarkDao>().upsertAll([
        Bookmark(
          id: 4,
          bookName: '夜雨聽書',
          chapterIndex: 3,
          chapterTitle: '改過的章名',
          excerpt: '書籤3號',
        ),
      ]),
    );
    await settleIo(tester);
    expect(find.text('改過的章名'), findsOneWidget);
    await closePage(tester);
  });

  for (final (tab, item) in [('書籤', '書籤0號'), ('標註', '標註0號')]) {
    testWidgets('刪掉最後一筆$tab再復原：清單直接回來，中間沒有空白', (tester) async {
      await openPage(tester, count: 1);
      await tester.tap(find.text(tab));
      await settleIo(tester);
      await tester.pumpAndSettle();
      await rowsPerFrame(
        tester,
        () => tester.drag(find.text(item), const Offset(-900, 0)),
      );
      expect(find.text('沒有$tab').hitTestable(), findsOneWidget);

      await tester.tap(find.text('復原'));
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(milliseconds: 8));
        expect(
          find.text(item).hitTestable().evaluate().length +
              find.text('沒有$tab').hitTestable().evaluate().length,
          1,
          reason: '第 $i 格是空白的',
        );
      }
      expect(find.text(item).hitTestable(), findsOneWidget);
      await closePage(tester);
    });
  }
}
