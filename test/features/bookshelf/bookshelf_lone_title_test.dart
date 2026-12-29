import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_skeleton.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';

/// 列表書卡沒有作者時，書名自己置中在兩行字的位置，不留空行；進度線與卡高
/// 和其他書一樣，骨架也是。
void main() {
  Future<void> pump(WidgetTester tester, Widget child, double scale) =>
      tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: scale,
            maxScaleFactor: scale,
            child: child!,
          ),
          home: Scaffold(body: child),
        ),
      );

  for (final scale in [1.0, 2.0]) {
    testWidgets('字級 $scale：書名置中、進度線不動', (tester) async {
      BookshelfListCard card(String url, String name, String author) =>
          BookshelfListCard(
            key: ValueKey(url),
            book: Book(bookUrl: url, name: name, author: author),
          );
      await pump(
        tester,
        ListView(children: [card('a', '有作者', '作者名'), card('b', '沒作者', '')]),
        scale,
      );
      Rect inCard(String url, Finder finder) {
        final origin = tester.getTopLeft(find.byKey(ValueKey(url)));
        return tester
            .getRect(
              find.descendant(of: find.byKey(ValueKey(url)), matching: finder),
            )
            .shift(-origin);
      }

      final both = inCard(
        'a',
        find.text('有作者'),
      ).expandToInclude(inCard('a', find.text('作者名')));
      final lone = inCard('b', find.text('沒作者'));
      expect(lone.center.dy, moreOrLessEquals(both.center.dy, epsilon: 0.01));
      final line = find.byType(BookshelfProgressLine);
      expect(inCard('b', line).top, inCard('a', line).top);
      expect(
        tester.getSize(find.byKey(const ValueKey('b'))),
        tester.getSize(find.byKey(const ValueKey('a'))),
      );

      final titleTop = lone.top;
      await pump(
        tester,
        const Skeleton(
          child: BookshelfSkeleton(
            grid: false,
            bookCount: 1,
            titles: [(name: '沒作者', author: '')],
            padding: EdgeInsets.zero,
          ),
        ),
        scale,
      );
      expect(find.byType(SkeletonText), findsOneWidget);
      expect(
        tester.getRect(find.byType(SkeletonText)).center.dy,
        moreOrLessEquals(titleTop + lone.height / 2, epsilon: 0.5),
      );
    });
  }

  testWidgets('主字型沒有中文時，字放大後沒有作者的書卡照樣和其他書卡一樣高', (tester) async {
    // 手機上中文由後備字型畫，升降部和主字型不同，行高取整後會差 1。
    await tester.runAsync(() async {
      final file = File('assets/fonts/NightReaderPunct-Regular.ttf');
      final loader = FontLoader('主字型')
        ..addFont(
          file.readAsBytes().then((bytes) => ByteData.sublistView(bytes)),
        );
      await loader.load();
    });
    for (final scale in [1.3, 1.6, 2.0, 2.4]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: '主字型', extensions: _extensions),
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: scale,
            maxScaleFactor: scale,
            child: child!,
          ),
          home: Scaffold(
            body: ListView(
              children: [
                for (final author in ['作者名', ''])
                  BookshelfListCard(
                    key: ValueKey(author),
                    book: Book(bookUrl: author, name: '書名', author: author),
                  ),
              ],
            ),
          ),
        ),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey(''))),
        tester.getSize(find.byKey(const ValueKey('作者名'))),
        reason: '字級 $scale',
      );
    }
  });
}

final _extensions = buildAppTheme(
  AppStyle.paper,
  Brightness.light,
).extensions.values;
