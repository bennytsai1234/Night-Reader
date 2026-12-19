// 全 App 探索「閱讀器」區。
//
// 從書架開書，叫出與收起選單、目錄抽屜（甩動、拖快速捲軸、點一章跳章）、排版
// 面板（字號、行高、風格、關閉）、閱讀偏好（左右對齊、繁簡轉換）、朗讀、替換規則、
// 自動翻頁、下一章上一章、拖章節進度條、點邊緣翻頁、連點翻頁、慢拖正文、日夜切換，最後返回書架。
// 點擊區域改成左欄上一頁、右欄下一頁（預設是全部喚起選單，點邊緣不會翻頁）。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/reader_menu.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'reader';

/// 正文中央（叫出、收起選單）、右欄與左欄（翻頁）。
const _centre = Offset(196, 420);
const _rightEdge = Offset(340, 420);
const _leftEdge = Offset(50, 420);

/// 點擊區域：每列 [上一頁, 喚起選單, 下一頁]，左欄上一頁、右欄下一頁。
final String _tapGrid = [
  for (var row = 0; row < 3; row++) ...[
    ReaderTapAction.prevPage.code,
    ReaderTapAction.menu.code,
    ReaderTapAction.nextPage.code,
  ],
].join(',');

bool _menuShown() => readerMenuAt(1);
bool _menuHidden() => readerMenuAt(0);

bool _sheetOpen() => find.byType(BottomSheet).evaluate().isNotEmpty;

bool _drawerOpen() {
  final drawers = find.byType(Drawer).evaluate();
  if (drawers.isEmpty) return false;
  final box = drawers.first.renderObject! as RenderBox;
  return box.localToGlobal(Offset.zero).dx.abs() < 0.5;
}

Finder get _drawerList => find.descendant(
  of: find.byType(ReaderChaptersDrawer),
  matching: find.byType(ListView),
);

Finder get _slider => find.byType(Slider);

/// 等一次操作（重排、換章、拖進度）做完：看見它開始過、之後不再忙、畫面也停了。
/// 沒有開始過的（不需要重排）就等 30 格，之後照樣算停。
bool Function() _opDone(WidgetTester tester) {
  var seen = false;
  var frames = 0;
  return surveySteady(() {
    frames++;
    final busy = readerRuntimeOf(tester).stateMachine.currentOperation != null;
    seen |= busy;
    return !busy && (seen || frames >= 30);
  });
}

/// 叫選單到 [shown]：狀態不對才點正文中央一下（不錄，只是讓下一步的起點對）。
/// 在計時前備妥選單，避免把等候動畫的時間算進下一次點擊。
Future<void> _menu(WidgetTester tester, {required bool shown}) async {
  if (shown ? _menuShown() : _menuHidden()) return;
  await tester.tapAt(_centre);
  await waitForReaderMenu(tester, shown: shown);
}

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: reader', (tester) async {
    Future<void> step(
      String key,
      String label,
      Future<void> Function() action, {
      bool Function()? until,
      Future<void> Function(int frame)? onFrame,
      int minFrames = 0,
    }) => surveyStep(
      tester,
      area: _area,
      key: key,
      label: label,
      action: action,
      until: until,
      onFrame: onFrame,
      minFrames: minFrames,
    );

    await runSurvey(
      tester,
      prefs: {
        PreferKey.readerClickActions: _tapGrid,
        PreferKey.readerJustifyText: false,
        PreferKey.readerChineseConvert: 0,
      },
      seed: ChineseUtils.initialize,
      launch: () => pumpAppAtSeedChapter(tester),
      steps: () async {
        await step(
          'reader01',
          '書架點「夜雨聽書」→閱讀器開好',
          () => tester.tap(find.text('夜雨聽書').first),
          until: surveySteady(readerSettled),
        );
        final runtime = readerRuntimeOf(tester);
        int chapter() => runtime.state.visibleLocation.chapterIndex;
        expect(chapter(), 2);
        expect(ChineseDisplay.convert('书'), '书');
        const prefs = ReaderPrefsRepository();
        await step(
          'reader02',
          '點正文中央→叫出選單',
          () => tester.tapAt(_centre),
          until: surveySteady(_menuShown),
        );
        await step(
          'reader03',
          '點正文中央→收起選單',
          () => tester.tapAt(_centre),
          until: surveySteady(_menuHidden),
        );
        await step(
          'reader04',
          '點正文中央→叫出選單',
          () => tester.tapAt(_centre),
          until: surveySteady(_menuShown),
        );
        await _menu(tester, shown: true);
        await step(
          'reader05',
          '點「目錄」→目錄抽屜滑入',
          () => tester.tap(find.text('目錄')),
          until: surveySteady(_drawerOpen),
        );
        double drawerOffset() =>
            tester.widget<ListView>(_drawerList).controller!.offset;
        final beforeFling = drawerOffset();
        await step(
          'reader06',
          '目錄內甩動',
          () => tester.fling(_drawerList, const Offset(0, -900), 3000),
        );
        expect(drawerOffset(), greaterThan(beforeFling));
        // 先讓捲軸出現並完成命中測試，避免手勢落在下方清單。
        if (chapterThumb.hitTestable().evaluate().isEmpty) {
          await tester.drag(_drawerList, const Offset(0, -48));
          await tester.pump();
        }
        expect(chapterThumb.hitTestable(), findsOneWidget);
        final beforeThumb = drawerOffset();
        await step(
          'reader07',
          '拖目錄快速捲軸',
          () async {},
          onFrame: dragOnFrames(
            tester,
            from: () => tester.getCenter(chapterThumb.hitTestable()),
            delta: const Offset(0, 120),
          ),
          minFrames: 14,
        );
        expect(drawerOffset(), greaterThan(beforeThumb));
        final target = find.textContaining('書頁之間').hitTestable().first;
        final destination = kChapterTitles.indexOf(
          tester.widget<Text>(target).data!,
        );
        expect(destination, greaterThan(chapter()));
        await step(
          'reader08',
          '目錄點一章→紙蓋上、跳到那一章',
          () => tester.tap(target),
          until: _opDone(tester),
        );
        expect(chapter(), destination);
        await step(
          'reader09',
          '點正文中央→叫出選單',
          () => tester.tapAt(_centre),
          until: surveySteady(_menuShown),
        );
        await _menu(tester, shown: true);
        await step(
          'reader10',
          '點「排版」→外觀與排版面板滑入',
          () => tester.tap(find.text('排版')),
          until: surveySteady(() => _sheetOpen() && _menuHidden()),
        );
        final initial = await prefs.load();
        await step(
          'reader11',
          '面板裡字號加大',
          () => tester.tap(find.bySemanticsLabel('增加字號')),
          until: _opDone(tester),
        );
        expect(runtime.state.layoutSpec.style.fontSize, initial.fontSize + 0.5);
        await step(
          'reader12',
          '面板裡字號縮小',
          () => tester.tap(find.bySemanticsLabel('減少字號')),
          until: _opDone(tester),
        );
        expect(runtime.state.layoutSpec.style.fontSize, initial.fontSize);
        await step(
          'reader13',
          '面板裡行高加大',
          () => tester.tap(find.bySemanticsLabel('增加行高')),
          until: _opDone(tester),
        );
        expect(
          runtime.state.layoutSpec.style.lineHeight,
          closeTo(initial.lineHeight + 0.1, 0.0001),
        );
        final context = tester.element(find.byType(BottomSheet));
        final theme = context.read<ThemeSettingsProvider>();
        final brightness = Theme.of(context).brightness;
        expect(theme.textStyleFor(brightness), isNot(AppStyle.bamboo));
        await step(
          'reader14',
          '面板裡正文風格換成「竹青」',
          () => tester.tap(find.text(AppStyle.bamboo.label)),
          until: surveySteady(() => true, frames: 60),
        );
        expect(theme.textStyleFor(brightness), AppStyle.bamboo);
        await step(
          'reader15',
          '外觀與排版面板關掉',
          () => goBack(tester),
          until: surveySteady(() => !_sheetOpen() && _menuShown()),
        );
        await _menu(tester, shown: true);
        await step(
          'reader16',
          '選單點「進階」→閱讀偏好頁推入',
          () => tester.tap(find.text('進階')),
          until: surveySteady(
            () => pageSettled(find.byType(ReadingSettingsPage)),
          ),
        );
        // 首屏下緣只排到了這一列的一部分，先把點擊位置捲進畫面。
        await showSurveyTarget(tester, find.text('左右對齊'));
        await step(
          'reader17',
          '閱讀偏好：左右對齊開',
          () => tester.tap(find.text('左右對齊')),
          until: surveySteady(() => true),
        );
        expect((await prefs.load()).justifyText, isTrue);
        await step(
          'reader18',
          '閱讀偏好：左右對齊關',
          () => tester.tap(find.text('左右對齊')),
          until: surveySteady(() => true),
        );
        expect((await prefs.load()).justifyText, isFalse);
        // 繁簡轉換在清單下面，列表是懶建的，先捲過去（不錄）。
        final list = find.descendant(
          of: find.byType(ReadingSettingsPage),
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          find.text('簡轉繁'),
          300,
          scrollable: list.first,
        );
        await showSurveyTarget(tester, find.text('簡轉繁'));
        await step(
          'reader19',
          '閱讀偏好：繁簡轉換改成簡轉繁',
          () => tester.tap(find.text('簡轉繁')),
          until: surveySteady(() => true),
        );
        expect((await prefs.load()).chineseConvert, 1);
        await step(
          'reader20',
          '閱讀偏好返回閱讀器',
          () => goBack(tester),
          until: _opDone(tester),
        );
        expect(readerSettled(), isTrue);
        expect(ChineseDisplay.convert('书'), '書');
        await _menu(tester, shown: true);
        await step(
          'reader21',
          '選單點「朗讀」→朗讀面板滑入',
          () => tester.tap(find.text('朗讀')),
          until: surveySteady(() => _sheetOpen() && _menuHidden()),
        );
        await step(
          'reader22',
          '朗讀面板關掉',
          () => goBack(tester),
          until: surveySteady(() => !_sheetOpen()),
        );
        await _menu(tester, shown: true);
        await step(
          'reader23',
          '選單點「替換規則」→替換規則面板打開',
          () => tester.tap(find.byTooltip('替換規則')),
          until: surveySteady(() => true),
        );
        expect(_sheetOpen(), isTrue);
        await step(
          'reader24',
          '替換規則面板關掉',
          () => goBack(tester),
          until: surveySteady(() => true),
        );
        expect(_sheetOpen(), isFalse);
        await _menu(tester, shown: true);
        final start = readerTextPosition(tester).pixels;
        await step(
          'reader25',
          '選單點「開始自動翻頁」→自動翻頁三秒',
          () => tester.tap(find.byTooltip('開始自動翻頁')),
          minFrames: surveyFrames(const Duration(seconds: 3)),
          until: () {
            expect(
              readerTextPosition(tester).pixels,
              greaterThan(start),
              reason: '自動翻頁三秒後正文應往前捲動',
            );
            return true;
          },
        );
        await step(
          'reader26',
          '點正文中央→叫出選單（自動翻頁中）',
          () => tester.tapAt(_centre),
          until: surveySteady(_menuShown),
        );
        await _menu(tester, shown: true);
        await step(
          'reader27',
          '選單點「結束自動翻頁」',
          () => tester.tap(find.byTooltip('結束自動翻頁')),
          until: surveySteady(() => true),
        );
        final prior = chapter();
        await _menu(tester, shown: true);
        await step(
          'reader28',
          '選單點「下一章」→跳到下一章',
          () => tester.tap(find.text('下一章')),
          until: _opDone(tester),
        );
        expect(chapter(), prior + 1);
        await _menu(tester, shown: true);
        await step(
          'reader29',
          '選單點「上一章」→回到上一章',
          () => tester.tap(find.text('上一章')),
          until: _opDone(tester),
        );
        expect(chapter(), prior);
        final beforeScrub = runtime.state.visibleLocation.charOffset;
        await _menu(tester, shown: true);
        await step(
          'reader30',
          '拖章節進度條→放開跳到那一段',
          () async {},
          onFrame: dragOnFrames(
            tester,
            from: () {
              final r = tester.getRect(_slider);
              return Offset(r.left + 24, r.center.dy);
            },
            delta: const Offset(120, 0),
          ),
          minFrames: 14,
          until: _opDone(tester),
        );
        expect(chapter(), prior);
        expect(
          runtime.state.visibleLocation.charOffset,
          greaterThan(beforeScrub),
        );
        final distance = readerPageDistance(tester);
        await _menu(tester, shown: false);
        var before = readerTextPosition(tester).pixels;
        await step(
          'reader31',
          '點右邊緣→翻下一頁',
          () => tester.tapAt(_rightEdge),
          until: surveySteady(() => !readerTextPosition(tester).isPageTurning),
        );
        expect(
          readerTextPosition(tester).pixels - before,
          closeTo(distance, 0.5),
          reason: '下一頁應捲動一頁',
        );
        await _menu(tester, shown: false);
        before = readerTextPosition(tester).pixels;
        await step(
          'reader32',
          '點左邊緣→翻上一頁',
          () => tester.tapAt(_leftEdge),
          until: surveySteady(() => !readerTextPosition(tester).isPageTurning),
        );
        expect(
          readerTextPosition(tester).pixels - before,
          closeTo(-distance, 0.5),
          reason: '上一頁應捲動一頁',
        );
        // 翻頁（預設「慢」0.4 秒，48 幀）走到一半再點一下：第二下接著翻，
        // 中途不能停一幀（#843）。
        await _menu(tester, shown: false);
        before = readerTextPosition(tester).pixels;
        await step(
          'reader32b',
          '連點右邊緣兩下→連翻兩頁',
          () => tester.tapAt(_rightEdge),
          onFrame: (frame) async {
            if (frame == 24) await tester.tapAt(_rightEdge);
          },
          minFrames: 26,
          until: surveySteady(() => !readerTextPosition(tester).isPageTurning),
        );
        expect(
          readerTextPosition(tester).pixels - before,
          closeTo(2 * distance, 0.5),
          reason: '連點兩下應捲動兩頁',
        );
        const steps = 12;
        const stepSize = 20.0;
        final drag = dragOnFrames(
          tester,
          from: () => const Offset(196, 600),
          delta: const Offset(0, -stepSize * steps),
          frames: steps,
        );
        final position = readerTextPosition(tester);
        late double dragged;
        await _menu(tester, shown: false);
        before = position.pixels;
        await step(
          'reader33',
          '正文慢慢往上拖',
          () async {},
          onFrame: (frame) async {
            if (frame == steps + 1) dragged = position.pixels - before;
            await drag(frame);
          },
          minFrames: steps + 2,
          until: surveySteady(() => true),
        );
        // 第一步辨認拖曳，放手前其餘各步都應帶動正文。
        expect(
          dragged,
          closeTo(stepSize * (steps - 1), 0.5),
          reason: '慢拖應走完預定距離',
        );
        await _menu(tester, shown: true);
        final wasLight = find.byTooltip('切換深色模式').evaluate().isNotEmpty;
        await step('reader34', '選單點日夜切換', () async {
          final dark = find.byTooltip('切換深色模式');
          await tester.tap(
            dark.evaluate().isNotEmpty ? dark : find.byTooltip('切換淺色模式'),
          );
        }, until: surveySteady(() => true, frames: 60));
        await _menu(tester, shown: true);
        expect(find.byTooltip(wasLight ? '切換淺色模式' : '切換深色模式'), findsOneWidget);
        await step(
          'reader35',
          '選單點「返回」→離開閱讀器回書架',
          () => tester.tap(find.byTooltip('返回')),
          until: surveySteady(() => pageSettled(find.byType(BookshelfPage))),
        );
      },
    );
  });
}
