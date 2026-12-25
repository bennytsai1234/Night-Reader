import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import 'source_daos.dart';

class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.book);

  final Book book;

  @override
  Future<Book?> getByUrl(String url) async => book;

  @override
  Future<void> upsert(Book book) async {}

  @override
  Future<bool> saveCover(Book book, {required BookRevision revision}) async =>
      true;
}

/// 每本書的目錄都是 [toc]。
class FixedChapterDao extends Fake implements ChapterDao {
  FixedChapterDao(this.toc);

  final List<BookChapter> toc;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async => toc;
}

/// 加入書架時排的整本下載：這裡不下載。
class IdleDownloads implements DownloadService {
  @override
  Future<void> keepShelfBookDownloaded(
    String bookUrl, {
    bool hasNewChapters = false,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 把 GetIt 裡的 [T] 換成 [instance]。
void replaceSingleton<T extends Object>(T instance) {
  final getIt = GetIt.instance;
  if (getIt.isRegistered<T>()) getIt.unregister<T>();
  getIt.registerSingleton<T>(instance);
}

/// [bookUrl] 的 [count] 章：網址是 `書的網址/c序號`，章名「第 n 章」。
List<BookChapter> numberedChapters(String bookUrl, int count) => [
  for (var i = 0; i < count; i++)
    BookChapter(
      url: '$bookUrl/c$i',
      title: '第${i + 1}章',
      bookUrl: bookUrl,
      index: i,
    ),
];

/// 開一本三百章、讀到第 [current] 個（章名「第 current+1 章」）的書，
/// 捲到目錄：目錄組標題停在頁首下方，畫面上是開頭那十幾章。
Future<void> openDetailAtToc(
  WidgetTester tester, {
  required int current,
}) async {
  tester.view.physicalSize = const Size(1080, 2340);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  const bookUrl = 'https://s.example/book/1';
  final book = Book(
    bookUrl: bookUrl,
    origin: 'https://s.example',
    name: '夜讀測試書',
    author: '某作者',
    chapterIndex: current,
  )..isInBookshelf = true;
  replaceSingleton<BookDao>(_FakeBookDao(book));
  replaceSingleton<ChapterDao>(FixedChapterDao(numberedChapters(bookUrl, 300)));
  replaceSingleton<BookSourceDao>(SingleSourceDao(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: BookDetailPage(book: book),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('目錄'));
  await tester.pumpAndSettle();
}

/// 書籍詳情頁的捲動位置。
ScrollPosition detailPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;
