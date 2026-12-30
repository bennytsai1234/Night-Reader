import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/explore/widgets/explore_book_item.dart';
import 'package:night_reader/features/explore/widgets/explore_skeletons.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

void main() {
  for (final scale in [1.0, 1.5]) {
    testWidgets('排隊時的空位對齊一行書名的列高，折兩行的不會比真實列高（系統字型 $scale 倍）', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.physicalSize = const Size(393, 852) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);

      SearchBook bookOf(String name) => SearchBook(
        bookUrl: 'https://book/$name',
        name: name,
        author: '長篇書的作者',
        latestChapterTitle: '第一百九十九章 最後的旅程',
        origin: 'https://source',
      );
      final books = [bookOf('短書名'), bookOf('很長很長很長很長很長很長很長很長很長很長的書名')];
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Scaffold(
            body: ListView(
              children: [
                for (final book in books)
                  ExploreBookItem(book: book, isInBookshelf: true),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      final rows = find.byType(ExploreBookItem);
      double placeholder(int i) =>
          exploreBookRowHeight(tester.element(rows.at(i)), books[i]);
      expect(tester.getSize(rows.first).height, closeTo(placeholder(0), 1));
      // 折兩行的書名換上真的列會高一點。換的時候書單還全透明，等每一列都
      // 換好才淡入，看得到的列不會往下推（explore_show_page_test 逐格核對）。
      expect(tester.getSize(rows.last).height, greaterThan(placeholder(1) + 5));
    });
  }
}
