// 書籍詳情目錄的分卷展開與收起：上千章的卷也只建畫面附近的列，卡片下緣跟著
// 走，定位目前章節與捲動位置照舊。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/toc_volume_row.dart';

import '../../support/book_detail_fakes.dart';
import '../../support/source_daos.dart';

class _BookDao extends Fake implements BookDao {
  _BookDao(this.stored);

  final Book stored;

  @override
  Future<Book?> getByUrl(String url) async => stored;

  @override
  Future<void> upsert(Book book) async {}

  @override
  Future<bool> saveCover(Book book, {required BookRevision revision}) async =>
      true;

  @override
  Future<void> saveStoredCover(Book book) async {}
}

class _ChapterDao extends Fake implements ChapterDao {
  _ChapterDao(this._chapters);

  final List<BookChapter> _chapters;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async =>
      List<BookChapter>.of(_chapters);
}

void main() {
  const bookUrl = 'https://s.example/book/1';

  /// 每卷 [counts] 章，讀到最後一卷的第 [current] 章。
  Future<ScrollPosition> open(
    WidgetTester tester,
    List<int> counts, {
    bool still = false,
    double height = 2340,
    int current = 1,
  }) async {
    tester.view.physicalSize = Size(1080, height);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final chapters = <BookChapter>[];
    void add(String title, {bool volume = false}) => chapters.add(
      BookChapter(
        url: '$bookUrl/${chapters.length}',
        title: title,
        bookUrl: bookUrl,
        index: chapters.length,
        isVolume: volume,
      ),
    );
    for (final (v, count) in counts.indexed) {
      add('第${v + 1}卷', volume: true);
      for (var i = 1; i <= count; i++) {
        add('${v + 1}之$i');
      }
    }
    replaceSingleton<BookDao>(
      _BookDao(
        Book(
          bookUrl: bookUrl,
          origin: 'https://s.example',
          originName: '測試書源',
          name: '夜讀測試書',
          author: '某作者',
          chapterIndex: chapters.length - counts.last + current - 1,
          durChapterTime: 1,
          totalChapterNum: chapters.length,
        )..isInBookshelf = true,
      ),
    );
    replaceSingleton<ChapterDao>(_ChapterDao(chapters));
    replaceSingleton<BookSourceDao>(SingleSourceDao(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: still),
          child: child!,
        ),
        home: BookDetailPage(
          book: Book(
            bookUrl: bookUrl,
            origin: 'https://s.example',
            name: '夜讀測試書',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
  }

  double top(WidgetTester tester, String title) =>
      tester.getTopLeft(find.text(title)).dy;

  testWidgets('第一次收短卷就逐步讓位，已收進去的章節點不到', (tester) async {
    await open(tester, [2, 3], height: 3000);
    final label = find.text('第2卷');
    double distance() => top(tester, '2之3') - top(tester, '第2卷');
    final full = distance();
    final other = tester.widget<TocVolumeRow>(find.byType(TocVolumeRow).first);
    await tester.tap(label);
    await tester.pump();
    expect(distance(), full);
    expect(find.text('2之2').hitTestable(), findsOneWidget);
    final first = tester.widget<BookTocChapterRow>(
      find.byType(BookTocChapterRow).first,
    );
    var last = full;
    for (var i = 1; i <= 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      expect(distance(), lessThan(last));
      last = distance();
      expect(find.text('2之2').hitTestable(), findsNothing);
      expect(
        find.text('2之1').hitTestable(),
        i == 1 ? findsOneWidget : findsNothing,
      );
      expect(tester.widget(find.byType(BookTocChapterRow).first), same(first));
      expect(tester.widget(find.byType(TocVolumeRow).first), same(other));
    }
    await tester.pumpAndSettle();
    expect(find.text('2之1'), findsNothing);
  });

  testWidgets('短卷連點，卷名立即報出新狀態，章節從目前的位置折返', (tester) async {
    final semantics = tester.ensureSemantics();
    await open(tester, [2, 3], height: 3000);
    final label = find.text('第2卷');
    final full = top(tester, '2之3');
    for (final expanded in [false, true]) {
      final before = top(tester, '2之3');
      await tester.tap(label);
      await tester.pump();
      expect(
        tester.getSemantics(label),
        isSemantics(isExpanded: expanded, hasTapAction: true),
      );
      expect(top(tester, '2之3'), moreOrLessEquals(before));
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        top(tester, '2之3'),
        expanded ? greaterThan(before) : lessThan(before),
      );
    }
    await tester.pumpAndSettle();
    expect(top(tester, '2之3'), full);
    expect(find.text('2之2').hitTestable(), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('收卷途中定位目前章，箭頭與章節一起復原，再收從全高開始', (tester) async {
    await open(tester, [2, 3], height: 3000);
    final label = find.text('第2卷');
    final arrow = find.descendant(
      of: find.byType(TocVolumeRow).last,
      matching: find.byType(RotationTransition),
    );
    double turn() => tester.widget<RotationTransition>(arrow).turns.value;
    final up = turn();
    final full = top(tester, '2之3');
    await tester.tap(label);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tap(find.byTooltip('定位目前閱讀章節'));
    await tester.pump();
    final restored = turn();
    final hits = find.text('2之2').hitTestable().evaluate().length;
    await tester.tap(label);
    await tester.pump();
    final start = top(tester, '2之3');
    await tester.pumpAndSettle();
    expect(restored, up);
    expect(hits, 1);
    expect(start, full);
    expect(find.text('2之1'), findsNothing);
  });

  for (final started in [false, true]) {
    testWidgets('定位畫面外的章節，捲動${started ? '開始後' : '開始前'}收起長卷就停止定位', (
      tester,
    ) async {
      final position = await open(tester, [2, 3000], height: 3000, current: 16);
      expect(find.text('2之16', skipOffstage: false), findsNothing);
      await tester.tap(find.byTooltip('定位目前閱讀章節'));
      if (started) await tester.pump();
      await tester.tap(find.text('第2卷'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      expect(find.text('目前這一章不在目錄裡'), findsNothing);
      await tester.pumpAndSettle();
      expect(position.pixels, 0);
      expect(find.text('2之1'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('展開或收完一卷時，底下沒變的章節整列搬過去，不重建', (tester) async {
    await open(tester, [2, 20, 3], height: 3000, current: 2);
    final rebuilt = <String>[];
    var built = <Element>{};
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    Future<void> toggle(String title) async {
      rebuilt.clear();
      built = tester.allElements.toSet();
      debugOnRebuildDirtyWidget = (element, _) {
        final widget = element.widget;
        if (!built.add(element) && widget is BookTocChapterRow) {
          rebuilt.add(widget.title);
        }
      };
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      debugOnRebuildDirtyWidget = null;
    }

    final below = tester.element(find.text('3之2'));
    await toggle('第1卷');
    expect(find.text('1之2'), findsOneWidget);
    expect(rebuilt, isEmpty);
    await toggle('第1卷');
    expect(find.text('1之2'), findsNothing);
    expect(rebuilt.where((title) => title.startsWith('3')), isEmpty);
    expect(tester.element(find.text('3之2')), same(below));
    // 搬過位置之後照樣點得到自己、反應自己的變化。
    await toggle('第3卷');
    expect(find.text('3之2'), findsNothing);
    await toggle('第3卷');
    expect(find.text('3之2').hitTestable(), findsOneWidget);
  });

  testWidgets('展開一千五百章的卷：標題不動、下一卷往下讓，只建畫面附近的列', (tester) async {
    await open(tester, [1500, 1500, 3]);
    final title = top(tester, '第1卷');
    final next = top(tester, '第2卷');
    final row = next - title;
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
      final built = find.byType(BookTocChapterRow).evaluate().length;
      if (built > most) most = built;
    }
    expect(most, lessThan(45));
    await tester.pumpAndSettle();
    expect(top(tester, '1之2') - top(tester, '1之1'), row);
    expect(find.text('第2卷'), findsNothing);
  });

  testWidgets('收起後下面的卷補上來；定位目前章節把它的卷展開並捲到', (tester) async {
    final position = await open(tester, [1500, 1500, 30]);
    final title = top(tester, '第3卷');
    await tester.tap(find.text('第3卷'));
    await tester.pumpAndSettle();
    expect(find.text('3之1'), findsNothing);
    final end = position.maxScrollExtent;
    await tester.tap(find.text('第2卷'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第2卷'));
    await tester.pumpAndSettle();
    expect(top(tester, '第3卷'), title);
    expect(position.maxScrollExtent, moreOrLessEquals(end, epsilon: 1));

    // 還在展開就按定位：直接到位、捲到目前這章。
    await tester.tap(find.text('第2卷'));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(find.byTooltip('定位目前閱讀章節'));
    await tester.pumpAndSettle();
    expect(find.text('3之1').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('卡片最底下的卷收起再展開，標題與最後一章都在原處', (tester) async {
    // 整張卡片都在畫面裡。
    await open(tester, [2, 5], height: 4800);
    final last = top(tester, '2之5');
    final closed = tester.getRect(find.byType(TocVolumeRow).last);
    await tester.tap(find.text('第2卷'));
    await tester.pumpAndSettle();
    expect(find.text('2之5'), findsNothing);
    await tester.tap(find.text('第2卷'));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(TocVolumeRow).last), closed);
    expect(top(tester, '2之5'), last);
  });

  testWidgets('系統關閉動畫時直接到位', (tester) async {
    await open(tester, [40, 3], still: true);
    await tester.tap(find.text('第2卷'));
    await tester.pump();
    expect(find.text('2之1'), findsNothing);
    await tester.tap(find.text('第2卷'));
    await tester.pump();
    expect(find.text('2之1').hitTestable(), findsOneWidget);
    await tester.tap(find.text('第1卷'));
    await tester.pump();
    expect(find.text('第2卷'), findsNothing);
    expect(find.text('1之1').hitTestable(), findsOneWidget);
    await tester.tap(find.text('第1卷'));
    await tester.pump();
    expect(find.text('1之1'), findsNothing);
    expect(find.text('第2卷').hitTestable(), findsOneWidget);
  });
}
