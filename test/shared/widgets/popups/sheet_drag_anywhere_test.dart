import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/widgets/search_scope_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoSources extends Fake implements BookSourceDao {
  @override
  Future<List<BookSource>> getAll() async => const [];
}

/// 底部面板上任何地方往下拉都能收起：內容不用捲時直接帶動面板，內容要捲時
/// 先捲回頂端、同一次手勢繼續往下才帶動面板；放開照一半與每秒 700 px 的門檻
/// 收起或彈回，擋住返回與不能點外面關的面板不會被拉掉。
void main() {
  late ReaderSettingsController readerSettings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    readerSettings = ReaderSettingsController();
  });

  tearDown(() {
    readerSettings.dispose();
    return GetIt.instance.reset();
  });

  /// 手指要先越過這麼多才算拖曳，這一段不帶動面板。
  const slop = 18.0;

  /// 手指移動的步幅讓越過門檻那一步多少吃掉一點；曲線沒有接好時差的是
  /// 好幾十 px。
  const tolerance = 8.0;

  final sheet = find.byType(BottomSheet);
  final content = find.descendant(
    of: sheet,
    matching: find.byType(SingleChildScrollView),
  );
  final contentScrollable = find.descendant(
    of: content,
    matching: find.byType(Scrollable),
  );

  double top(WidgetTester tester) => tester.getTopLeft(sheet).dy;
  double scrolled(WidgetTester tester) =>
      tester.state<ScrollableState>(contentScrollable).position.pixels;

  List<Widget> rows(int count) => [
    for (var i = 0; i < count; i++)
      GroupedSection(children: [GroupedRow(title: '列 $i')]),
  ];

  /// [reader] 是閱讀器的面板，否則是一般面板；[rowCount] 小的內容不用捲。
  /// [canPop] 為 false 時面板用 [PopScope] 擋住返回；[withField] 時一般面板
  /// 最後多一張放輸入框的卡片。
  Future<void> open(
    WidgetTester tester, {
    required bool reader,
    required int rowCount,
    bool isDismissible = true,
    bool canPop = true,
    bool withField = false,
  }) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                if (reader) {
                  ReaderMenuSheet.show<void>(
                    context,
                    settings: readerSettings,
                    builder: (_) => PopScope(
                      canPop: canPop,
                      child: ReaderSheetScaffold(
                        title: '面板',
                        children: rows(rowCount),
                      ),
                    ),
                  );
                } else {
                  AppBottomSheet.showCustom<void>(
                    context: context,
                    isScrollControlled: true,
                    isDismissible: isDismissible,
                    builder: (_) => PopScope(
                      canPop: canPop,
                      child: AppBottomSheet(
                        title: '面板',
                        children: [
                          ...rows(rowCount),
                          if (withField)
                            const GroupedSection(
                              children: [GroupedTextFieldRow(hintText: '輸入')],
                            ),
                        ],
                      ),
                    ),
                  );
                }
              },
              child: const Text('開'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
  }

  /// 慢慢移 [distance]（往下為正），每秒遠低於甩出的速度。
  Future<void> move(
    WidgetTester tester,
    TestGesture gesture,
    double distance,
  ) async {
    const steps = 10;
    for (var i = 0; i < steps; i++) {
      await gesture.moveBy(Offset(0, distance / steps));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// 從 [from] 按下去再慢慢移 [distance]；回傳還按著的手勢。
  Future<TestGesture> pull(
    WidgetTester tester,
    Offset from,
    double distance,
  ) async {
    final gesture = await tester.startGesture(from);
    await move(tester, gesture, distance);
    return gesture;
  }

  for (final reader in [false, true]) {
    final kind = reader ? '閱讀器面板' : '一般面板';

    testWidgets('$kind：內容不用捲，從內容中間往下拉跟手、拉過一半收起', (tester) async {
      await open(tester, reader: reader, rowCount: 2);
      expect(scrolled(tester), 0);
      final start = top(tester);
      final height = tester.getSize(sheet).height;

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 0')),
        height * 0.3,
      );
      expect(top(tester) - start, closeTo(height * 0.3 - slop, tolerance));
      await move(tester, gesture, height * 0.5);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    });

    testWidgets('$kind：內容要捲，在頂端從內容中間往下拉跟手、拉過一半收起', (tester) async {
      await open(tester, reader: reader, rowCount: 40);
      final start = top(tester);
      final height = tester.getSize(sheet).height;

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 2')),
        height * 0.3,
      );
      expect(top(tester) - start, closeTo(height * 0.3 - slop, tolerance));
      await move(tester, gesture, height * 0.5);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    });

    testWidgets('$kind：慢慢拉不到一半就放開，彈回原位', (tester) async {
      await open(tester, reader: reader, rowCount: 40);
      final start = top(tester);
      final height = tester.getSize(sheet).height;

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 2')),
        height * 0.3,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);
    });

    testWidgets('$kind：從內容中間往下甩，不到一半也收起', (tester) async {
      await open(tester, reader: reader, rowCount: 40);

      await tester.fling(find.text('列 2'), const Offset(0, 120), 1500);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    });

    testWidgets('$kind：內容捲到一半往下拉，先把內容捲回頂端，面板才跟著動', (tester) async {
      await open(tester, reader: reader, rowCount: 40);
      final start = top(tester);
      await tester.drag(find.text('列 5'), const Offset(0, -300));
      await tester.pumpAndSettle();
      final before = scrolled(tester);
      expect(before, greaterThan(250));

      // 往下拉的量還不夠把內容捲回頂端：只捲內容。
      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 12')),
        100,
      );
      expect(scrolled(tester), closeTo(before - (100 - slop), tolerance));
      expect(top(tester), start);

      // 同一次手勢繼續往下，捲到頂以後多出來的才帶動面板。
      await move(tester, gesture, before);
      expect(scrolled(tester), 0);
      expect(top(tester) - start, closeTo(100 - slop, tolerance));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);
    });

    testWidgets('$kind：往上拉只捲內容，面板不動', (tester) async {
      await open(tester, reader: reader, rowCount: 40);
      final start = top(tester);

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 5')),
        -150,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(top(tester), start);
      expect(scrolled(tester), greaterThan(100));
    });

    testWidgets('$kind：先拉下去再往回收、放開，面板回到原位', (tester) async {
      await open(tester, reader: reader, rowCount: 40);
      final start = top(tester);

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 2')),
        200,
      );
      expect(top(tester), greaterThan(start + 100));
      await move(tester, gesture, -150);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);
    });

    testWidgets('$kind：從頁首拉到一半彈回後，再從內容拉還是跟手', (tester) async {
      await open(tester, reader: reader, rowCount: 40);
      final start = top(tester);
      final height = tester.getSize(sheet).height;

      final header = await pull(tester, Offset(200, start + 30), 100);
      expect(top(tester), greaterThan(start + 50));
      await header.up();
      await tester.pumpAndSettle();
      expect(top(tester), start);

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 2')),
        height * 0.3,
      );
      expect(top(tester) - start, closeTo(height * 0.3 - slop, tolerance));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(top(tester), start);
    });

    testWidgets('$kind：擋住返回時，拉過一半放開彈回、不會被關掉', (tester) async {
      await open(tester, reader: reader, rowCount: 40, canPop: false);
      final start = top(tester);
      final height = tester.getSize(sheet).height;

      // 從內容。
      var gesture = await pull(
        tester,
        tester.getCenter(find.text('列 2')),
        height * 0.8,
      );
      expect(top(tester), greaterThan(start + height * 0.5));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);

      // 從頁首。
      gesture = await pull(tester, Offset(200, start + 30), height * 0.8);
      expect(top(tester), greaterThan(start + height * 0.5));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);
    });
  }

  testWidgets('一般面板：不能點外面關掉的面板，往下拉也拉不掉', (tester) async {
    await open(tester, reader: false, rowCount: 40, isDismissible: false);
    final start = top(tester);

    // 從內容與頁首各拉一次，拉得比一半多。
    for (final from in [
      tester.getCenter(find.text('列 2')),
      Offset(200, start + 30),
    ]) {
      final gesture = await pull(tester, from, 500);
      expect(top(tester), start);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);
    }
  });

  testWidgets('一般面板：內容區不畫拉伸或發光，捲動夾在範圍內不彈跳', (tester) async {
    await open(tester, reader: false, rowCount: 40);
    expect(find.byType(StretchingOverscrollIndicator), findsNothing);
    expect(find.byType(GlowingOverscrollIndicator), findsNothing);
    expect(
      tester.state<ScrollableState>(contentScrollable).position.physics,
      isA<ClampingScrollPhysics>(),
    );
  });

  group('一般面板：鍵盤開著，面板墊高到鍵盤上面', () {
    /// 鍵盤的高度：面板墊高這麼多，墊高的那一截在鍵盤後面看不到。
    const keyboard = 300.0;

    /// 打開有輸入框的面板、點輸入框叫出鍵盤；回傳鍵盤上面看得到的面板高度。
    Future<double> openWithKeyboard(WidgetTester tester) async {
      await open(tester, reader: false, rowCount: 2, withField: true);
      await tester.showKeyboard(find.byType(TextField));
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      final visible = 800 - keyboard - top(tester);
      expect(visible, greaterThan(100));
      expect(tester.getSize(sheet).height, closeTo(visible + keyboard, 1));
      return visible;
    }

    testWidgets('看得到的部分慢慢拉過一半就收起，不用連鍵盤後面的一起算', (tester) async {
      final visible = await openWithKeyboard(tester);
      final start = top(tester);

      // 過了看得到的一半，還沒過整個面板（連墊高的那截）的一半。
      final distance = visible / 2 + keyboard / 4;
      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 0')),
        distance + slop,
      );
      final moved = top(tester) - start;
      expect(moved, greaterThan(visible / 2));
      expect(moved, lessThan((visible + keyboard) / 2));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
    });

    testWidgets('看得到的部分拉不到一半就放開，彈回原位', (tester) async {
      final visible = await openWithKeyboard(tester);
      final start = top(tester);

      final gesture = await pull(
        tester,
        tester.getCenter(find.text('列 0')),
        visible / 2 - 40 + slop,
      );
      expect(top(tester), greaterThan(start + 20));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(top(tester), start);
    });
  });

  testWidgets('動作表：從選項中間往下拉也能收起', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showAppActionSheet<String>(
                context: context,
                title: '字型',
                actions: const [AppSheetAction(label: '系統字型', value: 'a')],
              ),
              child: const Text('開'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);

    final gesture = await pull(
      tester,
      tester.getCenter(find.text('系統字型')),
      400,
    );
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
  });

  testWidgets('搜尋範圍面板：自己的拖曳照舊，從頁首往下拉收起一次', (tester) async {
    GetIt.instance.registerSingleton<BookSourceDao>(_NoSources());
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => SearchScopeSheet.show(
                context,
                currentScope: SearchScope(),
                groups: const ['常用'],
                onScopeChanged: (_) {},
              ),
              child: const Text('開'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開'));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);

    final gesture = await pull(tester, Offset(200, top(tester) + 30), 700);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(find.text('開'), findsOneWidget);
  });
}
