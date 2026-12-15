import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

void main() {
  late UndoNotice notice;
  late List<String> log;
  late BuildContext context;

  setUp(() {
    notice = UndoNotice();
    log = [];
  });

  Future<void> pumpHost(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
  }

  void delete(String id) => notice.show(
    context,
    message: (count) => count == 1 ? '已刪除 $id' : '已刪除 $count 項',
    undo: () => log.add('undo $id'),
  );

  /// 等提示滑進來（點得到）。
  Future<void> settleIn(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('跳出提示，點「復原」收回那一次動作', (tester) async {
    await pumpHost(tester);
    delete('A');
    await settleIn(tester);
    expect(find.text('已刪除 A'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(log, ['undo A']);
    expect(find.text('已刪除 A'), findsNothing);
  });

  testWidgets('提示還在時又做了一次：一次收回全部，後做的先收', (tester) async {
    await pumpHost(tester);
    delete('A');
    await settleIn(tester);
    delete('B');
    await settleIn(tester);
    expect(find.text('已刪除 2 項'), findsOneWidget);

    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(log, ['undo B', 'undo A']);
  });

  testWidgets('提示收起後重新算：舊的復原不再帶進新的一則', (tester) async {
    await pumpHost(tester);
    delete('A');
    await settleIn(tester);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('已刪除 A'), findsNothing);

    delete('B');
    await settleIn(tester);
    expect(find.text('已刪除 B'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(log, ['undo B']);
  });
  testWidgets('一次復原多筆，等後一筆還原結束再做前一筆，失敗也繼續', (tester) async {
    await pumpHost(tester);
    delete('A');
    notice.show(
      context,
      message: (count) => '已刪除 $count 項',
      undo: () async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        log.add('undo B');
        throw StateError('儲存空間不足');
      },
    );
    await settleIn(tester);
    await tester.tap(find.text('復原'));
    await tester.pump();
    expect(log, isEmpty);
    await tester.pumpAndSettle();
    expect(log, ['undo B', 'undo A']);
    expect(find.text('復原失敗：儲存空間不足'), findsOneWidget);
  });
}
