// 卡片裡一段列的展開與收起（[ExpandableRows]）：下緣往下拉開、列停在原位，
// 上千列也只動畫面放得下的，最後一格就是靜止的樣子，系統關閉動畫時直接到位。

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

class _Page extends StatefulWidget {
  const _Page({required this.count});

  final int count;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> with TickerProviderStateMixin {
  late final expansion = ExpandableRows<String>(
    vsync: this,
    changed: () => setState(() => changes++),
  );
  int changes = 0;

  @override
  void dispose() {
    expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SingleChildScrollView(
      child: Column(
        children: [
          GroupedSection(
            children: [
              Semantics(
                expanded: expansion.isOpen('a'),
                child: GroupedRow(
                  title: '一段',
                  trailing: ExpandChevron(turn: expansion.turnOf('a')),
                  onTap: () => expansion.toggle(context, 'a'),
                ),
              ),
              ...expansion.rowsOf(
                context,
                'a',
                count: widget.count,
                row: (i) => GroupedRow(title: '第$i列', onTap: () {}),
              ),
            ],
          ),
          const Text('底下'),
        ],
      ),
    ),
  );
}

void main() {
  Future<_PageState> open(
    WidgetTester tester, {
    int count = 3,
    bool still = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: child!,
        ),
        home: _Page(count: count),
      ),
    );
    return tester.state(find.byType(_Page));
  }

  double below(WidgetTester tester) => tester.getTopLeft(find.text('底下')).dy;

  testWidgets('拉開時底下的內容一路讓開，列停在原位，停下後不再重建', (tester) async {
    final page = await open(tester);
    final closed = below(tester);
    await tester.tap(find.text('一段'));
    await tester.pump();
    expect(below(tester), closed);
    final row = tester.getTopLeft(find.text('第0列')).dy;
    var last = closed;
    for (var i = 0; i < 15; i++) {
      await tester.pump(AppMotion.sheetIn ~/ 15);
      expect(below(tester), greaterThan(last));
      expect(tester.getTopLeft(find.text('第0列')).dy, moreOrLessEquals(row));
      last = below(tester);
    }
    final built = page.changes;
    await tester.pumpAndSettle();
    expect(below(tester), moreOrLessEquals(last, epsilon: 0.01));
    expect(page.changes, built);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);

    await tester.tap(find.text('一段'));
    await tester.pumpAndSettle();
    expect(below(tester), closed);
    expect(find.text('第0列'), findsNothing);
  });

  testWidgets('拉開的第一格看不到任何一列：只建一半，下一格補完才露出來', (tester) async {
    await open(tester, count: 12);
    final closed = below(tester);
    await tester.tap(find.text('一段'));
    await tester.pump();
    expect(below(tester), closed);
    expect(find.textContaining('第', skipOffstage: false), findsNWidgets(6));
    await tester.pump(const Duration(milliseconds: 8));
    expect(find.textContaining('第', skipOffstage: false), findsNWidgets(12));
    expect(below(tester), greaterThan(closed));
  });

  testWidgets('展開到一半又收起：從現在的高度走回去，不跳', (tester) async {
    await open(tester);
    final closed = below(tester);
    await tester.tap(find.text('一段'));
    await tester.pump();
    await tester.pump(AppMotion.sheetIn ~/ 3);
    final half = below(tester);
    expect(half, greaterThan(closed));
    await tester.tap(find.text('一段'));
    await tester.pump();
    expect(below(tester), moreOrLessEquals(half, epsilon: 0.5));
    await tester.pump(const Duration(milliseconds: 16));
    expect(below(tester), inExclusiveRange(closed, half));
    await tester.pumpAndSettle();
    expect(below(tester), closed);
    expect(find.text('第0列'), findsNothing);
  });

  testWidgets('上千列只先放滿一個畫面，拉到底才接上其餘', (tester) async {
    await open(tester, count: 1200);
    await tester.tap(find.text('一段'));
    // 第一格只建一半，下一格才開始露出來。
    await tester.pump();
    await tester.pump();
    final head = RowMotion.headRows(tester.element(find.byType(_Page)));
    expect(find.byType(GroupedRow), findsNWidgets(head + 1));
    await tester.pumpAndSettle();
    expect(find.byType(GroupedRow), findsNWidgets(1201));
  });

  testWidgets('進場只量展開的前段，內距、字的位置與分隔線都和逐列排相同', (tester) async {
    final page = await open(tester);
    final context = tester.element(find.byType(_Page));
    final head = RowMotion.headRows(context);
    var measured = 0;
    Widget row(int i) => Padding(
      padding: const EdgeInsetsDirectional.only(start: 16, bottom: 3),
      child: GroupedRow(title: '第$i列', subtitle: i.isOdd ? '第二行' : null),
    );
    GroupedItemShape measure(
      List<Widget> rows, {
      double until = double.infinity,
    }) => GroupedItemShape.of(
      GroupedSection(
        children: [
          const GroupedRow(title: '一段'),
          ...rows,
        ],
      ),
      context: context,
      width: 360,
      until: until,
    );
    page.expansion.open('a');
    final shape = measure(
      page.expansion.rowsOf(
        context,
        'a',
        count: 1200,
        row: (i) => Builder(
          builder: (_) {
            measured++;
            return row(i);
          },
        ),
      ),
      until: MediaQuery.sizeOf(context).height,
    );
    expect(measured, head);
    final flat = measure([for (var i = 0; i < head; i++) row(i)]);
    expect(shape.height, flat.height);
    expect(shape.marks.map((m) => m.rect), flat.marks.map((m) => m.rect));
  });

  testWidgets('動畫中列數變了照新的列數拉開', (tester) async {
    await open(tester);
    await tester.tap(find.text('一段'));
    await tester.pump(const Duration(milliseconds: 50));
    await open(tester, count: 5);
    await tester.pumpAndSettle();
    expect(find.text('第4列'), findsOneWidget);
    await open(tester, count: 0);
    await tester.pumpAndSettle();
    expect(find.text('第0列'), findsNothing);
  });

  testWidgets('系統關閉動畫時直接到位', (tester) async {
    await open(tester, still: true);
    final closed = below(tester);
    await tester.tap(find.text('一段'));
    await tester.pump();
    final opened = below(tester);
    expect(find.text('第2列').hitTestable(), findsOneWidget);
    expect(opened, greaterThan(closed));
    await tester.pumpAndSettle();
    expect(below(tester), opened);
    await tester.tap(find.text('一段'));
    await tester.pump();
    expect(below(tester), closed);
  });

  testWidgets('整列 44 高都按得到，讀屏說得出展開了沒', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    final row = tester.getRect(find.byType(GroupedRow).first);
    expect(row.height, greaterThanOrEqualTo(44));
    expect(
      tester.getSemantics(find.text('一段')),
      isSemantics(label: '一段', isExpanded: false, hasTapAction: true),
    );
    await tester.tapAt(row.topLeft + const Offset(20, 1));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('一段')),
      isSemantics(label: '一段', isExpanded: true, hasTapAction: true),
    );
    await tester.tapAt(row.bottomRight - const Offset(20, 1));
    await tester.pumpAndSettle();
    expect(find.text('第0列'), findsNothing);
    semantics.dispose();
  });
}
