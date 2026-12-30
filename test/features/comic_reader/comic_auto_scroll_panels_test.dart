import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/comic_reader/comic_reader_page.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/reader_menu.dart';
import '../../support/real_work.dart';
import 'comic_test_pages.dart';

/// 漫畫自動捲動時打開「更多」與裡面的面板：條漫停在原處，面板與接著做的事
/// 都結束、選單也收起才繼續（同文字閱讀器）。
///
/// 手指碰到條漫，自動捲動就停了；捲著時叫得出選單的是讀屏的點擊，它不經過
/// 按下。
void main() {
  late AppDatabase db;
  const origin = 'https://comic.test';
  final book = Book(
    bookUrl: '$origin/book/1',
    origin: origin,
    originName: '範例漫畫',
    name: '夜行漫畫',
    type: 2,
    isInBookshelf: true,
  );
  final sheet = find.byType(BottomSheet);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await getIt<BookSourceDao>().upsert(
      BookSource(bookSourceUrl: origin, bookSourceName: '範例漫畫'),
    );
    await getIt<BookDao>().upsert(book);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> run(
    WidgetTester tester,
    Duration duration, {
    Duration step = const Duration(milliseconds: 50),
  }) async {
    for (var t = Duration.zero; t < duration; t += step) {
      await waitForRealWork(
        tester,
        comicImagesSettled,
        limit: const Duration(milliseconds: 5),
      );
      await tester.pump(step);
    }
  }

  const brief = Duration(milliseconds: 800);
  const twoSeconds = Duration(seconds: 2);

  double pixels(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(ComicStripView, skipOffstage: false),
              matching: find.byType(Scrollable, skipOffstage: false),
              skipOffstage: false,
            )
            .first,
      )
      .position
      .pixels;

  /// 讀屏點一下條漫：叫出或收起選單，不經過手指按下。
  Future<void> readerTap(WidgetTester tester) async {
    final node = tester.getSemantics(
      find
          .descendant(
            of: find.byType(ComicStripView),
            matching: find.byType(RawGestureDetector),
          )
          .first,
    );
    node.owner!.performAction(node.id, SemanticsAction.tap);
    await run(tester, brief);
  }

  Future<void> expectStill(WidgetTester tester, String reason) async {
    final before = pixels(tester);
    await run(tester, twoSeconds);
    expect(pixels(tester), before, reason: reason);
  }

  /// 照原本的速度捲：兩秒走的不超過設定的速度，停著的那段不補。
  Future<void> expectMoving(WidgetTester tester, {String? reason}) async {
    final before = pixels(tester);
    await run(tester, twoSeconds);
    final full = ReaderPrefsRepository.defaultAutoPageSpeed * 800 * 2;
    expect(
      pixels(tester) - before,
      allOf(greaterThan(full * 0.9), lessThan(full * 1.1)),
      reason: reason ?? '照原速接著捲',
    );
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: ComicReaderPage(
          book: book.copyWith(),
          initialChapters: [
            for (var i = 0; i < 4; i++)
              BookChapter(
                url: '$origin/c/$i',
                title: '第${i + 1}話',
                bookUrl: book.bookUrl,
                index: i,
              ),
          ],
          pageSource: FakeComicSource(pagesPerChapter: 12),
        ),
      ),
    );
    // 紙等呼吸收住才掀，假時間一步大一點。
    const step = Duration(milliseconds: 300);
    await run(tester, twoSeconds, step: step);
    for (var i = 0; find.byType(LoadingVeil).evaluate().isNotEmpty; i++) {
      expect(i, lessThan(20), reason: '開書的紙一直沒掀');
      await run(tester, twoSeconds, step: step);
    }
    await run(tester, brief);
    await tester.tapAt(const Offset(200, 400));
    await waitForReaderMenu(tester, shown: true);
  }

  /// 開書、開始自動捲動，再用讀屏叫出選單。
  Future<void> scrollAndShowMenu(WidgetTester tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('開始自動捲動').hitTestable());
    await run(tester, brief);
    await expectMoving(tester, reason: '自動捲動有在跑');
    await readerTap(tester);
    expect(readerMenuAt(1), isTrue);
  }

  Future<void> openMore(WidgetTester tester) async {
    await tester.tap(find.byTooltip('更多').hitTestable());
    await run(tester, brief);
    expect(sheet, findsOneWidget);
  }

  Future<void> pick(WidgetTester tester, String label) async {
    await tester.tap(find.descendant(of: sheet, matching: find.text(label)));
    await run(tester, brief);
  }

  testWidgets('「更多」開著時條漫不動；取消後選單收起才照原速接著捲', (tester) async {
    final semantics = tester.ensureSemantics();
    await scrollAndShowMenu(tester);
    await openMore(tester);
    await expectStill(tester, '「更多」開著');

    await tester.binding.handlePopRoute();
    await run(tester, brief);
    expect(readerMenuAt(1), isTrue);
    await expectStill(tester, '選單還蓋著');
    await readerTap(tester);
    await expectMoving(tester);
    semantics.dispose();
  });

  testWidgets('從「更多」開換源：條漫不動，取消就接著捲', (tester) async {
    final semantics = tester.ensureSemantics();
    await scrollAndShowMenu(tester);
    await openMore(tester);
    await pick(tester, '換源');
    expect(find.byType(ChangeSourceSheet), findsOneWidget);
    await expectStill(tester, '換源開著');

    await tester.binding.handlePopRoute();
    await run(tester, brief);
    expect(sheet, findsNothing);
    await expectMoving(tester);
    semantics.dispose();
  });

  testWidgets('從「更多」推到書籍詳情再回來：選單收起就接著捲，不卡在暫停', (tester) async {
    final semantics = tester.ensureSemantics();
    await scrollAndShowMenu(tester);
    await openMore(tester);
    final place = pixels(tester);
    await pick(tester, '書籍詳情');
    await run(tester, brief);
    expect(find.byType(BookDetailPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await run(tester, twoSeconds);
    expect(readerMenuAt(1), isTrue);
    expect(pixels(tester), place);
    await readerTap(tester);
    await expectMoving(tester);
    semantics.dispose();
  });

  testWidgets('面板開著時退到背景：自動捲動停下，回來關掉面板不會又開始', (tester) async {
    final semantics = tester.ensureSemantics();
    await scrollAndShowMenu(tester);
    await openMore(tester);
    await pick(tester, '換源');
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.binding.handlePopRoute();
    await run(tester, brief);
    expect(sheet, findsNothing);
    await expectStill(tester, '已經停下');
    await readerTap(tester);
    expect(find.byTooltip('開始自動捲動'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('漫畫偏好開著時照樣捲，邊調速度邊看', (tester) async {
    final semantics = tester.ensureSemantics();
    await scrollAndShowMenu(tester);
    await tester.tap(find.text('漫畫偏好').hitTestable());
    await run(tester, brief);
    expect(sheet, findsOneWidget);
    await expectMoving(tester);
    semantics.dispose();
  });
}
