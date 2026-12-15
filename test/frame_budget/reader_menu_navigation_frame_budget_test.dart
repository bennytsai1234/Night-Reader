@Tags(['frame_budget'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/comic_reader/comic_reader_page.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../features/comic_reader/comic_test_pages.dart';
import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);
  testWidgets('從文字閱讀選單開目錄', (tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await showReaderMenu(tester);
    await measureNavigation(
      tester,
      '文字閱讀選單開目錄',
      action: () => tester.tap(find.text('目錄')),
      settled: () {
        final drawer = find.byType(Drawer);
        return drawer.evaluate().isNotEmpty &&
            tester.getTopLeft(drawer).dx.abs() < 0.1;
      },
      note: () => '目錄滑入',
    );
    await tearDownApp(tester);
  });

  testWidgets('從漫畫選單推入設定並返回', (tester) async {
    setUpPhone(tester);
    final book = Book(
      bookUrl: 'local://menu',
      origin: 'local',
      name: '星港夜行',
      type: 2,
      isInBookshelf: true,
    );
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await getIt<BookDao>().upsert(book);
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ComicReaderPage(
          book: book,
          initialChapters: [
            BookChapter(
              url: 'local://menu/1',
              bookUrl: book.bookUrl,
              index: 0,
              title: '第一話',
            ),
          ],
          pageSource: FakeComicSource(),
        ),
      ),
    );
    await rest(tester);
    await rest(tester);
    await tester.tapAt(const Offset(196, 420));
    await rest(tester);
    await tester.tap(find.byTooltip('更多').hitTestable());
    await rest(tester);
    await measureNavigation(
      tester,
      '漫畫更多開設定',
      action: () => tester.tap(find.text('全域系統設定')),
      page: find.byType(SettingsPage),
    );
    await measureNavigation(
      tester,
      '設定返回漫畫',
      action: () => goBack(tester),
      settled: () {
        if (!pageSettled(find.byType(ComicStripView))) return false;
        final visible = tester
            .widget<ReaderTopMenu>(find.byType(ReaderTopMenu))
            .controlsVisible
            .value;
        return tester
            .widgetList<GlassSlide>(find.byType(GlassSlide))
            .every((slide) => slide.shown == (visible ? 1 : 0));
      },
      note: () => '返回閱讀器',
    );
    await tearDownApp(tester);
  });
}
