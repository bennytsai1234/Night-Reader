import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/widgets/search_scope_sheet.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_shapes.dart';

/// 讀書源要等測試放行（[load]）。
class _HeldSourceDao extends Fake implements BookSourceDao {
  final Completer<List<BookSource>> load = Completer();

  @override
  Future<List<BookSource>> getAll() => load.future;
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
      BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '書海閣'),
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
    expect(find.text('書海閣'), findsNothing);
  });
}
