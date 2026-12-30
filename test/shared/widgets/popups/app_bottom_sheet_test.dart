import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_controller.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

import '../../../support/opener.dart';

void main() {
  testWidgets('a bottom sheet sits above the keyboard', (tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    addTearDown(tester.view.reset);

    await pumpOpener(
      tester,
      (context) => AppBottomSheet.show<void>(
        context: context,
        title: '面板',
        children: [
          for (var i = 0; i < 12; i++)
            TextField(key: ValueKey(i), decoration: null),
        ],
      ),
      label: '開啟',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    // 面板內容（外框不含墊高的鍵盤內距）整個在鍵盤上方。
    final content = tester.getRect(
      find
          .descendant(
            of: find.byType(AppBottomSheet),
            matching: find.byType(SafeArea),
          )
          .first,
    );
    expect(content.bottom, lessThanOrEqualTo(800 - 320));

    // 最後一個輸入框捲進可視範圍後，整個在鍵盤上方。
    await tester.ensureVisible(find.byKey(const ValueKey(11)));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byKey(const ValueKey(11))).bottom,
      lessThanOrEqualTo(800 - 320),
    );
  });

  testWidgets('字放到最大時，面板標題縮到放得下、不被切掉；平常大小不變', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 568)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final title in const ['定時', '名稱很長、一行放不下的面板標題']) {
      for (final scale in const [1.0, 2.0, 2.4, 3.0]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        final reason = '「$title」字級 $scale';
        await tester.pumpWidget(const SizedBox());
        await pumpOpener(
          tester,
          (context) => AppBottomSheet.show<void>(
            context: context,
            title: title,
            children: const [SizedBox(height: 40)],
          ),
          label: '開啟',
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
        );
        await tester.tap(find.text('開啟'));
        await tester.pumpAndSettle();
        final toolbar = tester.getRect(find.byType(NavigationToolbar));
        final text = find.descendant(
          of: find.byType(SheetHeader),
          matching: find.byType(DragOverflowText),
        );
        final line = AppTextStyles.titleSm.fontSize! * scale * 1.3;
        // 文字自己的高度沒有被壓扁，畫出來的整個在頁首裡。
        expect(
          tester.renderObject<RenderBox>(text).size.height,
          greaterThanOrEqualTo(line.floorToDouble()),
          reason: '$reason被切掉',
        );
        final shown = tester.getRect(text);
        expect(shown.top, greaterThanOrEqualTo(toolbar.top), reason: reason);
        expect(shown.bottom, lessThanOrEqualTo(toolbar.bottom), reason: reason);
        if (scale <= 2.4) {
          expect(
            shown.height,
            closeTo(tester.renderObject<RenderBox>(text).size.height, 0.01),
            reason: '$reason不該縮小',
          );
        }
      }
    }
  });

  testWidgets('a long source name does not squeeze out the chapter title', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final menu = ReaderMenuController();
    addTearDown(menu.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.dark),
        home: Scaffold(
          body: Stack(
            children: [
              ReaderTopMenu(
                controlsVisible: visible,
                bookName: '書名',
                navigation: ReaderChapterNavigationState(
                  chapterCount: 1,
                  current: const AlwaysStoppedAnimation(0),
                  scrub: menu.scrub,
                  titleFor: (_) => '第一章 開始',
                ),
                originName: '🔥 範例書閣（優+發現）[2024.05 更新] 精品書源合集',
                onBack: () {},
                onAction: () {},
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.text('第一章 開始')).width, greaterThan(40));
  });

  testWidgets('點書源膠囊叫 onOpenOrigin；沒給時膠囊不能點', (tester) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final menu = ReaderMenuController();
    addTearDown(menu.dispose);
    var opened = 0;

    Future<void> pump(VoidCallback? onOpenOrigin) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ReaderTopMenu(
                controlsVisible: visible,
                bookName: '書名',
                navigation: ReaderChapterNavigationState(
                  chapterCount: 1,
                  current: const AlwaysStoppedAnimation(0),
                  scrub: menu.scrub,
                  titleFor: (_) => '第一章 開始',
                ),
                originName: '示范猫小说 · API',
                onBack: () {},
                onAction: () {},
                onOpenOrigin: onOpenOrigin,
              ),
            ],
          ),
        ),
      ),
    );

    await pump(() => opened++);
    await tester.tap(find.text('示范猫小说 · API'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(
      find.ancestor(
        of: find.text('示范猫小说 · API'),
        matching: find.byType(PressScale),
      ),
      findsOneWidget,
    );

    await pump(null);
    expect(
      find.ancestor(
        of: find.text('示范猫小说 · API'),
        matching: find.byType(PressScale),
      ),
      findsNothing,
      reason: '本地書沒有網頁，膠囊只是標籤',
    );
  });
}
