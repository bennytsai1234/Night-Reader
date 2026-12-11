// 書籍詳情的資料到了，骨架照新資料變形前，先在幾幀裡把新骨架要排的字排好
// （SliverSkeletonSwitcher.prepare），變形的那一幀不再排字（ADR 0095「由骨架層
// 裡面自己換上內容」、ADR 0096）。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_skeleton.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

class _BookDao extends Fake implements BookDao {
  _BookDao(this.stored);

  final Book stored;

  @override
  Future<Book?> getByUrl(String url) async => stored;

  @override
  Future<void> upsert(Book book) async {}

  @override
  Future<void> saveCover(Book book) async {}

  @override
  Future<void> saveStoredCover(Book book) async {}
}

/// 目錄等 [gate] 開了才讀到：資料到的那一刻由測試決定。
class _GatedChapterDao extends Fake implements ChapterDao {
  _GatedChapterDao(this.gate, this._chapters);

  final Completer<void> gate;
  final List<BookChapter> _chapters;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async {
    await gate.future;
    return List<BookChapter>.of(_chapters);
  }
}

class _NoSourceDao extends Fake implements BookSourceDao {
  @override
  Future<BookSource?> getByUrl(String url) async => null;
}

void main() {
  const bookUrl = 'https://s.example/book/1';

  void register<T extends Object>(T instance) {
    final getIt = GetIt.instance;
    if (getIt.isRegistered<T>()) getIt.unregister<T>();
    getIt.registerSingleton<T>(instance);
  }

  testWidgets('the frame the skeleton takes the loaded shape lays out no '
      'text: it was laid out in the frames before', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final book = Book(
      bookUrl: bookUrl,
      origin: 'https://s.example',
      originName: '測試書源',
      name: '夜讀測試書',
      author: '某作者',
      intro: '一段簡介。' * 20,
      totalChapterNum: 40,
    )..isInBookshelf = true;
    final gate = Completer<void>();
    register<BookDao>(_BookDao(book));
    register<ChapterDao>(
      _GatedChapterDao(gate, [
        for (var i = 0; i < 40; i++)
          BookChapter(
            url: '$bookUrl/$i',
            title: '第${i + 1}章　夜讀測試的章名',
            bookUrl: bookUrl,
            index: i,
          ),
      ]),
    );
    register<BookSourceDao>(_NoSourceDao());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: BookDetailPage(book: book),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    BookDetailSkeleton skeleton() =>
        tester.widget<BookDetailSkeleton>(find.byType(BookDetailSkeleton));
    expect(skeleton().loaded, isNull, reason: '目錄還沒讀到，骨架照進頁時的書');

    gate.complete();
    final before = GroupedItemShape.debugParagraphLayouts;
    var prepared = 0;
    for (var frame = 0; frame < 120; frame++) {
      final start = GroupedItemShape.debugParagraphLayouts;
      await tester.pump(const Duration(milliseconds: 16));
      final laidOut = GroupedItemShape.debugParagraphLayouts - start;
      if (find.byType(BookDetailSkeleton).evaluate().isNotEmpty &&
          skeleton().loaded != null) {
        expect(laidOut, 0, reason: '變形的那一幀取用排好的字');
        prepared = start - before;
        break;
      }
    }
    expect(prepared, greaterThan(16), reason: '簡介與 16 列目錄先排好了');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
