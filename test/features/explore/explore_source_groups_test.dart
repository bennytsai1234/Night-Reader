import 'dart:math' as math;
import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/source_manager/widgets/source_group_dialogs.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/alert_action.dart';
import '../../support/drag_reorder.dart';

class _BusyCheck extends CheckSourceService {
  @override
  bool get isChecking => true;
}

/// 還沒建好（[LaterRow] 還在佔位）、上緣卻已經露在 [bottom] 之上的列，露出
/// 多高。
double _blank(WidgetTester tester, double bottom) {
  var blank = 0.0;
  for (final row in find.byType(LaterRow, skipOffstage: false).evaluate()) {
    Widget? child;
    row.visitChildElements((element) => child = element.widget);
    if (child is! SizedBox) continue;
    final box = row.renderObject! as RenderBox;
    if (!box.hasSize) continue;
    final top = box.localToGlobal(Offset.zero).dy;
    blank += (math.min(bottom, top + box.size.height) - math.max(0, top)).clamp(
      0,
      double.infinity,
    );
  }
  return blank;
}

void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    getIt.registerSingleton<BookSourceDao>(dao);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  BookSource source(
    String url,
    String name, {
    String? group,
    int type = 0,
    bool discoverable = true,
  }) => BookSource(
    bookSourceUrl: 'https://$url.example',
    bookSourceName: name,
    bookSourceGroup: group,
    bookSourceType: type,
    exploreUrl: discoverable ? '/explore' : null,
    enabledExplore: discoverable,
    jsLib: 'function preserve() {}',
    ruleSearch: SearchRule(bookList: '.books', name: '.name'),
  );

  Future<ExploreProvider> openPage(
    WidgetTester tester,
    List<BookSource> sources,
  ) async {
    await tester.runAsync(() => dao.upsertAll(sources));
    final provider = ExploreProvider(sourceDao: dao);
    await tester.runAsync(() => provider.firstSources);
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return provider;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }
  }

  Future<void> openGroupSheet(WidgetTester tester) async {
    await tester.tap(find.byTooltip('分組'));
    await tester.pumpAndSettle();
    expect(find.text('書源分組'), findsOneWidget);
  }

  Future<void> beginCreate(WidgetTester tester, String name) async {
    await tester.tap(find.byTooltip('新增分組'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, name);
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
  }

  testWidgets('選了分組寫在搜尋框、分組鈕用強調色；名稱太長時不縮成小字，成員頁首能拖看全文', (tester) async {
    tester.view
      ..physicalSize = const Size(393, 852)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const group = '每個星期五晚上更新的科幻小說與短篇故事精選';
    final item = source('light', '山海書屋', group: group);
    final provider = await openPage(tester, [
      item,
      source('short', '星河書屋', group: '科幻'),
    ]);
    provider.setGroupFilter(group);
    await tester.pumpAndSettle();
    Future<void> checkTitle(String title) async {
      final label = find.bySemanticsLabel(title);
      expect(label, findsOneWidget);
      final heading = find.byWidgetPredicate(
        (widget) => widget is DragOverflowText && widget.child.data == title,
      );
      expect(heading, findsOneWidget);
      final scroll = find.descendant(
        of: heading,
        matching: find.byType(Scrollable),
      );
      final position = tester.state<ScrollableState>(scroll).position;
      expect(position.pixels, 0);
      await tester.drag(heading, const Offset(-280, 0));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(0));
      expect(
        find.descendant(of: heading, matching: find.byType(InkCentered)),
        findsOneWidget,
      );
    }

    TextField field() => tester.widget<TextField>(find.byType(TextField).first);
    GlassIconButton groupButton() => tester.widget<GlassIconButton>(
      find.ancestor(
        of: find.byTooltip('分組'),
        matching: find.byType(GlassIconButton),
      ),
    );
    final primary = Theme.of(tester.element(find.byType(ExplorePage)))
        .colorScheme
        .primary;
    expect(field().decoration!.hintText, '搜尋書源');
    expect(groupButton().color, primary);
    provider.setGroupFilter('科幻');
    await tester.pumpAndSettle();
    expect(field().decoration!.hintText, '在「科幻」搜尋');
    expect(field().decoration!.hintStyle!.fontSize, field().style!.fontSize);
    provider.setGroupFilter(null);
    await tester.pumpAndSettle();
    expect(field().decoration!.hintText, '搜尋書源');
    expect(groupButton().color, isNull);
    final selection = showSourceGroupMemberPicker(
      tester.element(find.byType(ExplorePage)),
      actionLabel: '加入分組',
      group: group,
      sources: [item],
    );
    await tester.pumpAndSettle();
    await checkTitle('加入分組「$group」');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(await selection, isNull);
  });

  testWidgets(
    'fixed search filters by name and group without opening keyboard',
    (tester) async {
      final provider = await openPage(tester, [
        source('a', 'Common novels', group: '常用'),
        source('b', 'Other novels', group: '常用,備用'),
        source('c', '漫畫來源', type: 2, group: '常用'),
      ]);

      final field = find.byType(SearchField);
      expect(field, findsOneWidget);
      expect(tester.testTextInput.isVisible, isFalse);

      await tester.enterText(find.byType(TextField).first, '  COMMON  ');
      await tester.pumpAndSettle();
      expect(provider.searchQuery, 'COMMON');
      expect(find.text('Common novels'), findsOneWidget);
      expect(find.text('Other novels'), findsNothing);

      await openGroupSheet(tester);
      await tester.tap(find.text('常用').last);
      await tester.pumpAndSettle();
      expect(provider.selectedGroup, '常用');
      expect(provider.searchQuery, 'COMMON');
      expect(find.text('Common novels'), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      expect(tester.testTextInput.isVisible, isFalse);

      await tester.tap(find.bySemanticsLabel('清除'));
      await tester.pumpAndSettle();
      expect(provider.searchQuery, isEmpty);
      expect(provider.selectedGroup, '常用');
      expect(find.text('Common novels'), findsOneWidget);
      expect(find.text('Other novels'), findsOneWidget);
      expect(find.text('漫畫來源'), findsNothing);
    },
  );

  testWidgets('search and groups keep the first row below the fixed header', (
    tester,
  ) async {
    await openPage(tester, [source('a', '甲書源', group: '常用')]);
    final gap =
        tester.getTopLeft(find.widgetWithText(PressInk, '甲書源')).dy -
        tester.getBottomLeft(find.byType(SearchField)).dy;
    expect(gap, inInclusiveRange(0, 24));
    await openGroupSheet(tester);
    expect(tester.getTopLeft(find.text('書源分組')).dy, greaterThan(300));
  });

  testWidgets('an empty result can broaden the group or clear only the words', (
    tester,
  ) async {
    final provider = await openPage(tester, [
      source('a', '甲書源', group: '常用'),
      source('b', '乙書源', group: '其他'),
    ]);
    await openGroupSheet(tester);
    await tester.tap(find.text('常用'));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.enterText(field, '乙');
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除搜尋'));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, isEmpty);
    expect(provider.selectedGroup, '常用');
    expect(find.text('甲書源'), findsOneWidget);
    await tester.enterText(field, '乙');
    await tester.pumpAndSettle();
    await tester.tap(find.text('搜尋全部分組'));
    await tester.pumpAndSettle();
    expect(provider.selectedGroup, isNull);
    expect(tester.widget<TextField>(field).controller!.text, '乙');
    expect(find.text('乙書源'), findsOneWidget);
  });

  testWidgets('editing keeps unrelated membership changes made while open', (
    tester,
  ) async {
    await openPage(tester, [
      source('a', '甲書源', group: '常用'),
      source('b', '乙書源'),
      source('c', '丙書源'),
    ]);
    await openGroupSheet(tester);
    await tester.longPress(find.text('常用'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('乙書源'));
    await tester.pump();
    await tester.runAsync(
      () => dao.upsertAll([
        source('a', '甲書源', group: '備用'),
        source('c', '丙書源', group: '常用'),
      ]),
    );
    await tester.tap(find.text('完成（2）'));
    await tester.pumpAndSettle();
    await settle(tester);
    expect((await dao.getByUrl('https://a.example'))!.groupTags, {'備用'});
    expect((await dao.getByUrl('https://b.example'))!.groupTags, {'常用'});
    expect((await dao.getByUrl('https://c.example'))!.groupTags, {'常用'});
  });

  testWidgets('cancelling member selection writes no group membership', (
    tester,
  ) async {
    await openPage(tester, [source('a', '未分組書源')]);
    await openGroupSheet(tester);
    await beginCreate(tester, '常用');
    expect(find.text('加入「常用」'), findsOneWidget);

    await tester.tap(find.text('未分組書源'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await settle(tester);

    expect((await dao.getByUrl('https://a.example'))!.groupTags, isEmpty);
    expect(find.text('常用'), findsNothing);
  });

  testWidgets('invalid names stay in the dialog and internal spaces are kept', (
    tester,
  ) async {
    await openPage(tester, [source('a', '未分組書源')]);
    await openGroupSheet(tester);
    await tester.tap(find.byTooltip('新增分組'));
    await tester.pumpAndSettle();
    final nameField = find.byType(TextField).last;

    await tester.enterText(nameField, '   ');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('請輸入分組名稱'), findsNothing);
    expect(alertActionEnabled(tester, '確定'), isFalse);

    await tester.enterText(nameField, '甲,乙');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('分組名稱不能包含分隔符'), findsOneWidget);

    await tester.enterText(nameField, '異常');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('這是校驗狀態，不能作為分組名稱'), findsOneWidget);

    await tester.enterText(nameField, '  常用 書源  ');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('加入「常用 書源」'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect((await dao.getByUrl('https://a.example'))!.groupTags, isEmpty);
  });

  testWidgets('adding to an existing name preserves other groups and spaces', (
    tester,
  ) async {
    final provider = await openPage(tester, [
      source('a', '甲書源', group: '常用 書源,別組'),
      source('b', '乙書源', group: '常用 書源'),
      source('c', '未分組書源'),
    ]);
    await openGroupSheet(tester);
    await beginCreate(tester, '常用 書源');
    expect(find.text('編輯「常用 書源」'), findsOneWidget);

    final search = find.byType(TextField).last;
    await tester.enterText(search, '未分組');
    await tester.pumpAndSettle();
    await tester.tap(find.text('未分組書源').first);
    await tester.pump();
    await tester.tap(find.text('完成（3）'));
    await tester.pumpAndSettle();
    await settle(tester);

    expect(provider.selectedGroup, '常用 書源');
    expect((await dao.getByUrl('https://a.example'))!.groupTags, {
      '常用 書源',
      '別組',
    });
    expect((await dao.getByUrl('https://b.example'))!.groupTags, {'常用 書源'});
    expect((await dao.getByUrl('https://c.example'))!.groupTags, {'常用 書源'});
  });

  testWidgets(
    'creating and editing a group changes real selected members only',
    (tester) async {
      final provider = await openPage(tester, [
        source('a', '甲書源'),
        source('b', '乙書源', group: '別組'),
        source('hidden', '隱藏書源', group: '常用', discoverable: false),
        source('comic', '漫畫書源', group: '常用', type: 2),
      ]);

      // 舊搜尋不應蓋住新建分組的成員結果。
      await tester.enterText(find.byType(TextField).first, '不會符合');
      await tester.pumpAndSettle();
      expect(provider.isEmpty, isTrue);
      await openGroupSheet(tester);
      await beginCreate(tester, '常用');

      final pickerSearch = find.byType(TextField).last;
      await tester.enterText(pickerSearch, '甲書源');
      await tester.pumpAndSettle();
      await tester.tap(find.text('甲書源').first);
      await tester.pump();
      await tester.enterText(pickerSearch, '乙書源');
      await tester.pumpAndSettle();
      await tester.tap(find.text('乙書源').first);
      await tester.pump();
      await tester.tap(find.text('完成（2）'));
      await tester.pumpAndSettle();
      await settle(tester);

      expect(provider.selectedGroup, '常用');
      expect(provider.searchQuery, isEmpty);
      final first = (await dao.getByUrl('https://a.example'))!;
      final second = (await dao.getByUrl('https://b.example'))!;
      expect(first.groupTags, {'常用'});
      expect(second.groupTags, {'別組', '常用'});
      expect(first.ruleSearch?.bookList, '.books');
      expect(second.jsLib, 'function preserve() {}');
      expect((await dao.getByUrl('https://hidden.example'))!.groupTags, {'常用'});
      expect((await dao.getByUrl('https://comic.example'))!.groupTags, {'常用'});

      // 長按使用者分組開成員編輯，搜尋隱藏的已勾選成員仍保留；只取消甲。
      await openGroupSheet(tester);
      await tester.longPress(find.text('常用').last);
      await tester.pumpAndSettle();
      expect(find.text('編輯「常用」'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, '甲書源');
      await tester.pumpAndSettle();
      await tester.tap(find.text('甲書源').first);
      await tester.pump();
      await tester.enterText(find.byType(TextField).last, '乙書源');
      await tester.pumpAndSettle();
      expect(find.text('乙書源').first, findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsWidgets);
      await tester.tap(find.text('完成（1）'));
      await tester.pumpAndSettle();
      await settle(tester);

      expect((await dao.getByUrl('https://a.example'))!.groupTags, isEmpty);
      expect((await dao.getByUrl('https://b.example'))!.groupTags, {
        '別組',
        '常用',
      });
      expect((await dao.getByUrl('https://hidden.example'))!.groupTags, {'常用'});
      expect((await dao.getByUrl('https://comic.example'))!.groupTags, {'常用'});
    },
  );

  testWidgets(
    'the validation mark named 全部 remains distinct from all sources',
    (tester) async {
      final provider = await openPage(tester, [
        source('a', '來源甲', group: '全部'),
        source('b', '來源乙', group: '常用'),
      ]);
      await openGroupSheet(tester);

      expect(find.text('全部・小說源'), findsOneWidget);
      expect(find.text('全部').last, findsOneWidget);
      await tester.tap(find.text('全部').last);
      await tester.pumpAndSettle();
      expect(provider.selectedGroup, '全部');
      expect(provider.sources.map((source) => source.bookSourceName), ['來源甲']);
    },
  );

  testWidgets('validation marks can filter but do not open member editing', (
    tester,
  ) async {
    final provider = await openPage(tester, [source('a', '狀態書源', group: '異常')]);
    await openGroupSheet(tester);

    expect(find.text('異常'), findsOneWidget);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNothing);
    expect(find.text('編輯「異常」'), findsNothing);

    await tester.tap(find.text('異常'));
    await tester.pumpAndSettle();
    expect(provider.selectedGroup, '異常');
    expect(provider.sources.map((source) => source.bookSourceName), ['狀態書源']);
  });

  testWidgets('while checking, groups may be filtered but not edited', (
    tester,
  ) async {
    final check = _BusyCheck();
    getIt.registerSingleton<CheckSourceService>(check);
    addTearDown(check.dispose);
    final provider = await openPage(tester, [
      source('a', '甲書源', group: '常用'),
      source('b', '乙書源'),
    ]);
    await openGroupSheet(tester);
    await tester.tap(find.byTooltip('新增分組'));
    await tester.pumpAndSettle();
    expect(find.text('確定'), findsNothing);
    await tester.longPress(find.text('常用'));
    await tester.pumpAndSettle();
    expect(find.text('編輯「常用」'), findsNothing);
    if (provider.selectedGroup == null) {
      await tester.tap(find.text('常用'));
      await tester.pumpAndSettle();
    }
    expect(provider.selectedGroup, '常用');
    expect(find.text('甲書源'), findsOneWidget);
    expect(find.text('乙書源'), findsNothing);
  });

  testWidgets('dragging past several groups leaves all sources pinned', (
    tester,
  ) async {
    final provider = await openPage(tester, [
      source('a', '甲書源', group: 'A,B,C,D,異常'),
    ]);
    await openGroupSheet(tester);
    final handles = find.byIcon(Icons.drag_handle_rounded);
    expect(handles, findsNWidgets(4));
    final offset =
        tester.getCenter(handles.first) - tester.getCenter(handles.last);
    await tester.timedDrag(
      handles.last,
      offset - const Offset(0, 30),
      const Duration(milliseconds: 650),
    );
    await tester.pumpAndSettle();
    expect(provider.orderedUserGroups, ['D', 'A', 'B', 'C']);
    expect(
      tester.getCenter(find.text('全部・小說源')).dy,
      lessThan(tester.getCenter(handles.first).dy),
    );
    await tester.timedDrag(
      handles.first,
      -offset + const Offset(0, 30),
      const Duration(milliseconds: 650),
    );
    await tester.pumpAndSettle();
    expect(provider.orderedUserGroups, ['A', 'B', 'C', 'D']);
    expect(
      tester.getCenter(find.text('異常')).dy,
      greaterThan(tester.getCenter(handles.last).dy),
    );
  });

  testWidgets('a long press on a group drags it; without moving it opens the '
      'member editor', (tester) async {
    final provider = await openPage(tester, [
      source('a', '甲書源', group: 'A,B,C,異常'),
    ]);
    await openGroupSheet(tester);
    Offset rowOf(String name) => tester.getCenter(
      find.ancestor(of: find.text(name), matching: find.byType(GroupedRow)),
    );
    await dragToReorder(tester, rowOf('A'), rowOf('C') + const Offset(0, 8));
    await tester.pumpAndSettle();
    expect(provider.orderedUserGroups, ['B', 'C', 'A']);
    // 拖過固定的「全部」與狀態分組，仍留在自己的分組裡。
    await dragToReorder(
      tester,
      rowOf('A'),
      rowOf('全部・小說源') - const Offset(0, 20),
    );
    await tester.pumpAndSettle();
    expect(provider.orderedUserGroups, ['A', 'B', 'C']);
    await dragToReorder(tester, rowOf('B'), rowOf('異常'));
    await tester.pumpAndSettle();
    expect(provider.orderedUserGroups, ['A', 'C', 'B']);
    expect(rowOf('全部・小說源').dy, lessThan(rowOf('A').dy));
    expect(rowOf('異常').dy, greaterThan(rowOf('B').dy));
    expect(find.text('編輯「A」'), findsNothing);

    final hold = await pickUp(tester, rowOf('C'));
    await hold.up();
    await tester.pumpAndSettle();
    expect(find.text('編輯「C」'), findsOneWidget);
    expect(provider.orderedUserGroups, ['A', 'C', 'B']);
  });

  testWidgets('被整頁蓋住時書源變了先不重建，返回的第一格就是新的清單', (tester) async {
    final provider = await openPage(tester, [
      for (var i = 0; i < 5; i++) source('s$i', '書源$i'),
    ]);
    Finder row(int i) => find.text('書源$i', skipOffstage: false);
    final kept = tester.widget(
      find.ancestor(of: row(3), matching: find.byType(GroupedSliceItem)),
    );
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('蓋住')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.runAsync(
      () => dao.updateEnabledExploreByUrl('https://s1.example', false),
    );
    await settle(tester);
    // 資料已經是新的，藏著的畫面還沒換。
    expect(provider.sources, hasLength(4));
    expect(row(1), findsOneWidget);

    navigator.pop();
    await tester.pump();
    expect(find.text('書源1', skipOffstage: false), findsNothing);
    expect(row(0), findsOneWidget);
    // 留下來的列沿用同一個元件。
    expect(
      tester.widget(
        find.ancestor(of: row(3), matching: find.byType(GroupedSliceItem)),
      ),
      same(kept),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('停用不影響發現頁列哪些書源時，清單不重建，選單照最新的資料', (tester) async {
    final provider = await openPage(tester, [
      for (var i = 0; i < 5; i++) source('s$i', '書源$i'),
    ]);
    final before = provider.sources;
    final list = tester.widget(find.bySubtype<ListView>());
    await tester.runAsync(
      () => dao.updateEnabledByUrl('https://s1.example', false),
    );
    await settle(tester);
    expect(provider.sources, isNot(same(before)));
    expect(provider.sources[1].enabled, isFalse);
    expect(tester.widget(find.bySubtype<ListView>()), same(list));
  });

  testWidgets('往右拖返回剛露出來時就是新的清單', (tester) async {
    await openPage(tester, [for (var i = 0; i < 5; i++) source('s$i', '書源$i')]);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('蓋住')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => dao.updateEnabledExploreByUrl('https://s1.example', false),
    );
    await settle(tester);
    expect(find.text('書源1', skipOffstage: false), findsOneWidget);

    final gesture = await tester.startGesture(const Offset(5, 300));
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(find.text('書源0'), findsOneWidget);
    expect(find.text('書源1', skipOffstage: false), findsNothing);
    await gesture.up();
    await tester.pumpAndSettle();
  });

  testWidgets('對話框蓋著時看得到底下，書源變了馬上換', (tester) async {
    await openPage(tester, [for (var i = 0; i < 5; i++) source('s$i', '書源$i')]);
    unawaited(
      showDialog<void>(
        context: tester.element(find.text('書源0')),
        builder: (_) => const AlertDialog(content: Text('對話框')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => dao.updateEnabledExploreByUrl('https://s1.example', false),
    );
    await settle(tester);
    expect(find.text('書源1', skipOffstage: false), findsNothing);
  });

  testWidgets('換回全部的那一格只建看得到的書源，畫面外的下一格才建', (tester) async {
    final provider = await openPage(tester, [
      for (var i = 0; i < 40; i++)
        source('s$i', '書源$i', group: i == 0 ? '分組' : null),
    ]);
    final rows = find.byType(GroupedSliceItem, skipOffstage: false);
    final settled = rows.evaluate().length;
    provider.setGroupFilter('分組');
    await tester.pumpAndSettle();
    expect(rows, findsOneWidget);

    provider.setGroupFilter(null);
    await tester.pump();
    final shown = rows.evaluate().length;
    expect(shown, lessThan(settled));
    expect(
      tester.getBottomLeft(rows.at(shown - 1)).dy,
      greaterThanOrEqualTo(600),
    );
    await tester.pump(const Duration(milliseconds: 8));
    expect(rows.evaluate().length, settled);
  });

  for (final interval in [8, 16, 33, 50]) {
    testWidgets('打開分組面板：外框先建、列分幾格建，每格隔 $interval 毫秒時露出來的都已建好', (tester) async {
      tester.view
        ..physicalSize = const Size(393, 852)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await openPage(tester, [
        for (var i = 0; i < 60; i++) source('s$i', '書源$i', group: '分組$i'),
      ]);
      final sheet = find.byType(AppBottomSheet, skipOffstage: false);
      final slices = find.descendant(
        of: sheet,
        matching: find.byType(GroupedSliceItem, skipOffstage: false),
      );
      final rows = find.descendant(
        of: sheet,
        matching: find.byType(GroupedRow, skipOffstage: false),
      );
      await tester.tap(find.byTooltip('分組'));
      await tester.pump();
      // 第一格整個在畫面下緣之外，只留每一列真正的高度。
      expect(tester.getTopLeft(sheet).dy, greaterThanOrEqualTo(852));
      expect(rows, findsNothing);
      final height = tester.getSize(sheet).height;

      var shown = 0;
      while (tester.getBottomLeft(sheet).dy > 852) {
        await tester.pump(Duration(milliseconds: interval));
        final now = rows.evaluate().length;
        // 手機照常跟得上時，一格最多三列。
        if (interval == 8) expect(now - shown, lessThanOrEqualTo(3));
        shown = now;
        for (final slice in slices.evaluate()) {
          final box = slice.renderObject! as RenderBox;
          if (box.localToGlobal(Offset.zero).dy >= 852) continue;
          expect(
            find.descendant(
              of: find.byElementPredicate((e) => identical(e, slice)),
              matching: find.byType(GroupedRow, skipOffstage: false),
            ),
            findsOneWidget,
          );
        }
      }
      await tester.pumpAndSettle();
      expect(tester.getSize(sheet).height, height);
      expect(rows.evaluate(), hasLength(slices.evaluate().length));
    });
  }

  testWidgets('系統關閉動畫時，分組面板的列一打開就到齊', (tester) async {
    await openPage(tester, [
      for (var i = 0; i < 9; i++) source('s$i', '書源$i', group: '分組$i'),
    ]);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pump();
    await tester.tap(find.byTooltip('分組'));
    await tester.pump();
    final sheet = find.byType(AppBottomSheet, skipOffstage: false);
    expect(
      find.descendant(
        of: sheet,
        matching: find.byType(GroupedRow, skipOffstage: false),
      ),
      findsNWidgets(10),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('選分組時面板邊收起邊換打勾，其他列不重建', (tester) async {
    final provider = await openPage(tester, [
      for (var i = 0; i < 6; i++) source('s$i', '書源$i', group: '分組$i'),
    ]);
    await openGroupSheet(tester);
    Finder row(String title) =>
        find.widgetWithText(GroupedRow, title, skipOffstage: false);
    final before = {for (var i = 0; i < 6; i++) i: tester.widget(row('分組$i'))};

    await tester.tap(find.text('分組2'));
    await tester.pump();
    // 面板先開始收，底下的清單下一格才換，不擠在同一格。
    expect(find.text('書源1', skipOffstage: false), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 8));
    expect(provider.selectedGroup, '分組2');
    expect(find.text('書源1', skipOffstage: false), findsNothing);
    // 打勾換到這一列。
    expect(
      find.descendant(
        of: row('分組2'),
        matching: find.byIcon(Icons.check_rounded),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    for (final i in [0, 1, 3, 4, 5]) {
      expect(tester.widget(row('分組$i')), same(before[i]), reason: '分組$i');
    }
    await tester.pumpAndSettle();
    expect(find.text('書源分組'), findsNothing);
  });

  testWidgets('選「全部」還原清單：面板蓋著的列晚點建，露出來的每一格都已經建好', (tester) async {
    await openPage(tester, [
      for (var i = 0; i < 40; i++)
        source('s$i', '書源$i', group: i < 5 ? '分組$i' : null),
    ]);
    final rows = find.byType(GroupedSliceItem, skipOffstage: false);
    final names = find.textContaining(RegExp(r'^書源\d+$'), skipOffstage: false);
    final settled = names.evaluate().length;
    final onScreen = [
      for (var i = 0; i < settled; i++)
        if (tester.getTopLeft(names.at(i)).dy < 600) i,
    ].length;
    await openGroupSheet(tester);
    await tester.tap(find.text('分組2'));
    await tester.pumpAndSettle();
    expect(names, findsOneWidget);

    await openGroupSheet(tester);
    await tester.tap(find.text('全部・小說源'));
    await tester.pump();
    final sheet = find.byType(AppBottomSheet, skipOffstage: false);
    final rowHeight = tester.getSize(rows.first).height;
    var before = names.evaluate().length;
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 8));
      final built = names.evaluate().length;
      if (frame == 0) {
        expect(built, greaterThan(before));
        expect(built, lessThan(onScreen - 3), reason: '面板蓋著的先不建');
      } else {
        // 蓋著的一格 4 列；最後畫面外預先建的 6 列照舊在同一格。
        expect(
          built - before,
          lessThanOrEqualTo(built > onScreen ? 6 : 4),
          reason: '第 $frame 格',
        );
      }
      before = built;
      // 面板上緣以上看得到的列都在。
      final top = sheet.evaluate().isEmpty
          ? 600.0
          : tester.getTopLeft(sheet).dy.clamp(0.0, 600.0);
      final last = tester.getTopLeft(names.at(built - 1)).dy;
      expect(last + rowHeight, greaterThanOrEqualTo(top), reason: '第 $frame 格');
    }
    await tester.pumpAndSettle();
    expect(names.evaluate().length, settled);
  });

  for (final (interval, dragged) in [
    for (final interval in [8, 16, 33, 50, 120])
      for (final dragged in [0.0, 60.0, 150.0]) (interval, dragged),
  ]) {
    testWidgets('換分組時面板往下收（先往下拖 $dragged 又彈回），每格隔 $interval 毫秒時露出來的書源列都已建好', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(393, 1200)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await openPage(tester, [
        for (var i = 0; i < 60; i++)
          source('s$i', '書源$i', group: '分組${i % 16}'),
      ]);
      await openGroupSheet(tester);
      await tester.tap(find.text('分組2'));
      await tester.pumpAndSettle();
      await openGroupSheet(tester);
      final sheet = find.byType(AppBottomSheet, skipOffstage: false);
      if (dragged > 0) {
        final open = tester.getTopLeft(sheet).dy;
        final finger = await tester.startGesture(
          tester.getCenter(find.text('書源分組')),
        );
        for (var i = 0; i < 10; i++) {
          await finger.moveBy(Offset(0, dragged / 10));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(tester.getTopLeft(sheet).dy, greaterThan(open));
        await tester.pump(const Duration(milliseconds: 300));
        await finger.up();
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(sheet).dy, open);
      }
      await tester.tap(find.text('全部・小說源'));
      await tester.pump();
      final seen = <double>[];
      while (sheet.evaluate().isNotEmpty) {
        await tester.pump(Duration(milliseconds: interval));
        final top = sheet.evaluate().isEmpty
            ? 1200.0
            : tester.getTopLeft(sheet).dy;
        seen.add(_blank(tester, top));
      }
      expect(seen, everyElement(0), reason: '每格露出但沒內容的高度');
      await tester.pumpAndSettle();
    });
  }

  testWidgets('換分組、面板收到一半就返回或離開頁面，清單照樣補齊、不出錯', (tester) async {
    for (final leave in [false, true]) {
      await openPage(tester, [
        for (var i = 0; i < 60; i++)
          source('s$i', '書源$i', group: '分組${i % 16}'),
      ]);
      await openGroupSheet(tester);
      await tester.tap(find.text('分組2'));
      await tester.pumpAndSettle();
      await openGroupSheet(tester);
      await tester.tap(find.text('全部・小說源'));
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      if (leave) {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 1));
        continue;
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(AppBottomSheet), findsNothing);
      expect(_blank(tester, 10000), 0);
      expect(find.text('書源0'), findsOneWidget);
    }
  });

  testWidgets('dragging groups updates the saved order', (tester) async {
    final provider = await openPage(tester, [
      source('a', '甲書源', group: 'A'),
      source('b', '乙書源', group: 'B'),
    ]);
    await openGroupSheet(tester);
    expect(provider.orderedUserGroups, ['A', 'B']);

    final handles = find.byIcon(Icons.drag_handle_rounded);
    expect(handles, findsNWidgets(2));
    await tester.drag(handles.last, const Offset(0, -90));
    await tester.pumpAndSettle();

    expect(provider.orderedUserGroups, ['B', 'A']);
    expect(
      getIt<SharedPreferences>().getString('explore_group_order_novel'),
      '["B","A"]',
    );
  });
}
