import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/book_type.dart';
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

/// 每查一本就停住，由測試決定查到幾個新章節。
class _HeldShelf extends BookshelfProvider {
  _HeldShelf()
    : super(keepBookDownloaded: (_, {hasNewChapters = false}) async {});

  final checks = <Completer<int>>[];

  @override
  Future<BookUpdateCheckResult> checkBookUpdate(Book book) async {
    final check = Completer<int>();
    checks.add(check);
    return BookUpdateCheckResult(
      bookUrl: book.bookUrl,
      newChapterCount: await check.future,
    );
  }
}

/// 書架多選「檢查更新」進行中的「結束」。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _HeldShelf shelf;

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

  /// 選取書架上所有的書，按「檢查更新」。
  Future<void> checkAll(WidgetTester tester) async {
    await tester.longPress(find.text('甲').first);
    await settle(tester);
    await tap(tester, '選取');
    if (find.text('全選').evaluate().isNotEmpty) await tap(tester, '全選');
    await tap(tester, '檢查更新');
  }

  Future<void> pumpShelf(
    WidgetTester tester, {
    String origin = 'https://a.example',
  }) async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final bookDao = BookDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db));
    await tester.runAsync(() async {
      await bookDao.upsertAll([
        for (final name in ['甲', '乙', '丙'])
          Book(
            bookUrl: 'https://a.example/$name',
            origin: origin,
            name: name,
            isInBookshelf: true,
          ),
      ]);
      shelf = _HeldShelf();
      await shelf.loadBooks();
    });
    addTearDown(shelf.dispose);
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
  }

  testWidgets('按結束後查完手上這本就停，提示查了幾本，馬上能再查', (tester) async {
    await pumpShelf(tester);
    await checkAll(tester);
    expect(find.text('正在檢查更新（剩 3 本）'), findsOneWidget);
    shelf.checks[0].complete(2);
    await settle(tester);
    expect(find.text('正在檢查更新（剩 2 本）'), findsOneWidget);

    await tap(tester, '結束');
    expect(find.text('正在結束…'), findsOneWidget);
    // 灰掉後再按沒有作用。
    await tap(tester, '結束');
    expect(shelf.checks, hasLength(2));

    shelf.checks[1].complete(0);
    await settle(tester);
    expect(shelf.checks, hasLength(2));
    expect(shelf.updatingCount, 0);
    expect(find.text('已結束：查了 2 本、1 本有更新、0 本失敗'), findsOneWidget);
    expect(find.text('已選 3 本'), findsNothing);

    await checkAll(tester);
    expect(find.text('正在檢查更新（剩 3 本）'), findsOneWidget);
    for (var i = 2; i < 5; i++) {
      shelf.checks[i].complete(0);
      await settle(tester);
    }
    expect(find.text('0 本有更新、0 個新章節、0 本失敗'), findsOneWidget);
  });

  testWidgets('查最後一本時按結束，照全部查完提示一次', (tester) async {
    await pumpShelf(tester);
    await checkAll(tester);
    for (var i = 0; i < 2; i++) {
      shelf.checks[i].complete(0);
      await settle(tester);
    }
    await tap(tester, '結束');
    shelf.checks[2].complete(1);
    await settle(tester);

    expect(find.text('1 本有更新、1 個新章節、0 本失敗'), findsOneWidget);
    // 提示收起後沒有另一則接著出現。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.textContaining('本有更新'), findsNothing);
  });

  testWidgets('選的都是本地書時沒有結束可按', (tester) async {
    await pumpShelf(tester, origin: BookType.localOrigin);
    await tester.longPress(find.text('甲').first);
    await settle(tester);
    await tap(tester, '選取');
    await tester.tap(find.text('檢查更新'));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 5));
      expect(find.text('結束'), findsNothing);
    }
    await settle(tester);
    expect(shelf.checks, isEmpty);
    expect(find.text('0 本有更新、0 個新章節、0 本失敗'), findsOneWidget);
  });

  testWidgets('按了結束後書架頁先不見，查完也不出錯', (tester) async {
    await pumpShelf(tester);
    await checkAll(tester);
    await tap(tester, '結束');
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    shelf.checks.single.complete(1);
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(shelf.checks, hasLength(1));
    expect(shelf.updatingCount, 0);
  });
}
