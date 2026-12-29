// 閱讀偏好頁的建構範圍（ADR 0029）：換頁那幾格不重建頁面裡的控制項、
// 進場時只畫骨架、播完才一格建一組，改一個設定只重建那一列。原本這三件事
// 都不成立：推入第 1 格與返回第 0、1 格各重建約 48 個 Focus，第 0 格把整頁
// 的列都建好，按一下字號整頁的列都重建。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });
  tearDown(GetIt.instance.reset);

  /// 手機大小的畫面，一個按鈕推入閱讀偏好（App 的換頁動畫）。
  Future<void> pumpHost(WidgetTester tester) async {
    tester.view.physicalSize = const Size(393, 852) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => ThemeSettingsProvider()),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const ReadingSettingsPage(),
                    ),
                  ),
                  child: const Text('開啟'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool inPage(Element element) =>
      element.findAncestorWidgetOfExactType<ReadingSettingsPage>() != null;

  /// 從現在起記下重建了哪幾列；用完把 [debugOnRebuildDirtyWidget] 清掉。
  Set<String> watchRebuiltRows() {
    // 每個重建的元件記在它所在的那一列（往上找）；不在任何一列裡的（清單
    // 的 keep-alive、組標題的「恢復預設」）不算。子元件換了新的 widget 也會
    // 經過這個回呼，整頁重建時每一列都會被記到。
    final rebuilt = <String>{};
    String? rowLabel(Widget widget) => switch (widget) {
      NumberStepperRow(:final label) => label,
      GroupedSwitchRow(:final title) => title,
      GroupedRow(:final title) => title,
      GlassSegmented() => 'GlassSegmented',
      _ => null,
    };
    // 頁面已經建好，這之後經過的都是重建。
    debugOnRebuildDirtyWidget = (element, _) {
      if (!inPage(element)) return;
      var label = rowLabel(element.widget);
      element.visitAncestorElements((ancestor) {
        label ??= rowLabel(ancestor.widget);
        return label == null;
      });
      if (label != null) rebuilt.add(label!);
    };
    return rebuilt;
  }

  testWidgets('推入與返回時，頁面裡的控制項不跟著路由的焦點重建', (tester) async {
    await pumpHost(tester);
    // `builtOnce` 只在 debugPrintRebuildDirtyWidgets 開著時才會是 true，
    // 自己記：第二次經過的元素才是重建。
    final built = <Element>{};
    final rebuilt = <String>[];
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is Focus && inPage(element) && !built.add(element)) {
        rebuilt.add(element.widget.toStringShort());
      }
    };
    try {
      await tester.tap(find.text('開啟'));
      await tester.pumpAndSettle();
      expect(find.byType(ReadingSettingsPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(ReadingSettingsPage))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(ReadingSettingsPage), findsNothing);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(rebuilt, isEmpty);
  });

  testWidgets('進場時只畫骨架，播完後一格建一列，都建好才換成內容', (tester) async {
    await pumpHost(tester);
    final sections = find.descendant(
      of: find.byType(ReadingSettingsPage, skipOffstage: false),
      matching: find.byType(GroupedSection, skipOffstage: false),
    );
    final skeleton = find.byType(SkeletonShapes, skipOffstage: false);
    // 已經建好的列：排隊的位置（[CoverRevealSlot]）底下不再是佔位的空白。
    int rowsBuilt() {
      var count = 0;
      for (final slot
          in find
              .descendant(
                of: find.byType(ReadingSettingsPage, skipOffstage: false),
                matching: find.byType(CoverRevealSlot, skipOffstage: false),
              )
              .evaluate()) {
        slot.visitChildren((child) {
          if (child.widget is! SizedBox) count++;
        });
      }
      return count;
    }

    await tester.tap(find.text('開啟'));
    // 推入的第一格：整個畫面的骨架是一個元件，一列都還沒建。
    await tester.pump();
    expect(sections, findsNothing);
    expect(skeleton, findsOneWidget);

    final route = ModalRoute.of(
      tester.element(find.byType(ReadingSettingsPage, skipOffstage: false)),
    )!;
    var built = 0;
    for (var frame = 1; skeleton.evaluate().isNotEmpty; frame++) {
      expect(frame, lessThan(300), reason: '骨架一直沒換掉');
      await tester.pump(const Duration(milliseconds: 16));
      final now = rowsBuilt();
      if (!route.animation!.isCompleted) {
        expect(sections, findsNothing, reason: '第 $frame 格還在換頁，不建內容');
      }
      expect(now - built, lessThanOrEqualTo(1), reason: '第 $frame 格建了好幾列');
      built = now;
    }
    expect(built, greaterThan(5));
    expect(sections, findsWidgets);

    await tester.pumpAndSettle();
    // 頁裡還有一個不能捲的清單，指定捲主清單；畫面外的組捲到才建。
    await tester.scrollUntilVisible(
      find.text('音量鍵翻頁'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(GroupedListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.text('音量鍵翻頁'), findsOneWidget);
  });

  testWidgets('按一下字號，只重建字號那一列', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    final rebuilt = watchRebuiltRows();
    try {
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      // 步進在 120ms 內沒有再按才提交給設定，提交後設定通知一次。
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(find.text('18.5'), findsOneWidget);
    // 每行字數的上限是畫面放得下的字數，跟著字號變（393 寬時 18 號放得下
    // 20 字、18.5 號 19 字），那一列跟著重建；上限沒變時不重建。字號離開
    // 預設值，排版卡片最後一列的「恢復預設」從灰掉變成可按，也跟著重建。
    expect(rebuilt.difference({'每行字數'}), {'字號', '恢復預設'});
  });

  testWidgets('多一列、少一列時，列數沒變的組不重建', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('隱藏系統狀態列'),
      200,
      scrollable: find
          .descendant(
            of: find.byType(GroupedListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.text('一起隱藏導覽列'), findsOneWidget);
    final rebuilt = watchRebuiltRows();
    try {
      await tester.tap(find.text('隱藏系統狀態列'));
      await tester.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    expect(find.text('一起隱藏導覽列'), findsNothing);
    // 排版、翻頁、自動翻頁、雷點清單、螢幕各組的列。
    expect(
      rebuilt.intersection({'字號', '行高', '翻頁時淡化重複行', '顯示插圖', '雷點清單', '螢幕常亮'}),
      isEmpty,
    );
    expect(rebuilt, contains('隱藏系統狀態列'));
  });

  testWidgets('一行放不到幾個字時，每行字數給的每個數都存得下', (tester) async {
    // 最大字號加上最寬的最少留白：393 寬的手機一行只放得下幾個字。
    final prefs = GetIt.instance<SharedPreferences>();
    await prefs.setDouble(PreferKey.readerFontSize, 40);
    await prefs.setDouble(PreferKey.readerPaddingHorizontal, 64);
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    final rowFinder = find.byWidgetPredicate(
      (w) => w is NumberStepperRow && w.label == '每行字數',
    );
    final row = tester.widget<NumberStepperRow>(rowFinder);
    final capacity = row.max.toInt();
    expect(capacity, lessThanOrEqualTo(6), reason: '這個情境要一行放不到 6 個字');
    expect(row.min, 1);

    await tester.tap(
      find.descendant(
        of: rowFinder,
        matching: find.byIcon(Icons.remove_rounded),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(prefs.getInt(PreferKey.readerLineChars), capacity - 1);
    expect(
      tester.widget<NumberStepperRow>(rowFinder).displayText,
      '${capacity - 1} 字',
    );
  });

  testWidgets('雷點清單從空白開始，能新增、修改、刪除、復原，全面同步保留原字', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('雷點清單'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('雷點清單'));
    await tester.pumpAndSettle();
    final prefs = GetIt.instance<SharedPreferences>();
    const key = PreferKey.readerMineWords;
    expect(prefs.containsKey(key), isFalse);
    Future<void> edit(String from, String word) async {
      await tester.tap(find.text(from));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText), word);
      await tester.pump();
      await tester.tap(find.text('確定'));
      await tester.pumpAndSettle();
    }

    await edit('新增', ' 失憶Ａ ');
    expect(prefs.getStringList(key), ['失憶Ａ']);
    await edit('失憶Ａ', '背叛');
    final sync = SettingsSync(prefs: prefs);
    final record = (await sync.local())[key]!;
    expect(record.data['v'], ['背叛']);
    await edit('背叛', '');
    expect(prefs.getStringList(key), isEmpty);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(prefs.getStringList(key), ['背叛']);
    await prefs.remove(key);
    await sync.apply({key: record});
    await tester.pumpAndSettle();
    expect(prefs.getStringList(key), ['背叛']);
    expect(find.text('背叛'), findsOneWidget);
  });

  testWidgets('翻頁時淡化重複行預設關閉，開啟後重讀和同步都保留', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    const label = '翻頁時淡化重複行';
    await tester.scrollUntilVisible(
      find.text(label),
      300,
      scrollable: find
          .descendant(
            of: find.byType(GroupedListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(
      tester
          .widget<GroupedSwitchRow>(
            find.widgetWithText(GroupedSwitchRow, label),
          )
          .value,
      isFalse,
    );
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    final prefs = GetIt.instance<SharedPreferences>();
    expect(prefs.getBool(PreferKey.readerFadeRepeatedLines), isTrue);
    expect(SettingsSync.keys, contains(PreferKey.readerFadeRepeatedLines));
    final settings = ReaderSettingsController();
    expect(settings.fadeRepeatedLines, isTrue);
    settings.dispose();
  });

  testWidgets('新書預設套用替換規則跟著開關，設定照舊同步', (tester) async {
    final prefs = GetIt.instance<SharedPreferences>();
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    Future<void> findRow() => tester.scrollUntilVisible(
      find.text('新書預設套用替換規則'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(GroupedListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );

    await findRow();
    expect(
      tester
          .widget<GroupedSwitchRow>(
            find.widgetWithText(GroupedSwitchRow, '新書預設套用替換規則'),
          )
          .value,
      isTrue,
    );
    expect(prefs.getBool(PreferKey.replaceEnableDefault), isNull);

    // 找到時可能還在畫面邊緣外的預備區。
    await tester.ensureVisible(find.text('新書預設套用替換規則'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新書預設套用替換規則'));
    await tester.pumpAndSettle();

    expect(prefs.getBool(PreferKey.replaceEnableDefault), isFalse);
    expect(
      Book(
        bookUrl: 'https://s.example/book/1',
        origin: 'https://s.example',
        name: '新加入書架的書',
        author: '作者',
      ).getUseReplaceRule(),
      isFalse,
    );
    expect(SettingsSync.keys, contains(PreferKey.replaceEnableDefault));

    await tester.tap(find.text('新書預設套用替換規則'));
    await tester.pumpAndSettle();
    expect(prefs.getBool(PreferKey.replaceEnableDefault), isTrue);
  });

  testWidgets('未讀章名預設顯示，改為隱藏後保存並跟著閱讀偏好同步', (tester) async {
    final prefs = GetIt.instance<SharedPreferences>();
    await pumpHost(tester);
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    final title = find.text('隱藏未讀章名');
    await tester.scrollUntilVisible(
      title,
      300,
      scrollable: find
          .descendant(
            of: find.byType(GroupedListView),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    bool hidden() => tester
        .widget<GroupedSwitchRow>(
          find.widgetWithText(GroupedSwitchRow, '隱藏未讀章名'),
        )
        .value;
    expect(hidden(), isFalse);
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(hidden(), isTrue);
    expect(prefs.getBool(PreferKey.hideUnreadChapterTitles), isTrue);
    expect(SettingsSync.keys, contains(PreferKey.hideUnreadChapterTitles));
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(hidden(), isFalse);
    expect(prefs.getBool(PreferKey.hideUnreadChapterTitles), isFalse);
  });
}
