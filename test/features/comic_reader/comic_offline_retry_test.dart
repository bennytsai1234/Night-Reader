// 漫畫因為手機沒有網路載不到：整本、一話、一張圖各自說明，連上後只重試
// 畫面上的那一處一次。
import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/comic_reader/comic_page_view.dart';
import 'package:night_reader/features/comic_reader/comic_reader_page.dart';
import 'package:night_reader/features/comic_reader/comic_strip_view.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/device_network.dart';
import '../../support/real_work.dart';
import 'comic_test_pages.dart';

/// 沒有網路時，還沒下載的都連不上。
class _Source extends FakeComicSource {
  _Source({this.reachable = true});

  bool reachable;

  /// 已經下載好的話。
  final Set<int> downloaded = {};
  final List<(int, String)> requestedPages = [];

  void _connect(int chapter) {
    if (reachable || downloaded.contains(chapter)) return;
    throw unreachable(RequestOptions(path: 'https://comic.test/$chapter'));
  }

  @override
  Future<List<ComicPage>> pagesOf(int chapterIndex) async {
    final pages = await super.pagesOf(chapterIndex);
    _connect(chapterIndex);
    return pages;
  }

  @override
  Future<Uint8List> bytesOf(
    int chapterIndex,
    ComicPage page, {
    bool refresh = false,
  }) async {
    requestedPages.add((chapterIndex, page.name));
    _connect(chapterIndex);
    return super.bytesOf(chapterIndex, page, refresh: refresh);
  }
}

void main() {
  test('一般失敗的原因：中文照用，連線錯誤與英文原文換成中文', () {
    expect(
      ComicLoadError.describe(unreachable(RequestOptions(path: '/1'))),
      '網路連線失敗',
    );
    expect(ComicLoadError.describe(TimeoutException('slow')), '連線逾時');
    expect(
      ComicLoadError.describe(const FormatException('這一話的正文裡沒有圖')),
      '這一話的正文裡沒有圖',
    );
    expect(ComicLoadError.describe(StateError('這一話沒有這張圖')), '這一話沒有這張圖');
  });

  late AppDatabase db;
  late FakeDeviceNetwork phone;
  final book = Book(
    bookUrl: 'https://comic.test/book/1',
    origin: 'https://comic.test',
    name: '夜行漫畫',
    type: 2,
    isInBookshelf: true,
  );
  final chapters = [
    for (var i = 0; i < 6; i++)
      BookChapter(
        url: 'https://comic.test/book/1/$i',
        title: '第${i + 1}話',
        bookUrl: book.bookUrl,
        index: i,
      ),
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await getIt<BookDao>().upsert(book);
    await getIt<BookSourceDao>().upsert(
      BookSource(bookSourceUrl: book.origin, bookSourceName: '夜行書源'),
    );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> settle(WidgetTester tester, [int rounds = 12]) async {
    for (var i = 0; i < rounds; i++) {
      await waitForRealWork(
        tester,
        // 沒有圖時等的是連書源與資料庫，看不出做完了沒，照上限等。
        () => comicPagesBuilt() && comicImagesSettled(),
        limit: const Duration(milliseconds: 15),
      );
      await tester.pump(const Duration(milliseconds: 300));
    }
  }

  Future<void> open(
    WidgetTester tester, {
    required bool? online,
    _Source? source,
    List<BookChapter>? toc,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    phone = FakeDeviceNetwork(online: online);
    await tester.pumpWidget(
      MaterialApp(
        home: ComicReaderPage(
          book: book.copyWith(),
          initialChapters: toc ?? chapters,
          pageSource: source,
        ),
      ),
    );
    await settle(tester, 24);
  }

  testWidgets('整本打不開：連上後自己重開，仍失敗照一般失敗', (tester) async {
    final site = FakeWebsite(reachable: false);
    await tester.runAsync(site.install);
    await open(tester, online: false, toc: const []);
    expect(find.text(offlineTitle), findsOneWidget);
    expect(find.text(offlineHint), findsOneWidget);
    expect(find.text('打不開這本漫畫'), findsNothing);
    final before = site.requests;
    await phone.change(true);
    await settle(tester, 24);
    expect(site.requests, greaterThan(before));
    expect(find.text('打不開這本漫畫'), findsOneWidget);
    final after = site.requests;
    await phone.change(false);
    await settle(tester);
    await phone.change(true);
    await settle(tester);
    expect(site.requests, after);
    await tester.pumpWidget(const SizedBox());
    expect(phone.calls.last, 'unwatch');
  });

  testWidgets('書源接住連線失敗、只回空的目錄：一樣說沒有網路', (tester) async {
    await tester.runAsync(FakeWebsite().install);
    await open(tester, online: false, toc: const []);
    expect(find.text(offlineTitle), findsOneWidget);
  });

  testWidgets('這一話載不到：連上後只重試這一話，不重試別話', (tester) async {
    final source = _Source(reachable: false);
    await open(tester, online: false, source: source);
    expect(find.text(offlineNotice), findsOneWidget);
    expect(source.requestedChapters, [0]);
    source.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(find.text(offlineNotice), findsNothing);
    expect(source.requestedChapters.take(2), [0, 0]);
    expect(source.requestedChapters.where((c) => c == 0), hasLength(2));
  });

  testWidgets('連上後這一話仍載不到：寫原因，不再自動重試', (tester) async {
    final source = _Source(reachable: false);
    await open(tester, online: false, source: source);
    await phone.change(true);
    await settle(tester);
    expect(find.text(offlineNotice), findsNothing);
    expect(find.text('網路連線失敗'), findsOneWidget);
    expect(find.text('重試'), findsOneWidget);
    expect(source.requestedChapters, [0, 0]);
    for (final online in [false, true, false, true]) {
      await phone.change(online);
      await settle(tester, 6);
    }
    expect(source.requestedChapters, [0, 0]);
  });

  testWidgets('讀到一半斷網：眼前載不到的圖連上後接回來', (tester) async {
    final source = _Source();
    await open(tester, online: true, source: source);
    source.reachable = false;
    await phone.change(false);
    // 甩過已經預先載好的那一段，停在還沒載的圖上。
    final position = tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(ComicStripView),
            matching: find.byType(Scrollable),
          ),
        )
        .position;
    for (var i = 0; i < 40 && find.text(offlineTitle).evaluate().isEmpty; i++) {
      position.jumpTo(
        (position.pixels + 600).clamp(0, position.maxScrollExtent),
      );
      await settle(tester, 2);
    }
    expect(find.text(offlineTitle), findsWidgets);
    expect(find.text('這張圖載不到'), findsNothing);
    final asked = source.requestedPages.length;
    source.reachable = true;
    await phone.change(true);
    await settle(tester);
    expect(source.requestedPages.length, greaterThan(asked));
    expect(find.text(offlineTitle), findsNothing);
  });

  testWidgets('已下載的話沒有網路照樣看', (tester) async {
    final source = _Source(reachable: false)..downloaded.add(0);
    await open(tester, online: false, source: source);
    expect(find.text(offlineNotice), findsNothing);
    expect(find.text(offlineTitle), findsNothing);
    expect(source.requestedPages, isNotEmpty);
  });

  testWidgets('有網路但網站壞掉：寫原因，不說沒有網路', (tester) async {
    final source = _Source(reachable: false);
    await open(tester, online: true, source: source);
    expect(find.text(offlineNotice), findsNothing);
    expect(find.text('重試'), findsOneWidget);
    await settle(tester);
    expect(source.requestedChapters, [0]);
  });
}
