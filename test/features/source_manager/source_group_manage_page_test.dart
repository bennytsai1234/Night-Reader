import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/source_manager/source_group_manage_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }
  }

  testWidgets('a new group is created from the sources picked for it', (
    tester,
  ) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 2; i++) {
        await dao.upsert(
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
            customOrder: i,
          ),
        );
      }
    });
    final provider = SourceManagerProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SourceManagerProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SourceGroupManagePage(),
        ),
      ),
    );
    await settle(tester);

    await tester.tap(find.bySemanticsLabel('新增分組').first);
    await tester.pumpAndSettle();
    // 空的完成鍵照「確定」：提示、框留著。
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('請輸入分組名稱'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '🔥 精選');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.text('加入「🔥 精選」'), findsOneWidget);
    await tester.tap(find.text('書源1'));
    await tester.pump();
    await tester.tap(find.text('完成（1）'));
    await settle(tester);

    final saved = await tester.runAsync(
      () => dao.getByUrl('https://s1.example'),
    );
    expect(saved!.groupTags, {'🔥 精選'});
    expect(provider.allGroups, ['🔥 精選']);
    expect(find.text('🔥 精選'), findsOneWidget);
  });

  testWidgets('leaving the picker without a source says no group was made', (
    tester,
  ) async {
    await tester.runAsync(
      () => dao.upsert(
        BookSource(bookSourceUrl: 'https://s0.example', bookSourceName: '書源0'),
      ),
    );
    final provider = SourceManagerProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<SourceManagerProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const SourceGroupManagePage(),
        ),
      ),
    );
    await settle(tester);

    await tester.tap(find.bySemanticsLabel('新增分組').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'ZZ組');
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('加入「ZZ組」'), findsOneWidget);

    // 點了一列又取消、再按返回：還是沒有書源，不建立，並且說一聲。
    await tester.tap(find.text('書源0'));
    await tester.pump();
    await tester.tap(find.text('書源0'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.text('沒選書源，沒有建立「ZZ組」'), findsOneWidget);
    expect(provider.allGroups, isEmpty);
  });
}
