import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:provider/provider.dart';

import 'app_harness.dart';

/// 書架上就是 [shelf] 這些書。
class ShelfBookDao extends Fake implements BookDao {
  ShelfBookDao(this.shelf);

  final List<Book> shelf;

  @override
  Future<List<Book>> getInBookshelf() async => List.of(shelf);
}

/// 開出書架頁，資料由 [provider] 給。
Future<void> pumpBookshelf(
  WidgetTester tester,
  BookshelfProvider provider,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: ChangeNotifierProvider<BookshelfProvider>.value(
        value: provider,
        child: const BookshelfPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 手機上清單與 PageView 用裝置的觸控門檻（Android 約 8），測試環境預設 18。
void useDeviceTouchSlop(WidgetTester tester) {
  tester.view.gestureSettings = ui.GestureSettings(
    physicalTouchSlop: 8 * tester.view.devicePixelRatio,
  );
  addTearDown(tester.view.reset);
}

/// 開 App 進書架（網格），等開 App 之後的背景工作跑完。
Future<BookshelfProvider> launchBookshelf(
  WidgetTester tester, {
  Future<void> Function()? seed,
  bool withContent = false,
}) async {
  setUpPhone(tester);
  await tester.runAsync(() async {
    await setUpApp(prefs: const {'bookshelf_is_grid': true});
    await seedLibrary(withContent: withContent);
    await seed?.call();
  });
  await pumpApp(tester);
  await settle(tester, const Duration(seconds: 3));
  expect(find.byType(BookshelfGridTile), findsWidgets);
  return tester.element(find.byType(BookshelfPage)).read<BookshelfProvider>();
}

Future<void> closeBookshelf(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester, const Duration(seconds: 3));
  await tester.pump(const Duration(minutes: 1));
}

/// 寫著 [name] 的書卡。
Finder shelfTile(String name) => find.ancestor(
  of: find.text(name),
  matching: find.byType(BookshelfGridTile),
);
