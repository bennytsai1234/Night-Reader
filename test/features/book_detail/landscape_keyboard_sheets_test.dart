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
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';
import '../../support/cover_site.dart';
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
  late Directory dir;

  setUpAll(loadChineseDictionary);

  setUp(() async {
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

  Future<void> openSourceSheet(WidgetTester tester) async {
    final provider = await tester.runAsync(() async {
      final sourceDao = BookSourceDao(db);
      for (var i = 0; i < _count; i++) {
        await sourceDao.upsert(
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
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
        builder: (_) => ChangeSourceSheet(
          book: book,
          onSelectSource: (_, _) async => (success: false, message: ''),
        ),
      ),
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await settle(tester, () => !provider!.isSearching);
    await tester.pump(const Duration(seconds: 1));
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
}
