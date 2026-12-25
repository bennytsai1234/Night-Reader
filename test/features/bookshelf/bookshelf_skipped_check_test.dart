import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

/// 甲檢查途中被移出或換了書源、乙有新章節、丙失敗。
class _ScriptedShelf extends BookshelfProvider {
  _ScriptedShelf()
    : super(keepBookDownloaded: (_, {hasNewChapters = false}) async {});

  final checked = <String>[];

  @override
  Future<BookUpdateCheckResult> checkBookUpdate(Book book) async {
    checked.add(book.name);
    return switch (book.name) {
      '甲' => BookUpdateCheckResult.skipped(bookUrl: book.bookUrl),
      '乙' => BookUpdateCheckResult(bookUrl: book.bookUrl, newChapterCount: 2),
      _ => BookUpdateCheckResult(
        bookUrl: book.bookUrl,
        newChapterCount: 0,
        error: StateError('書源壞了'),
      ),
    };
  }
}

/// 檢查途中被移出或換了書源的書：不算失敗、不算有更新，後面的書照查。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _ScriptedShelf shelf;

  Future<void> prepare() async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final bookDao = BookDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db));
    await bookDao.upsertAll([
      for (final name in ['甲', '乙', '丙'])
        Book(
          bookUrl: 'https://a.example/$name',
          origin: 'https://a.example',
          name: name,
          isInBookshelf: true,
        ),
    ]);
    shelf = _ScriptedShelf();
    await shelf.loadBooks();
  }

  tearDown(() async {
    shelf.dispose();
    await db.close();
    await GetIt.instance.reset();
  });

  test('下拉檢查：略過的書不掛角標，其他書照常', () async {
    await prepare();

    await shelf.refreshBookshelf(userInitiated: true);

    expect(shelf.checked, unorderedEquals(['甲', '乙', '丙']));
    expect(shelf.updateBadges.value['https://a.example/甲'], isNull);
    expect(shelf.updateBadges.value['https://a.example/乙']?.newChapterCount, 2);
    expect(shelf.updateBadges.value['https://a.example/丙']?.failed, isTrue);
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await settle(tester);
  }

  /// 打開書架，長按甲叫出選單。
  Future<void> openMenu(WidgetTester tester) async {
    await tester.runAsync(prepare);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: shelf,
          child: const BookshelfPage(),
        ),
      ),
    );
    await settle(tester);
    await tester.longPress(find.text('甲').first);
    await settle(tester);
  }

  Future<void> closePage(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 10));
  }

  testWidgets('單本檢查：略過的書照實說，不說沒有新章節', (tester) async {
    await openMenu(tester);
    await tap(tester, '檢查更新');

    expect(shelf.checked, ['甲']);
    expect(find.text('《甲》已移出或換了書源，沒有更新'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('多選檢查：略過的書不算失敗也不算有更新，後面的書照查', (tester) async {
    await openMenu(tester);
    await tap(tester, '選取');
    if (find.text('全選').evaluate().isNotEmpty) await tap(tester, '全選');
    await tap(tester, '檢查更新');

    expect(shelf.checked, unorderedEquals(['甲', '乙', '丙']));
    expect(find.text('1 本有更新、2 個新章節、1 本失敗'), findsOneWidget);
    await closePage(tester);
  });
}
