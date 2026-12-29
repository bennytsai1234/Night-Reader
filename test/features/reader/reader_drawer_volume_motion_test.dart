// 閱讀器目錄的分卷展開與收起：上千章的卷也只建畫面附近的列，標題停在原位，
// 播完後捲動位置照列高換算仍然準。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

const _perVolume = 1500;
// 單行列 48 加下面的分隔線。
const _extent = 48.5;

void main() {
  // 0 第一卷（1–1500）、1501 第二卷（1502–3001）、3002 第三卷（3003–3012）。
  final chapters = [
    for (final (volume, count) in [
      (1, _perVolume),
      (2, _perVolume),
      (3, 10),
    ]) ...[
      BookChapter(url: '/v/$volume', title: '第$volume卷', isVolume: true),
      for (var i = 1; i <= count; i++)
        BookChapter(url: '/c/$volume/$i', title: '$volume之$i'),
    ],
  ];

  Future<void> pumpDrawer(
    WidgetTester tester, {
    int current = 1502,
    ValueNotifier<int>? following,
    List<BookChapter>? list,
    bool still = false,
  }) {
    final shown = list ?? chapters;
    return tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: child!,
        ),
        home: Scaffold(
          body: ReaderChaptersDrawer(
            chapters: shown,
            currentChapter: following ?? ValueNotifier(current),
            titleFor: (index) => shown[index].title,
            onChapterTap: (_) {},
          ),
        ),
      ),
    );
  }

  Future<ScrollPosition> open(
    WidgetTester tester, {
    int current = 1502,
    ValueNotifier<int>? following,
    List<BookChapter>? list,
    bool still = false,
  }) async {
    await pumpDrawer(
      tester,
      current: current,
      following: following,
      list: list,
      still: still,
    );
    await tester.pumpAndSettle();
    return tester
        .state<ScrollableState>(
          find
              .ancestor(
                of: find.byType(GroupedRow).first,
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
  }

  double top(WidgetTester tester, String title) =>
      tester.getTopLeft(find.text(title)).dy;

  int rowsBuilt() => find.byType(GroupedRow).evaluate().length;

  testWidgets('展開一千五百章的卷：標題不動、下一卷往下讓，只建畫面附近的列', (tester) async {
    final position = await open(tester);
    expect(find.text('1之1'), findsNothing);
    final title = top(tester, '第1卷');
    final next = top(tester, '第2卷');
    await tester.tap(find.text('第1卷'));
    await tester.pump();
    expect(top(tester, '第2卷'), next);
    var last = next;
    var most = 0;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(top(tester, '第1卷'), title);
      if (find.text('第2卷').evaluate().isNotEmpty) {
        expect(top(tester, '第2卷'), greaterThanOrEqualTo(last));
        last = top(tester, '第2卷');
      }
      if (rowsBuilt() > most) most = rowsBuilt();
    }
    await tester.pumpAndSettle();
    // 600 高的畫面約放 10 列；動畫中露出高度還是零的列也只到一個畫面。
    expect(most, lessThan(30));
    expect(top(tester, '1之1'), title + _extent);
    expect(
      position.maxScrollExtent + position.viewportDimension,
      moreOrLessEquals((chapters.length) * _extent, epsilon: 1),
    );
    // 照列高換算的位置就是那一章。
    position.jumpTo(1400 * _extent);
    await tester.pumpAndSettle();
    expect(
      top(tester, '1之1400'),
      moreOrLessEquals(title + 0, epsilon: _extent),
    );
  });

  testWidgets('收起再展開到一半又收起，最後每列的位置和直接收起一樣', (tester) async {
    final position = await open(tester);
    await tester.tap(find.text('第2卷'));
    await tester.pumpAndSettle();
    final wide = position.maxScrollExtent;
    expect(find.text('2之1'), findsNothing);
    final third = top(tester, '第3卷');
    expect(third, top(tester, '第2卷') + _extent);
    expect(top(tester, '3之3'), third + 3 * _extent);

    await tester.tap(find.text('第2卷'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.text('第2卷'));
    await tester.pumpAndSettle();
    expect(top(tester, '第3卷'), moreOrLessEquals(third));
    expect(top(tester, '3之3'), moreOrLessEquals(third + 3 * _extent));
    expect(position.maxScrollExtent, moreOrLessEquals(wide));
  });

  testWidgets('還在收起就往下捲、就搜尋、就換目錄，都直接到位不出錯', (tester) async {
    final position = await open(tester);
    await tester.tap(find.text('第2卷'));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.drag(find.text('第2卷'), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(position.pixels, position.maxScrollExtent);
    expect(find.text('3之10'), findsOneWidget);

    position.jumpTo(position.maxScrollExtent - 3 * _extent);
    await tester.pump();
    await tester.tap(find.text('第3卷'));
    await tester.pump(const Duration(milliseconds: 40));
    // 換上一份多了一章的目錄：收起的照舊，還在動的直接到位。
    await open(
      tester,
      list: [
        ...chapters,
        BookChapter(url: '/c/3/11', title: '3之11'),
      ],
    );
    expect(find.text('3之1'), findsNothing);
    await tester.tap(find.text('第3卷'));
    await tester.pumpAndSettle();
    expect(find.text('3之11', skipOffstage: false), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('閱讀頁重建時，目錄停在原處', () {
    final short = [
      BookChapter(url: '/v/1', title: '第1卷', isVolume: true),
      for (var i = 1; i <= 8; i++) BookChapter(url: '/c/1/$i', title: '1之$i'),
      ...chapters.skip(_perVolume + 1),
    ];
    final longer = [...short, BookChapter(url: '/c/3/11', title: '3之11')];

    for (final (what, next) in [('同一份目錄', short), ('多了一章', longer)]) {
      testWidgets('展開過的短卷在上面，換上$what', (tester) async {
        final position = await open(tester, current: 20, list: short);
        position.jumpTo(0);
        await tester.pumpAndSettle();
        await tester.tap(find.text('第1卷'));
        await tester.pumpAndSettle();
        expect(find.text('1之1'), findsOneWidget);
        position.jumpTo(50 * _extent);
        await tester.pumpAndSettle();
        final reading = top(tester, '2之45');

        await open(tester, current: 20, list: List.unmodifiable(next));

        expect(position.pixels, 50 * _extent);
        expect(top(tester, '2之45'), reading);
      });
    }

    testWidgets('正在展開的卷照樣播完', (tester) async {
      final position = await open(tester, current: 20, list: short);
      position.jumpTo(0);
      await tester.pumpAndSettle();
      final closed = top(tester, '第2卷');
      await tester.tap(find.text('第1卷'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final moving = top(tester, '第2卷');
      expect(moving, inExclusiveRange(closed, closed + 8 * _extent));

      await pumpDrawer(tester, current: 20, list: List.unmodifiable(short));

      expect(top(tester, '第2卷'), moving);
      await tester.pumpAndSettle();
      expect(top(tester, '第2卷'), closed + 8 * _extent);
    });
  });

  testWidgets('長卷還在展開時換到卷內遠處的章，捲到新的目前章節', (tester) async {
    final current = ValueNotifier(1502);
    addTearDown(current.dispose);
    await open(tester, following: current);
    await tester.tap(find.text('第1卷'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    current.value = 1400;
    await tester.pumpAndSettle();
    expect(find.text('1之1400').hitTestable(), findsOneWidget);
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    expect(rowsBuilt(), lessThan(30));
  });

  testWidgets('系統關閉動畫時直接到位', (tester) async {
    await open(tester, still: true);
    final title = top(tester, '第1卷');
    await tester.tap(find.text('第1卷'));
    await tester.pump();
    expect(top(tester, '1之1'), title + _extent);
    expect(find.text('第2卷'), findsNothing);
    await tester.tap(find.text('第1卷'));
    await tester.pump();
    expect(top(tester, '第2卷'), title + _extent);
  });

  testWidgets('分卷列整列按得到，讀屏說得出展開了沒', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester);
    final row = tester.getRect(find.byType(TocVolumeRow).first);
    expect(row.height, greaterThanOrEqualTo(44));
    expect(
      tester.getSemantics(find.text('第1卷')),
      isSemantics(isExpanded: false, hasTapAction: true),
    );
    await tester.tapAt(row.topLeft + const Offset(20, 1));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('第1卷')),
      isSemantics(isExpanded: true, hasTapAction: true),
    );
    semantics.dispose();
  });
}
