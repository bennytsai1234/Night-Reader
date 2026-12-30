import 'dart:async';
import 'dart:io' as io;
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/features/source_manager/widgets/select_action_bar.dart';
import 'package:night_reader/features/source_manager/widgets/source_check_status_bar.dart';
import 'package:night_reader/features/source_manager/widgets/source_item_tile.dart';
import 'package:night_reader/features/source_manager/widgets/source_list_skeleton.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/drag_reorder.dart';
import '../../support/glass_motion.dart';
import '../../support/haptics.dart';
import '../../support/tap_reach.dart';
import '../../support/path_providers.dart';
import '../../support/settle_io.dart';
import '../../support/source_daos.dart';

void main() {
  late AppDatabase db;
  late GatedSourceDao gatedDao;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    gatedDao = GatedSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(gatedDao);
    // 編輯頁把書源換網址時，書、搜尋結果與正文跟著搬。
    GetIt.instance.registerLazySingleton<BookDao>(() => BookDao(db));
    GetIt.instance.registerLazySingleton<CheckSourceService>(
      CheckSourceService.new,
    );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> pumpPage(WidgetTester tester, {int sources = 3}) async {
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(() async {
      for (var i = 0; i < sources; i++) {
        await dao.upsert(
          BookSource(
            bookSourceUrl: 'https://s$i.example',
            bookSourceName: '書源$i',
            searchUrl: '/s?q={{key}}',
            customOrder: i,
          ),
        );
      }
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.dark),
        home: const SourceManagerPage(),
      ),
    );
    await settleIo(tester);
  }

  testWidgets('lists every source row', (tester) async {
    await pumpPage(tester);

    for (var i = 0; i < 3; i++) {
      expect(find.text('書源$i'), findsOneWidget);
      expect(find.text('https://s$i.example'), findsOneWidget);
    }
  });

  testWidgets('書源列有零個或多個標籤與錯誤行時，分幀空位照實際列高', (tester) async {
    await pumpPage(tester, sources: 0);
    await tester.runAsync(
      () => gatedDao.upsertAll([
        BookSource(
          bookSourceUrl: 'https://plain.example',
          bookSourceName: '沒有功能的書源',
          customOrder: 0,
        ),
        BookSource(
          bookSourceUrl: 'https://multi.example',
          bookSourceName: '分類很多而且還有搜尋及發現的書源',
          bookSourceGroup: '常用',
          searchUrl: '/search',
          exploreUrl: '/explore',
          enabledExplore: false,
          customOrder: 1,
        ),
        BookSource(
          bookSourceUrl: 'https://error.example',
          bookSourceName: '回報錯誤的書源',
          searchUrl: '/search',
          bookSourceComment: '// Error: 網站回應格式錯誤而且訊息比較長，需要保留真正的兩行高度',
          customOrder: 2,
        ),
      ]),
    );
    final p = Provider.of<SourceManagerProvider>(
      tester.element(find.byType(Scaffold).last),
      listen: false,
    );
    await tester.runAsync(() => p.loadSources());
    await tester.pumpAndSettle();
    final tiles = find.byType(SourceItemTile);
    expect(tiles, findsNWidgets(3));
    for (final element in tiles.evaluate()) {
      final row = element.widget as SourceItemTile;
      final finder = find.byWidget(row);
      final height = tester.getSize(finder).height;
      final placeholder = SourceListSkeleton.rowHeightFor(
        tester.element(finder),
        row.source,
        progress: p.checkService.progressOf(row.source.bookSourceUrl),
      );
      expect(
        (height - placeholder).abs(),
        lessThan(2),
        reason: '${row.source.bookSourceName}: 內容 $height 骨架 $placeholder',
      );
    }
  });

  testWidgets('「更多」第一層五項，會展開的四項點了開第二層', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );
    Future<void> openMore() async {
      await tester.tap(find.bySemanticsLabel('更多操作'));
      await tester.pumpAndSettle();
    }

    await openMore();
    for (final label in ['分組與篩選', '排序方式', '加入書源', '校驗與修復']) {
      expect(
        find.descendant(
          of: find.ancestor(of: find.text(label), matching: find.byType(Row)),
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsOneWidget,
        reason: label,
      );
    }
    expect(find.text('按標籤刪除'), findsOneWidget);
    expect(find.text('網路匯入'), findsNothing);

    await tester.tap(find.text('加入書源'));
    await tester.pumpAndSettle();
    expect(find.text('網路匯入'), findsOneWidget);
    expect(find.text('新建書源'), findsOneWidget);
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();

    await openMore();
    await tester.tap(find.text('校驗與修復'));
    await tester.pumpAndSettle();
    expect(find.text('AI 服務設定'), findsOneWidget);
    await tester.tapAt(const Offset(5, 590));
    await tester.pumpAndSettle();

    await openMore();
    await tester.tap(find.text('排序方式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('按域名分組'));
    await tester.pumpAndSettle();
    expect(provider.groupByDomain, isTrue);

    // 「按域名分組」是獨立的開關，只有排序裡選中的那一項加粗。
    await openMore();
    await tester.tap(find.text('排序方式'));
    await tester.pumpAndSettle();
    FontWeight? weightOf(String label) => tester
        .widget<RichText>(
          find.descendant(
            of: find.text(label),
            matching: find.byType(RichText),
            matchRoot: true,
          ),
        )
        .text
        .style
        ?.fontWeight;
    expect(weightOf('手動排序'), FontWeight.w700);
    expect(weightOf('按域名分組'), isNot(FontWeight.w700));

    // 「倒序排列」也是開關：選了有勾，字不加粗。
    Finder checkOf(String label) => find.descendant(
      of: find.ancestor(of: find.text(label), matching: find.byType(Row)).first,
      matching: find.byIcon(Icons.check_rounded),
    );
    expect(checkOf('倒序排列'), findsNothing);
    await tester.tap(find.text('倒序排列'));
    await tester.pumpAndSettle();
    expect(provider.sortDesc, isTrue);
    await openMore();
    await tester.tap(find.text('排序方式'));
    await tester.pumpAndSettle();
    expect(checkOf('倒序排列'), findsOneWidget);
    expect(weightOf('倒序排列'), isNot(FontWeight.w700));
    expect(weightOf('手動排序'), FontWeight.w700);
  });

  testWidgets('多選「⋯」收成七項，連續選取要選兩個以上', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    bool enabled(String label) =>
        tester
            .widget<PressInk>(
              find.ancestor(
                of: find.text(label),
                matching: find.byType(PressInk),
              ),
            )
            .onTap !=
        null;
    Future<void> openBatch() async {
      await tester.tap(find.bySemanticsLabel('更多批次操作'));
      await tester.pumpAndSettle();
    }

    await openBatch();
    expect(enabled('連續選取'), isFalse);
    for (final label in ['啟用與停用', '分組', '匯出與分享', '校驗與修復']) {
      expect(
        find.descendant(
          of: find.ancestor(of: find.text(label), matching: find.byType(Row)),
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsOneWidget,
        reason: label,
      );
    }
    await tester.tapAt(const Offset(5, 300));
    await tester.pumpAndSettle();

    await tester.tap(find.text('書源2'));
    await tester.pumpAndSettle();
    await openBatch();
    expect(enabled('連續選取'), isTrue);
    await tester.tap(find.text('啟用與停用'));
    await tester.pumpAndSettle();
    expect(find.text('停用選中'), findsOneWidget);
    expect(find.text('停用發現'), findsOneWidget);
  });

  testWidgets('刪除一個書源後提示已刪除；被別的工作占住沒刪成時不提示', (tester) async {
    await pumpPage(tester);
    Future<void> openConfirm() async {
      await tester.longPress(find.text('書源1'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('刪除書源'));
      await tester.pumpAndSettle();
      expect(find.text('刪除「書源1」？'), findsOneWidget);
    }

    await openConfirm();
    // 確認框開著時這個書源正在改別的東西。
    final provider = tester
        .element(find.byType(SourceItemTile, skipOffstage: false).first)
        .read<SourceManagerProvider>();
    final gate = gatedDao.gate = Completer<void>();
    final toggling = provider.toggleEnabled(
      provider.allSources.firstWhere((s) => s.bookSourceName == '書源1'),
    );
    await tester.tap(find.text('刪除').last);
    await settleIo(tester);
    expect(find.text('已刪除書源'), findsNothing);
    gate.complete();
    gatedDao.gate = null;
    await tester.runAsync(() => toggling);
    await tester.pumpAndSettle();
    expect(find.text('書源1'), findsOneWidget);

    await openConfirm();
    await tester.tap(find.text('刪除').last);
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.text('書源1'), findsNothing);
    expect(find.text('已刪除書源'), findsOneWidget);
  });

  testWidgets('長按預覽、選取與反選各震一次', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    final vibrations = recordHaptics(tester);
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    expect(vibrations, ['HapticFeedbackType.mediumImpact']);
    vibrations.clear();
    for (final label in ['選取', '書源2', '反選', '全選', '全不選']) {
      await tester.tap(find.text(label).first);
      await tester.pumpAndSettle();
      expect(vibrations, ['HapticFeedbackType.selectionClick'], reason: label);
      vibrations.clear();
    }
  });

  testWidgets('拖曳書源時拿起與放下各震一次，放下後清單和儲存的順序一致', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('全選'));
    await tester.pumpAndSettle();
    final vibrations = recordHaptics(tester);
    final handles = find.byIcon(Icons.drag_handle_rounded);
    final offset =
        tester.getCenter(handles.at(1)) - tester.getCenter(handles.first);
    await tester.timedDrag(
      handles.first,
      offset + const Offset(0, 20),
      const Duration(milliseconds: 650),
    );
    await tester.pumpAndSettle();
    await settleIo(tester);
    await tester.pumpAndSettle();
    final saved = (await tester.runAsync(gatedDao.getAllPart))!
      ..sort((a, b) => a.customOrder.compareTo(b.customOrder));
    expect(saved.map((s) => s.bookSourceName), ['書源1', '書源0', '書源2']);
    expect(
      tester.getTopLeft(find.text('書源0')).dy,
      greaterThan(tester.getTopLeft(find.text('書源1')).dy),
    );
    expect(vibrations, [
      'HapticFeedbackType.mediumImpact',
      'HapticFeedbackType.lightImpact',
    ]);
  });

  group('長按直接拖著排', () {
    Future<List<String>> saved(WidgetTester tester) async {
      await settleIo(tester);
      await tester.pumpAndSettle();
      final sources = (await tester.runAsync(gatedDao.getAllPart))!
        ..sort((a, b) => a.customOrder.compareTo(b.customOrder));
      return [for (final source in sources) source.bookSourceName];
    }

    Offset rowOf(WidgetTester tester, String name) =>
        tester.getCenter(find.text(name));

    testWidgets('拖到後面、拖到前面，存下來', (tester) async {
      await pumpPage(tester);
      await dragToReorder(
        tester,
        rowOf(tester, '書源0'),
        rowOf(tester, '書源2') + const Offset(0, 8),
      );
      expect(await saved(tester), ['書源1', '書源2', '書源0']);
      await dragToReorder(
        tester,
        rowOf(tester, '書源0'),
        rowOf(tester, '書源1') - const Offset(0, 8),
      );
      expect(await saved(tester), ['書源0', '書源1', '書源2']);
      expect(rowOf(tester, '書源0').dy, lessThan(rowOf(tester, '書源1').dy));
    });

    testWidgets('長清單拖到下緣會自動捲動，放下後留在新的位置', (tester) async {
      await pumpPage(tester, sources: 100);
      await tester.pumpAndSettle();
      final list = find
          .ancestor(
            of: find.text('書源0'),
            matching: find.byType(CustomScrollView),
          )
          .first;
      final scroll = Scrollable.of(
        tester.element(find.byType(SourceItemTile).first),
      ).position;
      final bounds = tester.getRect(list);
      final gesture = await pickUp(tester, rowOf(tester, '書源0'));
      await gesture.moveTo(bounds.bottomCenter - const Offset(0, 12));
      for (var i = 0; i < 120; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(scroll.pixels, greaterThan(scroll.viewportDimension));
      expect(find.byType(SourceItemTile).evaluate().length, lessThan(40));
      await gesture.moveTo(bounds.center);
      await tester.pump(const Duration(milliseconds: 100));
      final at = scroll.pixels;
      await gesture.up();
      final names = await saved(tester);
      expect(names.indexOf('書源0'), greaterThan(3));
      expect(scroll.pixels, closeTo(at, 1));
    });

    testWidgets('沒移動就放開，開長按選單', (tester) async {
      await pumpPage(tester);
      final gesture = await pickUp(tester, rowOf(tester, '書源1'));
      expect(find.text('置頂'), findsNothing, reason: '還按著');
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('在此書源中搜尋'), findsOneWidget);
      expect(await saved(tester), ['書源0', '書源1', '書源2']);
    });

    testWidgets('照名稱排時不能拖，長按開選單', (tester) async {
      await pumpPage(tester);
      final provider = tester
          .element(find.text('書源0'))
          .read<SourceManagerProvider>();
      provider.setSortMode(2);
      await tester.pumpAndSettle();
      expect(provider.showsManualOrder, isFalse);
      final before = await saved(tester);
      final from = rowOf(tester, '書源0');
      final gesture = await pickUp(tester, from);
      await tester.pumpAndSettle();
      expect(find.text('在此書源中搜尋'), findsOneWidget, reason: '長按到就開');
      await moveFinger(tester, gesture, from, from + const Offset(0, 200));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(await saved(tester), before);
    });

    testWidgets('選取中按著列不能拖，只有把手能', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('全選'));
      await tester.pumpAndSettle();
      await dragToReorder(
        tester,
        rowOf(tester, '書源0'),
        rowOf(tester, '書源2') + const Offset(0, 8),
      );
      expect(await saved(tester), ['書源0', '書源1', '書源2']);

      final handle = tester.getCenter(find.byType(DragReorderHandle).first);
      final gesture = await tester.startGesture(handle);
      await moveFinger(tester, gesture, handle, handle + const Offset(0, 160));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(await saved(tester), ['書源1', '書源2', '書源0']);
    });

    testWidgets('選取中讀屏照樣能移動書源', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPage(tester);
      await tester.tap(find.text('全選'));
      await tester.pumpAndSettle();
      moveDownBySemantics(tester, find.text('書源0'));
      await tester.pumpAndSettle();
      expect(await saved(tester), ['書源1', '書源0', '書源2']);
      semantics.dispose();
    });

    testWidgets('左右滑的動作照舊', (tester) async {
      await pumpPage(tester);
      final before = rowOf(tester, '書源1');
      await tester.drag(find.text('書源1'), const Offset(-160, 0));
      await tester.pumpAndSettle();
      expect(rowOf(tester, '書源1').dx, lessThan(before.dx - 60));
      expect(rowOf(tester, '書源0').dx, before.dx);
      expect(await saved(tester), ['書源0', '書源1', '書源2']);
    });
  });

  testWidgets('rows stay laid out in selection mode', (tester) async {
    await pumpPage(tester);

    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();

    expect(find.text('1/3'), findsOneWidget);
    for (var i = 0; i < 3; i++) {
      expect(find.text('書源$i'), findsOneWidget);
    }
  });

  testWidgets('退出選取的每一幀都維持有效的列寬', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );
    provider.toggleSelect('https://s0.example');
    await tester.pumpAndSettle();

    provider.clearSelection();
    await tester.pump();
    for (
      var elapsed = 0;
      elapsed <= AppMotion.spring.inMilliseconds;
      elapsed += 16
    ) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(SourceItemTile).first).width,
        greaterThan(0),
      );
    }
    expect(find.bySemanticsLabel('書源0 啟用'), findsOneWidget);
  });

  testWidgets('不在多選時看不到勾選圈', (tester) async {
    // 平常停在卡片左緣外，看得到多寬取決於卡片的裁切。
    double visibleCircleWidth() {
      final tile = find.byType(SourceItemTile).first;
      final circle = tester.renderObject<RenderBox>(
        find.descendant(
          of: tile,
          matching: find.byWidgetPredicate(
            (widget) => widget is SelectionCircle,
          ),
        ),
      );
      final tileBox = tester.renderObject(tile);
      var visible = circle.localToGlobal(Offset.zero) & circle.size;
      for (var node = circle.parent; node != null && node != tileBox;) {
        if (node is RenderClipRRect) {
          visible = visible.intersect(
            node.localToGlobal(Offset.zero) & node.size,
          );
        }
        node = node.parent;
      }
      return math.max(0, visible.width);
    }

    await pumpPage(tester);
    await tester.pumpAndSettle();
    expect(visibleCircleWidth(), 0);

    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );
    provider.toggleSelect('https://s0.example');
    await tester.pumpAndSettle();
    expect(visibleCircleWidth(), greaterThan(0));

    provider.clearSelection();
    await tester.pumpAndSettle();
    expect(visibleCircleWidth(), 0);
  });

  testWidgets('篩選書源後開啟編輯再返回，不再叫出鍵盤', (tester) async {
    await pumpPage(tester);
    await tester.enterText(find.byType(TextField), 's0');
    await tester.pumpAndSettle();
    tester.testTextInput.hide();
    await tester.tap(find.text('書源0'));
    await tester.pumpAndSettle();
    expect(find.byType(SourceEditorPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('s0'), findsOneWidget);
    expect(find.text('書源1'), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.testTextInput.hasAnyClients, isFalse);
  });

  testWidgets('搜尋框只多空白時不重新建立相同的書源清單', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );
    provider.setSearchQuery('書源');
    await tester.pumpAndSettle();
    var changes = 0;
    void onChanged() => changes++;
    provider.addListener(onChanged);

    provider.setSearchQuery('書源 ');

    expect(changes, 0);
    provider.removeListener(onChanged);
  });

  testWidgets('首次內容在骨架下面一幀只建立一列書源', (tester) async {
    gatedDao.gate = Completer<void>();
    await pumpPage(tester, sources: 30);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.byType(SourceListSkeleton)),
      listen: false,
    );
    final perFrame = <int>[];
    var rows = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is SourceItemTile) rows++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);

    gatedDao.gate!.complete();
    for (var frame = 0; frame < 180; frame++) {
      rows = 0;
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
      perFrame.add(rows);
      if (!provider.isLoading &&
          find.byType(SourceListSkeleton).evaluate().isEmpty) {
        break;
      }
    }
    debugOnRebuildDirtyWidget = previous;

    expect(provider.totalSourceCount, 30);
    expect(find.byType(SourceListSkeleton), findsNothing);
    expect(find.byType(SourceItemTile), findsWidgets);
    expect(
      perFrame.every((count) => count <= 1),
      isTrue,
      reason: '每一幀建立的書源列數：$perFrame',
    );
  });

  testWidgets('沒有上次的紀錄時，列的高度分幾幀量好才換上清單', (tester) async {
    await tester.runAsync(
      () => gatedDao.upsertAll([
        for (var i = 0; i < 40; i++)
          BookSource(
            bookSourceUrl: 'https://long-address-$i.example',
            bookSourceName: '名稱各不相同的書源$i',
            bookSourceGroup: '分組$i',
            searchUrl: '/s?q={{key}}',
            customOrder: i,
          ),
      ]),
    );
    final gate = gatedDao.gate = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.dark),
        home: const SourceManagerPage(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(CoverRevealSlot), findsNothing);
    GroupedItemShape.forgetParagraphs();
    gate.complete();

    final laid = <int>[];
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      final before = GroupedItemShape.paragraphsLaidOut;
      await tester.pump(const Duration(milliseconds: 8));
      laid.add(GroupedItemShape.paragraphsLaidOut - before);
      if (find.byType(CoverRevealSlot).evaluate().isNotEmpty) break;
    }
    expect(find.byType(CoverRevealSlot), findsWidgets);
    expect(laid.where((count) => count > 0).length, greaterThan(1));
    // 換上清單的那一幀，佔位用的都是量過的。
    expect(laid.last, lessThanOrEqualTo(4), reason: '$laid');
    expect(laid, everyElement(lessThanOrEqualTo(20)), reason: '$laid');
    await tester.pumpAndSettle();
    expect(find.text('名稱各不相同的書源0'), findsOneWidget);
  });

  testWidgets('一個畫面的字多到記不住時，不會一直停在載入中', (tester) async {
    tester.view.physicalSize = const Size(400, 16000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => gatedDao.upsertAll([
        for (var i = 0; i < 300; i++)
          BookSource(
            bookSourceUrl: 'https://long-address-$i.example',
            bookSourceName: '名稱各不相同的書源$i',
            bookSourceGroup: '分組$i',
            searchUrl: '/s?q={{key}}',
            customOrder: i,
          ),
      ]),
    );
    final gate = gatedDao.gate = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.dark),
        home: const SourceManagerPage(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    GroupedItemShape.forgetParagraphs();
    gate.complete();
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 8));
      if (find.byType(CoverRevealSlot).evaluate().isNotEmpty) break;
    }
    expect(find.byType(CoverRevealSlot), findsWidgets);
  });

  testWidgets('停用一筆書源時，第 0 幀之後只重建那一列的開關', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );

    // 點下去那一幀照 ADR 0036 允許很重；之後的幀只重建被改的那一列的開關，
    // 列裡的字不跟著重建（ADR 0037 策略二）。
    // `builtOnce` 只在 debugPrintRebuildDirtyWidgets 開著時才會是 true。
    var switches = 0;
    final perFrame = <int>[];
    final previous = debugOnRebuildDirtyWidget;
    final previousPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    debugPrintRebuildDirtyWidgets = true;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (builtOnce && element.widget is GroupedSwitch) switches++;
    };
    addTearDown(() {
      debugOnRebuildDirtyWidget = previous;
      debugPrintRebuildDirtyWidgets = false;
      debugPrint = previousPrint;
    });

    // 卡住寫入，讓第 0 幀只做「鎖住那一列」；資料寫完的下一幀才改開關。
    gatedDao.gate = Completer<void>();
    await tester.tap(find.byType(GroupedSwitch).first);
    await tester.pump();
    gatedDao.gate!.complete();
    for (var frame = 0; frame < 20; frame++) {
      switches = 0;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      perFrame.add(switches);
      if (!provider.isSourceLocked('https://s0.example') &&
          !provider.allSources.first.enabled) {
        break;
      }
    }
    debugOnRebuildDirtyWidget = previous;
    debugPrintRebuildDirtyWidgets = false;
    debugPrint = previousPrint;

    expect(provider.allSources.first.enabled, isFalse);
    expect(
      perFrame.any((count) => count == 1),
      isTrue,
      reason: '被停用的那一列的開關要重建',
    );
    expect(
      perFrame.every((count) => count <= 1),
      isTrue,
      reason: '第 0 幀之後每一幀重建的開關數：$perFrame',
    );
    expect(
      tester.widgetList<GroupedSwitch>(find.byType(GroupedSwitch)).first.value,
      isFalse,
    );
  });

  testWidgets('切換一筆書源的發現時，只重建那一列的標籤與圓點', (tester) async {
    await pumpPage(tester, sources: 0);
    await tester.runAsync(
      () => gatedDao.upsertAll([
        BookSource(
          bookSourceUrl: 'https://explore.example',
          bookSourceName: '有發現的書源',
          searchUrl: '/search',
          exploreUrl: '/explore',
          enabledExplore: false,
          customOrder: 0,
        ),
      ]),
    );
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.byType(Scaffold).last),
      listen: false,
    );
    await tester.runAsync(() => provider.loadSources());
    await tester.pumpAndSettle();
    expect(find.text('停發'), findsOneWidget);

    // 點下去那一幀照 ADR 0036 允許很重；之後的幀只重建那一列的標籤與圓點，
    // 列裡其他東西不跟著重建（ADR 0037 策略二）。
    var contents = 0;
    var tags = 0;
    final contentFrames = <int>[];
    final tagFrames = <int>[];
    final previous = debugOnRebuildDirtyWidget;
    final previousPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {};
    debugPrintRebuildDirtyWidgets = true;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is SourceRowContent) contents++;
      if (element.widget is SourceFunctionTags) tags++;
    };
    addTearDown(() {
      debugOnRebuildDirtyWidget = previous;
      debugPrintRebuildDirtyWidgets = false;
      debugPrint = previousPrint;
    });

    unawaited(provider.toggleEnabledExplore(provider.allSources.single));
    for (var frame = 0; frame < 20; frame++) {
      contents = 0;
      tags = 0;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      contentFrames.add(contents);
      tagFrames.add(tags);
      if (!provider.isSourceLocked('https://explore.example') &&
          provider.allSources.single.enabledExplore) {
        break;
      }
    }
    debugOnRebuildDirtyWidget = previous;
    debugPrintRebuildDirtyWidgets = false;
    debugPrint = previousPrint;

    expect(provider.allSources.single.enabledExplore, isTrue);
    expect(
      contentFrames.every((count) => count == 0),
      isTrue,
      reason: '列裡其他東西不重建：$contentFrames',
    );
    expect(
      tagFrames.any((count) => count == 1),
      isTrue,
      reason: '那一列的標籤要重建：$tagFrames',
    );
    expect(
      tagFrames.every((count) => count <= 1),
      isTrue,
      reason: '只重建那一列的標籤：$tagFrames',
    );
    expect(find.text('發'), findsOneWidget);
    expect(find.text('停發'), findsNothing);
    expect(
      tester.widget<SourceExploreDot>(find.byType(SourceExploreDot)).enabled,
      isTrue,
    );
  });

  testWidgets('「已停用」篩選下停用一筆，清單跟著重算', (tester) async {
    await pumpPage(tester);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );
    provider.setFilterGroup('已停用');
    await tester.pumpAndSettle();
    expect(find.text('找不到符合條件的書源'), findsOneWidget);

    await tester.runAsync(
      () => provider.toggleEnabled(provider.allSources.first),
    );
    await settleIo(tester);

    expect(find.text('書源0'), findsOneWidget);
    expect(find.text('書源1'), findsNothing);
  });

  testWidgets('進多選時搜尋框是同一個、留在原位，兩側的玻璃只改大小', (tester) async {
    await pumpPage(tester);
    await tester.enterText(find.byType(TextField), '書源');
    await tester.pumpAndSettle();
    final input = tester.state(find.byType(EditableText));
    final header = tester.getSize(find.byType(GlassNavHeader));
    double trailingWidth() =>
        tester.getSize(find.byType(GlassMorph).last).width;
    final menuWidth = trailingWidth();

    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    final midway = trailingWidth();
    expect(midway, greaterThan(menuWidth));
    expectNoGlassUnderFade(tester);
    await tester.pumpAndSettle();
    expect(trailingWidth(), greaterThan(midway));

    expect(tester.state(find.byType(EditableText)), same(input));
    expect(find.text('書源').hitTestable(), findsOneWidget);
    expect(tester.getSize(find.byType(GlassNavHeader)), header);
    final field = tester.getRect(find.byType(SearchField));
    final buttons = find.byType(GlassMorph);
    expect(field.left - tester.getRect(buttons.first).right, AppSpacing.md);
    expect(tester.getRect(buttons.last).left - field.right, AppSpacing.md);
  });

  testWidgets('系統關閉動畫時進出多選：直接換好，不出錯', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpPage(tester);
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(find.text('完成'), findsNothing);
  });

  testWidgets('進出多選那一格先不動列尾，下一格每一列一起換', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    final handle = find.byIcon(Icons.drag_handle_rounded);
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    expect(handle, findsNothing);

    await tester.tap(find.text('選取'));
    await tester.pump();
    expect(find.text('完成'), findsOneWidget);
    expect(handle, findsNothing);
    await tester.pump();
    expect(handle, findsNWidgets(3));
    await tester.pumpAndSettle();

    await tester.tap(find.text('完成'));
    await tester.pump();
    expect(find.byType(SourceEnabledSwitch), findsNothing);
    await tester.pump();
    expect(find.byType(SourceEnabledSwitch), findsNWidgets(3));
    await tester.pumpAndSettle();
    expect(handle, findsNothing);
  });

  testWidgets('系統關閉動畫時列尾和頁首同一格換好', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpPage(tester);
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pump();
    expect(find.text('完成'), findsOneWidget);
    expect(find.byIcon(Icons.drag_handle_rounded), findsNWidgets(3));
  });

  testWidgets('多選途中可以換關鍵字接著勾，先前勾的還在', (tester) async {
    await pumpPage(tester);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '書源2');
    await settleIo(tester);
    expect(find.text('書源0'), findsNothing);
    expect(find.text('0/1，另選 1 個'), findsOneWidget);
    await tester.tap(find.text('全選'));
    await tester.pumpAndSettle();
    expect(find.text('1/1，另選 1 個'), findsOneWidget);

    await tester.tap(find.byTooltip('清除'));
    await settleIo(tester);
    expect(find.text('2/3'), findsOneWidget);
    expect(provider.selectedUrls, {'https://s0.example', 'https://s2.example'});
  });

  testWidgets('reloading keeps the list instead of a full-page spinner', (
    tester,
  ) async {
    await pumpPage(tester);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.text('書源0')),
      listen: false,
    );

    gatedDao.gate = Completer<void>();
    final reload = provider.loadSources();
    await tester.pump();
    expect(provider.isLoading, isTrue);
    expect(find.text('書源0'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    gatedDao.gate!.complete();
    await tester.runAsync(() => reload);
  });

  testWidgets('the group menu lists check marks and filters by them', (
    tester,
  ) async {
    // 手機尺寸、狀態列高度帶小數：選單比螢幕高時要能捲動，不能整個崩掉。
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.75;
    tester.view.padding = const FakeViewPadding(top: 130, bottom: 66);
    addTearDown(tester.view.reset);
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(() async {
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://broken.example',
          bookSourceName: '壞掉的書源',
          bookSourceGroup: '精選,${sourceRuntimeStatusTags.join(',')}',
          customOrder: 9,
        ),
      );
      for (var i = 0; i < 12; i++) {
        await dao.upsert(
          BookSource(
            bookSourceUrl: 'https://g$i.example',
            bookSourceName: '分組書源$i',
            bookSourceGroup: '自訂分組$i',
            customOrder: 10 + i,
          ),
        );
      }
    });
    await pumpPage(tester);

    // 分組與篩選在「更多」選單的第一層，點了接著開出第二層。
    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分組與篩選'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text(abnormalSourceGroupTag), findsOneWidget);

    await tester.tap(find.text(abnormalSourceGroupTag));
    await tester.pumpAndSettle();
    expect(find.textContaining('壞掉的書源'), findsOneWidget);
    expect(find.textContaining('書源0'), findsNothing);

    // 篩出校驗失敗的書源後，用底部工作列全選刪除。
    await tester.tap(find.text('全選'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('刪除'));
    await tester.pumpAndSettle();
    // 提示框蓋在工作列上，它的「刪除」是最後一個。
    await tester.tap(find.text('刪除').last);
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    final remaining = await tester.runAsync(dao.getAll);
    expect(
      remaining!.map((s) => s.bookSourceUrl),
      isNot(contains('https://broken.example')),
    );
    expect(remaining, hasLength(15));
  });

  testWidgets('「沒有異常」只留下校驗沒標異常的書源', (tester) async {
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(() async {
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://broken.example',
          bookSourceName: '壞掉的書源',
          bookSourceGroup:
              '$abnormalSourceGroupTag,$searchBrokenSourceGroupTag',
          customOrder: 9,
        ),
      );
    });
    await pumpPage(tester);

    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.byType(SourceItemTile).first),
      listen: false,
    );
    expect(provider.checkResultTags, [
      abnormalSourceGroupTag,
      searchBrokenSourceGroupTag,
    ]);
    expect(provider.userGroups, isNot(contains(abnormalSourceGroupTag)));

    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分組與篩選'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(SourceManagerProvider.noAbnormalFilter));
    await tester.pumpAndSettle();
    expect(find.textContaining('壞掉的書源'), findsNothing);
    expect(find.textContaining('書源0'), findsOneWidget);
  });

  testWidgets('編輯頁先存檔（登入）後直接返回，書源清單照新的書名、網址顯示', (tester) async {
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(
      () => dao.upsert(
        BookSource(
          bookSourceUrl: 'https://edit-old.example',
          bookSourceName: '舊名稱',
          loginUrl: '@js: function login() {}',
          loginUi: '[{name: "帳號", type: "text"}]',
          customOrder: 0,
        ),
      ),
    );
    await pumpPage(tester, sources: 0);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.byType(Scaffold).last),
      listen: false,
    );
    await tester.runAsync(() => provider.loadSources());
    await tester.pumpAndSettle();

    await tester.tap(find.text('舊名稱'));
    await tester.pumpAndSettle();
    expect(find.byType(SourceEditorPage), findsOneWidget);
    final editorFields = find.descendant(
      of: find.byType(SourceEditorPage),
      matching: find.byType(TextField),
    );
    await tester.enterText(editorFields.at(0), '新名稱');
    await tester.enterText(editorFields.at(1), 'https://edit-new.example');

    // 登入會先存檔再開登入頁；不按登入，直接回編輯頁、再回書源管理。
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登入'));
    for (
      var i = 0;
      i < 80 && find.byType(SourceLoginPage).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(SourceLoginPage), findsOneWidget);
    await tester.state<NavigatorState>(find.byType(Navigator).first).maybePop();
    await tester.pumpAndSettle();
    expect(find.byType(SourceEditorPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // 清單重讀是資料庫的非同步工作，輪流推進。
    for (var i = 0; i < 20 && find.text('新名稱').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(find.byType(SourceEditorPage), findsNothing);
    expect(find.text('新名稱'), findsOneWidget);
    expect(find.text('https://edit-new.example'), findsOneWidget);
    expect(find.text('舊名稱'), findsNothing);
  });

  testWidgets('篩選「可以登入」只留有登入網址的書源', (tester) async {
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(() async {
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://login.example',
          bookSourceName: '有登入網址',
          loginUrl: '@js: function login() {}',
          customOrder: 0,
        ),
      );
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://plain.example',
          bookSourceName: '沒有登入網址',
          customOrder: 1,
        ),
      );
    });
    await pumpPage(tester, sources: 0);
    final provider = Provider.of<SourceManagerProvider>(
      tester.element(find.byType(Scaffold).last),
      listen: false,
    );
    await tester.runAsync(() => provider.loadSources());
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsLabel('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分組與篩選'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('可以登入'));
    await tester.pumpAndSettle();

    expect(find.text('有登入網址'), findsOneWidget);
    expect(find.text('沒有登入網址'), findsNothing);
    expect(provider.filterGroup, '可以登入');
  });

  testWidgets('名稱旁的分組只列使用者的分組，校驗結果只在狀態標籤出現一次', (tester) async {
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(() async {
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://broken.example',
          bookSourceName: '壞掉的書源',
          bookSourceGroup:
              '精選,$abnormalSourceGroupTag,$searchBrokenSourceGroupTag',
          customOrder: -1,
        ),
      );
    });
    await pumpPage(tester);

    final tile = find.ancestor(
      of: find.text('壞掉的書源'),
      matching: find.byType(SourceItemTile),
    );
    Finder inTile(String text) =>
        find.descendant(of: tile, matching: find.text(text));
    expect(inTile('精選'), findsOneWidget);
    expect(inTile(searchBrokenSourceGroupTag), findsOneWidget);
    expect(inTile(abnormalSourceGroupTag), findsNothing);
    expect(
      find.descendant(of: tile, matching: find.textContaining(',')),
      findsNothing,
    );
  });

  testWidgets('分組只有「異常」、沒有狀態標籤時照列，提示不會不見', (tester) async {
    final dao = GetIt.instance<BookSourceDao>();
    await tester.runAsync(() async {
      await dao.upsert(
        BookSource(
          bookSourceUrl: 'https://abnormal.example',
          bookSourceName: '只標異常的書源',
          bookSourceGroup: abnormalSourceGroupTag,
          customOrder: -1,
        ),
      );
    });
    await pumpPage(tester);

    final tile = find.ancestor(
      of: find.text('只標異常的書源'),
      matching: find.byType(SourceItemTile),
    );
    expect(
      find.descendant(of: tile, matching: find.text(abnormalSourceGroupTag)),
      findsOneWidget,
    );
  });

  testWidgets('the batch toolbar stays at the bottom outside selection mode', (
    tester,
  ) async {
    await pumpPage(tester);

    expect(find.text('全選'), findsOneWidget);
    expect(find.text('0/3'), findsOneWidget);

    await tester.tap(find.text('全選'));
    await tester.pumpAndSettle();
    expect(find.text('3/3'), findsOneWidget);
    expect(find.text('反選'), findsOneWidget);
  });

  testWidgets('a tap up to 22 from the middle of a row switch is the switch, '
      'further out is the row', (tester) async {
    await pumpPage(tester);
    final target = find.byType(GroupedSwitch).first;
    final rect = tester.getRect(target);
    expect(rect.size, const Size(40, 24));

    expect(
      tapReaches(tester, rect.center - const Offset(0, 21), target),
      isTrue,
    );
    expect(
      tapReaches(tester, rect.center + const Offset(0, 21), target),
      isTrue,
    );
    expect(
      tapReaches(tester, rect.center - const Offset(0, 23), target),
      isFalse,
    );
  });

  testWidgets('a row switch reaches 2 past the track on both sides, the row '
      'end included, so it is 44 wide', (tester) async {
    await pumpPage(tester);
    final target = find.byType(GroupedSwitch).first;
    final rect = tester.getRect(target);
    expect(rect.size, const Size(40, 24));

    final far = reach(tester, rect, target, max: 8);
    expect(far.left, closeTo(2, 0.5));
    expect(far.right, closeTo(2, 0.5));
  });

  testWidgets('toggling one source leaves the other rows usable', (
    tester,
  ) async {
    await pumpPage(tester);

    // 卡住寫入，畫面停在「第一列修改中」。
    gatedDao.gate = Completer<void>();
    await tester.tap(find.byType(GroupedSwitch).first);
    await tester.pump();

    final switches = tester
        .widgetList<GroupedSwitch>(find.byType(GroupedSwitch))
        .toList();
    expect(switches.first.onChanged, isNull);
    expect(switches.skip(1).every((s) => s.onChanged != null), isTrue);

    gatedDao.gate!.complete();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  });

  testWidgets('entering selection moves the text without resizing it', (
    tester,
  ) async {
    await pumpPage(tester);
    // 篩選中沒有排序把手，列尾從開關換成空的，字的寬度也一樣（ADR 0037）。
    await tester.enterText(find.byType(TextField), 'example');
    await tester.pumpAndSettle();
    final textArea = find
        .ancestor(
          of: find.text('https://s0.example'),
          matching: find.byType(Column),
        )
        .first;
    final rest = tester.getRect(textArea);

    await tester.tap(find.text('全選'));
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getSize(textArea), rest.size);
    }
    await tester.pumpAndSettle();

    expect(find.byType(GroupedSwitch), findsNothing);
    expect(tester.getRect(textArea).left, greaterThan(rest.left + 30));
    // 沒有蓋到列尾留的位置。
    expect(
      tester.getRect(textArea).right,
      lessThan(tester.getRect(find.byType(SourceItemTile).first).right),
    );
  });

  group('first open', () {
    Finder skeletonRows() => find.descendant(
      of: find.byType(SourceListSkeleton),
      matching: find.byType(GroupedSliceItem),
    );

    testWidgets(
      'without a record: no rows, the search box and toolbar placed',
      (tester) async {
        gatedDao.gate = Completer<void>();
        await pumpPage(tester);

        // 還不知道有哪些書源：不畫列，也不先出「尚未加入書源」。
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(skeletonRows(), findsNothing);
        expect(find.text('尚未加入書源'), findsNothing);
        expect(find.byType(SearchField), findsOneWidget);
        expect(find.byType(SelectActionBar), findsOneWidget);
        final headerHeight = tester.getSize(find.byType(GlassNavHeader)).height;

        gatedDao.gate!.complete();
        await settleIo(tester);
        await tester.pumpAndSettle();

        expect(find.byType(SourceListSkeleton), findsNothing);
        expect(find.byType(SourceItemTile), findsWidgets);
        // 清單出現時頁首沒有長高。
        expect(
          tester.getSize(find.byType(GlassNavHeader)).height,
          headerHeight,
        );
      },
    );

    testWidgets('the list shows where the remembered rows were', (
      tester,
    ) async {
      await pumpPage(tester);
      await tester.pumpWidget(const SizedBox());

      gatedDao.gate = Completer<void>();
      await pumpPage(tester);
      final skeletonTop = tester.getTopLeft(skeletonRows().first).dy;
      gatedDao.gate!.complete();
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byType(SourceItemTile).first).dy,
        skeletonTop,
      );
    });

    testWidgets('remembers how many sources there were', (tester) async {
      await pumpPage(tester);
      await tester.pumpWidget(const SizedBox());

      gatedDao.gate = Completer<void>();
      await pumpPage(tester, sources: 0);
      // 上次讀到 3 個書源，骨架就畫 3 列。
      expect(skeletonRows(), findsNWidgets(3));
      gatedDao.gate!.complete();
      await settleIo(tester);
    });

    testWidgets('a record of 3 but none read this time: straight to the empty '
        'page', (tester) async {
      await pumpPage(tester);
      await tester.pumpWidget(const SizedBox());
      final dao = GetIt.instance<BookSourceDao>();
      await tester.runAsync(() async {
        for (var i = 0; i < 3; i++) {
          await dao.deleteByUrl('https://s$i.example');
        }
      });

      gatedDao.gate = Completer<void>();
      await pumpPage(tester, sources: 0);
      expect(skeletonRows(), findsNWidgets(3));
      expect(find.text('尚未加入書源'), findsNothing);
      gatedDao.gate!.complete();
      await settleIo(tester);
      // 骨架不先變形，直接換成空頁。
      await tester.pumpAndSettle();
      expect(find.byType(SourceListSkeleton), findsNothing);
      expect(find.text('尚未加入書源'), findsOneWidget);
    });

    testWidgets('draws each row from the sources seen last time', (
      tester,
    ) async {
      List<List<Rect>> rowMarks() => [
        for (final row
            in find
                .descendant(
                  of: find.byType(SourceListSkeleton),
                  matching: find.byType(SkeletonShapes),
                )
                .evaluate())
          [
            for (final mark in (row.widget as SkeletonShapes).shapes(row.size!))
              mark.rect,
          ],
      ];

      await pumpPage(tester);
      await tester.pumpWidget(const SizedBox());

      // 書源還沒讀到：照上次記下的那幾列畫。
      gatedDao.gate = Completer<void>();
      await pumpPage(tester);
      final remembered = rowMarks();
      gatedDao.gate!.complete();
      await settleIo(tester);
      await tester.pump();
      // 讀到後、換場前照真正的書源畫：每一條都沒變，骨架不會先變一次樣子。
      final loaded = rowMarks();

      expect(remembered, hasLength(3));
      expect(loaded, remembered);
    });

    testWidgets('remembers every source even when reloaded while filtered', (
      tester,
    ) async {
      await pumpPage(tester);
      final provider = Provider.of<SourceManagerProvider>(
        tester.element(find.byType(SourceItemTile).first),
        listen: false,
      );
      // 搜尋中校驗完成或同步通知重讀：畫面上只剩一個書源。
      provider.setSearchQuery('書源2');
      await tester.runAsync(() => provider.loadSources(showLoading: false));
      await settleIo(tester);
      await tester.pumpWidget(const SizedBox());

      // 下次打開搜尋回到空白，骨架照全部書源的手動順序畫。
      gatedDao.gate = Completer<void>();
      await pumpPage(tester);
      final reopened = Provider.of<SourceManagerProvider>(
        tester.element(find.byType(SourceListSkeleton)),
        listen: false,
      );
      expect(
        [for (final row in reopened.lastRows) row.name],
        ['書源0', '書源1', '書源2'],
      );
      gatedDao.gate!.complete();
      await settleIo(tester);
    });

    testWidgets('no sources last time: search box and toolbar stay, greyed', (
      tester,
    ) async {
      await GetIt.instance<SharedPreferences>().setInt(
        'source_manager_last_count',
        0,
      );
      gatedDao.gate = Completer<void>();
      await pumpPage(tester, sources: 0);

      // 一律畫出（ADR 0059）：沒有書源時搜尋框與工具列也在，搜尋框灰掉。
      expect(skeletonRows(), findsNothing);
      expect(
        tester.widget<SearchField>(find.byType(SearchField)).enabled,
        isFalse,
      );
      expect(find.byType(SelectActionBar), findsOneWidget);
      // 還沒校驗過、也沒有校驗在跑：狀態列不佔位置。
      expect(find.byType(SourceCheckStatusBar), findsNothing);
      expect(find.text('尚未加入書源'), findsNothing);

      gatedDao.gate!.complete();
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(find.text('尚未加入書源'), findsOneWidget);
      expect(find.byType(SearchField), findsOneWidget);
      expect(find.byType(SelectActionBar), findsOneWidget);
    });

    for (final (label, record) in [('a string', 'bad'), ('negative', -3)]) {
      testWidgets('a damaged count record ($label) counts as no record', (
        tester,
      ) async {
        final prefs = GetIt.instance<SharedPreferences>();
        if (record is String) {
          await prefs.setString('source_manager_last_count', record);
        } else {
          await prefs.setInt('source_manager_last_count', record as int);
        }
        gatedDao.gate = Completer<void>();
        await pumpPage(tester);

        // 和沒有紀錄一樣：當作有書源，留好搜尋框與工具列，不畫列。
        expect(tester.takeException(), isNull);
        expect(skeletonRows(), findsNothing);
        expect(find.byType(SearchField), findsOneWidget);
        expect(find.byType(SelectActionBar), findsOneWidget);

        gatedDao.gate!.complete();
        await settleIo(tester);
        await tester.pumpAndSettle();
        expect(find.text('書源0'), findsOneWidget);
        expect(prefs.get('source_manager_last_count'), 3);
      });
    }

    testWidgets('the header keeps its height when the record was wrong', (
      tester,
    ) async {
      await GetIt.instance<SharedPreferences>().setInt(
        'source_manager_last_count',
        0,
      );
      gatedDao.gate = Completer<void>();
      await pumpPage(tester);
      final before = tester.getSize(find.byType(GlassNavHeader)).height;
      expect(
        tester.widget<SearchField>(find.byType(SearchField)).enabled,
        isFalse,
      );

      gatedDao.gate!.complete();
      await settleIo(tester);
      await tester.pumpAndSettle();

      // 搜尋框一直在，讀完發現有書源只是變成能用，頁首不長高、清單不讓位。
      expect(tester.getSize(find.byType(GlassNavHeader)).height, before);
      expect(
        tester.widget<SearchField>(find.byType(SearchField)).enabled,
        isTrue,
      );
      expect(find.byType(SelectActionBar), findsOneWidget);
    });
  });

  group('同步套用別台的書源', () {
    late SourceSync sync;

    setUp(() async {
      // 刪書源時要清掉它存的登入資訊（快取資料表與快取資料夾）。
      GetIt.instance.registerSingleton<CacheDao>(CacheDao(db));
      final appDir = io.Directory.systemTemp.createTempSync('nr-source-sync-');
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = SinglePath(appDir.path);
      addTearDown(() {
        PathProviderPlatform.instance = previous;
        appDir.deleteSync(recursive: true);
      });
      sync = SourceSync(
        dao: gatedDao,
        bookDao: BookDao(db),
        prefs: GetIt.instance<SharedPreferences>(),
      );
    });

    BookSource source(String id, String name) => BookSource(
      bookSourceUrl: 'https://$id.example',
      bookSourceName: name,
      searchUrl: '/s?q={{key}}',
    );

    Future<void> applyRemote(
      WidgetTester tester,
      Map<String, SyncRecord> remote,
    ) async {
      await tester.runAsync(() => sync.apply(remote));
      await settleIo(tester);
    }

    testWidgets('開著的書源管理跟著新增、修改、刪除更新，不用手動重讀', (tester) async {
      await pumpPage(tester, sources: 1);
      expect(find.text('書源0'), findsOneWidget);

      await applyRemote(tester, {
        'https://new.example': SourceSync.recordOf(source('new', '別台新增')),
      });
      expect(find.text('書源0'), findsOneWidget);
      expect(find.text('別台新增'), findsOneWidget);

      await applyRemote(tester, {
        'https://new.example': SourceSync.recordOf(source('new', '別台改名')),
      });
      expect(find.text('別台新增'), findsNothing);
      expect(find.text('別台改名'), findsOneWidget);

      await applyRemote(tester, {
        'https://s0.example': const SyncRecord(
          time: 0,
          data: {},
          deleted: true,
        ),
      });
      expect(find.text('書源0'), findsNothing);
      expect(find.text('別台改名'), findsOneWidget);
    });

    testWidgets('開著時從外面的連結匯入書源，清單馬上看得到', (tester) async {
      await pumpPage(tester, sources: 0);
      expect(find.text('外面來的'), findsNothing);

      final context = tester.element(find.byType(SourceManagerPage));
      final done = importSourcesWithPreview(
        context,
        '[{"bookSourceUrl":"https://outside.example",'
        '"bookSourceName":"外面來的","bookSourceType":0,'
        '"searchUrl":"/s?q={{key}}"}]',
      );
      await settleIo(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.text('匯入 1 個'));
      await settleIo(tester);
      await tester.pumpAndSettle();
      await settleIo(tester);
      await tester.pumpAndSettle();
      await done;

      expect(find.text('外面來的'), findsOneWidget);
    });

    testWidgets('沒有實際改到這台的書源時不通知', (tester) async {
      await pumpPage(tester, sources: 1);
      final applied = SourceSync.applied.value;

      await applyRemote(tester, {
        'https://gone.example': const SyncRecord(
          time: 0,
          data: {},
          deleted: true,
        ),
      });

      expect(SourceSync.applied.value, applied);
    });

    testWidgets('頁面關掉後不再聽同步，也不重讀', (tester) async {
      await pumpPage(tester, sources: 1);
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pumpAndSettle();

      await applyRemote(tester, {
        'https://new.example': SourceSync.recordOf(source('new', '別台新增')),
      });

      expect(tester.takeException(), isNull);
    });

    testWidgets('被別的頁面蓋著時等露出來才重讀（ADR 0018）', (tester) async {
      await pumpPage(tester, sources: 1);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push(
          MaterialPageRoute<void>(builder: (_) => const Text('上面那頁')),
        ),
      );
      await tester.pumpAndSettle();

      await applyRemote(tester, {
        'https://new.example': SourceSync.recordOf(source('new', '別台新增')),
      });
      navigator.pop();
      await tester.pump();
      // 返回動畫還在播：還沒讀。
      await tester.pump(const Duration(milliseconds: 50));
      await settleIo(tester);
      expect(find.text('別台新增'), findsNothing);

      await tester.pumpAndSettle();
      await settleIo(tester);
      expect(find.text('別台新增'), findsOneWidget);
    });
  });

  testWidgets('多選刪除後提示刪了幾個；清單被別的工作占住沒刪成時不提示', (tester) async {
    await pumpPage(tester);
    await tester.pumpAndSettle();
    await tester.longPress(find.text('書源0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('書源1'));
    await tester.pumpAndSettle();
    final provider = tester
        .element(find.byType(SourceItemTile, skipOffstage: false).first)
        .read<SourceManagerProvider>();
    expect(provider.selectedUrls, hasLength(2));
    Future<void> openConfirm() async {
      await tester.tap(find.text('刪除').first);
      await tester.pumpAndSettle();
      expect(find.text('刪除 2 個書源？'), findsOneWidget);
    }

    await openConfirm();
    // 確認框開著時另一個書源正在改別的東西。
    final gate = gatedDao.gate = Completer<void>();
    final toggling = provider.toggleEnabled(
      provider.allSources.firstWhere((s) => s.bookSourceName == '書源2'),
    );
    expect(provider.isMutationBusy, isTrue);
    await tester.tap(find.text('刪除').last);
    await settleIo(tester);
    expect(find.textContaining('已刪除'), findsNothing);
    gate.complete();
    gatedDao.gate = null;
    await tester.runAsync(() => toggling);
    await tester.pumpAndSettle();
    expect(provider.totalSourceCount, 3);

    await openConfirm();
    await tester.tap(find.text('刪除').last);
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(provider.totalSourceCount, 1);
    expect(find.text('已刪除 2 個書源'), findsOneWidget);
  });
}
