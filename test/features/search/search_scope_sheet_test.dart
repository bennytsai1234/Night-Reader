import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/widgets/search_scope_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_shapes.dart';

import '../../support/opener.dart';

/// 讀書源要等測試放行（[load]）。
class _HeldSourceDao extends Fake implements BookSourceDao {
  final Completer<List<BookSource>> load = Completer();

  @override
  Future<List<BookSource>> getAllPart() => load.future;
}

void main() {
  // 在測試裡建：放行時接著跑的那一段要在測試的時鐘裡。
  Future<_HeldSourceDao> openSourceTab(WidgetTester tester) async {
    final dao = _HeldSourceDao();
    getIt.registerSingleton<BookSourceDao>(dao);
    addTearDown(() => getIt.unregister<BookSourceDao>());
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SearchScopeSheet(
            currentScope: SearchScope(),
            groups: const ['常用'],
            onScopeChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.tap(find.text('書源'));
    await tester.pump();
    return dao;
  }

  testWidgets('書源還沒讀完時畫清單的骨架，不放置中轉圈；讀完照骨架換場換成書源', (tester) async {
    final dao = await openSourceTab(tester);

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(SkeletonShapes), findsOneWidget);
    // 搜尋框一開始就在，讀到前打的字讀完照樣篩。
    await tester.enterText(find.byType(TextField), '雨夜');
    await tester.pump();

    dao.load.complete([
      BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '範例文庫'),
      BookSource(
        bookSourceUrl: 'https://b.example',
        bookSourceName: '雨夜小說網',
        customOrder: 1,
      ),
    ]);
    // 搜尋框有焦點、游標一直閃，不等畫面靜止：等換場播完。
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(find.byType(SkeletonShapes), findsNothing);
    expect(find.text('雨夜小說網'), findsOneWidget);
    expect(find.text('範例文庫'), findsNothing);
  });

  testWidgets('順序值相同的書源照讀到的先後列，和書源管理一樣', (tester) async {
    tester.view.physicalSize = const Size(393, 8000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final dao = await openSourceTab(tester);
    final names = [for (var i = 0; i < 80; i++) '書源$i'];
    dao.load.complete([
      for (final (i, name) in names.indexed)
        BookSource(
          bookSourceUrl: 'https://s$i.example',
          bookSourceName: name,
          customOrder: i ~/ 20,
        ),
    ]);
    await tester.pumpAndSettle();

    final rows = find.textContaining(RegExp(r'^書源\d+$'));
    final top = {
      for (final row in rows.evaluate())
        (row.widget as Text).data!: tester.getTopLeft(
          find.byWidget(row.widget),
        ),
    };
    final shown = top.keys.toList()
      ..sort((a, b) => top[a]!.dy.compareTo(top[b]!.dy));
    expect(shown, hasLength(greaterThan(40)));
    expect(shown, names.take(shown.length));
  });

  Future<List<String>> showScope(WidgetTester tester) async {
    final dao = _HeldSourceDao();
    dao.load.complete([
      BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '範例文庫'),
    ]);
    getIt.registerSingleton<BookSourceDao>(dao);
    addTearDown(() => getIt.unregister<BookSourceDao>());
    final applied = <String>[];
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpOpener(
      tester,
      (context) => SearchScopeSheet.show(
        context,
        currentScope: SearchScope('小說'),
        groups: const ['小說', '常用'],
        onScopeChanged: (scope) => applied.add(scope.toString()),
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    return applied;
  }

  testWidgets('打開的第一格還看不到，只建一部分的分組；滑入途中讀到書源，分組列不重建', (tester) async {
    final dao = _HeldSourceDao();
    getIt.registerSingleton<BookSourceDao>(dao);
    addTearDown(() => getIt.unregister<BookSourceDao>());
    await pumpOpener(
      tester,
      (context) => SearchScopeSheet.show(
        context,
        currentScope: SearchScope(),
        groups: [for (var i = 0; i < 30; i++) '分組$i'],
        onScopeChanged: (_) {},
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    final rows = find.byType(GroupedRow, skipOffstage: false);
    await tester.tap(find.text('開'));
    await tester.pump();
    final hidden = rows.evaluate().length;
    // 看得到之後一格補三列，不把一整頁的列擠在同一格。
    var built = hidden;
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = rows.evaluate().length;
      expect(now - built, lessThanOrEqualTo(3));
      built = now;
    }
    final before = [for (final row in rows.evaluate()) row.widget];
    expect(before.length, greaterThan(hidden + 6));

    dao.load.complete([]);
    await tester.pump(const Duration(milliseconds: 8));
    expect([for (final row in rows.evaluate()) row.widget], before);
    await tester.pumpAndSettle();
  });

  testWidgets('面板靜止後先備好另一頁，切過去不必再建；切回來從頂端開始', (tester) async {
    final dao = _HeldSourceDao();
    dao.load.complete([
      for (var i = 0; i < 40; i++)
        BookSource(
          bookSourceUrl: 'https://s$i.example',
          bookSourceName: '書源$i',
        ),
    ]);
    getIt.registerSingleton<BookSourceDao>(dao);
    addTearDown(() => getIt.unregister<BookSourceDao>());
    await pumpOpener(
      tester,
      (context) => SearchScopeSheet.show(
        context,
        currentScope: SearchScope(),
        groups: [for (var i = 0; i < 30; i++) '分組$i'],
        onScopeChanged: (_) {},
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    final sources = find.byType(GroupedCheckRow, skipOffstage: false);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(sources, findsNothing);
    await tester.pump(const Duration(milliseconds: 400));
    // 備著的那一頁也是一格三列。
    var built = sources.evaluate().length;
    expect(built, lessThanOrEqualTo(3));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = sources.evaluate().length;
      expect(now - built, lessThanOrEqualTo(3));
      built = now;
    }
    final prepared = sources.evaluate().toList();
    expect(prepared.length, greaterThan(6));
    // 備著的那一頁看不到、點不到，讀螢幕軟體也不念。
    expect(find.text('書源0'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('書源0')), findsNothing);

    await tester.tap(find.text('書源'));
    await tester.pump();
    expect(find.text('書源0').hitTestable(), findsOneWidget);
    expect(sources.evaluate().toList(), prepared);
    expect(find.text('分組0', skipOffstage: false), findsNothing);

    await tester.fling(find.text('書源0'), const Offset(0, -300), 2000);
    await tester.pumpAndSettle();
    await tester.tap(find.text('分組'));
    await tester.pumpAndSettle();
    expect(find.text('分組0').hitTestable(), findsOneWidget);
    await tester.tap(find.text('書源'));
    await tester.pumpAndSettle();
    expect(find.text('書源0').hitTestable(), findsOneWidget);
  });

  testWidgets('分組有改就問，取消後保留選取，改回原樣點外面直接離開', (tester) async {
    final applied = await showScope(tester);
    expect(
      tester.widget<AppBottomSheet>(find.byType(AppBottomSheet)).showDragHandle,
      isTrue,
    );
    expect(find.byType(DraggableScrollableSheet), findsNothing);
    await tester.tap(find.text('常用'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 40));
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsNWidgets(2));
    await tester.tap(find.text('常用'));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(20, 40));
    await tester.pumpAndSettle();
    expect(find.byType(SearchScopeSheet), findsNothing);
    expect(applied, isEmpty);
  });

  testWidgets('搜尋書源的輸入欄上下間隔相同，開鍵盤也維持頁首間距', (tester) async {
    await showScope(tester);
    await tester.tap(find.text('書源'));
    await tester.pumpAndSettle();
    void checkGaps() {
      final tabs = find.byWidgetPredicate((w) => w is GlassSegmented);
      final field = tester.getRect(find.byType(SearchField));
      final first = tester.getRect(find.byType(GroupedSliceItem).first);
      expect(field.top - tester.getBottomLeft(tabs).dy, AppGlass.headerGap);
      expect(first.top - field.bottom, AppGlass.headerGap);
    }

    checkGaps();
    await tester.showKeyboard(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    checkGaps();
  });

  testWidgets('鍵盤只避讓一次，選取書源後下拉先問，取消後確定才套用', (tester) async {
    final applied = await showScope(tester);
    await tester.tap(find.text('書源'));
    await tester.pumpAndSettle();
    await tester.showKeyboard(find.byType(TextField));
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final rect = tester.getRect(find.byType(AppBottomSheet));
    expect(rect.bottom, closeTo(532, 1));
    expect(rect.height, closeTo(532 * .75, 1));
    await tester.tap(find.text('範例文庫'));
    tester.view.resetViewInsets();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.fling(find.text('搜尋範圍'), const Offset(0, 430), 1250);
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    expect(applied, isEmpty);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(applied, ['範例文庫::https://a.example']);
    expect(find.byType(SearchScopeSheet), findsNothing);
  });

  testWidgets('橫向鍵盤升起仍能輸入並點到篩選結果', (tester) async {
    final applied = await showScope(tester);
    tester.view.physicalSize = const Size(852, 393);
    await tester.pumpAndSettle();
    await tester.tap(find.text('書源'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '範例文');
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.ensureVisible(find.byType(TextField));
    await tester.pump();
    expect(
      tester.getBottomLeft(find.byType(TextField)).dy,
      lessThanOrEqualTo(193),
    );
    await tester.ensureVisible(find.text('範例文庫'));
    await tester.pump();
    await tester.tap(find.text('範例文庫'));
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(applied, ['範例文庫::https://a.example']);
  });
}
