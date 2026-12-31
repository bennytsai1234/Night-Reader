import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_text_converter.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_page.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/glass_motion.dart';
import '../../support/navigation_budget.dart';
import '../../support/skeleton_match.dart';
import '../../support/screenshot.dart';
import '../../support/sheet_edges.dart';
import '../../support/sheet_entrance.dart';

/// 閱讀器內容重的三個面板（外觀與排版、朗讀、替換規則）滑入時先只畫骨架，滑到位
/// 才在骨架底下逐列建立內容（ADR 0029）。骨架照真的內容的高度畫：從露出來的
/// 第一幀到換成內容，面板的高度一格都不變。點下去的那一幀面板整個在畫面外，
/// 只建頁首。
///
/// 畫面比手機高（393×1200），三個面板都放得下、不會頂到最大高度，高度
/// 不對時面板真的會長高或縮短。
void main() {
  const screen = Size(393, 1200);
  final sheet = find.byType(BottomSheet);
  final skeleton = find.descendant(
    of: sheet,
    matching: find.byType(SkeletonShapes),
  );

  setUp(() => useSheetClock(Duration.zero));

  /// 這本書目前讀到的第三章，第一段換成很長的一段：替換規則的即時測試框
  /// 會填進這一段，超過三行。
  final longParagraph = kParagraphs.take(5).join();

  Future<void> openReaderOn(
    WidgetTester tester, {
    Size size = screen,
    double textScale = 1,
    Brightness brightness = Brightness.light,
    bool longSample = false,
    ReplaceRuleDao Function(AppDatabase db)? replaceDao,
  }) async {
    setUpScreenshot(tester, size: size);
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.runAsync(() async {
      await setUpApp();
      if (replaceDao != null) {
        getIt
          ..unregister<ReplaceRuleDao>()
          ..registerSingleton<ReplaceRuleDao>(replaceDao(getIt<AppDatabase>()));
      }
      await seedLibrary();
      if (longSample) {
        final chapter = (await getIt<ChapterDao>().getByBook(kBookUrl))[2];
        await ReaderChapterContentStore(
          chapterDao: getIt<ChapterDao>(),
          contentDao: getIt<ReaderChapterContentDao>(),
        ).saveRawContent(
          book: Book(bookUrl: kBookUrl, origin: kOrigin, name: '夜雨聽書'),
          chapter: chapter,
          content: [longParagraph, ...kParagraphs].join('\n'),
          saveChapterMetadata: false,
          // 換掉書庫已經放好的這一章。
          replaceStored: true,
        );
      }
    });
    await pumpApp(tester);
    await openReader(tester);
    await tester.tapAt(Offset(size.width / 2, size.height / 2));
    await settle(tester, const Duration(milliseconds: 800));
    await waitForText(tester);
  }

  /// 打開 [label] 面板：點下去那一幀整個在畫面外、還沒有骨架；露出來的第一幀
  /// 就有骨架、沒有最重的元件；之後每一幀的面板高度都和這一幀一樣，直到骨架
  /// 換完再多半秒；換完後內容沒有頂到面板的最大高度（不必捲動）。
  Future<void> expectSteadyEntrance(WidgetTester tester, String label) async {
    // 各面板裡最重的元件：步進列、定時的分段控制、即時測試的輸入框。
    final heavy = switch (label) {
      '排版' => find.byType(NumberStepperRow),
      '朗讀' => find.byType(GlassSegmented<SleepTimerOption>),
      _ => find.byType(TextField),
    };
    await tester.tap(
      label == '替換規則' ? find.byTooltip(label) : find.text(label),
    );
    await tester.pump();
    final bottom =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(
      tester.getRect(sheet).top,
      moreOrLessEquals(bottom),
      reason: '$label 點下去那一幀就露出來了',
    );
    expect(skeleton, findsNothing, reason: '$label 看不到的那一幀就量了骨架');
    await tester.pump(const Duration(milliseconds: 1));
    expect(heavy, findsNothing, reason: '$label 露出來的第一幀就建了內容');
    expect(skeleton, findsOneWidget, reason: '$label 露出來的第一幀沒有骨架');
    final first = tester.getSize(sheet);

    var frames = 0;
    var tail = 0;
    // 面板滑到位後骨架畫的樣子，換成內容後拿來和內容逐塊比。
    SkeletonLayout? drawn;
    double? lastTop;
    while (tail < 30) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
      frames++;
      if (skeleton.evaluate().isNotEmpty) {
        final top = tester.getRect(sheet).top;
        if (top == lastTop) drawn ??= skeletonLayoutOf(tester, skeleton);
        lastTop = top;
      }
      if (frames == 8) expectNoGlassUnderFade(tester);
      expect(
        tester.getSize(sheet),
        first,
        reason: '$label 第 $frames 幀的高度和滑入第一幀不同',
      );
      if (skeleton.evaluate().isEmpty) tail++;
      expect(frames, lessThan(600), reason: '$label 骨架一直沒換完');
    }
    expect(heavy, findsWidgets, reason: '$label 換場後沒有內容');
    // 每一行字、色票與按鈕都畫在內容的位置。替換規則的規則數是打開後才
    // 讀到的、測試框裡的字骨架畫成撐滿的行，不逐塊比。
    if (label != '替換規則') {
      final content = find.byType(GroupedSheetContent);
      expect(drawn, isNotNull, reason: '$label 骨架沒停下來過');
      expect(
        skeletonMismatches(
          drawn!,
          contentLayoutOf(tester, content),
          visible: tester.getRect(content),
        ),
        isEmpty,
        reason: '$label 骨架和換上的內容對不上',
      );
    }
    final scrollable = find
        .descendant(
          of: find.byType(GroupedSheetContent),
          matching: find.byType(Scrollable),
        )
        .first;
    expect(
      tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
      0,
      reason: '$label 頂到了面板的最大高度，量不出高度有沒有跳',
    );
  }

  Future<void> closePanel(WidgetTester tester) async {
    await goBack(tester);
    await rest(tester);
  }

  Future<void> finish(WidgetTester tester) async {
    await tearDownApp(tester);
    await tester.runAsync(() => getIt<AppDatabase>().close());
  }

  testWidgets('選中的正文風格排在後面時，骨架和內容從同一個位置排起', (tester) async {
    await openReaderOn(tester, brightness: Brightness.dark);
    tester
        .element(find.byType(ReaderPage))
        .read<ThemeSettingsProvider>()
        .setTextStyle(Brightness.dark, NightTextStyle.midnight);
    await rest(tester);
    await expectSteadyEntrance(tester, '排版');
    await closePanel(tester);
    await finish(tester);
  });

  for (final width in [320.0, 360.0]) {
    testWidgets('寬 $width 的手機，朗讀面板的色點與名稱換場時不橫移', (tester) async {
      await openReaderOn(tester, size: Size(width, 1200));
      await expectSteadyEntrance(tester, '朗讀');
      await closePanel(tester);
      await finish(tester);
    });
  }

  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets('三種面板滑入第一幀只畫骨架，換成內容前後高度不變（$brightness）', (tester) async {
      await openReaderOn(tester, brightness: brightness);
      for (final label in ['排版', '朗讀', '替換規則']) {
        await expectSteadyEntrance(tester, label);

        // 骨架墊的底色就是面板本身的底色，關閉鈕維持原樣。
        final contentContext = tester.element(find.byType(GroupedSheetContent));
        final background = label == '替換規則'
            ? AppChrome.of(contentContext).groupedBackground
            : Theme.of(contentContext).colorScheme.surface;
        expect(
          tester
              .widget<GroupedSheetContent>(find.byType(GroupedSheetContent))
              .background,
          background,
        );
        final painted = tester
            .widgetList<Material>(
              find.ancestor(
                of: find.byType(GroupedSheetContent),
                matching: find.byType(Material),
              ),
            )
            .map((material) => material.color)
            .firstWhere((color) => color != null && color.a > 0);
        expect(painted, background);
        final closeGlass = find.descendant(
          of: find.byTooltip('關閉'),
          matching: find.byType(GlassSurface),
        );
        expect(closeGlass, findsOneWidget);
        expectSheetAligned(tester);

        if (label == '替換規則') {
          // 鍵盤出現時面板照舊墊高，輸入框捲得到鍵盤上方。
          final field = find.byType(TextField);
          tester.view.viewInsets = const FakeViewPadding(bottom: 300 * 3);
          await tester.pump();
          await settle(tester, const Duration(milliseconds: 400));
          final body = find
              .descendant(
                of: find.byType(AppBottomSheet),
                matching: find.byType(SafeArea),
              )
              .first;
          expect(
            tester.getRect(body).bottom,
            lessThanOrEqualTo(screen.height - 300),
          );
          await tester.ensureVisible(field);
          await tester.pump();
          expect(
            tester.getRect(field).bottom,
            lessThanOrEqualTo(screen.height - 300),
          );
          tester.view.resetViewInsets();
          await tester.pump();
          await settle(tester, const Duration(milliseconds: 400));
        } else {
          expect(
            tester
                .widget<ReaderSheetScaffold>(find.byType(ReaderSheetScaffold))
                .maxHeightFactor,
            label == '排版' ? 0.6 : 0.9,
          );
        }
        await closePanel(tester);
      }
      await finish(tester);
    });
  }

  // 看不到的那一格只建頁首；手機忙、格與格隔得久時，下一格一次就滑上來一大截，
  // 露出來的當下整個面板都要已經有骨架或內容，不露空白。
  testWidgets('格距拉長時，三種面板露出來的每一格都有骨架或內容', (tester) async {
    await openReaderOn(tester);
    for (final label in ['排版', '朗讀', '替換規則']) {
      for (final gap in kSheetFrameGaps) {
        await tester.tap(
          label == '替換規則' ? find.byTooltip(label) : find.text(label),
        );
        await expectCoveredEntrance(tester, label, gap: gap);
        await settle(tester, const Duration(milliseconds: 400));
        await closePanel(tester);
      }
    }
    await finish(tester);
  });

  // 每量一列花多久由測試給，不跟著機器快慢變。慢手機一格量不完時，露得到的列
  // 仍然當格量完，高度也在露出來的第一格就定下來；只有內容比面板高、還露不到
  // 的列才留給後面幾格。
  for (final (size, spread) in const [
    (screen, false),
    (Size(393, 640), true),
  ]) {
    testWidgets('量字再慢，露出來的每一格都沒有空卡片、面板高度不變'
        '（畫面高 ${size.height.toInt()}）', (tester) async {
      await openReaderOn(tester, size: size);
      for (final label in ['排版', '朗讀', '替換規則']) {
        final heights = <double>{};
        for (final perRow in const [0, 1, 2]) {
          useSheetClock(Duration(milliseconds: perRow));
          for (final gap in kSheetFrameGaps) {
            await tester.tap(
              label == '替換規則' ? find.byTooltip(label) : find.text(label),
            );
            final entrance = await expectCoveredEntrance(
              tester,
              '$label 一列 $perRow 毫秒',
              gap: gap,
            );
            heights.add(entrance.height);
            final reason = '$label 一列 $perRow 毫秒、每格 $gap 毫秒';
            if (perRow == 0) {
              expect(entrance.measuring, 0, reason: reason);
            } else if (!spread) {
              expect(entrance.measuring, 1, reason: reason);
            } else if (label == '排版' && perRow == 2 && gap == 8) {
              expect(entrance.measuring, greaterThan(1), reason: reason);
            }
            await settle(tester, const Duration(milliseconds: 400));
            await closePanel(tester);
          }
        }
        expect(heights, hasLength(1), reason: '$label 的高度跟著量字快慢變');
      }
      await finish(tester);
    });
  }

  testWidgets('系統開「移除動畫」時，三種面板露出來的第一格只畫骨架', (tester) async {
    await openReaderOn(tester);
    removeAnimations(tester);
    for (final label in ['排版', '朗讀', '替換規則']) {
      for (final gap in const [16, 50, 300]) {
        await tester.tap(
          label == '替換規則' ? find.byTooltip(label) : find.text(label),
        );
        await expectSkeletonAfterSlide(tester, label, gap: gap);
        await closePanel(tester);
      }
    }
    await finish(tester);
  });

  // 放大字級時標題會換行（2 倍時「本書套用替換規則」排成兩行），步進列與
  // 組標題也跟著變高；骨架照字與可用寬度真的排。
  for (final scale in [1.3, 2.0]) {
    testWidgets('系統字級 $scale 倍時三種面板換成內容前後高度不變', (tester) async {
      await openReaderOn(tester, textScale: scale);
      for (final label in ['排版', '朗讀', '替換規則']) {
        await expectSteadyEntrance(tester, label);
        await closePanel(tester);
      }
      await finish(tester);
    });
  }

  // 點下去面板就滑上來，原文是之後才讀到、填進測試框的；測試框固定三行高，
  // 長的原文在框內捲動，面板從第一幀到換完都一樣高。
  testWidgets('即時測試框之後才填進很長的一段，替換規則面板高度不變', (tester) async {
    await openReaderOn(tester, longSample: true);
    await expectSteadyEntrance(tester, '替換規則');
    final field = tester.widget<TextField>(find.byType(TextField));
    // 測試原文是規則看到的寫法：轉過繁簡（預設簡轉繁，ADR 0084）。
    final converted = const ChineseTextConverter().convert(
      longParagraph,
      convertType: 1,
    );
    expect(field.controller!.text, converted);
    expect((field.minLines, field.maxLines), (3, 3));
    await closePanel(tester);
    await finish(tester);
  });

  // 規則數是面板打開後才讀的：讀不到時「管理規則」換成「規則讀取失敗／
  // 重試」。窄畫面放大字級時「規則讀取失敗」放不下一行，這一列只排一行
  // （截斷），換成失敗那一列面板也不長高。
  testWidgets('讀不到啟用的規則時，換成失敗那一列面板高度也不變', (tester) async {
    late _FlakyReplaceRuleDao dao;
    await openReaderOn(
      tester,
      size: const Size(320, 1600),
      textScale: 2,
      replaceDao: (db) => dao = _FlakyReplaceRuleDao(db),
    );
    // 閱讀器開書時已經讀好、記住了規則；之後才讀不到，只影響面板自己的讀取。
    dao.failing = true;
    await expectSteadyEntrance(tester, '替換規則');
    expect(find.text('規則讀取失敗'), findsOneWidget);

    // 重試仍讀不到時留在失敗那一列，錯誤不外漏；讀得到了就換回規則數。
    await tester.tap(find.text('重試'));
    await settle(tester, const Duration(milliseconds: 300));
    expect(find.text('規則讀取失敗'), findsOneWidget);
    dao.failing = false;
    await tester.tap(find.text('重試'));
    await settle(tester, const Duration(milliseconds: 300));
    final enabled = await tester.runAsync(
      () => dao.getEnabledForBook('夜雨聽書', kOrigin),
    );
    expect(
      tester.widget<GroupedRow>(find.widgetWithText(GroupedRow, '管理規則')).value,
      '${enabled!.length}',
    );
    await closePanel(tester);
    await finish(tester);
  });

  // 進管理頁前要先讀全部規則的快照，用來判斷回來時有沒有改動；讀不到時
  // 照樣進管理頁，回來當作有改動重載，錯誤不留給沒人等的 Future。
  testWidgets('進管理規則前讀不到規則快照，照樣進得去、錯誤不外漏', (tester) async {
    late _FlakyReplaceRuleDao dao;
    await openReaderOn(
      tester,
      replaceDao: (db) => dao = _FlakyReplaceRuleDao(db),
    );
    await expectSteadyEntrance(tester, '替換規則');
    dao.failNextGetAll = true;
    await tester.tap(find.text('管理規則'));
    await settle(tester, const Duration(milliseconds: 800));
    expect(tester.takeException(), isNull);
    expect(find.byType(ReaderReplaceRulePage), findsOneWidget);
    await goBack(tester);
    await settle(tester, const Duration(milliseconds: 800));
    expect(tester.takeException(), isNull);
    expect(find.text('管理規則'), findsOneWidget);
    await closePanel(tester);
    await finish(tester);
  });
}

/// [failing] 時讀不到這本書啟用的規則；[failNextGetAll] 時下一次讀全部規則
/// 失敗一次。
class _FlakyReplaceRuleDao extends ReplaceRuleDao {
  _FlakyReplaceRuleDao(super.attachedDatabase);

  bool failing = false;
  bool failNextGetAll = false;

  @override
  Future<List<ReplaceRule>> getAll() async {
    if (failNextGetAll) {
      failNextGetAll = false;
      throw StateError('資料庫讀不到');
    }
    return super.getAll();
  }

  @override
  Future<List<ReplaceRule>> getEnabledForBook(
    String name,
    String origin,
  ) async {
    if (failing) throw StateError('資料庫讀不到');
    return super.getEnabledForBook(name, origin);
  }
}
