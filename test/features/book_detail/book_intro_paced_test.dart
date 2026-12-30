import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_skeleton.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_intro.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

/// 書籍詳情的簡介一段一段排，長簡介的骨架分幾幀補完：第一次打開詳情的第一幀
/// 不必排完整篇，排出來的樣子和讀屏唸的和整篇當一段字時一樣。
void main() {
  final lines = [
    for (var i = 0; i < 12; i++) '第$i段：${'雨是從傍晚開始下的，他撐著傘慢慢走。' * (1 + i % 4)}',
  ];
  Book book(List<String> intro) => Book(
    bookUrl: 'https://example.com/1',
    origin: 'https://example.com',
    originName: '範例書源',
    name: '書名',
    author: '作者',
    intro: intro.join('\n'),
    totalChapterNum: 80,
  );

  Widget app(
    Widget home, {
    Key? key,
    bool still = false,
    bool accessible = false,
  }) => MaterialApp(
    key: key,
    theme: buildAppTheme(AppStyle.paper, Brightness.light),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: still, accessibleNavigation: accessible),
      child: child!,
    ),
    home: home,
  );

  testWidgets('分段排的簡介和整篇當一段字一樣高，讀屏一次唸完', (tester) async {
    final semantics = tester.ensureSemantics();
    final whole = GlobalKey();
    await tester.pumpWidget(
      app(
        SingleChildScrollView(
          child: Column(
            children: [
              BookInfoIntro(book: book(lines)),
              GroupedSection(
                children: [
                  GroupedContent(
                    child: Text(
                      lines.join('\n'),
                      key: whole,
                      style: AppTextStyles.bodyBase.copyWith(height: 1.6),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    final parts = find.descendant(
      of: find.byType(BookInfoIntro),
      matching: find.byType(RichText),
    );
    expect(parts, findsNWidgets(12));
    final box = whole.currentContext!.size!;
    expect(
      tester.getRect(parts.last).bottom - tester.getRect(parts.first).top,
      closeTo(box.height, 0.01),
    );
    expect(tester.getSize(parts.first).width, closeTo(box.width, 0.01));
    expect(
      tester.getSemantics(parts.first).getSemanticsData().label,
      lines.join('\n'),
    );
    semantics.dispose();
  });

  /// 推進一頁骨架，回傳每一幀簡介排好的行數與目錄標題列在不在。
  Future<List<(int, bool)>> push(
    WidgetTester tester,
    Book book, {
    bool still = false,
    bool accessible = false,
  }) async {
    await tester.pumpWidget(
      app(
        key: UniqueKey(),
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Material(
                  child: SingleChildScrollView(
                    child: Skeleton(child: BookDetailSkeleton(book: book)),
                  ),
                ),
              ),
            ),
            child: const Text('打開'),
          ),
        ),
        still: still,
        accessible: accessible,
      ),
    );
    await tester.tap(find.text('打開'));
    final frames = <(int, bool)>[];
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final shapes = tester
          .widgetList<SkeletonShapes>(
            find.byType(SkeletonShapes, skipOffstage: false),
          )
          .toList();
      // 第一幀只建頁面的骨幹，資訊分組與簡介從第二幀起。
      if (shapes.isEmpty) {
        frames.add((0, false));
        continue;
      }
      // 資訊分組；接著是簡介（第一個形狀是卡片的底），最後是目錄標題列的三顆
      // 圓鈕。
      final intro = i == 0 ? 0 : 1;
      final buttons = shapes.length - intro - 1;
      expect(buttons, anyOf(0, 3));
      frames.add((shapes[intro].shapes(Size.zero).length - 1, buttons == 3));
    }
    return frames;
  }

  testWidgets('長簡介的骨架第一幀先不排，之後一幀排幾段，幾幀內補完', (tester) async {
    final whole = await push(tester, book(lines), still: true);
    expect(whole.toSet(), hasLength(1), reason: '關閉動畫時一次排完');
    final total = whole.first.$1;
    expect(whole.first.$2, isTrue);

    final paced = await push(tester, book(lines));
    expect(paced.first.$1, 0);
    expect(paced[1].$1, inExclusiveRange(0, total ~/ 2));
    expect(paced[1].$2, isFalse, reason: '目錄標題列跟著整篇的高度');
    for (var i = 1; i < paced.length; i++) {
      expect(paced[i].$1 - paced[i - 1].$1, inInclusiveRange(0, total ~/ 2));
    }
    expect(paced[6], whole.first);

    // Android 上任何無障礙服務讀過一次畫面，accessibleNavigation 就一直是真。
    final accessible = await push(tester, book(lines), accessible: true);
    expect(accessible, paced, reason: '開著無障礙服務時一樣分幾幀');
  });

  testWidgets('短簡介第二幀（還沒露出來）就排完', (tester) async {
    final short = await push(tester, book(['短短一段簡介。']));
    expect(short.first, (0, false));
    expect(short.skip(1).toSet(), {(1, true)});
  });
}
