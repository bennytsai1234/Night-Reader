import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_group_sheets.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/drag_reorder.dart';
import '../../support/haptics.dart';
import '../../test_helper.dart';
import '../../support/alert_action.dart';
import '../../support/cover_colors.dart';
import '../../support/shelf_fakes.dart';

/// 書架分組：自己建分組、把書分進去，書架照分組切換（同 Legado 的位元
/// 分組，一本書可以同時在好幾組）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late BookDao bookDao;
  late BookGroupDao groupDao;
  late BookshelfProvider provider;

  Book book(String name, {int group = 0, int type = 0}) => Book(
    bookUrl: 'https://a.example/$name',
    origin: 'https://a.example',
    name: name,
    type: type,
    group: group,
    isInBookshelf: true,
  );

  Future<void> setUpShelf(List<Book> books) async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    bookDao = BookDao(db);
    groupDao = BookGroupDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookGroupDao>(groupDao);
    await bookDao.upsertAll(books);
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
    );
    addTearDown(provider.dispose);
    await provider.loadBooks();
  }

  Future<void> pumpShelf(WidgetTester tester) =>
      pumpBookshelf(tester, provider);

  Future<void> openArrange(WidgetTester tester) async {
    await tester.tap(find.byTooltip('整理書架'));
    await tester.pumpAndSettle();
  }

  /// 點最上層的 [label]。
  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  /// 「整理」→「分組」。
  Future<void> openGroupsMenu(WidgetTester tester) async {
    await openArrange(tester);
    await tester.tap(find.text('分組'));
    await tester.pumpAndSettle();
  }

  test('建立、改名、刪分組：刪掉分組後書還在，歸屬一起拿掉', () async {
    await setUpShelf([book('甲'), book('乙')]);

    final created = await provider.createGroup('待讀');
    expect(created, isNotNull);
    expect(created!.groupId, 1);
    expect(provider.groups.map((group) => group.groupName), ['待讀']);

    await provider.renameGroup(created, '已讀');
    expect(provider.groups.single.groupName, '已讀');
    expect((await groupDao.getAll()).single.groupName, '已讀');

    await provider.setBookGroups({book('甲').bookUrl}, {created.groupId});
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 1);

    await provider.deleteGroup(provider.groups.single);
    expect(provider.groups, isEmpty);
    expect(await groupDao.getAll(), isEmpty);
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 0);
    expect(await bookDao.getInBookshelf(), hasLength(2));
    expect(provider.shownBooks, hasLength(2));
  });

  test('第 64 個分組（編號是負數的最高位）照常列出、篩選與刪除，固定分組不列', () async {
    await setUpShelf([book('甲'), book('乙')]);
    await groupDao.upsert(
      BookGroup(groupId: BookGroup.idHighestBit, groupName: '第六十四組'),
    );
    await groupDao.upsert(
      BookGroup(groupId: BookGroup.idLocal, groupName: '本地'),
    );
    await provider.loadBooks();
    final last = provider.groups.single;
    expect(last.groupName, '第六十四組');

    await provider.setBookGroups({book('甲').bookUrl}, {last.groupId});
    expect(
      (await bookDao.getByUrl(book('甲').bookUrl))!.group,
      BookGroup.idHighestBit,
    );
    provider.setGroupFilter(last.groupId);
    expect(provider.shownBooks.map((b) => b.name), ['甲']);

    await provider.deleteGroup(last);
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 0);
    expect(provider.shownBooks, hasLength(2));
  });

  test('分組編號照 Legado 用位元：可同時在多組，也能全部移出', () async {
    await setUpShelf([book('甲')]);
    final first = (await provider.createGroup('武俠'))!;
    final second = (await provider.createGroup('待讀'))!;
    expect(first.groupId, 1);
    expect(second.groupId, 2);

    await provider.setBookGroups(
      {book('甲').bookUrl},
      {first.groupId, second.groupId},
    );
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 3);

    await provider.setBookGroups({book('甲').bookUrl}, {second.groupId});
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 2);

    await provider.setBookGroups({book('甲').bookUrl}, <int>{});
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 0);
    expect(provider.books.single.group, 0);
  });

  test('選分組的途中那一組被刪掉（另一台同步）：不寫進書裡，之後的新分組不會多出書', () async {
    await setUpShelf([book('甲'), book('乙')]);
    final gone = (await provider.createGroup('武俠'))!;
    final kept = (await provider.createGroup('待讀'))!;
    await groupDao.deleteGroup(gone.groupId);

    await provider.setBookGroups(
      {book('甲').bookUrl},
      {gone.groupId, kept.groupId},
    );
    await provider.addBooksToGroups(
      {book('乙').bookUrl},
      {gone.groupId, kept.groupId},
    );

    for (final name in ['甲', '乙']) {
      final stored = (await bookDao.getByUrl(book(name).bookUrl))!;
      expect(stored.group, kept.groupId, reason: name);
    }
    expect([for (final item in provider.books) item.group], [2, 2]);
  });

  test('同一本書同時加進兩組：兩組都在', () async {
    await setUpShelf([book('甲')]);
    final first = (await provider.createGroup('武俠'))!;
    final second = (await provider.createGroup('待讀'))!;

    await Future.wait([
      provider.addBooksToGroups({book('甲').bookUrl}, {first.groupId}),
      provider.addBooksToGroups({book('甲').bookUrl}, {second.groupId}),
    ]);

    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 3);
  });

  test('小說、漫畫、有聲書、本地書都能分組', () async {
    final local = Book(
      bookUrl: '/storage/本地書.txt',
      origin: BookType.localOrigin,
      originName: '本地',
      name: '本地書',
      isInBookshelf: true,
    );
    await setUpShelf([
      book('小說', type: 0),
      book('漫畫', type: 2),
      book('有聲書', type: 1),
      local,
    ]);
    final group = (await provider.createGroup('都放這'))!;
    await provider.setBookGroups(
      [for (final item in provider.books) item.bookUrl],
      {group.groupId},
    );
    provider.setGroupFilter(group.groupId);

    expect(provider.shownBooks.map((book) => book.name), [
      '小說',
      '漫畫',
      '有聲書',
      '本地書',
    ]);
    for (final item in await bookDao.getInBookshelf()) {
      expect(item.group, group.groupId);
    }
  });

  test('調整分組順序寫回資料庫，重讀照新順序', () async {
    await setUpShelf([book('甲')]);
    final first = (await provider.createGroup('武俠'))!;
    final second = (await provider.createGroup('待讀'))!;

    await provider.moveGroup(second, -1);
    expect(provider.groups.map((group) => group.groupId), [
      second.groupId,
      first.groupId,
    ]);
    expect((await groupDao.getAll()).map((group) => group.groupName), [
      '待讀',
      '武俠',
    ]);
  });

  group('分組管理拖著排', () {
    /// 在記憶體資料庫裡建好分組、打開「書架分組」。
    Future<void> openSheet(WidgetTester tester, int count) async {
      tester.view.physicalSize = const Size(400, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await setUpShelf([book('甲')]);
        for (var i = 1; i <= count; i++) {
          await provider.createGroup('分組$i');
        }
      });
      await pumpShelf(tester);
      unawaited(
        showShelfGroupsSheet(
          tester.element(find.byType(BookshelfPage)),
          provider,
        ),
      );
      await tester.pumpAndSettle();
    }

    Offset rowOf(WidgetTester tester, String name) => tester.getCenter(
      find.ancestor(of: find.text(name), matching: find.byType(GroupedRow)),
    );
    List<String> names() => [
      for (final group in provider.groups) group.groupName,
    ];

    /// 等資料庫寫完、清單重讀完。
    Future<void> written(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('拖到後面、拖到前面，寫回資料庫', (tester) async {
      await openSheet(tester, 4);
      await dragToReorder(
        tester,
        rowOf(tester, '分組1'),
        rowOf(tester, '分組3') + const Offset(0, 6),
      );
      expect(names(), ['分組2', '分組3', '分組1', '分組4']);
      await written(tester);
      await dragToReorder(
        tester,
        rowOf(tester, '分組4'),
        rowOf(tester, '分組2') - const Offset(0, 6),
      );
      await written(tester);
      expect(names(), ['分組4', '分組2', '分組3', '分組1']);
      expect(rowOf(tester, '分組4').dy, lessThan(rowOf(tester, '分組2').dy));
      final stored = await tester.runAsync(groupDao.getAll);
      expect(stored!.map((group) => group.groupName), names());
    });

    testWidgets('拖過「新增分組」也只排到最後一組', (tester) async {
      await openSheet(tester, 3);
      await dragToReorder(
        tester,
        rowOf(tester, '分組1'),
        rowOf(tester, '新增分組') + const Offset(0, 60),
      );
      await written(tester);
      expect(names(), ['分組2', '分組3', '分組1']);
      expect(rowOf(tester, '分組1').dy, lessThan(rowOf(tester, '新增分組').dy));
    });

    testWidgets('沒移動就放開，開那一組的選單', (tester) async {
      await openSheet(tester, 3);
      final gesture = await pickUp(tester, rowOf(tester, '分組2'));
      expect(find.text('重新命名'), findsNothing, reason: '還按著');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('重新命名'), findsOneWidget);
      expect(find.text('上移'), findsOneWidget);
      await tester.tap(find.text('上移'));
      await tester.pumpAndSettle();
      await written(tester);
      expect(names(), ['分組2', '分組1', '分組3']);
    });

    testWidgets('分組多到要捲時，拖到下緣會自動捲', (tester) async {
      await openSheet(tester, 20);
      final from = rowOf(tester, '分組1');
      final gesture = await pickUp(tester, from);
      await moveFinger(tester, gesture, from, const Offset(200, 690));
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pump();
      await written(tester);
      expect(names().last, '分組1');
    });
  });

  test('新建分組有識別碼，改名與調順序不會換掉', () async {
    await setUpShelf([book('甲')]);
    final first = (await provider.createGroup('武俠'))!;
    final second = (await provider.createGroup('待讀'))!;
    expect(first.syncId, isNotNull);
    expect(first.syncId, isNotEmpty);
    expect(second.syncId, isNot(first.syncId));
    final firstSyncId = first.syncId;
    final secondSyncId = second.syncId;

    await provider.renameGroup(first, '已讀');
    expect(first.syncId, firstSyncId);
    expect(first.groupName, '已讀');
    expect((await groupDao.getById(first.groupId))!.syncId, firstSyncId);

    await provider.moveGroup(second, -1);
    expect(provider.groups.map((group) => group.syncId), [
      secondSyncId,
      firstSyncId,
    ]);
    expect(provider.groups.map((group) => group.order), [0, 1]);
    final stored = {
      for (final group in await groupDao.getAll()) group.groupId: group,
    };
    expect(stored[first.groupId]!.syncId, firstSyncId);
    expect(stored[first.groupId]!.order, 1);
    expect(stored[second.groupId]!.syncId, secondSyncId);
    expect(stored[second.groupId]!.order, 0);
  });

  test('同一個順序的分組照識別碼、再照編號排，每次打開都一樣', () async {
    await setUpShelf([]);
    await groupDao.upsert(
      BookGroup(groupId: 2, groupName: '乙', order: 0, syncId: 'b'),
    );
    await groupDao.upsert(
      BookGroup(groupId: 1, groupName: '甲', order: 0, syncId: 'a'),
    );
    await groupDao.upsert(BookGroup(groupId: 4, groupName: '丁', order: 0));
    await groupDao.upsert(
      BookGroup(groupId: 3, groupName: '丙', order: 0, syncId: 'a'),
    );

    expect((await groupDao.getAll()).map((group) => group.groupId), [
      4,
      1,
      3,
      2,
    ]);
  });

  testWidgets('整理直接切換常用排序，保留分組與類別，完整選單仍可選其他排序', (tester) async {
    await setUpShelf([book('小說甲', group: 1), book('漫畫乙', type: 2, group: 1)]);
    await provider.createGroup('待讀');
    provider.setGroupFilter(1);
    provider.setKindFilter(BookSourceKind.comic);
    await pumpShelf(tester);

    for (final mode in [
      BookshelfSortMode.bookName,
      BookshelfSortMode.updateTime,
      BookshelfSortMode.recentRead,
      BookshelfSortMode.author,
    ]) {
      await openArrange(tester);
      if (mode == BookshelfSortMode.author) {
        expect(find.text(mode.label), findsNothing);
        await tester.tap(find.text('排序與篩選'));
        await tester.pumpAndSettle();
        for (final choice in BookshelfSortMode.values) {
          expect(find.text(choice.label), findsOneWidget);
        }
      }
      await tester.tap(find.text(mode.label));
      await tester.pump();
      await tester.pump(AppMotion.viewSwitchWait);
      await tester.pumpAndSettle();
      expect(find.text('排序與篩選'), findsNothing);
      expect(provider.sortMode, mode);
      expect(provider.activeGroupId, 1);
      expect(provider.activeKindFilter, BookSourceKind.comic);
      expect(provider.shownBooks.single.name, '漫畫乙');
    }
  });

  testWidgets('捷徑同字級、選中加粗、勾號跟在字後，點分組和全部只換顯示範圍', (tester) async {
    await setUpShelf([
      book('小說甲', group: 1),
      book('漫畫乙', type: 2, group: 1),
      book('漫畫丙', type: 2),
    ]);
    await provider.createGroup('武俠');
    provider.setKindFilter(BookSourceKind.comic);
    await pumpShelf(tester);
    await openArrange(tester);

    TextStyle style(String s) => tester.widget<Text>(find.text(s)).style!;
    final left = tester.getTopLeft(find.text('網格')).dx;
    for (final label in ['列表', '排序與篩選', '最近閱讀', '分組', '全部', '選取']) {
      expect(tester.getTopLeft(find.text(label)).dx, left, reason: label);
    }
    for (final label in ['最近閱讀', '更新時間', '書名', '全部', '武俠']) {
      expect(style(label).fontSize, style('分組').fontSize);
    }
    expect(style('最近閱讀').fontWeight, FontWeight.w700);
    expect(style('全部').fontWeight, FontWeight.w700);
    expect(style('武俠').fontWeight, FontWeight.w400);
    final view = find.text(provider.isGridView ? '網格' : '列表');
    final check = find.descendant(
      of: find.ancestor(of: view, matching: find.byType(PressInk)),
      matching: find.byIcon(Icons.check_rounded),
    );
    expect(
      tester.getTopLeft(check).dx,
      greaterThan(tester.getTopRight(view).dx),
    );

    await tester.tap(find.text('武俠'));
    await tester.pumpAndSettle();
    expect(find.text('分組'), findsNothing);
    expect(provider.shownBooks.single.name, '漫畫乙');
    await openArrange(tester);
    expect(style('武俠').fontWeight, FontWeight.w700);
    expect(style('全部').fontWeight, FontWeight.w400);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(provider.activeGroupId, isNull);
    expect(provider.activeKindFilter, BookSourceKind.comic);
    expect(provider.shownBooks, hasLength(2));
  });

  testWidgets('分組左右翻頁不會選取，「全部」不動，重開定位到所選分組', (tester) async {
    await setUpShelf([book('甲', group: 8)]);
    for (final name in ['武俠', '待讀', '推理', '睡前讀物', '奇幻', '歷史']) {
      await provider.createGroup(name);
    }
    await pumpShelf(tester);
    await openArrange(tester);
    final all = tester.getCenter(find.text('全部'));
    await tester.drag(find.text('推理'), const Offset(-155, 0));
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('全部')), all);
    expect(provider.activeGroupId, isNull);
    await tester.tap(find.text('睡前讀物'));
    await tester.pumpAndSettle();
    expect(provider.activeGroupId, 8);
    await openArrange(tester);
    expect(find.text('睡前讀物').hitTestable(), findsOneWidget);
    await tester.drag(find.text('睡前讀物'), const Offset(155, 0));
    await tester.pumpAndSettle();
    expect(find.text('武俠').hitTestable(), findsOneWidget);
    expect(provider.activeGroupId, 8);
  });

  testWidgets('小螢幕與放大字級仍能選超長分組及捲到選單末尾', (tester) async {
    tester.view.physicalSize = const Size(320, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await setUpShelf([book('甲', group: 1)]);
    const name = '每月讀書會春季選書與心得分享會指定讀物';
    await provider.createGroup(name);
    await provider.createGroup('待讀');
    await pumpShelf(tester);
    await openArrange(tester);
    await tester.drag(find.byType(ListView).last, const Offset(0, -260));
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel(name));
    await tester.pumpAndSettle();
    expect(provider.activeGroupId, 1);
    await openArrange(tester);
    await tester.drag(find.byType(ListView).last, const Offset(0, -260));
    await tester.pumpAndSettle();
    expect(find.text('匯出書架').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切換分組後書架只顯示該組，選全部回到所有書', (tester) async {
    await setUpShelf([book('甲', group: 1), book('乙', group: 2), book('丙')]);
    await groupDao.upsert(BookGroup(groupId: 1, groupName: '武俠'));
    await groupDao.upsert(BookGroup(groupId: 2, groupName: '科幻'));
    await provider.loadBooks();
    await pumpShelf(tester);

    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);
    expect(find.text('丙'), findsOneWidget);

    await openGroupsMenu(tester);
    await tester.tap(find.text('武俠'));
    await tester.pumpAndSettle();
    expect(provider.activeGroupId, 1);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsNothing);
    expect(find.text('丙'), findsNothing);

    await openGroupsMenu(tester);
    await tester.tap(find.text('科幻'));
    await tester.pumpAndSettle();
    expect(find.text('乙'), findsOneWidget);
    expect(find.text('甲'), findsNothing);

    await openGroupsMenu(tester);
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(provider.activeGroupId, isNull);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);
    expect(find.text('丙'), findsOneWidget);
  });

  test('分組和類別篩選一起用', () async {
    await setUpShelf([
      book('小說甲', group: 1, type: 0),
      book('漫畫乙', group: 1, type: 2),
      book('小說丙', group: 2, type: 0),
    ]);
    await groupDao.upsert(BookGroup(groupId: 1, groupName: '武俠'));
    await groupDao.upsert(BookGroup(groupId: 2, groupName: '科幻'));
    await provider.loadBooks();

    provider.setGroupFilter(1);
    expect(provider.shownBooks.map((book) => book.name), ['小說甲', '漫畫乙']);
    provider.setKindFilter(BookSourceKind.comic);
    expect(provider.shownBooks.map((book) => book.name), ['漫畫乙']);
    provider.setGroupFilter(2);
    expect(provider.shownBooks, isEmpty);
    provider.setKindFilter(null);
    expect(provider.shownBooks.map((book) => book.name), ['小說丙']);
  });

  testWidgets('沒有分組時書架和有分組之前一樣，每本書都看得到', (tester) async {
    await setUpShelf([book('甲'), book('乙')]);
    await pumpShelf(tester);

    expect(provider.groups, isEmpty);
    expect(provider.activeGroupId, isNull);
    expect(provider.shownBooks, hasLength(2));
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);
    // 沒有分組時書架上不多任何分組列或膠囊。
    expect(find.text('全部'), findsNothing);
    expect(find.byType(BookshelfPage), findsOneWidget);
    await openArrange(tester);
    expect(find.text('全部'), findsNothing);
    expect(find.text('分組'), findsOneWidget);
    expect(find.text('最近閱讀'), findsOneWidget);
  });

  testWidgets('Legado 備份還原進來的分組顯示得出來，切過去只看那組的書', (tester) async {
    // 還原服務讀 bookGroup.json 時走的就是 BookGroup.fromJson + upsert。
    await setUpShelf([book('連載中', group: 1), book('完結')]);
    await groupDao.upsert(
      BookGroup.fromJson({'groupId': 1, 'groupName': '連載', 'order': 1}),
    );
    // Legado 的備份也帶這些負數編號的固定分組，不列成使用者的分組。
    await groupDao.upsert(BookGroup(groupId: BookGroup.idAll, groupName: '全部'));
    await groupDao.upsert(
      BookGroup(groupId: BookGroup.idLocal, groupName: '本地'),
    );
    await provider.loadBooks();
    await pumpShelf(tester);

    expect(provider.groups.map((group) => group.groupName), ['連載']);
    await openGroupsMenu(tester);
    expect(find.text('連載'), findsOneWidget);
    await tester.tap(find.text('連載'));
    await tester.pumpAndSettle();
    expect(find.text('連載中'), findsOneWidget);
    expect(find.text('完結'), findsNothing);
  });

  testWidgets('分組管理：新增、改名、刪除分組，書不會跟著刪', (tester) async {
    await setUpShelf([book('甲'), book('乙')]);
    await pumpShelf(tester);

    await openGroupsMenu(tester);
    await tester.tap(find.text('管理分組'));
    await tester.pumpAndSettle();
    expect(find.text('書架分組'), findsOneWidget);

    await tester.tap(find.text('新增分組'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '武俠');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(provider.groups.map((group) => group.groupName), ['武俠']);

    // 點分組列開選單改名。
    await tester.tap(find.text('武俠'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新命名'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '玄幻');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(provider.groups.single.groupName, '玄幻');

    await tester.tap(find.text('玄幻'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除分組'));
    await tester.pumpAndSettle();
    expect(find.text('刪除分組「玄幻」？'), findsOneWidget);
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    expect(provider.groups, isEmpty);
    expect(await bookDao.getInBookshelf(), hasLength(2));
  });

  testWidgets('分組名按鍵盤完成鍵就是按「確定」；空的不送出、「確定」灰著', (tester) async {
    await setUpShelf([book('甲')]);
    await pumpShelf(tester);

    await openGroupsMenu(tester);
    await tester.tap(find.text('管理分組'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新增分組'));
    await tester.pumpAndSettle();

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsWidgets);
    expect(alertActionEnabled(tester, '確定'), isFalse);
    expect(provider.groups, isEmpty);

    await tester.enterText(find.byType(TextField).last, '武俠');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('確定'), findsNothing);
    expect(provider.groups.map((group) => group.groupName), ['武俠']);
  });

  testWidgets('長按書加入分組：勾了按完成才寫進資料庫', (tester) async {
    await setUpShelf([book('甲'), book('乙')]);
    await groupDao.upsert(BookGroup(groupId: 1, groupName: '武俠'));
    await groupDao.upsert(BookGroup(groupId: 2, groupName: '科幻'));
    await provider.loadBooks();
    await pumpShelf(tester);

    final vibrations = recordHaptics(tester);
    await tester.longPress(find.text('甲').first);
    expect(vibrations, ['HapticFeedbackType.mediumImpact']);
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入分組'));
    await tester.pumpAndSettle();
    expect(find.text('加入分組'), findsOneWidget);

    await tester.tap(find.text('武俠'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('關閉').last);
    await tester.pumpAndSettle();
    expect(find.text('放棄這次的修改？'), findsOneWidget);
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();

    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 1);
    expect((await bookDao.getByUrl(book('乙').bookUrl))!.group, 0);
  });

  testWidgets('管理分組刪掉一個分組後提示已刪除', (tester) async {
    await setUpShelf([book('甲')]);
    await provider.createGroup('待讀');
    await provider.createGroup('武俠');
    await pumpShelf(tester);
    await openGroupsMenu(tester);
    for (final label in ['管理分組', '武俠', '刪除分組', '刪除']) {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }
    expect(provider.groups.single.groupName, '待讀');
    // 面板底下的書架也有一份，只有畫在面板上面的那份點得到。
    expect(find.text('已刪除分組').hitTestable(), findsOneWidget);
  });

  testWidgets('書架單本與多選移出都先說明無法復原，取消保留書籍', (tester) async {
    await setUpShelf([book('甲'), book('乙')]);
    await pumpShelf(tester);
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '移出書架');
    expect(find.text('把《甲》移出書架？'), findsOneWidget);
    expect(find.text('無法復原'), findsOneWidget);
    await tap(tester, '取消');
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '選取');
    await tap(tester, '乙');
    await tap(tester, '移出書架');
    expect(find.text('把 2 本書移出書架？'), findsOneWidget);
    expect(find.text('移出'), findsOneWidget);
    expect(find.text('無法復原'), findsOneWidget);
    await tap(tester, '取消');
    expect(provider.books, hasLength(2));
    expect(find.text('已選 2 本'), findsOneWidget);
  });

  testWidgets('移出本地書與混合多選分別說明夜讀保存的原檔', (tester) async {
    await setUpShelf([
      book('甲').copyWith(origin: BookType.localOrigin),
      book('乙'),
    ]);
    await pumpShelf(tester);
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '移出書架');
    expect(find.textContaining('夜讀內的本地書副本'), findsOneWidget);
    expect(find.textContaining('匯入時選的原檔會保留'), findsOneWidget);
    expect(find.textContaining('未同步的進度可能遺失'), findsOneWidget);
    await tap(tester, '取消');
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '選取');
    await tap(tester, '乙');
    await tap(tester, '移出書架');
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            w.data?.replaceAll('\n', '').contains('正文與插圖、夜讀內的本地書副本和封面') == true,
      ),
      findsOneWidget,
    );
    expect(find.text('無法復原'), findsOneWidget);
    await tap(tester, '取消');
    expect(provider.books, hasLength(2));
  });

  testWidgets('移出會刪手動下載的音訊與漫畫，取消後兩本都留下', (tester) async {
    await setUpShelf([
      book('甲', type: BookType.audio),
      book('乙', type: BookType.image),
    ]);
    await pumpShelf(tester);
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '移出書架');
    expect(find.textContaining('下載的音訊'), findsOneWidget);
    expect(find.textContaining('正文'), findsNothing);
    expect(find.textContaining('未同步的進度可能遺失'), findsOneWidget);
    await tap(tester, '取消');
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '選取');
    await tap(tester, '乙');
    await tap(tester, '移出書架');
    expect(find.textContaining('漫畫圖片'), findsOneWidget);
    expect(find.textContaining('音訊'), findsOneWidget);
    await tap(tester, '取消');
    expect(provider.books, hasLength(2));
  });

  testWidgets('移出前重載書架，僅確認及移出仍在書架的選取項目', (tester) async {
    await setUpShelf([book('甲'), book('乙'), book('丙')]);
    await pumpShelf(tester);
    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tap(tester, '選取');
    await tap(tester, '乙');
    await tester.runAsync(() async {
      await bookDao.deleteByUrl(book('甲').bookUrl);
      await provider.loadBooks();
    });
    await tester.pumpAndSettle();
    await tap(tester, '移出書架');
    expect(find.text('把《乙》移出書架？'), findsOneWidget);
    await tester.tap(find.text('移出'));
    await tester.pump();
    for (var i = 0; i < 20 && provider.books.length > 1; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(milliseconds: 350));
    expect(provider.books.map((b) => b.name), ['丙']);
    expect(find.text('已從書架移出 1 本書'), findsOneWidget);
  });

  testWidgets('換分組後，預設封面照這一組裡的位置換顏色', (tester) async {
    await setUpShelf([
      for (final (i, name) in ['甲', '乙', '丙', '丁', '戊'].indexed)
        book(name, group: i.isOdd ? 1 : 0),
    ]);
    await groupDao.upsert(BookGroup(groupId: 1, groupName: '待讀'));
    await provider.loadBooks();
    await pumpShelf(tester);
    for (final (group, count) in [(1, 2), (0, 5)]) {
      provider.setGroupFilter(group);
      await tester.pumpAndSettle();
      expect(provider.shownBooks, hasLength(count));
      await expectFreshCoverColors(tester, provider, reason: '分組 $group');
    }
  });

  for (final grid in [true, false]) {
    for (final batch in [true, false]) {
      testWidgets('移出${batch ? '一批' : '一本'}後，留下的預設封面照新的位置換顏色：'
          '${grid ? '網格' : '列表'}', (tester) async {
        tester.view.physicalSize = const Size(1200, 2700);
        addTearDown(tester.view.reset);
        await setUpShelf([
          for (final name in ['甲', '乙', '丙', '丁', '戊', '己']) book(name),
        ]);
        provider.setGridView(grid);
        await pumpShelf(tester);
        final before = await coverColors(tester);
        final gone = provider.shownBooks.take(batch ? 3 : 1).toList();
        await tester.longPress(find.text(gone.first.name).first);
        await tester.pumpAndSettle();
        if (batch) {
          await tap(tester, '選取');
          for (final book in gone.skip(1)) {
            await tap(tester, book.name);
          }
        }
        await tap(tester, '移出書架');
        await tester.tap(find.text('移出'));
        await tester.pump();
        for (
          var i = 0;
          i < 20 && provider.books.length > 6 - gone.length;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));
        if (find.text('完成').evaluate().isNotEmpty) await tap(tester, '完成');
        await tester.pumpAndSettle();
        final after = await coverColors(tester);
        expect(after, hasLength(6 - gone.length));
        final first = provider.shownBooks.first.bookUrl;
        expect(after[first], isNot(before[first]));
        await expectFreshCoverColors(tester, provider);
      });
    }
  }

  testWidgets('多選加入分組：只加入勾的組，原本待的分組留著', (tester) async {
    await setUpShelf([book('甲', group: 1), book('乙', group: 2), book('丙')]);
    await groupDao.upsert(BookGroup(groupId: 1, groupName: '武俠'));
    await groupDao.upsert(BookGroup(groupId: 2, groupName: '科幻'));
    await provider.loadBooks();
    await pumpShelf(tester);

    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('乙'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分組'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('科幻'));
    await tester.pumpAndSettle();
    // 編輯模式的頁首也有一顆「完成」，面板的在最上面。
    await tester.tap(find.text('完成').last);
    await tester.pumpAndSettle();

    // 甲原本在武俠（1），加了科幻（2）之後兩組都在；乙本來就在科幻。
    expect((await bookDao.getByUrl(book('甲').bookUrl))!.group, 3);
    expect((await bookDao.getByUrl(book('乙').bookUrl))!.group, 2);
    expect((await bookDao.getByUrl(book('丙').bookUrl))!.group, 0);
  });
}
