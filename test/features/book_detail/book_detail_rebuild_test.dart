// 書籍詳情在資料更新時只重建畫面上真的跟著變的那一塊（ADR 0037）：從閱讀
// 器回來只有目前這章與底部膠囊會換，目錄搜尋只換目錄，頁首與簡介不動。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_skeleton.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_header.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_intro.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';

import '../../support/book_detail_fakes.dart';
import '../../support/source_daos.dart';

/// 詳情讀的書：可以換成閱讀器寫回來的那一份。
class _StoredBookDao extends Fake implements BookDao {
  _StoredBookDao(this.stored);

  Book stored;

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

/// 每次都回一份新的清單：資料庫重讀本來就會換 List 實例，內容一樣。
class _StoredChapterDao extends Fake implements ChapterDao {
  _StoredChapterDao(this._chapters, {this.fetched});

  final List<BookChapter> _chapters;

  /// 給了就是手機裡還沒有目錄：第一次讀是空的，第二次等它完成才有。
  final Completer<void>? fetched;
  bool _asked = false;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async {
    if (fetched case final fetched?) {
      if (!_asked) {
        _asked = true;
        return [];
      }
      await fetched.future;
    }
    return List<BookChapter>.of(_chapters);
  }
}

/// [page] 這一幀畫不畫得出來：在 offstage，或換頁動畫讓它全透明就不行。
bool _shown(WidgetTester tester, Finder page) =>
    !tester
        .widgetList<Offstage>(
          find.ancestor(
            of: page,
            matching: find.byType(Offstage, skipOffstage: false),
          ),
        )
        .any((box) => box.offstage) &&
    !tester
        .widgetList<Opacity>(
          find.ancestor(
            of: page,
            matching: find.bySubtype<Opacity>(skipOffstage: false),
          ),
        )
        .any((box) => box.opacity == 0);

void main() {
  const bookUrl = 'https://s.example/book/1';
  const chapterCount = 40;

  late _StoredBookDao bookDao;
  late _StoredChapterDao chapterDao;

  Book bookWith({bool inShelf = true}) => Book(
    bookUrl: bookUrl,
    origin: 'https://s.example',
    originName: '測試書源',
    name: '夜讀測試書',
    author: '某作者',
    chapterIndex: 3,
    durChapterTitle: '第4章',
    charOffset: 10,
    durChapterTime: 1,
    totalChapterNum: chapterCount,
  )..isInBookshelf = inShelf;

  /// 備好資料，從 [home] 那一頁開始。
  Future<void> pumpApp(
    WidgetTester tester,
    Widget Function(Book book) home, {
    int? volumeEvery,
    bool inShelf = true,
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    bookDao = _StoredBookDao(bookWith(inShelf: inShelf));
    replaceSingleton<BookDao>(bookDao);
    chapterDao = _StoredChapterDao([
      for (var i = 0; i < chapterCount; i++)
        BookChapter(
          url: '$bookUrl/$i',
          title: '第${i + 1}章',
          bookUrl: bookUrl,
          index: i,
          isVolume: volumeEvery != null && i % volumeEvery == 0,
        ),
    ], fetched: inShelf ? null : Completer<void>());
    replaceSingleton<ChapterDao>(chapterDao);
    replaceSingleton<BookSourceDao>(SingleSourceDao(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: home(bookDao.stored),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 開詳情、等載入完成，回傳這一頁的 Provider。
  Future<BookDetailProvider> pumpDetail(
    WidgetTester tester, {
    int? volumeEvery,
  }) async {
    await pumpApp(
      tester,
      (book) => BookDetailPage(book: book),
      volumeEvery: volumeEvery,
    );
    return Provider.of<BookDetailProvider>(
      tester.element(find.byType(BookInfoHeader)),
      listen: false,
    );
  }

  /// 記下安裝之後重建的元件（觸發後才掛上，觸發前的不算）。
  List<Widget> recordRebuilds() {
    final rebuilt = <Widget>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    return rebuilt;
  }

  testWidgets('回到詳情只有進度變時，目錄列與頁首不重建', (tester) async {
    final provider = await pumpDetail(tester);
    final rebuilt = recordRebuilds();

    // 閱讀器只寫了進度：章節沒變，目前這章也沒換。
    bookDao.stored = bookDao.stored.copyWith(charOffset: 42);
    await provider.reloadAfterReading();
    await tester.pump();

    expect(rebuilt, isNotEmpty, reason: '量測有接上');
    expect(rebuilt.whereType<BookTocChapterRow>(), isEmpty);
    expect(rebuilt.whereType<BookInfoHeader>(), isEmpty);
    expect(rebuilt.whereType<GlassNavHeader>(), isEmpty);
    expect(rebuilt.whereType<BookInfoIntro>(), isEmpty);
    expect(rebuilt.whereType<BookInfoDetails>(), isEmpty);

    // 閱讀器讀到另一章：只有新舊兩列的「目前」標記換，目錄與頁首不動。
    bookDao.stored = bookDao.stored.copyWith(
      chapterIndex: 7,
      durChapterTitle: '第8章',
    );
    await provider.reloadAfterReading();
    await tester.pump();

    final rows = rebuilt.whereType<BookTocChapterRow>().toList();
    expect(rows, hasLength(2), reason: '只有新舊兩列換了目前標記');
    expect(rebuilt.whereType<BookInfoHeader>(), isEmpty);
    expect(rebuilt.whereType<GlassNavHeader>(), isEmpty);
    expect(
      {for (final row in rows) row.title: row.isCurrent},
      {'第4章': false, '第8章': true},
    );
    debugOnRebuildDirtyWidget = null;
  });

  testWidgets('閱讀器就地換了章名，回到詳情目錄跟著換', (tester) async {
    final provider = await pumpDetail(tester);

    // 閱讀器和詳情共用章節物件，抓正文時直接換上正文頁給的章名。
    provider.filteredChapters.first.title = '第1章 新章名';
    await provider.reloadAfterReading();
    await tester.pump();

    expect(find.text('第1章 新章名'), findsOneWidget);
  });

  testWidgets('目錄搜尋只換目錄，頁首與簡介不重建', (tester) async {
    final provider = await pumpDetail(tester);
    final rebuilt = recordRebuilds();

    provider.setSearchQuery('第1');
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('搜尋結果（11/40 章）'), findsOneWidget);
    expect(rebuilt.whereType<BookTocChapterRow>(), isNotEmpty);
    expect(rebuilt.whereType<BookInfoHeader>(), isEmpty);
    expect(rebuilt.whereType<GlassNavHeader>(), isEmpty);
    expect(rebuilt.whereType<BookInfoIntro>(), isEmpty);
    expect(rebuilt.whereType<BookInfoDetails>(), isEmpty);
    debugOnRebuildDirtyWidget = null;

    provider.clearTocSearch();
    await tester.pumpAndSettle();
  });

  testWidgets('目錄換倒序、搜尋：看得到的列留著，只換成別章的字', (tester) async {
    final provider = await pumpDetail(tester);
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(600);
    await tester.pumpAndSettle();
    final rows = find.byType(BookTocChapterRow);
    List<Element> elements() => rows.evaluate().toList();
    List<String> titles() => [
      for (final row in tester.widgetList<BookTocChapterRow>(rows)) row.title,
    ];
    final before = elements();
    final forward = titles();

    provider.toggleSort();
    await tester.pump();
    expect(elements(), containsAll(before.where((row) => row.mounted)));
    expect(before.every((row) => row.mounted), isTrue);
    final count = forward.length;
    int number(String title) => int.parse(title.replaceAll(RegExp(r'\D'), ''));
    expect(titles().take(count).map(number), [
      for (final title in forward) chapterCount + 1 - number(title),
    ]);

    // 每一章都含「章」：列數不變，看得到的列一樣留著。
    provider.setSearchQuery('章');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
    expect(before.every((row) => row.mounted), isTrue);
    await tester.pumpAndSettle();
  });

  testWidgets('分卷的目錄換倒序、搜尋、清除：不照舊編號多建又丟掉', (tester) async {
    final provider = await pumpDetail(tester, volumeEvery: 8);
    expect(provider.groupsVolumes, isTrue);
    // 收起前面的卷：同一列在兩種排法裡的編號才會錯開。
    provider
      ..toggleVolume(0)
      ..toggleVolume(8);
    await tester.pumpAndSettle();
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(600);
    await tester.pumpAndSettle();
    final rebuilt = recordRebuilds();
    // [most]：清單估高本來就會多試的幾列也算在內，改前改後都一樣。
    // 拿舊編號去找新列時，會照錯的位置再多建一輪（換倒序是 33 列）。
    Future<void> change(
      String what,
      VoidCallback act, {
      required int most,
      int wait = 0,
    }) async {
      rebuilt.clear();
      act();
      await tester.pump(Duration(milliseconds: wait));
      expect(
        rebuilt.whereType<BookTocChapterRow>().length,
        inInclusiveRange(6, most),
        reason: what,
      );
      await tester.pumpAndSettle();
    }

    await change('換倒序', provider.toggleSort, most: 21);
    await change('改回正序', provider.toggleSort, most: 21);
    await change('搜尋', () => provider.setSearchQuery('章'), most: 20, wait: 350);
    await change('清除搜尋', provider.clearTocSearch, most: 18);
    debugOnRebuildDirtyWidget = null;
  });

  testWidgets('目錄換倒序、搜尋：換內容那一幀只建看得到的列，下一幀補齊', (tester) async {
    final provider = await pumpDetail(tester);
    tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position
        .jumpTo(600);
    await tester.pumpAndSettle();
    final height = tester.view.physicalSize.height / 3;
    List<double> tops() => [
      for (final row
          in find.byType(BookTocChapterRow, skipOffstage: false).evaluate())
        tester.getTopLeft(find.byWidget(row.widget, skipOffstage: false)).dy,
    ];
    int hidden() => tops().where((top) => top >= height || top <= -100).length;
    int shown() => tops().where((top) => top < height && top > 0).length;
    expect(hidden(), greaterThan(2));
    final before = shown();

    provider.toggleSort();
    await tester.pump();
    expect(hidden(), 0);
    expect(shown(), before, reason: '看得到的列同一幀全換好');
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester.pump();
    expect(hidden(), greaterThan(2));

    provider.setSearchQuery('章');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    provider.setSearchQuery('第');
    provider.toggleSort();
    await tester.pump();
    expect(hidden(), 0);
    await tester.pump();
    expect(hidden(), greaterThan(2));
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
  });

  group('資料到了：目錄第一批列在骨架底下分幾格補，補完才開始換場', () {
    const frame = Duration(milliseconds: 8);
    final rows = find.byType(BookTocChapterRow, skipOffstage: false);
    final waiting = find.byType(LaterRow, skipOffstage: false);

    /// 頁首以下那一段開始換場了沒；頁首的動作鈕另有自己的骨架，不看。
    bool revealing(WidgetTester tester) {
      final layers = tester.widgetList<SkeletonRevealLayer>(
        find.descendant(
          of: find.byType(SliverSkeletonSwitcher, skipOffstage: false),
          matching: find.byType(SkeletonRevealLayer, skipOffstage: false),
          skipOffstage: false,
        ),
      );
      return rows.evaluate().isNotEmpty &&
          (layers.isEmpty || layers.any((layer) => layer.presence.value < 1));
    }

    Future<void> open(
      WidgetTester tester, {
      Size size = const Size(360, 780),
      double textScale = 1,
      bool inShelf = true,
    }) async {
      await pumpApp(
        tester,
        (book) => Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => MediaQuery.withClampedTextScaling(
                  minScaleFactor: textScale,
                  maxScaleFactor: textScale,
                  child: BookDetailPage(book: book),
                ),
              ),
            ),
            child: const Text('開詳情'),
          ),
        ),
        inShelf: inShelf,
      );
      tester.view.physicalSize = size * 3;
      await tester.pump();
      await tester.tap(find.text('開詳情'));
    }

    /// 走到第一批列冒出來的那一幀。
    Future<void> untilRows(WidgetTester tester) async {
      for (var i = 0; i < 200 && rows.evaluate().isEmpty; i++) {
        await tester.pump(frame);
      }
      expect(rows, findsWidgets);
      expect(revealing(tester), isFalse);
    }

    /// 走到開始換場：回傳每一幀各補幾列。
    Future<List<int>> untilRevealing(WidgetTester tester) async {
      final perFrame = [rows.evaluate().length];
      for (var i = 0; i < 60 && !revealing(tester); i++) {
        final before = rows.evaluate().length;
        await tester.pump(frame);
        perFrame.add(rows.evaluate().length - before);
      }
      expect(revealing(tester), isTrue, reason: '一直沒換場：$perFrame');
      expect(
        rows.evaluate().length,
        waiting.evaluate().length,
        reason: '開始淡入時列要齊：$perFrame',
      );
      return perFrame;
    }

    /// 比一次建完晚幾幀換場：一次建完時，列冒出來的下一幀動畫起步（還在
    /// 起點），再下一幀開始看得到，共三幀。
    int late(List<int> perFrame) => perFrame.length - 3;

    for (final (size, textScale, atMost) in const [
      (Size(360, 780), 0.85, 3),
      (Size(360, 780), 1.0, 3),
      (Size(800, 1280), 1.0, 7),
      (Size(1024, 1366), 1.0, 7),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()} '
          '字級 $textScale：最多晚三幀', (tester) async {
        await open(tester, size: size, textScale: textScale);
        await untilRows(tester);
        final perFrame = await untilRevealing(tester);
        await tester.pumpAndSettle();
        expect(late(perFrame), inInclusiveRange(1, 3), reason: '$perFrame');
        expect(perFrame.first, 2);
        expect(
          perFrame.every((count) => count <= atMost),
          isTrue,
          reason: '$perFrame',
        );
      });
    }

    testWidgets('不在書架、目錄晚到：照樣補齊才換場', (tester) async {
      await open(tester, inShelf: false);
      for (var i = 0; i < 100; i++) {
        await tester.pump(frame);
      }
      expect(rows, findsNothing, reason: '目錄還沒到');
      expect(revealing(tester), isFalse);

      chapterDao.fetched!.complete();
      await untilRows(tester);
      final perFrame = await untilRevealing(tester);
      expect(late(perFrame), inInclusiveRange(1, 3), reason: '$perFrame');
      await tester.pumpAndSettle();
      expect(rows.evaluate().length, waiting.evaluate().length);
    });

    for (final fling in [false, true]) {
      testWidgets('列還沒補齊就往下${fling ? '甩' : '拖'}：不露出空白', (tester) async {
        await open(tester);
        await untilRows(tester);
        final list = find.byType(CustomScrollView).last;
        final gesture = await tester.startGesture(tester.getCenter(list));
        for (var i = 0; i < 60; i++) {
          if (i < 12) {
            await gesture.moveBy(
              Offset(0, fling ? -60 : -30),
              timeStamp: frame * i,
            );
          }
          if (i == 12) await gesture.up(timeStamp: frame * i);
          await tester.pump(frame);
          if (!revealing(tester)) continue;
          expect(
            rows.evaluate().length,
            waiting.evaluate().length,
            reason: '第 $i 幀看得到還沒建的列',
          );
        }
        await tester.pumpAndSettle();
        expect(detailPosition(tester).pixels, greaterThan(0));
        expect(find.byType(BookTocChapterRow), findsWidgets);
        expect(rows.evaluate().length, waiting.evaluate().length);
      });
    }

    testWidgets('讀屏開著：換場後念得到目錄', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester, size: const Size(800, 1280));
      await untilRows(tester);
      await untilRevealing(tester);
      await tester.pumpAndSettle();
      for (final title in ['第1章', '第2章', '第5章']) {
        expect(
          find.semantics.byLabel(RegExp('^$title')),
          findsAtLeast(1),
          reason: title,
        );
      }
      semantics.dispose();
    });
  });

  for (final transition in AppPageTransition.values) {
    testWidgets('打開詳情（${transition.label}）：看不到的兩幀分著建，露出來的第一幀就齊了', (
      tester,
    ) async {
      AppPageTransition.current.value = transition;
      addTearDown(
        () => AppPageTransition.current.value = AppPageTransition.slide,
      );
      await pumpApp(
        tester,
        (book) => Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => BookDetailPage(book: book),
              ),
            ),
            child: const Text('開詳情'),
          ),
        ),
      );
      final page = find.byType(BookDetailPage, skipOffstage: false);
      bool shown() => _shown(tester, page);
      int count(Type part, {Finder? inside}) => find
          .descendant(
            of: inside ?? page,
            matching: find.byType(part, skipOffstage: false),
            skipOffstage: false,
          )
          .evaluate()
          .length;
      List<int> built() => [
        count(BookInfoHeader),
        // 頁首按鈕自己的骨架不算。
        count(
          SkeletonShapes,
          inside: find.byType(BookDetailSkeleton, skipOffstage: false),
        ),
        count(GlassNavHeader),
      ];
      await tester.tap(find.text('開詳情'));
      await tester.pump();
      expect(shown(), isFalse);
      expect(built(), [1, 0, 0]);
      await tester.pump(const Duration(milliseconds: 8));
      expect(shown(), isFalse, reason: '換頁動畫還停在起點');
      expect(built(), [1, greaterThan(0), 0]);
      final shapes = built()[1];
      // 起點之後的第一幀；縮放前三成時間全透明，照樣已經齊了。
      await tester.pump(const Duration(milliseconds: 8));
      expect(shown(), transition != AppPageTransition.zoom);
      expect(built(), [1, shapes, 1]);
      await tester.pump(const Duration(milliseconds: 200));
      expect(shown(), isTrue);
      await tester.pumpAndSettle(const Duration(milliseconds: 350));
    });

    for (final gap in [8, 40, 160, 300, 600]) {
      testWidgets('打開詳情（${transition.label}），一格隔 $gap 毫秒：露出來時頁首都在', (
        tester,
      ) async {
        AppPageTransition.current.value = transition;
        addTearDown(
          () => AppPageTransition.current.value = AppPageTransition.slide,
        );
        await pumpApp(
          tester,
          (book) => Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => BookDetailPage(book: book),
                ),
              ),
              child: const Text('開詳情'),
            ),
          ),
        );
        final page = find.byType(BookDetailPage, skipOffstage: false);
        await tester.tap(find.text('開詳情'));
        await tester.pump();
        // 縮放前 90 毫秒新頁全透明，要走到看得到為止才有檢查到。
        var checked = 0;
        for (var frame = 1; checked < 7; frame++) {
          expect(frame, lessThan(100), reason: '新頁一直沒露出來');
          await tester.pump(Duration(milliseconds: gap));
          if (!_shown(tester, page)) continue;
          checked++;
          expect(
            find.descendant(of: page, matching: find.byType(GlassNavHeader)),
            findsOneWidget,
            reason: '第 $frame 格',
          );
        }
        await tester.pumpAndSettle(const Duration(milliseconds: 350));
      });
    }
  }

  testWidgets('打開詳情：頁首最後建，內容不跟著移動', (tester) async {
    await pumpApp(
      tester,
      (book) => Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(builder: (_) => BookDetailPage(book: book)),
          ),
          child: const Text('開詳情'),
        ),
      ),
    );
    await tester.tap(find.text('開詳情'));
    await tester.pump();
    final page = find.byType(BookDetailPage, skipOffstage: false);
    final bar = find.descendant(
      of: page,
      matching: find.byType(GlassNavHeader, skipOffstage: false),
      skipOffstage: false,
    );
    // 這一幀整頁還沒畫出來。
    bool hidden() => tester
        .widgetList<Offstage>(
          find.ancestor(
            of: page,
            matching: find.byType(Offstage, skipOffstage: false),
          ),
        )
        .any((box) => box.offstage);
    expect(hidden(), isTrue);
    expect(find.byType(BookInfoHeader, skipOffstage: false), findsOneWidget);
    expect(bar, findsNothing);
    // 在頁面裡的位置：不算換頁動畫的移動。
    Rect title() {
      final box = tester.renderObject<RenderBox>(
        find.byType(BookInfoHeader, skipOffstage: false),
      );
      return box.localToGlobal(
            Offset.zero,
            ancestor: tester.renderObject(page),
          ) &
          box.size;
    }

    final reserved = title();

    await tester.pump();
    expect(hidden(), isFalse);
    expect(title(), reserved, reason: '頁首的位置一開始就留好，內容不跟著移動');
    await tester.pump();
    expect(bar, findsOneWidget);
    expect(title(), reserved, reason: '頁首的位置一開始就留好，內容不跟著移動');
    await tester.pumpAndSettle();
  });

  testWidgets('目錄搜不到結果、清除之後，點章節照樣帶著章節回閱讀器', (tester) async {
    String? opened;
    await pumpApp(
      tester,
      (book) => Builder(
        builder: (context) => TextButton(
          onPressed: () async => opened = await Navigator.of(context).push(
            MaterialPageRoute<String>(
              builder: (_) => BookDetailPage(book: book, fromReader: true),
            ),
          ),
          child: const Text('開詳情'),
        ),
      ),
    );
    await tester.tap(find.text('開詳情'));
    await tester.pumpAndSettle();
    Provider.of<BookDetailProvider>(
      tester.element(find.byType(BookInfoHeader)),
      listen: false,
    ).setSearchQuery('沒有這一章');
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    await tester.tap(find.text('清除搜尋'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('第2章'));
    await tester.pumpAndSettle();
    expect(opened, '$bookUrl/1');
  });
}
