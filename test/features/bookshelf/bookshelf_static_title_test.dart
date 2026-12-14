import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.shelf);

  final List<Book> shelf;

  @override
  Future<List<Book>> getInBookshelf() async => List.of(shelf);
}

class _FakeBookSourceDao extends Fake implements BookSourceDao {
  @override
  Stream<bool> watchHasAny() => Stream<bool>.value(true);
}

class _FakeChapterDao extends Fake implements ChapterDao {}

class _PendingUpdateBookshelfProvider extends BookshelfProvider {
  _PendingUpdateBookshelfProvider(this.result)
    : super(keepBookDownloaded: (url, {hasNewChapters = false}) async {});

  final Completer<BookUpdateCheckResult> result;
  bool checkStarted = false;

  @override
  Future<BookUpdateCheckResult> checkBookUpdate(Book book) {
    checkStarted = true;
    return result.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bookUrl = 'https://a.example/1';
  const result = BookUpdateCheckResult(bookUrl: bookUrl, newChapterCount: 2);
  final shelf = [
    Book(
      bookUrl: bookUrl,
      origin: 'https://a.example',
      name: '測試書名',
      author: '作者',
      isInBookshelf: true,
    ),
  ];

  _PendingUpdateBookshelfProvider? provider;

  Future<_PendingUpdateBookshelfProvider> createProvider() async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues({'bookshelf_is_grid': true});
    final bookDao = _FakeBookDao(shelf);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(_FakeBookSourceDao())
      ..registerSingleton<ChapterDao>(_FakeChapterDao());
    final next = _PendingUpdateBookshelfProvider(Completer());
    await next.firstLoad;
    return next;
  }

  tearDown(() async {
    provider?.dispose();
    provider = null;
    await GetIt.instance.reset();
  });

  testWidgets('waiting for a shelf check does not keep requesting frames', (
    tester,
  ) async {
    provider = await createProvider();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: provider!,
          child: const BookshelfPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pending = provider!.refreshBookshelf(userInitiated: true);
    await tester.pump();
    expect(provider!.checkingShelf.value, isTrue);
    expect(provider!.checkStarted, isTrue);
    expect(find.byType(BookshelfPage), findsOneWidget);
    expect(find.text('書架'), findsOneWidget);
    expect(find.text('測試書名'), findsOneWidget);

    var requested = 0;
    for (var opportunity = 0; opportunity < 10; opportunity++) {
      // pump 只推進模擬時間；統計的是處理完後仍自行排出的下一幀。
      await tester.pump(const Duration(milliseconds: 16));
      if (tester.binding.hasScheduledFrame) requested++;
    }
    expect(requested, 0, reason: '10 個 16ms 刷新機會裡不自行排下一幀');
    expect(provider!.checkingShelf.value, isTrue);

    provider!.result.complete(result);
    await pending;
    expect(provider!.checkingShelf.value, isFalse);
    expect(provider!.updateBadges.value[bookUrl], result);
    await tester.pumpWidget(const SizedBox.shrink());
    provider!.dispose();
    provider = null;
  });
}
