import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/source_item_tile.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';

/// 「連續選取」只在目前清單裡勾了兩筆以上時能按。
void main() {
  late AppDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerLazySingleton<CheckSourceService>(CheckSourceService.new);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  testWidgets('勾的兩筆不都在目前清單裡時不能按，都在時照舊補齊中間', (tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        await GetIt.instance<BookSourceDao>().upsert(
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
            searchUrl: '/s?q={{key}}',
            customOrder: i,
          ),
        );
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const SourceManagerPage(),
      ),
    );
    await settleIo(tester);
    await tester.pumpAndSettle();

    final provider = tester
        .element(find.byType(SourceItemTile).first)
        .read<SourceManagerProvider>();
    Future<void> search(String key) async {
      await tester.enterText(find.byType(SearchField), key);
      await tester.pumpAndSettle();
      await settleIo(tester);
      await tester.pumpAndSettle();
    }

    Future<bool> intervalEnabled() async {
      await tester.tap(find.bySemanticsLabel('更多批次操作'));
      await tester.pumpAndSettle();
      return tester
              .widget<PressInk>(
                find.ancestor(
                  of: find.text('連續選取'),
                  matching: find.byType(PressInk),
                ),
              )
              .onTap !=
          null;
    }

    Future<void> closeMenu() async {
      await tester.tapAt(const Offset(5, 300));
      await tester.pumpAndSettle();
    }

    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();

    // 勾著書源0 去搜書源2 再全選：一共兩筆，清單裡只有一筆。
    await search('書源2');
    await tester.tap(
      find.descendant(
        of: find.byType(SourceItemTile),
        matching: find.text('書源2'),
      ),
    );
    await tester.pumpAndSettle();
    expect(provider.selectedSourceCount, 2);
    expect(await intervalEnabled(), isFalse);
    await closeMenu();

    // 清單回到三筆、勾著的兩筆都在：能按，中間那筆一起勾上。
    await search('');
    expect(await intervalEnabled(), isTrue);
    await tester.tap(find.text('連續選取'));
    await tester.pumpAndSettle();
    expect(provider.selectedSourceCount, 3);
  });
}
