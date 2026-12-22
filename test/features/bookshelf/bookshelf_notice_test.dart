// 書架頁的底部提示：手動下拉檢查更新從進行中到打勾，單本移出寫出書名。

import 'dart:async';
import 'dart:ui' show Tristate;
import 'dart:io';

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

/// 每本書的檢查都等 [gate]；[failing] 裡的書查不成。
class _GatedShelf extends BookshelfProvider {
  _GatedShelf()
    : super(keepBookDownloaded: (url, {hasNewChapters = false}) async {});

  final gate = Completer<void>();
  final failing = <String>{};
  final checked = <String>[];
  final removed = <String>[];

  @override
  Future<BookUpdateCheckResult> checkBookUpdate(Book book) async {
    checked.add(book.name);
    await gate.future;
    return BookUpdateCheckResult(
      bookUrl: book.bookUrl,
      newChapterCount: 0,
      error: failing.contains(book.name)
          ? const SocketException('offline')
          : null,
    );
  }

  /// 移出要等它才做完；沒給就馬上做完。
  Completer<void>? removing;

  @override
  Future<void> deleteBook(String bookUrl) async {
    await removing?.future;
    removed.add(bookUrl);
  }
}

Book _book(String name, {bool local = false}) => Book(
  bookUrl: local ? 'local://$name' : 'https://a.example/$name',
  origin: local ? 'local' : 'https://a.example',
  name: name,
  isInBookshelf: true,
);

void main() {
  const checking = '正在檢查更新…';
  const finished = '更新完成';
  final bar = find.byType(SnackBar);
  final tick = find.descendant(
    of: bar,
    matching: find.byIcon(Icons.check_rounded),
  );

  Future<_GatedShelf> pumpShelf(WidgetTester tester, List<Book> books) async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues({'bookshelf_is_grid': true});
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(_FakeBookDao(books))
      ..registerSingleton<BookSourceDao>(_FakeBookSourceDao())
      ..registerSingleton<ChapterDao>(_FakeChapterDao());
    addTearDown(GetIt.instance.reset);
    final shelf = _GatedShelf();
    await shelf.firstLoad;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.kraft, Brightness.light),
        home: ChangeNotifierProvider<BookshelfProvider>(
          create: (_) => shelf,
          child: const BookshelfPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return shelf;
  }

  Future<void> pull(WidgetTester tester) async {
    await tester.fling(find.text('甲'), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();
  }

  /// 收掉頁面，並等角標與提示的計時走完。
  Future<void> close(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('下拉寫正在檢查，有書失敗也算完成：同一條打勾，自己收起', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲'), _book('乙')]);
    shelf.failing.add('乙');
    await pull(tester);
    expect(find.text(checking), findsOneWidget);
    expect(tick, findsNothing);
    final original = tester.element(bar);

    shelf.gate.complete();
    await tester.pumpAndSettle();
    expect(tester.element(bar), same(original));
    expect(find.text(finished), findsOneWidget);
    expect(tick, findsOneWidget);
    expect(find.text('!'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await close(tester);
  });

  testWidgets('自動檢查不顯示；途中下拉才顯示，接上同一次、不重複檢查', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲')]);
    unawaited(shelf.refreshBookshelf());
    await tester.pumpAndSettle();
    expect(shelf.checkingShelf.value, isTrue);
    expect(bar, findsNothing);

    await pull(tester);
    await pull(tester);
    expect(find.text(checking), findsOneWidget);
    shelf.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text(finished), findsOneWidget);
    expect(shelf.checked, ['甲']);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await close(tester);
  });

  testWidgets('只跑自動檢查：查完也不顯示', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲')]);
    unawaited(shelf.refreshBookshelf());
    shelf.gate.complete();
    await tester.pumpAndSettle();
    expect(shelf.checkingShelf.value, isFalse);
    expect(bar, findsNothing);
    await close(tester);
  });

  testWidgets('全部沒查成：不打勾，寫一句失敗', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲'), _book('乙')]);
    shelf.failing.addAll(['甲', '乙']);
    await pull(tester);
    shelf.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('檢查更新失敗：網路連線失敗'), findsOneWidget);
    expect(find.text(finished), findsNothing);
    expect(tick, findsNothing);
    await close(tester);
  });

  for (final failed in [false, true]) {
    for (final swipe in [true, false]) {
      testWidgets('進行中${swipe ? '往下滑' : '點別處'}收掉，'
          '${failed ? '失敗' : '完成'}時不再跳出來', (tester) async {
        final shelf = await pumpShelf(tester, [_book('甲')]);
        if (failed) shelf.failing.add('甲');
        await pull(tester);
        if (swipe) {
          await tester.drag(find.text(checking), const Offset(0, 140));
        } else {
          await tester.tap(find.text('書架'));
        }
        await tester.pumpAndSettle();
        expect(bar, findsNothing);

        shelf.gate.complete();
        await tester.pumpAndSettle();
        expect(shelf.checkingShelf.value, isFalse);
        expect(bar, findsNothing);
        await close(tester);
      });
    }
  }

  testWidgets('只有本地書：沒有要查的，直接完成', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲', local: true)]);
    await pull(tester);
    expect(find.text(finished), findsOneWidget);
    expect(shelf.checked, isEmpty);
    await close(tester);
  });

  testWidgets('途中進別頁，完成顯示在那一頁；整個書架收掉後才完成也不出錯', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲')]);
    await pull(tester);
    unawaited(
      tester
          .state<NavigatorState>(find.byType(Navigator))
          .pushAndRemoveUntil(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('別頁')),
            ),
            (_) => false,
          ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BookshelfPage), findsNothing);
    shelf.gate.complete();
    await tester.pumpAndSettle();
    expect(find.text(finished), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('途中切到背景、在背景查完：回來後提示收起，不留在正在檢查', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲')]);
    await pull(tester);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    shelf.gate.complete();
    await tester.pump(const Duration(seconds: 3));
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pumpAndSettle();
    expect(shelf.checkingShelf.value, isFalse);
    expect(find.text(checking), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    await close(tester);
  });

  /// 長按 [name] 打開選單，看 [labels] 各按不按得下去，再收掉選單。
  Future<List<bool>> menuEnabled(
    WidgetTester tester,
    String name,
    List<String> labels,
  ) async {
    await tester.longPress(find.text(name).first);
    await tester.pumpAndSettle();
    final enabled = [
      for (final label in labels)
        tester.getSemantics(find.text(label).last).flagsCollection.isEnabled !=
            Tristate.isFalse,
    ];
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    return enabled;
  }

  testWidgets('單本檢查更新進行中，那一本的「檢查更新」灰掉，別本照樣能按', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲'), _book('乙')]);
    await tester.longPress(find.text('甲'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('檢查更新'));
    await tester.pumpAndSettle();

    expect(await menuEnabled(tester, '甲', ['檢查更新', '移出書架']), [false, true]);
    expect(await menuEnabled(tester, '乙', ['檢查更新']), [true]);

    shelf.gate.complete();
    await tester.pumpAndSettle();
    expect(await menuEnabled(tester, '甲', ['檢查更新']), [true]);
    expect(shelf.checked, ['甲']);
    await close(tester);
  });

  testWidgets('單本移出進行中，那一本的「移出書架」與「檢查更新」灰掉', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲'), _book('乙')]);
    shelf.removing = Completer<void>();
    await tester.longPress(find.text('乙'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出書架'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出'));
    await tester.pumpAndSettle();

    expect(await menuEnabled(tester, '乙', ['移出書架', '檢查更新', '自動檢查更新']), [
      false,
      false,
      false,
    ]);
    expect(await menuEnabled(tester, '甲', ['移出書架', '檢查更新']), [true, true]);

    shelf.removing!.complete();
    await tester.pumpAndSettle();
    expect(shelf.removed, ['https://a.example/乙']);
    await close(tester);
  });

  testWidgets('單本移出的提示寫出書名', (tester) async {
    final shelf = await pumpShelf(tester, [_book('甲'), _book('乙')]);
    await tester.longPress(find.text('乙'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出書架'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移出'));
    await tester.pumpAndSettle();
    expect(shelf.removed, ['https://a.example/乙']);
    expect(find.text('《乙》已移出書架'), findsOneWidget);
    await close(tester);
  });
}
