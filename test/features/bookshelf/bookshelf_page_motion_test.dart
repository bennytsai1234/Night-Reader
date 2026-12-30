import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_motion.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/painted_ahead.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/glass_motion.dart';
import '../../support/shelf_fakes.dart';

class _FakeBookSourceDao extends Fake implements BookSourceDao {
  final StreamController<bool> hasAny = StreamController<bool>.broadcast();

  @override
  Stream<bool> watchHasAny() => hasAny.stream;
}

class _FakeChapterDao extends Fake implements ChapterDao {}

/// 系統選檔器打不開。
class _BrokenPicker extends FilePickerPlatform {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async => throw PlatformException(code: 'no_activity');
}

void main() {
  // 最近閱讀：甲、乙、丙；依書名（Unicode）：丙、乙、甲。
  final books = [
    Book(bookUrl: 'u1', origin: 'o', name: '甲', durChapterTime: 3),
    Book(bookUrl: 'u2', origin: 'o', name: '乙', durChapterTime: 2),
    Book(bookUrl: 'u3', origin: 'o', name: '丙', durChapterTime: 1),
  ]..forEach((book) => book.isInBookshelf = true);

  late BookshelfProvider provider;
  late ShelfBookDao bookDao;
  late _FakeBookSourceDao sourceDao;

  setUp(() async {
    await GetIt.instance.reset();
    // 這組測的是網格的書卡動畫。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'bookshelf_is_grid': true,
    });
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao = ShelfBookDao(List.of(books)))
      ..registerSingleton<BookSourceDao>(sourceDao = _FakeBookSourceDao())
      ..registerSingleton<ChapterDao>(_FakeChapterDao());
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
    );
  });

  tearDown(() async {
    provider.dispose();
    await GetIt.instance.reset();
  });

  Future<void> pumpShelf(WidgetTester tester, {bool settle = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: provider,
          child: const BookshelfPage(),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  /// 照書架重新建立 provider（例如換成空書架或很多本書）。
  void reshelve(List<Book> shelf) {
    provider.dispose();
    bookDao.shelf
      ..clear()
      ..addAll(shelf);
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
    );
  }

  Future<void> enterSelect(WidgetTester tester) async {
    await tester.tap(find.byTooltip('整理書架'));
    await tester.pumpAndSettle();
    // 選單一律畫出所有項目（ADR 0059），測試的畫面較矮，要捲到「選取」。
    await tester.ensureVisible(find.text('選取', skipOffstage: false));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pump();
  }

  Offset slotOf(WidgetTester tester, String name) =>
      tester.getTopLeft(find.widgetWithText(BookshelfGridTile, name).first);

  testWidgets('換排序時整頁交叉淡化，書卡不滑動，結束後只留新順序', (tester) async {
    await pumpShelf(tester);
    final slots = [
      for (final name in ['甲', '乙', '丙']) slotOf(tester, name),
    ];
    expect(slots[0].dx, lessThan(slots[1].dx));

    unawaited(provider.setSortMode(BookshelfSortMode.bookName));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 舊順序淡出、新順序淡入：兩份清單疊著，新的那份甲已經在第三格，
    // 不從第一格滑過去（畫面外的書追蹤不到，逐本滑會有書突然消失）。
    expect(find.byType(GridView), findsNWidgets(2));
    final positions = [
      for (final element
          in find.widgetWithText(BookshelfGridTile, '甲').evaluate())
        tester.getTopLeft(find.byWidget(element.widget)),
    ];
    expect(positions, containsAll([slots[0], slots[2]]));

    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsOneWidget);
    expect(slotOf(tester, '丙'), slots[0]);
    expect(slotOf(tester, '乙'), slots[1]);
    expect(slotOf(tester, '甲'), slots[2]);
  });

  testWidgets('網格與列表互換時交叉淡化，結束後只留新的檢視', (tester) async {
    await pumpShelf(tester);
    expect(find.byType(GridView), findsOneWidget);

    provider.setGridView(false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(GridView), findsOneWidget);
    expect(find.byType(ListView), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byType(GridView), findsNothing);
    expect(find.byType(ListView), findsOneWidget);
    expect(find.widgetWithText(BookshelfListCard, '甲'), findsWidgets);
  });

  /// 畫出來的書卡（還沒輪到的只佔位），不管是不是全透明。
  int cards<T extends Widget>() =>
      find.byType(T, skipOffstage: false).evaluate().length;

  List<Book> manyBooks() => [
    for (var i = 0; i < 40; i++)
      Book(
        bookUrl: 'm$i',
        origin: 'o',
        name: '書$i',
        durChapterTime: 100 - i,
        group: i < 20 ? 0 : 1,
      )..isInBookshelf = true,
  ];

  for (final (toGrid, size) in [
    for (final toGrid in [false, true])
      for (final size in const [
        Size(800, 600),
        // 手機：一頁看得到的書多，一格要建到四張才趕得上。
        Size(360, 800),
        Size(392, 872),
        Size(412, 915),
      ])
        (toGrid, size),
  ]) {
    testWidgets('換成${toGrid ? '網格' : '列表'}（${size.width.toInt()}'
        '×${size.height.toInt()}）：新的書卡分幾幀建，開始淡化前就都在', (tester) async {
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      reshelve(manyBooks());
      provider.setGridView(!toGrid);
      await pumpShelf(tester);
      provider.setGridView(!toGrid);
      await tester.pumpAndSettle();
      final built = toGrid
          ? cards<BookshelfGridTile>
          : cards<BookshelfListCard>;
      expect(built(), 0);

      provider.setGridView(toGrid);
      await tester.pump();
      final counts = [built()];
      // 照 60Hz 的手機算：淡化前靜止的那一段有幾幀。
      const frame = Duration(microseconds: 16667);
      for (var at = frame; at < AppMotion.stillGap; at += frame) {
        await tester.pump(frame);
        counts.add(built());
      }
      final before = counts.last;
      await tester.pumpAndSettle();
      final whole = built();
      expect(whole, greaterThan(3), reason: '一次建完要建好幾張');
      expect(before, whole, reason: '開始淡化時都在了');
      for (final (i, count) in counts.indexed) {
        final added = count - (i == 0 ? 0 : counts[i - 1]);
        final most = i == 0
            ? 1
            : size.width < 600
            ? 4
            : 3;
        expect(added, lessThanOrEqualTo(most), reason: '第 $i 幀：$counts');
      }
    });
  }

  for (final toGrid in [false, true]) {
    testWidgets('換成${toGrid ? '網格' : '列表'}：看得到的新書卡在靜止那段分幾幀先畫好，'
        '不全擠在開始淡入那一幀', (tester) async {
      tester.view
        ..physicalSize = const Size(392, 872)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      reshelve(manyBooks());
      provider.setGridView(!toGrid);
      await pumpShelf(tester);

      final list = toGrid ? find.byType(GridView) : find.byType(ListView);
      // 新的那一份裡，畫過的書卡（各自一個繪製層）。
      int painted() => [
        for (final item
            in find
                .descendant(
                  of: list,
                  matching: find.byType(BookshelfMotionItem),
                )
                .evaluate())
          if (tester
                  .renderObject(
                    find
                        .descendant(
                          of: find.byWidget(item.widget),
                          matching: find.byType(RepaintBoundary),
                        )
                        .first,
                  )
                  .debugLayer
                  ?.attached ??
              false)
            item,
      ].length;
      double opacity() => tester
          .widget<FadeTransition>(
            find
                .ancestor(of: list, matching: find.byType(FadeTransition))
                .first,
          )
          .opacity
          .value;

      final semantics = tester.ensureSemantics();
      final spoken = find.semantics.byLabel(RegExp('書0'));
      expect(spoken, findsAtLeast(1));
      provider.setGridView(toGrid);
      await tester.pump();
      const frame = Duration(microseconds: 16667);
      final counts = [painted()];
      for (var at = frame; at < AppMotion.stillGap; at += frame) {
        await tester.pump(frame);
        expect(opacity(), 1 / 255, reason: '還在靜止，不能看得出來');
        expect(spoken, findsNothing, reason: '看不到的讀屏也念不到');
        counts.add(painted());
      }
      for (final (i, count) in counts.indexed.skip(1)) {
        expect(
          count - counts[i - 1],
          lessThanOrEqualTo(5),
          reason: '第 $i 幀：$counts',
        );
      }
      await tester.pumpAndSettle();
      expect(counts.last, painted(), reason: '開始淡入時都畫過了：$counts');
      expect(counts.last, greaterThan(4));
      expect(spoken, findsAtLeast(1));
      semantics.dispose();
    });
  }

  // 淡入照時間走，書卡照格數分批建：每一格隔得久時，看得見了還沒補齊。
  for (final (name, from, change) in [
    ('換成列表', true, (BookshelfProvider p) => p.setGridView(false)),
    ('換成網格', false, (BookshelfProvider p) => p.setGridView(true)),
    (
      '列表換排序',
      false,
      (BookshelfProvider p) =>
          unawaited(p.setSortMode(BookshelfSortMode.bookName)),
    ),
    (
      '網格換排序',
      true,
      (BookshelfProvider p) =>
          unawaited(p.setSortMode(BookshelfSortMode.bookName)),
    ),
  ]) {
    for (final gap in [8, 16, 33, 50, 85, 120, 200]) {
      testWidgets('$name，每格 $gap 毫秒：看得見時該有的書卡都已畫好', (tester) async {
        tester.view
          ..physicalSize = const Size(392, 872)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        reshelve(manyBooks());
        provider.setGridView(from);
        await pumpShelf(tester);

        // 還在淡出的那一份照順序在前面，正在淡入的是最後一份。
        final lists = find.byWidgetPredicate(
          (it) => it is GridView || it is ListView,
        );
        Finder fresh() => lists.last;
        double opacity() => tester
            .widget<FadeTransition>(
              find
                  .ancestor(of: fresh(), matching: find.byType(FadeTransition))
                  .first,
            )
            .opacity
            .value;
        // 畫面上露得到、畫過的書卡。
        Set<String> shown() => {
          for (final item
              in find
                  .descendant(
                    of: fresh(),
                    matching: find.byType(BookshelfMotionItem),
                  )
                  .evaluate())
            if (item.renderObject case final RenderBox box
                when box.localToGlobal(Offset.zero).dy < 872 &&
                    (box as RenderObjectWithChildMixin<RenderBox>)
                            .child!
                            .debugLayer
                            ?.attached ==
                        true)
              (item.widget as BookshelfMotionItem).id,
        };

        change(provider);
        await tester.pump();
        final frames = <(double, Set<String>)>[];
        for (var at = 0; at < 700; at += gap) {
          await tester.pump(Duration(milliseconds: gap));
          // 換排序要先存好，下一格才開始換。
          if (frames.isEmpty && lists.evaluate().length < 2) continue;
          frames.add((opacity(), shown()));
        }
        await tester.pumpAndSettle();
        final all = shown();
        expect(all.length, greaterThan(6));
        for (final (i, (value, ids)) in frames.indexed) {
          if (value <= PaintedAhead.unseen) continue;
          expect(
            all.difference(ids),
            isEmpty,
            reason: '第 $i 格已露出 ${(value * 100).round()}%',
          );
        }
      });
    }
  }

  for (final (name, change) in [
    (
      '轉向',
      (WidgetTester tester) => tester.view.physicalSize = const Size(872, 392),
    ),
    (
      '放大字級',
      (WidgetTester tester) =>
          tester.platformDispatcher.textScaleFactorTestValue = 1.6,
    ),
  ]) {
    for (final toGrid in [false, true]) {
      testWidgets('換成${toGrid ? '網格' : '列表'}途中$name：淡出、淡入的書卡都放得下', (
        tester,
      ) async {
        tester.view
          ..physicalSize = const Size(392, 872)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        reshelve(manyBooks());
        provider.setGridView(!toGrid);
        await pumpShelf(tester);

        provider.setGridView(toGrid);
        await tester.pump();
        await tester.pump(AppMotion.stillGap + AppMotion.fade ~/ 3);
        expect(find.byType(GridView), findsOneWidget);
        expect(find.byType(ListView), findsOneWidget);
        change(tester);
        // 放不下時排版會報錯，測試跟著失敗。
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull, reason: '第 $i 格');
        }
        expect(find.byType(GridView), findsOneWidget);
        expect(find.byType(ListView), findsOneWidget);
        await tester.pumpAndSettle();
      });
    }
  }

  for (final grid in [true, false]) {
    /// 做 [action]，新的排法一出現後，[moving] 隔幾幀才開始移到新位置。
    Future<int> framesUntilMoving(
      WidgetTester tester,
      String moving,
      FutureOr<void> Function() action,
    ) async {
      const frame = Duration(microseconds: 16667);
      Set<Key?> slots() => {
        for (final row in find.byType(LaterRow).evaluate()) row.widget.key,
      };
      Offset place() => tester.getTopLeft(
        find
            .widgetWithText(
              grid ? BookshelfGridTile : BookshelfListCard,
              moving,
            )
            .first,
      );
      final before = slots();
      final from = place();
      await action();
      await tester.pump();
      for (var i = 0; setEquals(slots(), before); i++) {
        expect(i, lessThan(60), reason: '新的排法一直沒出現');
        await tester.pump(frame);
      }
      var frames = 0;
      while (place() == from) {
        expect(frames, lessThan(60), reason: '一直沒起步');
        await tester.pump(frame);
        frames++;
      }
      await tester.pumpAndSettle();
      return frames;
    }

    /// 露出一張新書卡時當格就起步；[run] 露出兩、三張時也要一樣快。
    Future<void> expectSameStart(
      WidgetTester tester,
      Future<int> Function(int fresh) run,
    ) async {
      final one = await run(1);
      for (final fresh in [2, 3]) {
        // 上一輪的頁面還記著上一個書架。
        await tester.pumpWidget(const SizedBox.shrink());
        expect(await run(fresh), one, reason: '露出 $fresh 張');
      }
    }

    Book shelfBook(int i, {int group = 0}) => Book(
      bookUrl: 'm$i',
      origin: 'o',
      name: '書$i',
      durChapterTime: 1000 - i,
      group: group,
    )..isInBookshelf = true;

    final view = grid ? '網格' : '列表';

    testWidgets('$view換分組露出兩、三張新書卡，和露出一張一樣快起步', (tester) async {
      await expectSameStart(tester, (fresh) async {
        reshelve([
          for (var i = 0; i < 200; i++)
            shelfBook(
              i,
              group: const {1, 3}.contains(i) || i >= 200 - fresh ? 1 : 0,
            ),
        ]);
        provider.setGridView(grid);
        await pumpShelf(tester);
        provider.groups = [BookGroup(groupId: 1, groupName: '睡前讀')];
        return framesUntilMoving(
          tester,
          '書3',
          () => provider.setGroupFilter(1),
        );
      });
    });

    testWidgets('$view加進兩、三本書，和加一本一樣快起步', (tester) async {
      await expectSameStart(tester, (fresh) async {
        reshelve([for (var i = 10; i < 13; i++) shelfBook(i)]);
        provider.setGridView(grid);
        await pumpShelf(tester);
        return framesUntilMoving(tester, '書11', () {
          bookDao.shelf.insertAll(0, [
            for (var i = 0; i < fresh; i++) shelfBook(i),
          ]);
          return provider.loadBooks();
        });
      });
    });

    testWidgets('$view移出兩、三本後補位，和移出一本一樣快起步', (tester) async {
      await expectSameStart(tester, (fresh) async {
        reshelve([for (var i = 0; i < 200; i++) shelfBook(i)]);
        provider.setGridView(grid);
        await pumpShelf(tester);
        return framesUntilMoving(tester, '書4', () {
          bookDao.shelf.removeRange(0, fresh);
          return provider.loadBooks();
        });
      });
    });
  }

  testWidgets('選分組：新露出來的書卡分幾幀建，從全透明淡入；關閉動畫時一次建完', (tester) async {
    reshelve(manyBooks());
    await pumpShelf(tester);
    provider.groups = [BookGroup(groupId: 1, groupName: '睡前讀')];
    final before = cards<BookshelfGridTile>();
    expect(before, greaterThan(3));

    provider.setGroupFilter(1);
    await tester.pump();
    int fresh() => [
      for (var i = 20; i < 40; i++)
        if (find
            .widgetWithText(BookshelfGridTile, '書$i', skipOffstage: false)
            .evaluate()
            .isNotEmpty)
          i,
    ].length;
    // 這一幀畫出來的新書卡各是多濃；全透明的不畫。
    Set<int> alphas() {
      final shown = <int>{};
      for (final card in find.byType(BookshelfMotionItem).evaluate()) {
        final item = card.widget as BookshelfMotionItem;
        if (int.parse(item.id.substring(1)) < 20) continue;
        final box = card.renderObject! as RenderProxyBox;
        if (box.child!.debugLayer?.attached != true) continue;
        final layer = box.debugLayer;
        shown.add(layer is OpacityLayer ? layer.alpha! : 255);
      }
      return shown;
    }

    // 不在這一組的先淡出，淡完才換上。
    final counts = [fresh()];
    final faded = <int>{};
    final seen = <int>{};
    while (tester.binding.hasScheduledFrame) {
      // 每幀都慢的手機。
      await tester.pump(const Duration(milliseconds: 33));
      counts.add(fresh());
      final shown = alphas();
      if (shown.isEmpty) continue;
      faded.addAll(shown);
      seen.add(counts.last);
    }
    expect(faded, hasLength(greaterThan(3)));
    expect(faded, contains(255));
    expect(seen, {counts.last}, reason: '看得到的時候全都建好了，不是一波波冒出來');
    final first = counts.indexWhere((count) => count > 0);
    expect(first, greaterThan(0));
    expect(counts[first + 5], counts.last, reason: '幾幀內就補齊');
    expect(counts.last, fresh());
    expect(fresh(), greaterThan(3));
    for (final (i, count) in counts.indexed) {
      final added = count - (i == 0 ? 0 : counts[i - 1]);
      expect(added, lessThanOrEqualTo(3), reason: '第 $i 幀');
    }
    expect(slotOf(tester, '書20').dx, lessThan(slotOf(tester, '書21').dx));

    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpAndSettle();
    provider.setGroupFilter(null);
    await tester.pump();
    expect(cards<BookshelfGridTile>(), before);
  });

  for (final (grid, group) in [(true, 1), (true, 2), (false, 1), (false, 2)]) {
    testWidgets('${grid ? '網格' : '列表'}捲到深處選${group == 1 ? '一半' : '很少'}書的分組：'
        '幾幀內到齊，位置和一次建完一樣', (tester) async {
      tester.view
        ..physicalSize = const Size(400, 850)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      reshelve([
        for (var i = 0; i < 400; i++)
          Book(
            bookUrl: 'm$i',
            origin: 'o',
            name: '書$i',
            durChapterTime: 1000 - i,
            group: i % 20 == 0 ? 2 : i % 2,
          )..isInBookshelf = true,
      ]);
      provider.setGridView(grid);
      await pumpShelf(tester);
      provider.groups = [
        BookGroup(groupId: 1, groupName: '一半'),
        BookGroup(groupId: 2, groupName: '很少'),
      ];
      ScrollPosition position() => tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .map((scrollable) => scrollable.position)
          .lastWhere((position) => position.axis == Axis.vertical);
      position().jumpTo(10500);
      await tester.pumpAndSettle();

      provider.setGroupFilter(group);
      final before = position().maxScrollExtent;
      await tester.pump();
      // 不在這一組的先淡出，淡完才換上。
      while (position().maxScrollExtent == before) {
        await tester.pump(const Duration(microseconds: 8333));
      }
      final extent = position().maxScrollExtent;
      expect(position().pixels, extent < 10500 ? extent : 10500);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(microseconds: 8333));
      }
      for (final slot in find.byType(LaterRow).evaluate()) {
        final card = find.descendant(
          of: find.byWidget(slot.widget),
          matching: find.byType(BookshelfMotionItem),
        );
        expect(card, findsOneWidget, reason: '五幀內都建好');
      }
      await tester.pumpAndSettle();
      expect(position().pixels, extent < 10500 ? extent : 10500);
    });
  }

  testWidgets('移出的書先淡出，淡完其他書卡才移過去補位', (tester) async {
    await pumpShelf(tester);
    final slots = [
      for (final name in ['甲', '乙', '丙']) slotOf(tester, name),
    ];

    bookDao.shelf.removeWhere((book) => book.name == '乙');
    unawaited(provider.loadBooks());
    await tester.pump();
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    // 乙還在原位淡出，丙還沒動。
    expect(slotOf(tester, '乙'), slots[1]);
    expect(slotOf(tester, '丙'), slots[2]);

    await tester.pump(AppMotion.fade);
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.widgetWithText(BookshelfGridTile, '乙'), findsNothing);
    final midway = slotOf(tester, '丙').dx;
    expect(midway, lessThan(slots[2].dx));
    expect(midway, greaterThan(slots[1].dx));

    await tester.pumpAndSettle();
    expect(slotOf(tester, '丙'), slots[1]);
  });

  /// 做 [action] 並推到停下，回傳途中重建了哪幾本已經在畫面上的書卡。
  Future<List<String>> rebuiltCards(
    WidgetTester tester,
    Future<void> Function() action,
  ) async {
    final rebuilt = <String>[];
    final built = tester.allElements.toSet();
    debugOnRebuildDirtyWidget = (element, _) {
      if (built.add(element)) return;
      if (element.widget case BookshelfGridTile(:final book)) {
        rebuilt.add(book.name);
      } else if (element.widget case BookshelfListCard(:final book)) {
        rebuilt.add(book.name);
      }
    };
    try {
      await action();
      await tester.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    return rebuilt;
  }

  for (final grid in [true, false]) {
    testWidgets('${grid ? '網格' : '列表'}移出一本，留下來的書卡從淡出到補位都不重建', (tester) async {
      await pumpShelf(tester);
      provider.setGridView(grid);
      await tester.pumpAndSettle();

      final rebuilt = await rebuiltCards(tester, () async {
        bookDao.shelf.removeWhere((book) => book.name == '乙');
        await provider.loadBooks();
      });
      expect(find.text('乙'), findsNothing);
      // 移出的那本一離開書架就不再聽書架的更新，按下那一格重建一次。
      expect(rebuilt, ['乙']);
    });
  }

  testWidgets('多選勾一本只重建那一本的書卡', (tester) async {
    await pumpShelf(tester);
    await enterSelect(tester);
    await tester.pumpAndSettle();

    final tile = find.widgetWithText(BookshelfGridTile, '乙');
    final rebuilt = await rebuiltCards(tester, () => tester.tap(tile));
    expect(tester.widget<BookshelfGridTile>(tile).selected, isTrue);
    expect(rebuilt, ['乙']);
  });

  testWidgets('移出又加回來的書，之後改名書卡照樣跟著變', (tester) async {
    await pumpShelf(tester);
    Future<void> reload(void Function() change) async {
      change();
      await provider.loadBooks();
      await tester.pumpAndSettle();
    }

    Book second(String name) =>
        Book(bookUrl: 'u2', origin: 'o', name: name, durChapterTime: 2)
          ..isInBookshelf = true;

    await reload(() => bookDao.shelf.removeAt(1));
    await reload(() => bookDao.shelf.insert(1, second('乙')));
    expect(find.widgetWithText(BookshelfGridTile, '乙'), findsOneWidget);
    await reload(() => bookDao.shelf[1] = second('乙新名'));
    expect(find.widgetWithText(BookshelfGridTile, '乙新名'), findsOneWidget);
  });

  testWidgets('進出多選時標題淡換、頁首按鈕的玻璃留著只改寬度', (tester) async {
    await pumpShelf(tester);
    double leadingWidth() =>
        tester.getSize(find.byType(GlassMorph).first).width;
    final iconWidth = leadingWidth();

    await enterSelect(tester);
    await tester.pump(AppMotion.fade ~/ 2);
    // 淡換途中新舊標題都在，玻璃不在淡入裡，寬度在半路。
    expect(find.text('書架'), findsOneWidget);
    expect(find.text('選取書籍'), findsOneWidget);
    expectNoGlassUnderFade(tester);
    final midway = leadingWidth();
    expect(midway, greaterThan(iconWidth));

    await tester.pumpAndSettle();
    expect(find.text('書架'), findsNothing);
    final textWidth = leadingWidth();
    expect(midway, lessThan(textWidth));
    // 頁首兩側各只有一塊玻璃（按鈕自己的玻璃交給 GlassMorph）。
    expect(
      find.descendant(
        of: find.byType(GlassNavHeader),
        matching: find.byType(BackdropFilter),
      ),
      findsNWidgets(2),
    );

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('書架'), findsOneWidget);
    expect(leadingWidth(), iconWidth);
  });

  testWidgets('點「選取」那一格只換書卡與頁首；底部工具列在畫面外，下一格才建', (tester) async {
    await pumpShelf(tester);
    await enterSelect(tester);
    final toolbar = find.byType(BookshelfEditToolbar, skipOffstage: false);
    expect(find.text('選取書籍'), findsOneWidget);
    expect(toolbar, findsNothing);

    await tester.pump(const Duration(milliseconds: 8));
    expect(toolbar, findsOneWidget);
    final height =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(
      tester.getTopLeft(toolbar).dy,
      greaterThan(height - 30),
      reason: '工具列還在畫面下緣附近，沒有晚出現',
    );
    await tester.pumpAndSettle();
    expect(find.text('檢查更新').hitTestable(), findsOneWidget);
  });

  for (final grid in [true, false]) {
    testWidgets('進出選取與勾選只換勾選圈，封面、書名與進度線不重建：'
        '${grid ? '網格' : '列表'}', (tester) async {
      await pumpShelf(tester);
      if (!grid) {
        provider.setGridView(false);
        await tester.pumpAndSettle();
      }
      final rebuilt = <Type>[];
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, _) {
        final type = element.widget.runtimeType;
        if (type == BookCoverWidget || type == BookshelfProgressLine) {
          rebuilt.add(type);
        }
      };
      await enterSelect(tester);
      expect(find.byType(BookshelfCheckMark), findsNWidgets(3));
      await tester.pumpAndSettle();
      await tester.tap(find.text('乙'));
      await tester.pumpAndSettle();
      expect(find.text('已選 1 本'), findsOneWidget);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      debugOnRebuildDirtyWidget = previous;
      expect(rebuilt, isEmpty);
    });
  }

  // 書卡裡面在動、清單同時在捲：讀屏的框一起更新時，框架曾因書卡在動畫途中
  // 固定大小而拿不到位置，那幾格丟例外、停用的元件也沒清掉。手機開著自動點擊、
  // 隨選朗讀時讀屏資料一直開著，不限讀屏使用者。
  group('讀屏資料開著，進出選取途中捲動：沒有例外，讀屏的框和書卡一致', () {
    Rect spokenRect(SemanticsNode node) {
      var rect = node.rect;
      for (SemanticsNode? at = node; at != null; at = at.parent) {
        if (at.transform case final transform?) {
          rect = MatrixUtils.transformRect(transform, rect);
        }
      }
      return rect;
    }

    for (final grid in [false, true]) {
      // 進入選取時選單正在收合，書架要等它收完讀屏才念得到，那時滑開也快播完：
      // 滑開途中就捲的抓例外，念得到才捲的逐格比框。離開選取沒有選單，兩樣一起。
      for (final (leaving, spoken) in [
        (false, false),
        (false, true),
        (true, true),
      ]) {
        for (final how in ['100', '600', '-100', '手指']) {
          testWidgets('${grid ? '網格' : '列表'}'
              '${leaving
                  ? '離開選取'
                  : spoken
                  ? '進入選取，讀屏念得到後'
                  : '進入選取，滑開途中'}捲 $how', (tester) async {
            tester.view
              ..physicalSize = const Size(392, 872)
              ..devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final semantics = tester.ensureSemantics();
            reshelve([
              for (var i = 0; i < 200; i++)
                Book(
                  bookUrl: 'm$i',
                  origin: 'o',
                  name: '書$i',
                  author: '作者',
                  durChapterTime: 1000 - i,
                )..isInBookshelf = true,
            ]);
            provider.setGridView(grid);
            await pumpShelf(tester);
            final position = tester
                .stateList<ScrollableState>(
                  find.byType(Scrollable, skipOffstage: false),
                )
                .map((state) => state.position)
                .singleWhere(
                  (position) =>
                      position.axis == Axis.vertical &&
                      position.maxScrollExtent > 3000,
                );
            position.jumpTo(3000);
            await tester.pumpAndSettle();
            await enterSelect(tester);
            if (leaving) {
              await tester.pumpAndSettle();
              await tester.tap(find.text('完成'));
              await tester.pump();
            }
            const frame = Duration(milliseconds: 16);
            await tester.pump(frame);
            await tester.pump(frame);

            final cards = grid
                ? find.byType(BookshelfGridTile)
                : find.byType(BookshelfListCard);
            Future<int> check() async {
              await tester.pump(frame);
              expect(tester.takeException(), isNull);
              var checked = 0;
              for (final card in cards.evaluate().toList()) {
                RenderObject? owner = card.renderObject;
                while (owner != null && owner.debugSemantics == null) {
                  owner = owner.parent;
                }
                final node = owner?.debugSemantics;
                // 選單還沒收完時，後面的書架整頁不給讀屏念。
                if (owner == null || node == null || !node.attached) continue;
                final at = MatrixUtils.transformRect(
                  owner.getTransformTo(null),
                  owner.semanticBounds,
                );
                // 只比整張露出來的：頁首、頁尾蓋住的會照邊緣裁。
                if (at.top < 140 || at.bottom > 740) continue;
                expect(
                  spokenRect(node),
                  rectMoreOrLessEquals(at, epsilon: 0.01),
                );
                checked++;
              }
              return checked;
            }

            Future<void> checkFrame(int i) async {
              final checked = await check();
              if (spoken) expect(checked, greaterThan(2), reason: '第 $i 格');
            }

            for (var i = 0; spoken && await check() == 0; i++) {
              expect(i, lessThan(20), reason: '讀屏一直念不到書架');
            }
            if (how == '手指') {
              final finger = await tester.startGesture(const Offset(200, 600));
              for (var i = 0; i < 8; i++) {
                await finger.moveBy(const Offset(0, -40));
                await checkFrame(i);
              }
              await finger.up();
            } else {
              position.jumpTo(position.pixels + double.parse(how));
            }
            for (var i = 0; i < 24; i++) {
              await checkFrame(i);
            }
            expect(await check(), greaterThan(2));
            await tester.pumpAndSettle();
            semantics.dispose();
          });
        }
      }
    }
  });

  testWidgets('換深淺時，書卡留著的書名跟著換色', (tester) async {
    Future<void> pumpIn(Brightness brightness) => tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, brightness),
        themeAnimationDuration: Duration.zero,
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: provider,
          child: const BookshelfPage(),
        ),
      ),
    );
    Color titleColor() => tester
        .widget<RichText>(
          find.descendant(of: find.text('甲'), matching: find.byType(RichText)),
        )
        .text
        .style!
        .color!;
    await pumpIn(Brightness.light);
    await tester.pumpAndSettle();
    final light = titleColor();
    await pumpIn(Brightness.dark);
    await tester.pumpAndSettle();
    expect(titleColor(), isNot(light));
    expect(
      titleColor(),
      buildAppTheme(AppStyle.paper, Brightness.dark).colorScheme.onSurface,
    );
  });

  testWidgets('自訂排序的列表進出多選時保留捲動位置，勾選圈滑進來', (tester) async {
    reshelve([
      for (var i = 0; i < 30; i++)
        Book(bookUrl: 'm$i', origin: 'o', name: '書$i', order: i)
          ..isInBookshelf = true,
    ]);
    await provider.setSortMode(BookshelfSortMode.custom);
    provider.setGridView(false);
    await pumpShelf(tester);
    expect(find.byType(DragReorder), findsOneWidget);

    await tester.drag(find.byType(DragReorder), const Offset(0, -400));
    await tester.pumpAndSettle();
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(DragReorder),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    final offset = scrollable.position.pixels;
    expect(offset, greaterThan(0));

    await enterSelect(tester);
    await tester.pump(AppMotion.menu ~/ 2);
    // 同一個清單、同一個捲動位置；勾選圈的位子正在讓出來。
    expect(find.byType(DragReorder), findsOneWidget);
    expect(
      tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(DragReorder),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .pixels,
      offset,
    );
    final slot = tester
        .getSize(
          find
              .ancestor(
                of: find.byType(BookshelfCheckMark).first,
                matching: find.byType(ClipRect),
              )
              .first,
        )
        .width;
    expect(slot, inExclusiveRange(0, BookshelfCheckMark.size + 10));

    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, offset);
  });

  for (final label in ['加入本地書籍', '從檔案匯入書架']) {
    testWidgets('「$label」的選檔器打不開時說明原因', (tester) async {
      final previous = FilePickerPlatform.instance;
      FilePickerPlatform.instance = _BrokenPicker();
      addTearDown(() => FilePickerPlatform.instance = previous);
      await pumpShelf(tester);
      await tester.tap(find.byTooltip('加入書籍'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(find.textContaining('匯入失敗'), findsOneWidget);
    });
  }

  testWidgets('全新安裝的空書架等查到書源才換場，不先畫搜尋書籍', (tester) async {
    reshelve([]);
    await pumpShelf(tester, settle: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('書架還是空的'), findsNothing);
    expect(find.text('搜尋書籍'), findsNothing);

    sourceDao.hasAny.add(false);
    await tester.pump();
    expect(find.text('搜尋書籍'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('匯入書源'), findsOneWidget);

    // 之後加了書源：兩種空書架交叉淡換。
    sourceDao.hasAny.add(true);
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    expect(find.text('匯入書源'), findsOneWidget);
    expect(find.text('搜尋書籍'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('匯入書源'), findsNothing);
    expect(find.text('搜尋書籍'), findsOneWidget);
  });

  testWidgets('書名要轉換時等字典好了才換場，書名一出現就是轉換後的字', (tester) async {
    reshelve([
      Book(bookUrl: 's1', origin: 'o', name: '星罗大陆')..isInBookshelf = true,
    ]);
    ChineseDisplay.mode.value = 1;
    addTearDown(() => ChineseDisplay.mode.value = 0);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        builder: (context, child) => ChineseDisplayScope(child: child!),
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: provider,
          child: const BookshelfPage(),
        ),
      ),
    );
    // 骨架一直呼吸，等不到靜止。
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('星罗大陆'), findsNothing, reason: '書到了，字典還沒好');
    expect(find.text('星羅大陸'), findsNothing);

    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
    ChineseDisplay.mode.refresh();
    await tester.pumpAndSettle();
    expect(find.text('星羅大陸'), findsOneWidget);
    expect(find.text('星罗大陆'), findsNothing);
  });
}
