import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_speed.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 動畫節奏表（`AppMotion`）的每一格：數字、曲線與格子之間的長短關係。改
/// 節奏表上的數字時，這份要跟著改；其他測試一律讀表上的名字，不另寫數字。
void main() {
  Duration ms(int value) => Duration(milliseconds: value);

  group('換頁前的停頓', () {
    test('預留停頓 100ms，比動畫中不回收記憶體放開的靜止時間短', () {
      expect(AppMotion.stillGap, ms(100));
      expect(AppMotion.stillGap, lessThan(AppMotion.latencySettle));
    });
  });

  group('動畫中不回收記憶體', () {
    test('畫面靜止 500ms 才放開、連續最多開 5 秒', () {
      expect(AppMotion.latencySettle, ms(500));
      expect(AppMotion.latencyMaxHold, const Duration(seconds: 5));
      expect(AppMotion.latencyMaxHold, greaterThan(AppMotion.latencySettle));
    });
  });

  group('骨架', () {
    test('總長 600ms，換成內容右緣晚 180ms，長出骨架晚 300ms', () {
      expect(AppMotion.skeletonReveal, ms(600));
      expect(AppMotion.skeletonReveal * AppMotion.skeletonContentLag, ms(180));
      expect(AppMotion.skeletonReveal * AppMotion.skeletonGrowthLag, ms(300));
    });

    test('呼吸半輪 800ms、一輪 1600ms', () {
      expect(AppMotion.skeletonPulse, ms(800));
      expect(AppMotion.skeletonBreathCycle, ms(1600));
      expect(AppMotion.skeletonBreathCycle, AppMotion.skeletonPulse * 2);
    });

    test('開 App 的呼吸一口 300ms、一輪 600ms、停頓等於一口', () {
      expect(AppMotion.launchBreath, ms(300));
      expect(AppMotion.launchBreathCycle, ms(600));
      expect(AppMotion.launchBreathPause, ms(300));
      expect(AppMotion.launchBreathCycle, AppMotion.launchBreath * 2);
      expect(AppMotion.launchBreathPause, AppMotion.launchBreath);
    });

    test('閱讀器紙上的骨架長完停 500ms，比預留停頓長', () {
      expect(AppMotion.readerVeilRest, ms(500));
      expect(AppMotion.readerVeilRest, greaterThan(AppMotion.stillGap));
    });
  });

  group('等資料', () {
    test('等封面最多 300ms', () {
      expect(AppMotion.revealCoverWait, ms(300));
    });
  });

  group('換場', () {
    test('淡入淡出 250ms easeInOut', () {
      expect(AppMotion.fade, ms(250));
      expect(AppMotion.fadeCurve, same(Curves.easeInOut));
    });

    test('彈簧 400ms，曲線是 AppSpringCurve', () {
      expect(AppMotion.spring, ms(400));
      expect(AppMotion.springCurve, isA<AppSpringCurve>());
      expect((AppMotion.springCurve as AppSpringCurve).bounce, 0.12);
    });

    test('書卡淡入比移位短，在移位的前段（250/400）完成', () {
      expect(AppMotion.fade, lessThan(AppMotion.spring));
      final fraction = 250 / 400;
      expect(AppMotion.cardShiftFadeCurve.transform(0), 0);
      expect(
        AppMotion.cardShiftFadeCurve.transform(fraction / 2),
        closeTo(Curves.easeInOut.transform(0.5), 1e-9),
      );
      expect(AppMotion.cardShiftFadeCurve.transform(fraction), 1);
      expect(AppMotion.cardShiftFadeCurve.transform(1), 1);
    });

    test('網格與列表互換：先停 100ms 再淡 250ms，總長 350ms', () {
      expect(AppMotion.viewSwitchFade, ms(350));
      expect(AppMotion.viewSwitchFade, AppMotion.fade + AppMotion.stillGap);
      final hold = 100 / 350;
      // 新清單等前面那段靜止過了才淡進來，舊清單在前 250ms 淡出。
      expect(AppMotion.viewSwitchInCurve.transform(hold), 0);
      expect(AppMotion.viewSwitchInCurve.transform(1), 1);
      expect(AppMotion.viewSwitchOutCurve.transform(0), 0);
      expect(AppMotion.viewSwitchOutCurve.transform(1 - hold), 1);
      expect(AppMotion.viewSwitchOutCurve.transform(1), 1);
    });

    test('換排序前等玻璃選單收完再靜止：200 + 100 = 300ms', () {
      expect(AppMotion.viewSwitchWait, ms(300));
      expect(
        AppMotion.viewSwitchWait,
        AppMotion.glassMenuExit + AppMotion.stillGap,
      );
    });

    test('墨水暈開 450ms easeInOutCubic，比彈簧長', () {
      expect(AppMotion.themeReveal, ms(450));
      expect(AppMotion.themeRevealCurve, same(Curves.easeInOutCubic));
      expect(AppMotion.themeReveal, greaterThan(AppMotion.spring));
    });
  });

  group('面板', () {
    test('選單、面板、小元件 200ms easeOutCubic', () {
      expect(AppMotion.menu, ms(200));
      expect(AppMotion.menuCurve, same(Curves.easeOutCubic));
    });

    test('收起用 easeInCubic，倒著播時用它的翻轉', () {
      expect(AppMotion.exitCurve, same(Curves.easeInCubic));
      for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(
          AppMotion.exitReverseCurve.transform(t),
          Curves.easeInCubic.flipped.transform(t),
        );
      }
    });

    test('玻璃選單收起 200ms，和閱讀選單收起一致', () {
      expect(AppMotion.glassMenuExit, ms(200));
      expect(AppMotion.glassMenuExit, AppMotion.readerMenuOut);
    });

    test('閱讀選單進 320ms、出 200ms、亮度條晚 60ms；收起比進場短', () {
      expect(AppMotion.readerMenuIn, ms(320));
      expect(AppMotion.readerMenuOut, ms(200));
      expect(AppMotion.readerMenuStagger, ms(60));
      expect(AppMotion.readerMenuOut, lessThan(AppMotion.readerMenuIn));
    });

    test('閱讀選單進場曲線：晚出發的那塊前段不動，之後照 menuCurve', () {
      final delayed = AppMotion.readerMenuInCurve(AppMotion.readerMenuStagger);
      final start =
          AppMotion.readerMenuStagger.inMicroseconds /
          (AppMotion.readerMenuIn + AppMotion.readerMenuStagger).inMicroseconds;
      expect(delayed.transform(start / 2), 0);
      expect(delayed.transform(1), 1);
      final mid = start + (1 - start) / 2;
      expect(delayed.transform(mid), AppMotion.menuCurve.transform(0.5));
      // 不晚出發就是 menuCurve 本身。
      final plain = AppMotion.readerMenuInCurve(Duration.zero);
      expect(plain.transform(0.3), AppMotion.menuCurve.transform(0.3));
    });

    test('底部面板開 250ms、收 200ms、legacyDecelerate，開比閱讀選單收起長', () {
      expect(AppMotion.sheetIn, ms(250));
      expect(AppMotion.sheetOut, ms(200));
      expect(AppMotion.sheetCurve, same(Easing.legacyDecelerate));
      // 滑到位時閱讀選單已收完、畫面靜止才建內容（ADR 0095）。
      expect(AppMotion.sheetIn, greaterThan(AppMotion.readerMenuOut));
    });

    test('選字選單展開 140ms，比選單短', () {
      expect(AppMotion.selectionMenuExpand, ms(140));
      expect(AppMotion.selectionMenuExpand, lessThan(AppMotion.menu));
    });

    test('目錄面板收放基準 246ms', () {
      expect(AppMotion.sidePanelSettle, ms(246));
    });
  });

  group('捲動', () {
    test('程式捲到某處 260ms easeOutCubic', () {
      expect(AppMotion.scroll, ms(400));
      expect(AppMotion.scrollCurve, same(Curves.easeOutCubic));
    });

    test('閱讀器定位自成一格，和翻頁速度「標準」同值', () {
      expect(AppMotion.readerPageTurnNormal, ms(260));
      expect(AppMotion.readerPageTurnCurve, same(Curves.easeOutCubic));
      expect(AppMotion.readerLocate, ms(260));
      expect(AppMotion.readerLocateCurve, same(Curves.easeOutCubic));
      expect(AppMotion.readerLocate, AppMotion.readerPageTurnNormal);
      expect(AppMotion.readerLocate, ReaderPageTurnSpeed.normal.duration);
    });

    test('讀者選的翻頁速度：快 160、標準 260、慢 400', () {
      expect(ReaderPageTurnSpeed.fast.duration, ms(160));
      expect(ReaderPageTurnSpeed.normal.duration, ms(260));
      expect(ReaderPageTurnSpeed.slow.duration, ms(400));
    });
  });

  group('按下回饋', () {
    test('玻璃按鈕按下 90ms easeOut', () {
      expect(AppMotion.pressDown, ms(90));
      expect(AppMotion.pressDownCurve, same(Curves.easeOut));
    });

    test('列按下的淡墨 200ms', () {
      expect(AppMotion.inkFade, ms(200));
    });
  });
}
