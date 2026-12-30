import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';

/// 系統字級放到最大時，目錄側面板的每一頁都不超出右緣：頁首的分段再收緊
/// 還放不下時整排一起縮，字看得完、右上的鈕按得到。
void main() {
  final segments = find.byWidgetPredicate((w) => w is GlassSegmented);

  /// 打開側面板；[marks] 是文字閱讀器（有書籤與標註），否則是漫畫。
  Future<void> open(
    WidgetTester tester, {
    required double width,
    required double scale,
    required bool marks,
  }) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = Size(width, 850);
    addTearDown(tester.view.reset);
    final chapters = [
      BookChapter(url: '/v/1', title: '第一卷 很長很長的卷名放不下一行', isVolume: true),
      BookChapter(url: '/c/1', title: '第一章 很長很長的章名放不下一行'),
      BookChapter(url: '/c/2', title: '第二章 很長很長的章名放不下一行', isVip: true),
      BookChapter(url: '/c/3', title: '第三章'),
    ];
    final bookmarks = ValueNotifier([
      Bookmark(
        id: 1,
        bookName: '雨城',
        chapterIndex: 1,
        chapterTitle: chapters[1].title,
        excerpt: '燈下的字句彷彿活了過來，一行一行往下走',
      ),
    ]);
    final highlights = ValueNotifier([
      Highlight(
        id: 2,
        bookName: '雨城',
        chapterIndex: 3,
        quote: '雨一直下到天亮，誰也沒有先開口說話',
        note: '這一句很長的筆記也要排得下',
      ),
    ]);
    addTearDown(bookmarks.dispose);
    addTearDown(highlights.dispose);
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
              currentChapter: ValueNotifier(1),
              titleFor: (index) => chapters[index].title,
              onChapterTap: (_) {},
              bookmarks: marks ? bookmarks : null,
              highlights: marks ? highlights : null,
              onExport: marks ? (_) {} : null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final width in const [320.0, 360.0, 393.0]) {
    for (final scale in const [1.0, 1.3, 2.0, 2.5, 3.0, 3.5]) {
      testWidgets('寬 $width、字級 $scale：每一頁都不超出右緣', (tester) async {
        for (final marks in [true, false]) {
          await open(tester, width: width, scale: scale, marks: marks);
          for (final (label, action) in [
            ('目錄', '搜尋目錄'),
            if (marks) ...[('書籤', '匯出'), ('標註', '匯出')],
          ]) {
            final reason = '${marks ? '文字' : '漫畫'} $label';
            await tester.tap(find.text(label));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: reason);
            final track = tester.getRect(segments);
            final button = tester.getRect(find.byTooltip(action));
            final panel = tester.getRect(find.byType(Drawer));
            expect(track.right, lessThanOrEqualTo(button.left), reason: reason);
            expect(button.right, lessThanOrEqualTo(panel.right));
          }
        }
      });
    }
  }
}
