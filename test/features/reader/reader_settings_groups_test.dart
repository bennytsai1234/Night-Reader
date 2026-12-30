import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_groups.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_sheets.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 按「開啟」就打開外觀與排版面板的一頁。
Widget interfaceOpener(ReaderSettingsController settings) => Builder(
  builder: (context) => Scaffold(
    body: TextButton(
      onPressed: () =>
          ReaderSettingsSheets.showInterfaceSettings(context, settings),
      child: const Text('開啟'),
    ),
  ),
);

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    // 與正式環境一致：啟動時已初始化，後續 fire-and-forget 寫入依序完成。
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });
  tearDown(GetIt.instance.reset);

  group('ReaderSettingsController resets', () {
    test('resetTypography restores and persists defaults', () async {
      final settings = ReaderSettingsController();
      settings.setTypography(
        fontSize: 30,
        lineHeight: 2.4,
        letterSpacing: 1.5,
        paragraphSpacing: 2.0,
        chapterSpacing: 3.5,
        titleSpacing: 2.0,
        textIndent: 4,
      );

      settings.resetTypography();
      await pumpEventQueue();

      final defaults = ReaderPrefsSnapshot.defaults();
      expect(settings.fontSize, defaults.fontSize);
      expect(settings.lineHeight, defaults.lineHeight);
      expect(settings.letterSpacing, defaults.letterSpacing);
      expect(settings.paragraphSpacing, defaults.paragraphSpacing);
      expect(settings.chapterSpacing, defaults.chapterSpacing);
      expect(settings.textIndent, defaults.textIndent);
      expect(settings.titleSpacing, defaults.titleSpacing);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getDouble(PreferKey.readerTitleSpacing),
        defaults.titleSpacing,
      );
      expect(prefs.getDouble(PreferKey.readerFontSize), defaults.fontSize);
      expect(prefs.getInt(PreferKey.readerTextIndent), defaults.textIndent);
      expect(
        prefs.getDouble(PreferKey.readerChapterSpacing),
        defaults.chapterSpacing,
      );
    });
  });

  /// 畫出「排版」那張卡。
  Future<ReaderSettingsController> pumpSection(
    WidgetTester tester, {
    UndoNotice? undoNotice,
  }) async {
    final settings = ReaderSettingsController();
    final groups = ReaderSettingsGroups(settings, undoNotice: undoNotice);
    addTearDown(groups.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: groups.typography())),
      ),
    );
    return settings;
  }

  group('恢復預設的復原', () {
    test('排版：連看不到的項目一起寫回重設前的值，也存進偏好', () async {
      final settings = ReaderSettingsController();
      settings
        ..setBodyBold(true)
        ..setTitleCenter(true)
        ..setTypography(fontSize: 30, lineHeight: 2.4, textIndent: 4);
      await pumpEventQueue();

      final undo = settings.resetTypography();
      await pumpEventQueue();
      final defaults = ReaderPrefsSnapshot.defaults();
      expect(settings.fontSize, defaults.fontSize);
      expect(settings.bodyBold, defaults.bodyBold);

      undo();
      await pumpEventQueue();
      expect(settings.fontSize, 30);
      expect(settings.lineHeight, 2.4);
      expect(settings.textIndent, 4);
      expect(settings.bodyBold, isTrue);
      expect(settings.titleCenter, isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble(PreferKey.readerFontSize), 30);
      expect(prefs.getInt(PreferKey.readerTextIndent), 4);
    });

    test('版面：頁首頁尾與時間格式也寫回', () async {
      final settings = ReaderSettingsController();
      settings
        ..setLineChars(40)
        ..setJustifyText(!settings.justifyText)
        ..setClockFormat(ReaderClockFormat.hour12)
        ..setHeaderInfo(
          const ReaderInfoSlots(
            left: ReaderInfoItem.none,
            right: ReaderInfoItem.none,
          ),
        );
      await pumpEventQueue();
      final changed = (
        lineChars: settings.lineChars,
        justify: settings.justifyText,
        clock: settings.clockFormat,
        header: settings.headerInfo,
      );
      expect(settings.isPageLayoutDefault, isFalse);

      final undo = settings.resetPageLayout();
      await pumpEventQueue();
      expect(settings.isPageLayoutDefault, isTrue);

      undo();
      await pumpEventQueue();
      expect(settings.lineChars, changed.lineChars);
      expect(settings.justifyText, changed.justify);
      expect(settings.clockFormat, changed.clock);
      expect(settings.headerInfo, changed.header);
      expect(settings.isPageLayoutDefault, isFalse);
    });

    test('點擊區域寫回；控制器釋放後再按什麼都不做', () async {
      final settings = ReaderSettingsController();
      settings.setClickAction(0, ReaderTapAction.values.last.code);
      final before = List<int>.of(settings.clickActions);
      await pumpEventQueue();

      final undo = settings.resetClickActions();
      await pumpEventQueue();
      expect(settings.clickActions, ReaderTapAction.defaultGrid());
      undo();
      await pumpEventQueue();
      expect(settings.clickActions, before);

      final other = ReaderSettingsController();
      final lateUndo = other.resetClickActions();
      other.dispose();
      expect(lateUndo, returnsNormally);
    });

    testWidgets('排版卡：按「恢復預設」跳提示，「復原」把調過的字號收回來', (tester) async {
      final settings = await pumpSection(tester, undoNotice: UndoNotice());
      // 還在暫存的步進也算進重設前的值。
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.tap(find.byIcon(Icons.add_rounded).first);
      await tester.pump();
      final adjusted = ReaderPrefsSnapshot.defaults().fontSize + 1;

      await tester.ensureVisible(find.widgetWithText(GroupedRow, '恢復預設'));
      await tester.tap(find.widgetWithText(GroupedRow, '恢復預設'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      expect(settings.fontSize, ReaderPrefsSnapshot.defaults().fontSize);
      expect(find.text('已恢復預設'), findsOneWidget);

      await tester.tap(find.text('復原'));
      await tester.pumpAndSettle();
      expect(settings.fontSize, adjusted);
    });
  });

  testWidgets('typography steps are coalesced into one delayed commit', (
    tester,
  ) async {
    final settings = await pumpSection(tester);
    final initial = settings.fontSize;
    var notifications = 0;
    settings.addListener(() => notifications++);

    final plus = find.byIcon(Icons.add_rounded).first;
    await tester.tap(plus);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(plus);
    await tester.pump(const Duration(milliseconds: 50));
    expect(settings.fontSize, initial);

    await tester.pump(const Duration(milliseconds: 150));
    // 字號每步 0.5。
    expect(settings.fontSize, initial + 1);
    expect(notifications, 1);
  });

  testWidgets('the reset row is greyed at defaults and restores values', (
    tester,
  ) async {
    final settings = await pumpSection(tester);
    // 「恢復預設」是卡片最後一列（ADR 0076）。
    GroupedRow resetRow() =>
        tester.widget<GroupedRow>(find.widgetWithText(GroupedRow, '恢復預設'));
    expect(resetRow().enabled, isFalse);

    await tester.tap(find.byIcon(Icons.add_rounded).first);
    await tester.pump();
    expect(resetRow().enabled, isTrue);

    // 延遲提交尚未觸發前重設，待提交的步進必須被丟棄。卡片最後一列可能在
    // 畫面外，先捲進來。
    await tester.ensureVisible(find.widgetWithText(GroupedRow, '恢復預設'));
    await tester.tap(find.widgetWithText(GroupedRow, '恢復預設'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(settings.fontSize, ReaderPrefsSnapshot.defaults().fontSize);
    expect(resetRow().enabled, isFalse);
  });

  testWidgets('點擊區域：最後一格喚起選單換不掉，還有別格喚起選單時照換', (tester) async {
    final settings = ReaderSettingsController();
    final groups = ReaderSettingsGroups(settings);
    addTearDown(groups.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: groups.clickActions()),
        ),
      ),
    );

    // 只剩正中間一格喚起選單：選項表上其他功能灰著、說明原因，點了不換。
    for (var zone = 0; zone < 9; zone++) {
      if (zone != 4) {
        settings.setClickAction(zone, ReaderTapAction.nextPage.code);
      }
    }
    await tester.pump();
    await tester.tap(find.text('喚起選單'));
    await tester.pumpAndSettle();
    expect(find.text('至少要留一格「喚起選單」'), findsOneWidget);
    await tester.tap(find.text('上一頁').last);
    await tester.pumpAndSettle();
    expect(settings.clickActions[4], ReaderTapAction.menu.code);

    // 另外留一格喚起選單，正中間那格就能換掉。
    await tester.tap(find.byTooltip('關閉'));
    await tester.pumpAndSettle();
    settings.setClickAction(0, ReaderTapAction.menu.code);
    await tester.pump();
    await tester.tap(find.text('喚起選單').last);
    await tester.pumpAndSettle();
    expect(find.text('至少要留一格「喚起選單」'), findsNothing);
    await tester.tap(find.text('上一頁').last);
    await tester.pumpAndSettle();
    expect(settings.clickActions[4], ReaderTapAction.prevPage.code);
  });

  test('menu sheet theme follows menu palette colors', () {
    const foreground = Color(0xFFE0DACC);
    final style = ReaderMenuStyle(
      brightness: Brightness.dark,
      background: const Color(0xF5141210),
      backgroundElevated: const Color(0x14FFFFFF),
      foreground: foreground,
      mutedForeground: foreground.withValues(alpha: 0.68),
      outline: foreground.withValues(alpha: 0.12),
      cardOutline: foreground.withValues(alpha: 0.12),
      accent: const Color(0xFFD67B6E),
      onAccent: const Color(0xFF100D0A),
      accentMuted: const Color(0x2ED67B6E),
      scrim: const Color(0x2E000000),
    );
    final theme = style.toSheetTheme(ThemeData.light());

    expect(theme.colorScheme.brightness, Brightness.dark);
    expect(theme.colorScheme.onPrimary, const Color(0xFF100D0A));
    expect(theme.colorScheme.onSurface, foreground);
    expect(theme.colorScheme.surface, const Color(0xFF141210));
    expect(theme.textTheme.bodyMedium?.color, foreground);
  });

  testWidgets('外觀與排版面板在窄視窗不溢位，每個風格都點得到，點了只換目前深淺的正文風格', (tester) async {
    // 面板左右各內縮 16，內容寬 248，放不下六個並排的色票。
    tester.view.physicalSize = const Size(280, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final themeSettings = ThemeSettingsProvider();
    final settings = ReaderSettingsController();

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: themeSettings,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: interfaceOpener(settings),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    final last = find.text(AppStyle.values.last.label);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pump();
    expect(themeSettings.textStyleFor(Brightness.light), AppStyle.values.last);
    expect(
      themeSettings.lightStyle,
      ThemeSettingsProvider.defaultLightStyle,
      reason: '色票只換正文，選單與 App 的介面風格不動',
    );
    expect(themeSettings.darkTextStyle, isNull, reason: '淺色時點色票不動深色的正文');
  });

  testWidgets('夜間正文配色只在深色的色票裡：各種寬度都捲得到、看得出後面還有，點了只換深色的正文', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final themeSettings = ThemeSettingsProvider();
    final settings = ReaderSettingsController();
    addTearDown(settings.dispose);

    Future<void> open(Brightness brightness, double width) async {
      tester.view.physicalSize = Size(width, 1000);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: themeSettings,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.plain, brightness),
            home: interfaceOpener(settings),
          ),
        ),
      );
      await tester.tap(find.text('開啟'));
      await tester.pumpAndSettle();
    }

    await open(Brightness.light, 390);
    expect(find.text('整晚慢慢變'), findsNothing);
    expect(find.text(AppStyle.values.last.label), findsOneWidget);
    for (final night in NightTextStyle.values) {
      expect(find.text(night.label), findsNothing);
    }

    // 淺色的六格照舊排：很窄時隔 6 左右捲動，看得到的格數不變少。
    for (final width in [280.0, 320.0]) {
      await open(Brightness.light, width);
      final lefts = [
        for (final style in AppStyle.values.take(3))
          tester.getRect(find.text(style.label)).center.dx,
      ];
      expect(lefts[1] - lefts[0], closeTo(58, 0.5), reason: '$width 寬');
      expect(lefts[2] - lefts[1], closeTo(58, 0.5), reason: '$width 寬');
    }

    for (final width in [320.0, 360.0, 375.0, 390.0, 393.0, 412.0, 430.0]) {
      await open(Brightness.dark, width);
      final swatches = [
        for (final style in ReaderTextStyle.choicesFor(Brightness.dark))
          tester.getRect(
            find
                .ancestor(
                  of: find.text(style.label),
                  matching: find.byType(PressScale),
                )
                .first,
          ),
      ];
      // 面板左右各內縮 16。
      final edge = width - 16;
      expect(
        swatches.any((s) => s.left < edge - 16 && s.right > edge + 5),
        isTrue,
        reason: '$width 寬時右緣要切在一格中間：$swatches',
      );
      expect(tester.takeException(), isNull);
    }

    for (final night in NightTextStyle.values) {
      await tester.ensureVisible(find.text(night.label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(night.label));
      await tester.pumpAndSettle();
      expect(themeSettings.darkTextStyle, night);
    }
    expect(themeSettings.lightTextStyle, isNull);
    expect(themeSettings.darkStyle, ThemeSettingsProvider.defaultDarkStyle);

    final toggle = find.text('整晚慢慢變');
    expect(themeSettings.eveningText, isFalse);
    for (final enabled in [true, false, true]) {
      await tester.tap(toggle);
      await tester.pump();
      expect(themeSettings.eveningText, enabled);
    }
    expect(themeSettings.darkTextStyle, NightTextStyle.midnight);
    await tester.pumpAndSettle();

    await open(Brightness.dark, 800);
    final first = tester.getRect(find.text(AppStyle.values.first.label));
    final last = tester.getRect(find.text(NightTextStyle.values.last.label));
    expect(
      800 - last.center.dx,
      closeTo(first.center.dx, 0.5),
      reason: '寬度夠時平均分散到兩邊',
    );
  });

  testWidgets('打開面板時選中的正文風格整格看得到，排在後面的先捲過去', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final themeSettings = ThemeSettingsProvider();
    final settings = ReaderSettingsController();
    addTearDown(settings.dispose);
    final choices = ReaderTextStyle.choicesFor(Brightness.dark);

    for (final width in [320.0, 390.0, 430.0]) {
      tester.view.physicalSize = Size(width, 1000);
      for (final (index, style) in choices.indexed) {
        themeSettings.setTextStyle(Brightness.dark, style);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          ChangeNotifierProvider.value(
            value: themeSettings,
            child: MaterialApp(
              theme: buildAppTheme(AppStyle.plain, Brightness.dark),
              home: interfaceOpener(settings),
            ),
          ),
        );
        await tester.tap(find.text('開啟'));
        await tester.pumpAndSettle();

        Rect swatch(ReaderTextStyle style) => tester.getRect(
          find
              .ancestor(
                of: find.text(style.label),
                matching: find.byType(PressScale),
              )
              .first,
        );
        final chosen = swatch(style);
        // 面板左右各內縮 16。
        expect(
          chosen.left,
          greaterThanOrEqualTo(16 - 0.5),
          reason: '$width 寬、${style.label}',
        );
        expect(
          chosen.right,
          lessThanOrEqualTo(width - 16 + 0.5),
          reason: '$width 寬、${style.label}',
        );
        if (index == 0) expect(chosen.left, closeTo(16, 0.5));
        if (index == choices.length - 1) {
          expect(chosen.right, closeTo(width - 16, 0.5));
        } else if (swatch(choices.first).left < 16 - 0.5) {
          expect(
            swatch(choices[index + 1]).center.dx,
            closeTo(width - 16, 0.5),
            reason: '$width 寬、${style.label}：後面那格露出一半',
          );
        }
      }
    }
  });

  testWidgets('點正跟著介面風格的那個色票，也記下正文，之後換介面風格正文不跟著換', (tester) async {
    final themeSettings = ThemeSettingsProvider();
    final settings = ReaderSettingsController();
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: themeSettings,
        child: MaterialApp(
          theme: buildAppTheme(themeSettings.lightStyle, Brightness.light),
          home: interfaceOpener(settings),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();
    expect(themeSettings.lightTextStyle, isNull);

    final current = find.text(themeSettings.lightStyle.label);
    await tester.ensureVisible(current);
    await tester.pumpAndSettle();
    await tester.tap(current);
    await tester.pump();
    expect(
      themeSettings.lightTextStyle,
      ThemeSettingsProvider.defaultLightStyle,
    );

    themeSettings.setStyle(Brightness.light, AppStyle.paper);
    expect(
      themeSettings.textStyleFor(Brightness.light),
      ThemeSettingsProvider.defaultLightStyle,
    );
  });

  testWidgets('外觀與排版面板只放常調的幾項，更多排版設定進閱讀偏好，關掉後閱讀器才重讀', (tester) async {
    final themeSettings = ThemeSettingsProvider();
    final settings = ReaderSettingsController();
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: themeSettings),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: interfaceOpener(settings),
        ),
      ),
    );
    await tester.tap(find.text('開啟'));
    await tester.pumpAndSettle();

    for (final label in ['字號', '行高', '段距', '每行字數']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    for (final label in ['標題字號', '字距', '章節間距', '上邊距', '頁首與頁尾']) {
      expect(find.text(label), findsNothing, reason: label);
    }

    final more = find.text('更多排版設定');
    await tester.ensureVisible(more);
    await tester.pumpAndSettle();
    await tester.tap(more);
    await tester.pumpAndSettle();

    expect(find.byType(ReadingSettingsPage), findsOneWidget);
    expect(find.text('標題字號'), findsOneWidget);

    // 閱讀偏好頁用自己的控制器寫入；閱讀器的設定等那一頁整個關掉才重讀，
    // 不在被蓋住時排版、拖到返回動畫裡。
    final before = settings.fontSize;
    final pageSettings = ReaderSettingsController()
      ..setTypography(fontSize: before + 1);
    await tester.pump(const Duration(milliseconds: 200));
    pageSettings.dispose();
    expect(settings.fontSize, before, reason: '蓋著時不換');

    Navigator.of(tester.element(find.byType(ReadingSettingsPage))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(ReadingSettingsPage), findsNothing);
    expect(settings.fontSize, before + 1, reason: '關掉後照最後的設定重讀');
  });
}
