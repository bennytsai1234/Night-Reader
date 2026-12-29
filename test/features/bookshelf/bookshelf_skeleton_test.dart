import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/provider/bookshelf_provider_base.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_skeleton.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

import '../../support/layout_position.dart';
import '../../support/skeleton_match.dart';

void main() {
  Future<void> pump(
    WidgetTester tester, {
    required bool grid,
    // 預設是書多到超出畫面的書架。
    int? bookCount = 500,
    List<ShelfSkeletonTitle> titles = const [],
    EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 16),
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Skeleton(
            child: BookshelfSkeleton(
              grid: grid,
              bookCount: bookCount,
              titles: titles,
              padding: padding,
            ),
          ),
        ),
      ),
    );
  }

  final gridCovers = find.byWidgetPredicate(
    (widget) =>
        widget is AspectRatio &&
        widget.aspectRatio == BookshelfGridTile.coverAspectRatio,
  );

  testWidgets('without a record of the shelf the skeleton draws no books', (
    tester,
  ) async {
    for (final grid in [true, false]) {
      await pump(tester, grid: grid, bookCount: null);
      expect(find.byType(SkeletonBox), findsNothing);
      expect(find.byType(SkeletonText), findsNothing);
    }
  });

  testWidgets('grid skeleton fills the screen with cover-shaped boxes', (
    tester,
  ) async {
    await pump(tester, grid: true);
    // 360 寬的三欄網格，一個畫面至少三列。
    expect(gridCovers.evaluate().length, greaterThanOrEqualTo(9));
    expect(gridCovers.evaluate().length % 3, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('list skeleton draws list-card sized covers', (tester) async {
    await pump(tester, grid: false);
    final covers = tester
        .widgetList<SkeletonBox>(find.byType(SkeletonBox))
        .where(
          (box) =>
              box.width == BookshelfListCard.coverWidth &&
              box.height == BookshelfListCard.coverHeight,
        );
    expect(covers.length, greaterThanOrEqualTo(6));
    expect(tester.takeException(), isNull);
  });

  // 書架的書排到浮動分頁列底下（底部內距讓的是最後一本捲得上來的位置），
  // 透過玻璃看得到，骨架也要畫到畫面底。
  for (final grid in [true, false]) {
    testWidgets('${grid ? 'grid' : 'list'} skeleton reaches the screen bottom '
        'under the tab bar', (tester) async {
      await pump(
        tester,
        grid: grid,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 200),
      );
      final screen = tester.getSize(find.byType(BookshelfSkeleton));
      // 每一列封面的頂端：再多一列就會落在畫面外，才算鋪到畫面底。
      final covers = grid
          ? gridCovers
          : find.byWidgetPredicate(
              (widget) =>
                  widget is SkeletonBox &&
                  widget.width == BookshelfListCard.coverWidth,
            );
      final tops = {
        for (final cover in covers.evaluate())
          (cover.renderObject! as RenderBox).localToGlobal(Offset.zero).dy,
      }.toList()..sort();
      final step = tops[1] - tops[0];
      expect(tops.last + step, greaterThanOrEqualTo(screen.height));
    });
  }

  testWidgets('skeleton draws as many books as the shelf had last time', (
    tester,
  ) async {
    Iterable<Widget> covers() => tester.widgetList(gridCovers);
    await pump(tester, grid: true, bookCount: 4);
    expect(covers().length, 4);
    await pump(tester, grid: false, bookCount: 2);
    expect(
      tester
          .widgetList<SkeletonBox>(find.byType(SkeletonBox))
          .where((box) => box.width == BookshelfListCard.coverWidth)
          .length,
      2,
    );
    // 書多到超出畫面時只畫一個畫面的量。
    await pump(tester, grid: true, bookCount: 500);
    expect(covers().length, lessThan(30));
  });

  // 骨架淡成書時版面不能跳：第四本書（網格第二列、列表第四張，看得出
  // 前面累積的偏差）的進度線要落在骨架的進度線上；系統字級放大、書沒有
  // 作者時也一樣。
  for (final grid in [true, false]) {
    for (final scale in [1.0, 2.0]) {
      for (final author in ['作者', '']) {
        for (final remembered in [false, true]) {
          testWidgets(
            '${grid ? 'grid' : 'list'} skeleton progress line sits where the '
            'real one does (text x$scale, author "$author"'
            '${remembered ? ', titles remembered' : ''})',
            (tester) async {
              tester.platformDispatcher.textScaleFactorTestValue = scale;
              addTearDown(
                tester.platformDispatcher.clearTextScaleFactorTestValue,
              );
              await pump(
                tester,
                grid: grid,
                titles: [
                  if (remembered)
                    for (var i = 0; i < 6; i++) (name: '書$i', author: author),
                ],
              );
              final skeletonLine = tester.getRect(
                find
                    .byWidgetPredicate(
                      (widget) =>
                          widget is SkeletonBox &&
                          widget.height == BookshelfProgressLine.height,
                    )
                    .at(3),
              );

              await pumpReal(tester, grid: grid, author: author);
              final realLine = tester.getRect(
                find.byType(BookshelfProgressLine).at(3),
              );

              // 文字行高取整會差零點幾像素，看不出來。
              expect(skeletonLine.left, realLine.left);
              expect(skeletonLine.width, realLine.width);
              expect(skeletonLine.top, closeTo(realLine.top, 1));
            },
          );
        }
      }
    }
  }

  // 進度線緊貼自己的封面下緣，書名在它下面：離自己的封面一定比離下一排的
  // 封面近，書名再長、字再大都一樣，不會看成下一排的。
  for (final scale in [1.0, 2.0]) {
    testWidgets('grid progress line belongs to the cover above it '
        '(text x$scale)', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await pumpReal(
        tester,
        grid: true,
        names: ['短', '一本書名很長很長的小說很長很長的小說', '丙', '丁', '戊', '己'],
      );
      final cards = find.byType(BookshelfGridTile);
      Rect cover(int i) => tester.getRect(
        find.descendant(of: cards.at(i), matching: find.byType(AspectRatio)),
      );
      Rect line(int i) => tester.getRect(
        find.descendant(
          of: cards.at(i),
          matching: find.byType(BookshelfProgressLine),
        ),
      );
      final title = tester.getRect(find.textContaining('一本書名很長'));
      for (var i = 0; i < 3; i++) {
        expect(line(i).top - cover(i).bottom, closeTo(6, 0.01));
        expect(line(i).left, cover(i).left);
        expect(line(i).right, cover(i).right);
      }
      expect(title.top, greaterThan(line(1).bottom));
      expect(
        cover(4).top - title.bottom,
        greaterThan(title.top - cover(1).bottom),
      );
      expect(tester.takeException(), isNull);
    });
  }

  // 骨架照上次記下的書名畫：每一條長條就是那本書名露出的一行，寬度與位置
  // 都和真的文字相同，換場時長條剛好換成字；放不下時最後一行收在「…」，
  // 長條畫到「…」。
  const names = [
    '短',
    '中等長度書名',
    '一本書名很長很長的小說',
    '都市：我成了富二代反派（快穿之後漫長的好幾十年歲月）',
    '雨夜',
    // 網格兩行、列表一行都放不下，收在「…」。
    '都市：我成了富二代反派（快穿之後漫長的好幾十年歲月，還有更長更長更長更長的後記與番外篇，以及作者在連載期間寫給讀者的每一封長信）',
  ];
  for (final grid in [true, false]) {
    testWidgets('${grid ? 'grid' : 'list'} title bars match the real title '
        'lines', (tester) async {
      await pump(
        tester,
        grid: grid,
        bookCount: names.length,
        titles: [for (final name in names) (name: name, author: '某作者')],
      );
      List<Rect> bars() => [
        for (final element
            in find
                .byWidgetPredicate(
                  (widget) =>
                      // 文字條和字一樣高；封面方塊高得多。
                      widget is SkeletonBox &&
                      widget.height != null &&
                      widget.height! < 30 &&
                      widget.height != BookshelfProgressLine.height,
                )
                .evaluate())
          tester.getRect(find.byWidget(element.widget)),
      ];
      final skeleton = bars();

      await pumpReal(tester, grid: grid, author: '某作者', names: names);
      final expected = grid
          ? [for (final name in names) ...textLines(tester, name)]
          : _perCard(tester, names);
      expect(skeleton.length, expected.length);
      for (var i = 0; i < expected.length; i++) {
        expect(skeleton[i].left, closeTo(expected[i].left, 0.5), reason: '$i');
        expect(
          skeleton[i].width,
          closeTo(expected[i].width, 0.5),
          reason: '$i',
        );
        expect(
          skeleton[i].center.dy,
          closeTo(expected[i].center.dy, 1),
          reason: '$i',
        );
      }
    });
  }

  for (final grid in [true, false]) {
    testWidgets('${grid ? 'grid' : 'list'} line breaks in a title show as '
        'spaces', (tester) async {
      await pumpReal(
        tester,
        grid: grid,
        names: ['上集」\n下集', for (var i = 1; i < 6; i++) '書$i'],
      );
      expect(find.text('上集」 下集'), findsOneWidget);
    });
  }

  for (final grid in [true, false]) {
    testWidgets('${grid ? 'grid' : 'list'} long titles end with an ellipsis '
        'and do not drag', (tester) async {
      final long = names.last;
      await pumpReal(tester, grid: grid, author: '某作者', names: names);
      final title = find.byWidgetPredicate(
        (widget) =>
            widget is RichText &&
            widget.text.toPlainText() == long &&
            widget.overflow == TextOverflow.ellipsis,
      );
      expect(title, findsOneWidget);
      expect(
        find.ancestor(of: title, matching: find.byType(DragOverflowText)),
        findsNothing,
      );
      expect(
        (tester.renderObject(title) as RenderParagraph).didExceedMaxLines,
        isTrue,
      );
    });
  }
}

/// 列表每張卡的書名一行、作者一行，依卡片順序；作者是同一個字串，每張卡
/// 各取自己那一個。
List<Rect> _perCard(WidgetTester tester, List<String> names) {
  final authors = find.text('某作者');
  return [
    for (var i = 0; i < names.length; i++) ...[
      ...textLines(tester, names[i]),
      tester.getRect(authors.at(i)),
    ],
  ];
}

/// [text] 在畫面上每一行的範圍（同一行的字框併成一個，含刪節的「…」）。
List<Rect> textLines(WidgetTester tester, String text) {
  final rects = <Rect>[];
  for (final element in find.byWidgetPredicate((widget) {
    if (widget is! RichText) return false;
    final shown = widget.text.toPlainText();
    return shown.isNotEmpty &&
        (shown == text || text.startsWith(shown) || text.endsWith(shown));
  }).evaluate()) {
    final paragraph = element.renderObject! as RenderParagraph;
    final shown = paragraph.text.toPlainText();
    final origin = MatrixUtils.transformPoint(
      layoutTransformTo(paragraph),
      Offset.zero,
    );
    final lines = <double, Rect>{};
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: shown.length),
    )) {
      final rect = box.toRect().shift(origin);
      final line = lines[rect.top];
      lines[rect.top] = line == null ? rect : line.expandToInclude(rect);
    }
    for (final line
        in (lines.values.toList()..sort((a, b) => a.top.compareTo(b.top)))) {
      rects.add(horizontallyClippedPaintRect(paragraph, line));
    }
  }
  return rects..sort((a, b) => a.top.compareTo(b.top));
}

/// 與書架頁同樣排法的真書卡（左右內距與 [pump] 的骨架相同）。
Future<void> pumpReal(
  WidgetTester tester, {
  required bool grid,
  String author = '作者',
  List<String>? names,
}) async {
  const padding = EdgeInsets.symmetric(horizontal: 16);
  final books = [
    for (var i = 0; i < 6; i++)
      Book(
        bookUrl: 'u$i',
        origin: 'o',
        name: names?[i] ?? '書$i',
        author: author,
      ),
  ];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: Scaffold(
        body: grid
            ? LayoutBuilder(
                builder: (context, constraints) {
                  final cellWidth =
                      (constraints.maxWidth - 32 - AppSpacing.lg * 2) / 3;
                  return GridView.builder(
                    padding: padding,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisExtent: BookshelfGridTile.heightFor(
                        cellWidth,
                        MediaQuery.textScalerOf(context),
                      ),
                      crossAxisSpacing: AppSpacing.lg,
                      mainAxisSpacing: BookshelfGridTile.rowGap,
                    ),
                    itemCount: books.length,
                    itemBuilder: (_, i) => BookshelfGridTile(book: books[i]),
                  );
                },
              )
            : ListView(
                padding: padding,
                children: [
                  for (final book in books)
                    Padding(
                      padding: const EdgeInsets.only(
                        bottom: BookshelfListCard.gap,
                      ),
                      child: BookshelfListCard(book: book),
                    ),
                ],
              ),
      ),
    ),
  );
}
