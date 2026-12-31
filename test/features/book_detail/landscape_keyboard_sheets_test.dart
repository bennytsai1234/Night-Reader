import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/features/book_detail/change_cover_sheet.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_change_source_item.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/features/book_detail/widgets/cover/cover_grid_item.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';
import '../../support/cover_site.dart';
import '../../support/large_text.dart' show AndroidLargestTextScaler;
import '../../support/opener.dart';
import '../../support/picture_bytes.dart';
import '../../support/tap_reach.dart';
import 'change_source_sites.dart';

/// 手機橫拿或字放到最大時叫出鍵盤，換源與換封面仍看得到輸入框、捲得到結果。

const _count = 8;

class _Sites extends BookSourceService with ChapterListSites {
  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) async => [
    SearchBook(
      bookUrl: '${source.bookSourceUrl}/book',
      name: '夜雨聽書',
      author: '沈知秋',
      origin: source.bookSourceUrl,
      originName: source.bookSourceName,
      originOrder: source.customOrder,
    ),
  ];
}

void main() {
  final book = Book(
    bookUrl: 'https://mine.example/book',
    origin: 'https://mine.example',
    name: '夜雨聽書',
    author: '沈知秋',
  );

  late AppDatabase db;

  /// 換源選了哪個書源。
  String? picked;
  late Directory dir;

  setUpAll(loadChineseDictionary);

  setUp(() async {
    picked = null;
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dir = Directory.systemTemp.createTempSync('nr_landscape_sheets_');
  });

  tearDown(() async {
    ChangeSourceSheet.createProvider = null;
    dir.deleteSync(recursive: true);
    await db.close();
    await GetIt.instance.reset();
  });

  /// 橫拿時系統狀態列照樣佔掉最上面這一截。
  const statusBar = 24.0;

  void screen(WidgetTester tester, Size size) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1
      ..padding = const FakeViewPadding(top: statusBar)
      ..viewPadding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
  }

  /// 叫出 [height] 高的鍵盤。
  Future<void> keyboard(WidgetTester tester, double height) async {
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// 讓資料庫、搜尋回來並畫出來。
  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue);
  }

  Future<BookDetailChangeSourceProvider> openSourceSheet(
    WidgetTester tester, {
    TextScaler? textScaler,
    bool grouped = false,
  }) async {
    final provider = await tester.runAsync(() async {
      final sourceDao = BookSourceDao(db);
      for (var i = 0; i < _count; i++) {
        await sourceDao.upsert(
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: grouped && i >= 6 ? '別站$i' : '書源$i',
            bookSourceGroup: grouped ? (i == 0 ? '少量' : '一般') : null,
            customOrder: i,
          ),
        );
      }
      return BookDetailChangeSourceProvider(
        book,
        service: _Sites(),
        sourceDao: sourceDao,
        searchBookDao: SearchBookDao(db),
        bookDao: BookDao(db),
      );
    });
    ChangeSourceSheet.createProvider = (_) => provider!;
    await pumpOpener(
      tester,
      (context) => AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: ChangeSourceSheet(
            book: book,
            onSelectSource: (source, _) async {
              picked = source.origin;
              return (success: false, message: '');
            },
          ),
        ),
      ),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await settle(tester, () => !provider!.isSearching);
    await tester.pump(const Duration(seconds: 1));
    return provider!;
  }

  Future<void> openCoverSheet(WidgetTester tester) async {
    const origin = 'https://cover.example';
    final site = CoverSite(dir);
    BookCoverWidget.forgetFailedCovers();
    SourceCoverLoader.clearSourcesForTest();
    imageCache
      ..clear()
      ..clearLiveImages();
    CachedNetworkImageProvider.defaultCacheManager = site;
    await tester.runAsync(() async {
      final png = await solidPng(3, 4);
      final sourceDao = BookSourceDao(db);
      GetIt.instance
        ..registerSingleton<BookSourceDao>(sourceDao)
        ..registerSingleton<SearchBookDao>(SearchBookDao(db));
      await sourceDao.upsert(CoverSite.source(origin));
      for (var i = 0; i < _count; i++) {
        site.images[(url: '$origin/$i.jpg', origin: origin)] = png;
        await SearchBookDao(db).upsert(
          SearchBook(
            bookUrl: '$origin/book$i',
            name: book.name,
            author: book.author,
            coverUrl: '$origin/$i.jpg',
            origin: origin,
            originName: '封面站$i',
          ),
        );
      }
    });
    await pumpOpener(
      tester,
      (context) => AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) =>
            ChangeCoverSheet(bookName: book.name, author: book.author),
      ),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await settle(
      tester,
      () => find.byType(CoverGridItem).evaluate().length > 1,
    );
    await tester.pump(const Duration(seconds: 1));
  }

  /// [finder] 整個在鍵盤上方、畫面裡。
  bool visible(WidgetTester tester, Finder finder, double bottom) {
    if (finder.evaluate().isEmpty) return false;
    final rect = tester.getRect(finder);
    return rect.top >= statusBar &&
        rect.bottom <= bottom &&
        finder.hitTestable(at: Alignment.center).evaluate().isNotEmpty;
  }

  /// 在清單上往上拖，直到 [target] 的下緣露出來、點得到。橫拿的封面格比面板
  /// 還高，看不到整張。
  Future<void> scrollTo(
    WidgetTester tester,
    Finder target,
    double bottom,
  ) async {
    bool reached() =>
        target.hitTestable(at: const Alignment(0, 0.9)).evaluate().isNotEmpty &&
        tester.getRect(target).bottom <= bottom;
    for (var i = 0; i < 60 && !reached(); i++) {
      final list = tester.getRect(find.byType(CustomScrollView));
      await tester.dragFrom(
        Offset(list.center.dx, math.min(list.bottom, bottom) - 8),
        const Offset(0, -60),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(reached(), isTrue);
  }

  final lastSource = find.byWidgetPredicate(
    (w) =>
        w is BookDetailChangeSourceItem &&
        w.searchBook.origin == 'https://s${_count - 1}.example',
  );
  final lastCover = find.byWidgetPredicate(
    (w) =>
        w is CoverGridItem &&
        (w.result.book as SearchBook).originName == '封面站${_count - 1}',
  );

  for (final height in [200.0, 230.0]) {
    final bottom = 390 - height;

    for (final (name, open, last) in [
      ('換源', openSourceSheet, lastSource),
      ('換封面', openCoverSheet, lastCover),
    ]) {
      testWidgets('$name：橫拿、鍵盤 $height 時看得到輸入框、捲得到結果', (tester) async {
        screen(tester, const Size(844, 390));
        await open(tester);
        final field = find.byType(TextField);
        await tester.tap(field, warnIfMissed: false);
        await tester.pump();
        await keyboard(tester, height);

        expect(tester.takeException(), isNull);
        expect(visible(tester, field, bottom), isTrue);
        final editable = tester.widget<EditableText>(find.byType(EditableText));
        expect(editable.focusNode.hasFocus, isTrue);

        await scrollTo(tester, last, bottom);
        expect(tester.takeException(), isNull);
        expect(visible(tester, field, bottom), isTrue);

        // 收起鍵盤照樣排得下。
        await keyboard(tester, 0);
        expect(tester.takeException(), isNull);
        expect(visible(tester, field, 390), isTrue);
      });
    }
  }

  for (final height in [200.0, 230.0]) {
    for (final (name, open) in [
      ('換源', openSourceSheet),
      ('換封面', openCoverSheet),
    ]) {
      testWidgets('$name：直拿開著鍵盤轉橫拿、鍵盤 $height 時輸入框不被遮，轉回直拿清單還在開頭', (
        tester,
      ) async {
        screen(tester, const Size(390, 844));
        await open(tester);
        final field = find.byType(TextField);
        await tester.tap(field, warnIfMissed: false);
        await tester.pump();
        await keyboard(tester, 336);
        final list = find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first;

        tester.view.physicalSize = const Size(844, 390);
        await keyboard(tester, height);
        expect(tester.takeException(), isNull);
        expect(visible(tester, field, 390 - height), isTrue);
        final editable = tester.widget<EditableText>(find.byType(EditableText));
        expect(editable.focusNode.hasFocus, isTrue);

        tester.view.physicalSize = const Size(390, 844);
        await keyboard(tester, 336);
        expect(visible(tester, field, 844 - 336), isTrue);
        expect(tester.state<ScrollableState>(list).position.pixels, 0);
      });
    }
  }

  for (final (name, open, last) in [
    ('換源', openSourceSheet, lastSource),
    ('換封面', openCoverSheet, lastCover),
  ]) {
    for (final height in [300.0, 0.0]) {
      testWidgets('$name：小手機、最大字級、鍵盤 $height 時捲得到結果', (tester) async {
        screen(tester, const Size(360, 640));
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(tester);
        final field = find.byType(TextField);
        await tester.tap(field, warnIfMissed: false);
        await tester.pump();
        await keyboard(tester, height);
        final bottom = 640 - height;

        expect(tester.takeException(), isNull);
        expect(visible(tester, field, bottom), isTrue);
        await scrollTo(tester, last, bottom);
        expect(tester.takeException(), isNull);
        expect(visible(tester, field, bottom), isTrue);
      });
    }
  }

  testWidgets('換源：橫拿沒開鍵盤時也捲得到結果', (tester) async {
    screen(tester, const Size(844, 390));
    await openSourceSheet(tester);
    await scrollTo(tester, lastSource, 390);
    final field = find.byType(TextField);
    expect(visible(tester, field, 390), isTrue);
    // 停在頂端的篩選框照樣有 44 高點得到。
    final rect = tester.getRect(field);
    final far = reach(tester, rect, field);
    expect(far.top + rect.height + far.bottom, greaterThanOrEqualTo(43.5));
  });

  testWidgets('換封面：小手機直拿叫出鍵盤時版面照舊', (tester) async {
    screen(tester, const Size(360, 640));
    await openCoverSheet(tester);
    await keyboard(tester, 300);
    expect(tester.takeException(), isNull);
    // 面板佔鍵盤上方的八成，頁首固定在清單外。
    expect(tester.getSize(find.byType(ChangeCoverSheet)).height, 272);
    expect(
      find.ancestor(
        of: find.text('更換封面'),
        matching: find.byType(CustomScrollView),
      ),
      findsNothing,
    );
  });

  for (final (name, open, title, last) in [
    ('換源', openSourceSheet, '更換來源', lastSource),
    ('換封面', openCoverSheet, '更換封面', lastCover),
  ]) {
    testWidgets('$name：直拿叫出鍵盤時頁首固定，只捲結果', (tester) async {
      screen(tester, const Size(390, 844));
      await open(tester);
      await keyboard(tester, 336);
      expect(tester.takeException(), isNull);
      final header = tester.getRect(find.text(title));
      final field = tester.getRect(find.byType(TextField));
      for (var i = 0; i < 30 && last.hitTestable().evaluate().isEmpty; i++) {
        await tester.dragFrom(const Offset(195, 420), const Offset(0, -80));
        await tester.pump(const Duration(milliseconds: 300));
      }
      expect(last.hitTestable(), findsOneWidget);
      expect(tester.getRect(find.text(title)), header);
      expect(tester.getRect(find.byType(TextField)), field);
    });
  }

  for (final (name, open) in [
    ('換封面', openCoverSheet),
    ('換源', openSourceSheet),
  ]) {
    for (final height in [340.0, 350.0]) {
      testWidgets('$name：轉橫拿的第一格鍵盤還是直拿的 $height，下一格輸入框就回到畫面、'
          '還在輸入', (tester) async {
        screen(tester, const Size(360, 800));
        await open(tester);
        await tester.tap(find.byType(TextField));
        await tester.pump();
        await keyboard(tester, height);
        tester.view
          ..physicalSize = const Size(800, 360)
          ..viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
        tester.view.viewInsets = const FakeViewPadding(bottom: 230);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull);
        final field = find.byType(TextField);
        expect(visible(tester, field, 360 - 230), isTrue);
        expect(
          tester
              .widget<EditableText>(find.byType(EditableText))
              .focusNode
              .hasFocus,
          isTrue,
        );
      });
    }
  }

  group('換源：版面換來換去時', () {
    const portrait = Size(390, 844);
    const landscape = Size(844, 390);

    /// 換到 [size]，鍵盤依序是 [heights]，一格一個；每一格都照 [each] 看，
    /// 最後停穩。
    Future<void> turn(
      WidgetTester tester,
      Size size,
      List<double> heights, {
      void Function(double height)? each,
    }) async {
      tester.view.physicalSize = size;
      for (final height in heights) {
        tester.view.viewInsets = FakeViewPadding(bottom: height);
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.takeException(), isNull, reason: '鍵盤 $height');
        each?.call(height);
      }
      await tester.pump(const Duration(milliseconds: 300));
    }

    Finder rowOf(int source) => find.byWidgetPredicate(
      (w) =>
          w is BookDetailChangeSourceItem &&
          w.searchBook.origin == 'https://s$source.example',
    );

    /// 露在篩選框（或清單上緣）下面的結果，由上往下是哪幾個書源與上緣。
    Map<int, double> shownRows(WidgetTester tester) {
      final list = tester.getRect(find.byType(CustomScrollView));
      final field = tester.getRect(find.byType(TextField));
      final top = math.max(
        list.top,
        math.min(field.bottom + AppGrouped.sectionGap, list.bottom),
      );
      final rows = {
        for (var i = 0; i < _count; i++)
          if (rowOf(i).evaluate().isNotEmpty) i: tester.getRect(rowOf(i)),
      }..removeWhere((_, r) => r.bottom <= top + 1 || r.top >= list.bottom);
      return {
        for (final MapEntry(:key, :value)
            in rows.entries.toList()
              ..sort((a, b) => a.value.top.compareTo(b.value.top)))
          key: value.top,
      };
    }

    double offset(WidgetTester tester) => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position
        .pixels;

    bool focused(WidgetTester tester) => tester
        // 剛轉成橫拿、鍵盤還是直拿的高度時，面板可能一點高度都沒有。
        .widget<EditableText>(find.byType(EditableText, skipOffstage: false))
        .focusNode
        .hasFocus;

    Future<BookDetailChangeSourceProvider> openTyping(
      WidgetTester tester,
      Size size, {
      double keyboardHeight = 336,
    }) async {
      screen(tester, size);
      final provider = await openSourceSheet(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await keyboard(tester, keyboardHeight);
      return provider;
    }

    /// 往上拖結果 [distance]，放開後停住。
    Future<void> dragUp(WidgetTester tester, double distance) async {
      final list = tester.getRect(find.byType(CustomScrollView));
      final finger = await tester.startGesture(
        Offset(list.center.dx, list.bottom - 8),
      );
      for (var moved = 0.0; moved < distance; moved += 10) {
        await finger.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pump(const Duration(milliseconds: 200));
      await finger.up();
      await tester.pump(const Duration(milliseconds: 300));
    }

    for (final (name, heights) in [
      ('分兩段升起', [200.0, 230.0]),
      ('先留著直拿的高度再變矮', [336.0, 300.0, 230.0]),
      ('從 0 逐格升起', [for (var h = 0.0; h <= 230; h += 23) h]),
    ]) {
      for (final scrolled in [false, true]) {
        testWidgets('轉橫拿時鍵盤$name，轉回直拿清單${scrolled ? '停在原來那一筆' : '還在開頭'}，'
            '來回三次都一樣', (tester) async {
          await openTyping(tester, portrait);
          if (scrolled) {
            await dragUp(tester, 120);
            await tester.tap(find.byType(TextField));
            await keyboard(tester, 336);
          }
          final before = shownRows(tester);
          expect(before, isNotEmpty);
          for (var round = 0; round < 3; round++) {
            await turn(
              tester,
              landscape,
              heights,
              each: (_) => expect(focused(tester), isTrue),
            );
            expect(visible(tester, find.byType(TextField), 390 - 230), isTrue);
            // 換回來的第一格就在對的位置，不先閃一格錯的。
            await turn(tester, portrait, [
              336,
            ], each: (_) => expect(shownRows(tester), before));
            expect(shownRows(tester), before, reason: '第 $round 次');
          }
        });
      }
    }

    testWidgets('轉橫拿期間搜尋結果更新，轉回直拿清單還在開頭', (tester) async {
      final provider = await openTyping(tester, portrait);
      final top = shownRows(tester).values.first;
      await turn(tester, landscape, [200, 230]);
      // 重新搜尋：結果先清空，再一筆一筆回來。
      unawaited(provider.refreshSearch());
      expect(provider.filteredResults, isEmpty);
      await tester.pump(const Duration(milliseconds: 16));
      expect(visible(tester, find.byType(TextField), 390 - 230), isTrue);
      await settle(tester, () => !provider.isSearching);
      expect(provider.filteredResults, hasLength(_count));
      expect(visible(tester, find.byType(TextField), 390 - 230), isTrue);
      await turn(tester, portrait, [336]);
      expect(shownRows(tester).values.first, top);
    });

    testWidgets('橫拿開鍵盤自動捲到篩選框，收鍵盤留在原地，轉回直拿回到開頭；拖過就接著看', (tester) async {
      screen(tester, landscape);
      await openSourceSheet(tester);
      for (final drag in [false, true]) {
        await tester.tap(find.byType(TextField));
        await tester.pump();
        for (final height in [100.0, 200.0, 230.0]) {
          await keyboard(tester, height);
        }
        expect(offset(tester), greaterThan(0));
        expect(visible(tester, find.byType(TextField), 390 - 230), isTrue);
        if (drag) await dragUp(tester, 330);
        final kept = offset(tester);
        for (var height = 230.0; height >= 0; height -= 23) {
          tester.view.viewInsets = FakeViewPadding(bottom: height);
          await tester.pump(const Duration(milliseconds: 16));
          expect(offset(tester), kept, reason: '鍵盤 $height');
          expect(visible(tester, find.byType(TextField), 390 - height), isTrue);
        }
        final seen = shownRows(tester).keys.firstOrNull;
        await turn(tester, portrait, [0]);
        if (drag) {
          expect(shownRows(tester).keys.first, seen);
        } else {
          expect(offset(tester), 0);
          await turn(tester, landscape, [0]);
        }
      }
    });

    for (final (name, size) in [
      ('直拿轉橫拿', portrait),
      ('橫拿轉直拿', landscape),
      ('字放大的小手機', const Size(360, 720)),
    ]) {
      testWidgets('$name：清單還在滑就轉向，停穩後轉過去再轉回來，停在同一個地方', (tester) async {
        if (name == '字放大的小手機') {
          tester.platformDispatcher.textScaleFactorTestValue = 2;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        }
        screen(tester, size);
        await openSourceSheet(tester);
        final list = tester.getRect(find.byType(CustomScrollView));
        await tester.flingFrom(
          list.bottomCenter - const Offset(0, 25),
          const Offset(0, -100),
          1200,
        );
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        final moving = offset(tester);
        expect(moving, greaterThan(0));
        var turned = 0.0;
        await turn(tester, size.flipped, [
          0,
        ], each: (_) => turned = offset(tester));
        await tester.pumpAndSettle();
        final stopped = offset(tester);
        expect(stopped, greaterThan(turned));
        await turn(tester, size, [0]);
        await tester.pumpAndSettle();
        await turn(tester, size.flipped, [0]);
        expect(offset(tester), closeTo(stopped, 0.5));
      });
    }

    testWidgets('讀屏把別筆結果捲出來、直接捲到某個位置，都算讀者捲的', (tester) async {
      for (final byRow in [true, false]) {
        await openTyping(tester, portrait);
        await turn(tester, landscape, [200, 230]);
        if (byRow) {
          tester
              .renderObject(
                find
                    .byType(BookDetailChangeSourceItem, skipOffstage: false)
                    .last,
              )
              .showOnScreen();
        } else {
          tester
              .state<ScrollableState>(
                find
                    .descendant(
                      of: find.byType(CustomScrollView),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              )
              .position
              .jumpTo(600);
        }
        await tester.pump();
        final kept = offset(tester);
        expect(kept, greaterThan(100));
        await turn(tester, portrait, [336]);
        await turn(tester, landscape, [230]);
        expect(offset(tester), closeTo(kept, 0.5), reason: '捲到某一筆：$byRow');
        tester.state<NavigatorState>(find.byType(Navigator)).pop();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
      }
    });

    for (final (size, look, scaler, height) in [
      (const Size(360, 640), '1.5 倍', const TextScaler.linear(1.5), 280.0),
      (const Size(360, 720), '1.5 倍', const TextScaler.linear(1.5), 300.0),
      (
        const Size(390, 844),
        'Android 最大',
        const AndroidLargestTextScaler(),
        320.0,
      ),
      (
        const Size(412, 915),
        'Android 最大',
        const AndroidLargestTextScaler(),
        350.0,
      ),
    ]) {
      for (final (how, steps) in [('一次到位', 1), ('逐格升起', 18)]) {
        /// 還沒捲時的第一筆、整份清單的最後一筆。
        late int top;
        late int end;

        /// 捲 [times] 次、點看得見的篩選框、開關鍵盤；[each] 看每一格。回傳點
        /// 之前看得到的結果，由上往下。
        Future<List<int>> run(
          WidgetTester tester,
          int times, {
          required void Function(List<int> before, double height) each,
        }) async {
          screen(tester, size);
          final provider = await openSourceSheet(tester, textScaler: scaler);
          // 測試的字型比較寬，狀態字換成好幾行會把結果擠出畫面。
          provider
            ..status = '完成'
            ..applyFilter('');
          await tester.pump();
          top = shownRows(tester).keys.first;
          end = int.parse(
            RegExp(r'\d+')
                .firstMatch(provider.filteredResults.last.origin)![0]!,
          );
          for (var i = 0; i < times; i++) {
            await dragUp(tester, 80);
          }
          final before = shownRows(tester).keys.toList();
          expect(offset(tester), greaterThan(50));
          expect(visible(tester, find.byType(TextField), size.height), isTrue);
          await tester.tap(find.byType(TextField));
          await tester.pump();
          final rise = [for (var i = 1; i <= steps; i++) height * i / steps];
          await turn(
            tester,
            size,
            [...rise, ...rise.reversed.skip(1), 0],
            each: (h) {
              expect(focused(tester), isTrue, reason: '鍵盤 $h');
              expect(
                visible(tester, find.byType(TextField), size.height - h),
                isTrue,
                reason: '鍵盤 $h',
              );
              each(before, h);
            },
          );
          return before;
        }

        final name =
            '${size.width.toInt()}×${size.height.toInt()}、$look字級、鍵盤$how';

        testWidgets('$name：捲到中段再點看得見的篩選框，不改字就收鍵盤，結果一直是同一筆', (tester) async {
          final before = await run(
            tester,
            5,
            each: (before, h) => expect(
              shownRows(tester).keys.firstOrNull,
              before.first,
              reason: '鍵盤 $h',
            ),
          );
          // 要真的在中段：開頭那筆已經捲掉，最後一筆還沒出現。
          expect(before, isNot(contains(top)));
          expect(before, isNot(contains(end)));
          expect(shownRows(tester).keys.first, before.first);
        });

        testWidgets('$name：捲到尾端再點篩選框不跳回第一筆，收鍵盤後最後一筆貼齊底部', (tester) async {
          await run(
            tester,
            16,
            each: (_, h) => expect(
              shownRows(tester).keys,
              isNot(contains(top)),
              reason: '鍵盤 $h',
            ),
          );
          final list = tester.getRect(find.byType(CustomScrollView));
          final last = rowOf(end);
          expect(visible(tester, last, size.height), isTrue);
          expect(
            list.bottom - tester.getRect(last).bottom,
            inInclusiveRange(0, 40),
          );
          await tester.tap(last);
          await settle(tester, () => picked != null);
          expect(picked, 'https://s$end.example');
        });
      }
    }

    for (final (size, height) in [
      (portrait, 336.0),
      (const Size(360, 720), 300.0),
    ]) {
      testWidgets('${size.width.toInt()}×${size.height.toInt()}：捲到底、打字、收鍵盤後'
          '點只有一筆的分組，那一筆直接看得到、點得到', (tester) async {
        screen(tester, size);
        final provider = await openSourceSheet(tester, grouped: true);
        for (var i = 0; i < 16; i++) {
          await dragUp(tester, 80);
        }
        await tester.tap(find.byType(TextField));
        await tester.pump();
        await turn(tester, size, [
          for (var i = 1; i <= 16; i++) height * i / 16,
        ]);
        await tester.enterText(find.byType(TextField), '書源');
        await tester.pumpAndSettle();
        expect(provider.filteredResults, hasLength(6));
        await turn(tester, size, [
          for (var i = 15; i >= 0; i--) height * i / 16,
        ]);
        await tester.tap(find.textContaining('少量'));
        await settle(
          tester,
          () => !provider.isSearching && provider.filteredResults.length == 1,
        );
        await tester.pumpAndSettle();
        expect(visible(tester, rowOf(0), size.height), isTrue);
        await tester.tap(rowOf(0));
        await settle(tester, () => picked != null);
        expect(picked, 'https://s0.example');
      });
    }

    for (final (size, height) in [
      (const Size(720, 320), 230.0),
      (const Size(800, 360), 280.0),
    ]) {
      for (final (text, count) in [('書源1', 1), ('沒有這個', 0)]) {
        testWidgets('橫拿 ${size.width.toInt()}×${size.height.toInt()}：捲到底、篩到剩 '
            '$count 筆、收鍵盤，結果或提示沒有被篩選框擋住', (tester) async {
          screen(tester, size);
          final provider = await openSourceSheet(tester);
          for (var i = 0; i < 12; i++) {
            await dragUp(tester, 80);
          }
          await tester.tap(find.byType(TextField));
          await tester.pump();
          await turn(tester, size, [
            for (var i = 1; i <= 16; i++) height * i / 16,
          ]);
          await tester.enterText(find.byType(TextField), text);
          await tester.pumpAndSettle();
          expect(provider.filteredResults, hasLength(count));
          await turn(tester, size, [
            for (var i = 15; i >= 0; i--) height * i / 16,
          ]);
          await tester.pumpAndSettle();
          final shown = count == 0 ? find.textContaining('沒有符合') : rowOf(1);
          expect(
            tester.getRect(shown).top,
            greaterThanOrEqualTo(tester.getRect(find.byType(TextField)).bottom),
          );
          expect(shown.hitTestable(), findsOneWidget);
        });
      }
    }

    testWidgets('篩選框被鍵盤遮住時，再打字會露出來；手指按著清單時不捲', (tester) async {
      screen(tester, landscape);
      await openSourceSheet(tester);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await keyboard(tester, 230);
      void hide() => tester
          .state<ScrollableState>(
            find
                .descendant(
                  of: find.byType(CustomScrollView),
                  matching: find.byType(Scrollable),
                )
                .first,
          )
          .position
          .jumpTo(0);
      hide();
      await tester.pump();
      expect(visible(tester, find.byType(TextField), 390 - 230), isFalse);
      await tester.enterText(find.byType(TextField), '書源');
      await tester.pumpAndSettle();
      expect(visible(tester, find.byType(TextField), 390 - 230), isTrue);

      hide();
      await tester.pump();
      final list = tester.getRect(find.byType(CustomScrollView));
      final finger = await tester.startGesture(
        list.bottomCenter - const Offset(0, 8),
      );
      await tester.pump();
      tester.renderObject(find.byType(EditableText)).showOnScreen();
      await tester.pump();
      expect(offset(tester), 0);
      await finger.up();
    });

    testWidgets('橫拿改了篩選字，還在捲到游標就轉回直拿，不會再被推走', (tester) async {
      await openTyping(tester, const Size(360, 640), keyboardHeight: 330);
      for (final frames in [0, 1, 3, 5]) {
        await turn(tester, const Size(640, 360), [230]);
        await dragUp(tester, 330);
        await tester.tap(find.byType(TextField));
        await tester.enterText(
          find.byType(TextField),
          // 每次都換一個字，仍留著全部的結果。
          ['書', '源', '書源', '沈'][const [0, 1, 3, 5].indexOf(frames)],
        );
        for (var i = 0; i < frames; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await turn(tester, const Size(360, 640), [
          330,
        ], each: (_) => expect(offset(tester), 0, reason: '$frames 格'));
        expect(offset(tester), 0, reason: '$frames 格');
      }
    });

    testWidgets('橫拿時改了篩選字，轉回直拿從結果的開頭看起', (tester) async {
      await openTyping(tester, portrait);
      await dragUp(tester, 120);
      await tester.tap(find.byType(TextField));
      await keyboard(tester, 336);
      for (final drag in [false, true]) {
        await turn(tester, landscape, [200, 230]);
        if (drag) await dragUp(tester, 330);
        await tester.enterText(find.byType(TextField), drag ? '書源1' : '書源');
        await tester.pump(const Duration(milliseconds: 300));
        await turn(tester, portrait, [336]);
        expect(offset(tester), 0, reason: '拖過：$drag');
      }
    });

    testWidgets('轉橫拿後自己拖過，轉回直拿接著看到的那一筆', (tester) async {
      await openTyping(tester, portrait);
      await turn(tester, landscape, [200, 230]);
      await dragUp(tester, 330);
      final seen = shownRows(tester);
      expect(seen, isNotEmpty);
      final covered =
          tester.getRect(find.byType(TextField)).bottom +
          AppGrouped.sectionGap -
          seen.values.first;
      await turn(tester, portrait, [336]);
      final after = shownRows(tester);
      expect(after.keys.first, seen.keys.first);
      final top = tester.getRect(find.byType(CustomScrollView)).top;
      final field = tester.getRect(find.byType(TextField));
      expect(field.bottom, lessThan(top));
      // 橫拿時那一筆被篩選框蓋住多少，直拿時就被清單上緣蓋住多少。
      expect(top - after.values.first, closeTo(covered, 0.5));
    });

    for (final (size, scale, height) in [
      (const Size(360, 720), 2.0, 300.0),
      (const Size(360, 640), 1.5, 300.0),
      (const Size(390, 844), 2.0, 380.0),
      (const Size(412, 915), 2.0, 320.0),
      (const Size(360, 640), 1.0, 330.0),
    ]) {
      final name = '${size.width.toInt()}×${size.height.toInt()}、字級 $scale';

      Future<BookDetailChangeSourceProvider> open(WidgetTester tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        screen(tester, size);
        final provider = await openSourceSheet(tester);
        expect(tester.takeException(), isNull, reason: '搜尋時');
        return provider;
      }

      testWidgets('$name：鍵盤逐格升起時，篩選框一直有焦點、看得到', (tester) async {
        await open(tester);
        await tester.tap(find.byType(TextField));
        await tester.pump();
        await turn(
          tester,
          size,
          [for (var h = 0.0; h <= height; h += 20) h],
          each: (h) {
            expect(focused(tester), isTrue, reason: '鍵盤 $h');
            expect(
              visible(tester, find.byType(TextField), size.height - h),
              isTrue,
              reason: '鍵盤 $h',
            );
          },
        );
      });

      /// 標題整個看得到、「重新搜尋」點得到。
      void expectHeader(WidgetTester tester, double bottom, String when) {
        expect(
          visible(tester, find.text('更換來源'), bottom),
          isTrue,
          reason: when,
        );
        expect(
          visible(tester, find.byTooltip('重新搜尋'), bottom),
          isTrue,
          reason: when,
        );
      }

      for (final (how, heights) in [
        ('分兩段升起', [200.0, 230.0]),
        ('直接到位', [230.0]),
        ('先留著直拿的高度', [height, 230.0]),
      ]) {
        testWidgets('$name：轉橫拿時鍵盤$how，轉回來與收鍵盤後都看得到頁首，'
            '來回三次都一樣', (tester) async {
          await open(tester);
          await tester.tap(find.byType(TextField));
          await tester.pump();
          await keyboard(tester, height);
          final before = offset(tester);
          expectHeader(tester, size.height - height, '轉之前');
          for (var round = 0; round < 3; round++) {
            await turn(
              tester,
              size.flipped,
              heights,
              each: (_) => expect(focused(tester), isTrue),
            );
            expect(
              visible(tester, find.byType(TextField), size.width - 230),
              isTrue,
            );
            // 換回來的第一格就在對的位置。
            await turn(tester, size, [
              height,
            ], each: (_) => expect(offset(tester), before));
            expect(offset(tester), before, reason: '第 $round 次');
            expectHeader(tester, size.height - height, '第 $round 次');
            expect(focused(tester), isTrue);
          }
          await keyboard(tester, 0);
          expect(offset(tester), before);
          expectHeader(tester, size.height, '收鍵盤後');

          // 橫拿時先收了鍵盤再轉回來也一樣。
          await keyboard(tester, height);
          await turn(tester, size.flipped, heights);
          await turn(tester, size.flipped, [100, 0]);
          await turn(tester, size, [0]);
          expect(offset(tester), before);
          expectHeader(tester, size.height, '橫拿收鍵盤後轉回');
        });
      }

      for (final (where, times) in [('中段', 2), ('尾端', 16)]) {
        testWidgets('$name：捲到$where，按住書源時鍵盤逐格收起，放開就換那個書源', (tester) async {
          // 測試的字型比較寬，狀態字換成好幾行會把結果擠出畫面。
          (await open(tester))
            ..status = '完成'
            ..applyFilter('');
          for (var i = 0; i < times; i++) {
            await dragUp(tester, 80);
          }
          await tester.tap(find.byType(TextField));
          await tester.pump();
          await turn(tester, size, [
            for (var i = 1; i <= 16; i++) height * i / 16,
          ]);
          final list = find.byType(CustomScrollView);
          final pressed = shownRows(tester).keys.last;
          final point = tester
              .getRect(rowOf(pressed))
              .intersect(tester.getRect(list))
              .center;
          final kept = offset(tester);
          final finger = await tester.startGesture(point);
          await tester.pump(const Duration(milliseconds: 16));
          expect(focused(tester), isFalse);
          await turn(
            tester,
            size,
            [for (var h = height; h > 0; h -= 2) h, 0],
            each: (h) {
              if (where == '中段') {
                expect(offset(tester), kept, reason: '鍵盤 $h');
                return;
              }
              // 清單變高就貼齊底部，上面多露出前面幾筆。
              final last = shownRows(tester).keys.last;
              expect(
                tester.getRect(list).bottom -
                    tester.getRect(rowOf(last)).bottom,
                lessThanOrEqualTo(40),
                reason: '鍵盤 $h',
              );
            },
          );
          await finger.up();
          await settle(tester, () => picked != null);
          expect(picked, 'https://s$pressed.example');
        });
      }

      testWidgets('$name：橫拿時拖過，轉回來接著看到的那一筆，收鍵盤也不拉回去', (tester) async {
        await open(tester);
        await tester.tap(find.byType(TextField));
        await tester.pump();
        await keyboard(tester, height);
        await turn(tester, size.flipped, [200, 230]);
        // 字最大時結果在很下面，拖到看得到為止。
        for (var i = 0; i < 20 && (i < 1 || shownRows(tester).isEmpty); i++) {
          await dragUp(tester, 200);
        }
        double covered() =>
            tester.getRect(find.byType(TextField)).bottom +
            AppGrouped.sectionGap -
            shownRows(tester).values.first;
        final seen = shownRows(tester).keys.first;
        final hidden = covered();
        await turn(tester, size, [height]);
        expect(shownRows(tester).keys.first, seen);
        expect(covered(), closeTo(hidden, 0.5));
        final kept = offset(tester);
        for (var h = height; h >= 0; h -= 30) {
          await keyboard(tester, h);
          expect(offset(tester), closeTo(kept, 0.01), reason: '鍵盤 $h');
        }
        await keyboard(tester, 0);
        expect(offset(tester), closeTo(kept, 0.01));
        expect(shownRows(tester).keys.first, seen);
      });

      testWidgets('$name：拖著結果時鍵盤逐格收起，版面不在手指下換掉', (tester) async {
        await open(tester);
        await tester.tap(find.byType(TextField));
        await tester.pump();
        await keyboard(tester, height);

        final field = find.byType(TextField);
        final list = find.byType(CustomScrollView);
        final box = tester.getRect(list);
        final finger = await tester.startGesture(
          Offset(box.center.dx, box.bottom - 20),
        );
        // 先拖起來，拖到看得到一筆結果。
        for (
          var i = 0;
          i < 8 ||
              i < 60 &&
                  !shownRows(tester).values.any((y) => y < box.bottom - 60);
          i++
        ) {
          await finger.moveBy(const Offset(0, -10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        var rows = shownRows(tester);
        expect(rows, isNotEmpty);
        var top = tester.getRect(list).top;
        var gap = tester.getRect(field).top - top;
        const drag = 4.0;
        for (var h = height; h >= 0; h -= 10) {
          tester.view.viewInsets = FakeViewPadding(bottom: h);
          await finger.moveBy(const Offset(0, -drag));
          await tester.pump(const Duration(milliseconds: 16));
          expect(tester.takeException(), isNull);
          final nowTop = tester.getRect(list).top;
          final nowGap = tester.getRect(field).top - nowTop;
          // 面板最多跟著鍵盤往下 10；篩選框在面板裡只跟著手指走、停在最上面。
          expect(nowTop - top, inInclusiveRange(0, 10), reason: '鍵盤 $h');
          expect(gap - nowGap, inInclusiveRange(-0.01, drag + 0.01));
          // 看得到的結果只跟著手指與面板移動，沒有換掉。
          final now = shownRows(tester);
          for (final MapEntry(:key, :value) in rows.entries) {
            if (now[key] case final y?) {
              expect(
                y - value - (nowTop - top),
                closeTo(-drag, 0.01),
                reason: '鍵盤 $h 書源$key',
              );
            } else {
              expect(
                value,
                lessThan(tester.getRect(field).bottom),
                reason: '鍵盤 $h 書源$key 不見了',
              );
            }
          }
          rows = now;
          top = nowTop;
          gap = nowGap;
        }
        await finger.up();
        await tester.pump(const Duration(milliseconds: 300));
      });
    }
  });
}
