import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';

void main() {
  testWidgets('右上的總數不會只露一部分數字：放不下整串就不顯示，讀屏照樣念完整', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(412, 915);
    addTearDown(tester.view.reset);

    /// 開一次目錄，回傳總數有沒有顯示。
    Future<bool> shows(int total, double scale) async {
      final chapters = [
        for (var i = 1; i <= total; i++)
          BookChapter(url: '/c/$i', title: '第$i章'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.centerLeft,
              child: ReaderChaptersDrawer(
                key: UniqueKey(),
                chapters: chapters,
                currentChapter: ValueNotifier(0),
                titleFor: (index) => chapters[index].title,
                onChapterTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final count = find.text('共 $total 章');
      final reason = '$total 章，字級 $scale';
      expect(
        find.bySemanticsLabel('共 $total 章'),
        findsOneWidget,
        reason: reason,
      );
      final opacity = tester
          .widget<Opacity>(
            find.ancestor(of: count, matching: find.byType(Opacity)).first,
          )
          .opacity;
      if (opacity == 0) return false;
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: count, matching: find.byType(RichText)),
      );
      expect(
        text.size.width,
        greaterThanOrEqualTo(text.getMaxIntrinsicWidth(double.infinity)),
        reason: reason,
      );
      return true;
    }

    expect(await shows(9, 1), isTrue);
    for (final total in [9, 120, 1280]) {
      for (final scale in [1.0, 1.15, 1.3, 1.5, 1.8]) {
        await shows(total, scale);
      }
      expect(await shows(total, 2), isFalse, reason: '$total 章');
    }
    semantics.dispose();
  });
}
