import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_sheets.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/opener.dart';

/// 閱讀選單與面板跟著每行字數對齊正文的左右邊。
void main() {
  Future<ReaderSettingsController> settingsWith(int lineChars) async {
    SharedPreferences.setMockInitialValues({
      PreferKey.readerLineChars: lineChars,
    });
    final getIt = GetIt.instance;
    if (getIt.isRegistered<SharedPreferences>()) {
      getIt.unregister<SharedPreferences>();
    }
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    return ReaderSettingsController();
  }

  tearDown(GetIt.instance.reset);

  test(
    'a phone that cannot fit the line keeps the menus where they were',
    () async {
      final settings = await settingsWith(32);
      addTearDown(settings.dispose);

      expect(settings.menuSideFor(412), isNull);
    },
  );

  test('on a phone the menus reach 4 past the text so line ends stay covered, '
      'between 4 and 16 from the screen edge', () async {
    final settings = await settingsWith(32);
    addTearDown(settings.dispose);

    // 預設留白（12 起）：選單在正文左右邊再往外 4。
    final text = settings.paddingHorizontalFor(412);
    expect(text, lessThan(20));
    expect(settings.menuInsetFor(412), text - 4);

    // 留白很寬：選單照原本離邊 16。
    settings.paddingHorizontal = 40;
    expect(settings.menuInsetFor(412), 16);

    // 正文貼著畫面邊：選單也留 4。
    settings.paddingHorizontal = 0;
    expect(settings.paddingHorizontalFor(412), lessThan(8));
    expect(settings.menuInsetFor(412), 4);
  });

  test('a narrowed text column puts the menus on its edges', () async {
    final settings = await settingsWith(32);
    addTearDown(settings.dispose);

    final side = settings.menuSideFor(1280);
    expect(side, isNotNull);
    expect(side, settings.paddingHorizontalFor(1280));
    expect(side, greaterThan(settings.paddingHorizontal));
  });

  test('fewer characters per line pull the menus further in', () async {
    final narrow = await settingsWith(20);
    addTearDown(narrow.dispose);
    final narrowSide = narrow.menuSideFor(1280)!;
    await GetIt.instance.reset();

    final wide = await settingsWith(40);
    addTearDown(wide.dispose);
    final wideSide = wide.menuSideFor(1280)!;

    expect(narrowSide, greaterThan(wideSide));
  });

  test('a very short line still leaves the menus wide enough for their '
      'buttons', () async {
    final settings = await settingsWith(3);
    addTearDown(settings.dispose);

    final side = settings.menuSideFor(1280)!;
    expect(1280 - side * 2, ReaderSettingsController.menuMinWidth);
  });

  group('reader panels', () {
    Future<void> openPanel(
      WidgetTester tester,
      ReaderSettingsController settings,
    ) async {
      tester.view.physicalSize = const Size(1280, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpOpener(
        tester,
        (context) => ReaderMenuSheet.show<void>(
          context,
          settings: settings,
          // 裡面放一層接得到點擊的底，點面板時點到的是面板本身。
          builder: (_) => const SizedBox(
            key: Key('panel'),
            height: 200,
            child: ColoredBox(color: Colors.transparent),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    double panelWidth(WidgetTester tester) =>
        tester.getSize(find.byKey(const Key('panel'))).width;

    testWidgets('changing characters per line while a panel is open moves '
        'its edges with the text', (tester) async {
      final settings = await tester.runAsync(() => settingsWith(32));
      addTearDown(settings!.dispose);
      await openPanel(tester, settings);

      final before = panelWidth(tester);
      expect(before, 1280 - settings.menuSideFor(1280)! * 2);

      settings.setLineChars(24);
      await tester.pump();
      final after = panelWidth(tester);
      expect(after, lessThan(before));
      expect(after, 1280 - settings.menuSideFor(1280)! * 2);
    });

    testWidgets('a wide text column stops the panel at 640, centred, without '
        'a jump on the way', (tester) async {
      final settings = await tester.runAsync(() => settingsWith(3));
      addTearDown(settings!.dispose);
      await openPanel(tester, settings);

      final cell = settings.cellWidth!;
      var last = panelWidth(tester);
      expect(last, ReaderSettingsController.menuMinWidth);
      // 從最少的字數一字一字加到放不下，正文欄到 640 以前面板切齊正文。
      for (
        var chars = 4;
        chars <= settings.lineCapacityFor(1280) + 1;
        chars++
      ) {
        settings.setLineChars(chars);
        await tester.pump();
        final panel = tester.getRect(find.byKey(const Key('panel')));
        final text = 1280 - settings.paddingHorizontalFor(1280) * 2;
        expect(
          panel.width,
          closeTo(text.clamp(ReaderSettingsController.menuMinWidth, 640), 0.01),
          reason: '一行 $chars 字',
        );
        expect(panel.center.dx, closeTo(640, 0.01), reason: '一行 $chars 字');
        expect(
          panel.width - last,
          inInclusiveRange(-0.01, cell + 0.01),
          reason: '一行 $chars 字：一次最多寬一個字',
        );
        last = panel.width;
      }
      expect(last, 640);
    });

    testWidgets('a panel opened from another panel is as wide as that one', (
      tester,
    ) async {
      final settings = await tester.runAsync(() => settingsWith(24));
      addTearDown(settings!.dispose);
      tester.view.physicalSize = const Size(1280, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final text = 1280 - settings.menuSideFor(1280)! * 2;
      expect(text, lessThan(640));

      late BuildContext inside;
      Widget panel(String name) => Builder(
        builder: (context) {
          inside = context;
          return SizedBox(key: Key(name), height: 120, width: double.infinity);
        },
      );
      Rect rect(String name) => tester.getRect(find.byKey(Key(name)));
      Future<void> openInside(String name) async {
        unawaited(
          AppBottomSheet.showCustom<void>(
            context: inside,
            builder: (_) => panel(name),
          ),
        );
        await tester.pumpAndSettle();
      }

      inside = await pumpHost(tester);
      await openInside('from a page');
      expect(rect('from a page').width, 640);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();

      // 寬度跟著設定變的面板、打開時就定下寬度的面板，都往裡傳。
      for (final fixed in [false, true]) {
        await pumpOpener(
          tester,
          (context) => fixed
              ? AppBottomSheet.showCustom<void>(
                  context: context,
                  constraints: ReaderMenuSheet.constraintsFor(
                    context,
                    settings,
                  ),
                  builder: (_) => panel('first'),
                )
              : ReaderMenuSheet.show<void>(
                  context,
                  settings: settings,
                  builder: (_) => panel('first'),
                ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(rect('first').width, closeTo(text, 0.01));
        for (final name in ['second', 'third']) {
          await openInside(name);
          expect(rect(name).left, closeTo(rect('first').left, 0.01));
          expect(rect(name).right, closeTo(rect('first').right, 0.01));
        }
        for (var i = 0; i < 3; i++) {
          tester.state<NavigatorState>(find.byType(Navigator)).pop();
          await tester.pumpAndSettle();
        }
      }
    });

    testWidgets('on a phone both panels widen together when it is turned', (
      tester,
    ) async {
      final settings = await tester.runAsync(() => settingsWith(32));
      addTearDown(settings!.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      expect(settings.menuSideFor(390), isNull);

      late BuildContext inside;
      Widget panel(String name) => Builder(
        builder: (context) {
          inside = context;
          return SizedBox(key: Key(name), height: 120, width: double.infinity);
        },
      );
      double width(String name) => tester.getSize(find.byKey(Key(name))).width;
      await pumpOpener(
        tester,
        (context) => ReaderMenuSheet.show<void>(
          context,
          settings: settings,
          builder: (_) => panel('first'),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      unawaited(
        AppBottomSheet.showCustom<void>(
          context: inside,
          builder: (_) => panel('second'),
        ),
      );
      await tester.pumpAndSettle();
      expect(width('first'), 390);
      expect(width('second'), 390);

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(width('first'), greaterThan(390));
      expect(width('second'), greaterThanOrEqualTo(width('first')));
    });

    testWidgets('panels that fix their width on opening stop at 640 too', (
      tester,
    ) async {
      final wide = await tester.runAsync(() => settingsWith(60));
      addTearDown(wide!.dispose);
      late BoxConstraints constraints;
      Future<void> read(Size size) async {
        tester.view.physicalSize = size;
        await tester.pumpWidget(
          Builder(
            key: UniqueKey(),
            builder: (context) {
              constraints = ReaderMenuSheet.constraintsFor(context, wide);
              return const SizedBox();
            },
          ),
        );
      }

      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await read(const Size(1280, 880));
      expect(constraints.maxWidth, 640);
      await read(const Size(390, 844));
      expect(constraints.maxWidth, 390);
      wide.setLineChars(20);
      await read(const Size(1280, 880));
      expect(constraints.maxWidth, 1280 - wide.menuSideFor(1280)! * 2);
      expect(constraints.maxWidth, lessThan(640));
    });

    testWidgets('resizing or rotating with the typography panel open never '
        'overflows', (tester) async {
      final settings = await tester.runAsync(() => settingsWith(60));
      addTearDown(settings!.dispose);
      tester.view.physicalSize = const Size(1280, 880);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final theme = ThemeSettingsProvider();
      addTearDown(theme.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: theme,
          child: MaterialApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => ReaderSettingsSheets.showInterfaceSettings(
                  context,
                  settings,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      for (final size in const [
        Size(1000, 880),
        Size(700, 880),
        Size(640, 880),
        Size(500, 880),
        Size(390, 880),
        Size(320, 880),
        Size(844, 390),
        Size(880, 1280),
        Size(1280, 880),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: '$size');
        final panel = tester.getRect(find.byType(ReaderSheetScaffold));
        expect(panel.width, lessThanOrEqualTo(640), reason: '$size');
        expect(panel.left, greaterThanOrEqualTo(0), reason: '$size');
        expect(panel.right, lessThanOrEqualTo(size.width), reason: '$size');
        expect(panel.center.dx, closeTo(size.width / 2, 0.01), reason: '$size');
      }
    });

    testWidgets('tapping beside a narrowed panel closes it', (tester) async {
      final settings = await tester.runAsync(() => settingsWith(20));
      addTearDown(settings!.dispose);
      await openPanel(tester, settings);
      expect(find.byKey(const Key('panel')), findsOneWidget);

      // 面板下緣旁邊、畫面左邊的空白。
      await tester.tapAt(const Offset(20, 870));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel')), findsNothing);
    });

    testWidgets('tapping inside the panel keeps it open', (tester) async {
      final settings = await tester.runAsync(() => settingsWith(20));
      addTearDown(settings!.dispose);
      await openPanel(tester, settings);

      await tester.tap(find.byKey(const Key('panel')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('panel')), findsOneWidget);
    });
  });
}
