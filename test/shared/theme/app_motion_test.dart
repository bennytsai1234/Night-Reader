import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_speed.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

/// 動畫節奏表（`AppMotion`）的每一格：數字、曲線與格子之間的長短關係。改
/// 節奏表上的數字時，這份要跟著改；其他測試一律讀表上的名字，不另寫數字。
/// 和 Flutter 同名曲線同一條、改用 [AppCubic] 解到浮點精度的那一條。
Curve precise(Curve flutter) {
  final c = flutter as Cubic;
  return AppCubic(c.a, c.b, c.c, c.d);
}

void main() {
  Duration ms(int value) => Duration(milliseconds: value);

  group('換頁前的停頓', () {
    test('預留停頓 100ms，比動畫中不回收記憶體放開的靜止時間短', () {
      expect(AppMotion.stillGap, ms(100));
      expect(AppMotion.stillGap, lessThan(AppMotion.latencySettle));
    });
  });

  group('動畫中不回收記憶體', () {
    test('畫面靜止 500ms 才放開', () {
      expect(AppMotion.latencySettle, ms(500));
    });
  });

  group('骨架', () {
    test('骨架長出與換場都是 600ms，右緣晚 180ms', () {
      expect(AppMotion.skeletonReveal, ms(600));
      expect(AppMotion.skeletonReveal * AppMotion.skeletonSweepLag, ms(180));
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
      expect(AppMotion.fadeCurve, precise(Curves.easeInOut));
    });

    test('彈簧 400ms，曲線是 AppSpringCurve', () {
      expect(AppMotion.spring, ms(400));
      expect(AppMotion.springCurve, isA<AppSpringCurve>());
      expect((AppMotion.springCurve as AppSpringCurve).bounce, 0.12);
    });

    test('底部提示從下方 14 浮上來、收起沉 6；淡入比浮動先完、換字在 250ms 內', () {
      expect(AppMotion.noticeRise, 14);
      expect(AppMotion.noticeSink, 6);
      expect(AppMotion.noticeFadeInCurve.transform(0.75), 1);
      final swapped =
          AppMotion.fade.inMicroseconds / AppMotion.spring.inMicroseconds;
      expect(AppMotion.noticeTextCurve.transform(swapped), 1);
      expect(AppMotion.noticeTextCurve.transform(swapped - 0.05), lessThan(1));
    });

    test('選取膠囊的彈簧和 springCurve 同一條，形變照 Telegram', () {
      expect(AppMotion.lensOmega, closeTo(22.5, 1e-9));
      expect(AppMotion.lensDamping, closeTo(0.88, 1e-9));
      expect(AppMotion.lensFlexOmega, closeTo(14.15, 0.01));
      expect(AppMotion.lensFlexDamping, 0.56);
      expect(AppMotion.lensStretch, 0.12);
      expect(AppMotion.lensSquash, 0.08);
      expect(AppMotion.lensSwipeFlex, 0.35);
      expect(AppMotion.lensSmallFlex, 0.5);
      expect(AppMotion.lensMagnify, 0.1);
    });

    test('膠囊浮起 3，分段切換 1，都不碰到邊', () {
      expect(AppMotion.lensLift, 3);
      expect(AppMotion.lensLift, lessThan(AppGlass.tabInnerInset));
      expect(AppMotion.lensSmallLift, 1);
    });

    test('拖著切換：按住 200ms 進入、放手往前估 100ms、頁面落後 60ms', () {
      expect(AppMotion.lensHold, ms(200));
      expect(AppMotion.lensThrow, ms(100));
      expect(AppMotion.lensPageLag, ms(60));
      expect(AppMotion.lensPageRest, 0.1);
      expect(AppMotion.lensCrossMargin, 0.06);
    });

    test('書卡淡入比移位短，在移位的前段（250/400）完成', () {
      expect(AppMotion.fade, lessThan(AppMotion.spring));
      final fraction = 250 / 400;
      expect(AppMotion.cardShiftFadeCurve.transform(0), 0);
      expect(
        AppMotion.cardShiftFadeCurve.transform(fraction / 2),
        closeTo(AppMotion.fadeCurve.transform(0.5), 1e-9),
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

    test('由左而右寫出來的進度等速往前', () {
      expect(AppMotion.sweepProgress.transform(0.3), closeTo(0.3, 1e-9));
    });

    test('同一處換一段字：舊的退完，新的才進來', () {
      // 退場倒著播：剩 60% 時已經退完，這時新的剛要進。
      expect(AppMotion.textSwapOutCurve.transform(0.6), 0);
      expect(AppMotion.textSwapInCurve.transform(0.4), 0);
      expect(AppMotion.textSwapInCurve.transform(1), 1);
    });

    test('換排序前等玻璃選單收完再靜止：200 + 100 = 300ms', () {
      expect(AppMotion.viewSwitchWait, ms(300));
      expect(
        AppMotion.viewSwitchWait,
        AppMotion.glassMenuExit + AppMotion.stillGap,
      );
    });

    test('換一整組卡片：舊的退到一半新的就進來，中間沒有整片空白', () {
      for (var i = 1; i < 20; i++) {
        final t = i / 20;
        final incoming = AppMotion.stageSwapInCurve.transform(t);
        final leaving = AppMotion.stageSwapOutCurve.transform(1 - t);
        expect(incoming + leaving, greaterThan(0), reason: '走到 $t');
      }
    });

    test('步驟之間的線：走完上半截才走下半截', () {
      expect(AppMotion.stepLineOutCurve.transform(0.5), 1);
      expect(AppMotion.stepLineInCurve.transform(0.5), 0);
      expect(AppMotion.stepLineInCurve.transform(1), 1);
    });

    test('墨水暈開 450ms easeInOutCubic，比彈簧長', () {
      expect(AppMotion.themeReveal, ms(450));
      expect(AppMotion.themeRevealCurve, precise(Curves.easeInOutCubic));
      expect(AppMotion.themeReveal, greaterThan(AppMotion.spring));
    });

    test('讀過的地圖縮到整本 480ms、回正文 440ms，從靜止出發先慢後穩', () {
      expect(AppMotion.bookMapOpen, ms(480));
      expect(AppMotion.bookMapLand, ms(440));
      expect(AppMotion.bookMapCurve, const AppCubic(.42, 0, .14, 1));
      expect(AppMotion.bookMapOpen, greaterThan(AppMotion.themeReveal));
      expect(AppMotion.bookMapLand, lessThan(AppMotion.bookMapOpen));
    });

    test('讀過的地圖放手後接著手指速度停下，不過頭、不倒退，剛好到位', () {
      const seconds = .48;
      for (final speed in [-3.0, 0.0, 2.0, 9.0, 80.0]) {
        final curve = AppMotion.bookMapSettleCurve(ms(480), speed: speed);
        expect(curve.transform(1), 1);
        var before = 0.0;
        for (var i = 1; i < 1000; i++) {
          final at = curve.transform(i / 1000);
          expect(at, inInclusiveRange(before, 1), reason: '$speed 第 $i 步');
          before = at;
        }
      }
      final curve = AppMotion.bookMapSettleCurve(ms(480), speed: 9);
      expect(curve.transform(.001) / (.001 * seconds), closeTo(9, .2));
    });

    test('拖著地圖放手滑 910ms，走的距離是放手速度乘七分之一的時間', () {
      expect(AppMotion.bookMapGlide, ms(910));
      expect(AppMotion.bookMapGlideReach, ms(130));
      expect(AppMotion.bookMapGlide, greaterThan(AppMotion.bookMapOpen));
      const curve = AppMotion.bookMapGlideCurve;
      expect(curve.transform(.001) / .001 * .13 / .91, closeTo(1, .02));
      expect(curve.transform(1), 1);
    });
  });

  group('面板', () {
    test('選單、面板、小元件 200ms easeOutCubic', () {
      expect(AppMotion.menu, ms(200));
      expect(AppMotion.menuCurve, precise(Curves.easeOutCubic));
    });

    test('收起用 easeInCubic，倒著播時用它的翻轉', () {
      expect(AppMotion.exitCurve, precise(Curves.easeInCubic));
      for (final t in [0.0, 0.25, 0.5, 0.75, 1.0]) {
        expect(
          AppMotion.exitReverseCurve.transform(t),
          1 - AppMotion.exitCurve.transform(1 - t),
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
      expect(
        delayed.transform(mid),
        closeTo(AppMotion.menuCurve.transform(0.5), 1e-12),
      );
      // 不晚出發就是 menuCurve 本身。
      final plain = AppMotion.readerMenuInCurve(Duration.zero);
      expect(plain.transform(0.3), AppMotion.menuCurve.transform(0.3));
    });

    test('底部面板開 250ms、收 200ms、legacyDecelerate，開比閱讀選單收起長', () {
      expect(AppMotion.sheetIn, ms(250));
      expect(AppMotion.sheetOut, ms(200));
      expect(AppMotion.sheetCurve, precise(Easing.legacyDecelerate));
      // 滑到位時閱讀選單已收完、畫面靜止才建內容（ADR 0095）。
      expect(AppMotion.sheetIn, greaterThan(AppMotion.readerMenuOut));
    });

    test('選字選單展開 140ms，比選單短', () {
      expect(AppMotion.selectionMenuExpand, ms(140));
      expect(AppMotion.selectionMenuExpand, lessThan(AppMotion.menu));
    });

    test('加書籤 1000ms：等閱讀選單收完才開始，短線 400ms、亮 240ms、退 560ms', () {
      expect(AppMotion.bookmarkArrive, ms(1000));
      const all = AppMotion.bookmarkArrive;
      double at(Curve curve, Duration time) =>
          curve.transform(time.inMicroseconds / all.inMicroseconds);
      const start = AppMotion.readerMenuOut;
      expect(at(AppMotion.bookmarkGrowCurve, start), 0);
      expect(at(AppMotion.bookmarkGlowInCurve, start), 0);
      expect(
        at(AppMotion.bookmarkGrowCurve, start + AppMotion.spring),
        closeTo(1, 1e-9),
      );
      expect(at(AppMotion.bookmarkGlowInCurve, ms(440)), closeTo(1, 1e-9));
      expect(at(AppMotion.bookmarkGlowOutCurve, ms(440)), closeTo(0, 1e-9));
      expect(at(AppMotion.bookmarkGlowOutCurve, all), 1);
    });

    test('目錄面板收放基準 246ms', () {
      expect(AppMotion.sidePanelSettle, ms(246));
    });
  });

  group('捲動', () {
    test('程式捲到某處 400ms easeOutCubic', () {
      expect(AppMotion.scroll, ms(400));
      expect(AppMotion.scrollCurve, precise(Curves.easeOutCubic));
    });

    test('閱讀器定位自成一格，和翻頁速度「標準」同值', () {
      expect(AppMotion.readerPageTurnNormal, ms(260));
      expect(AppMotion.readerPageTurnCurve, precise(Curves.easeOutCubic));
      expect(AppMotion.readerLocate, ms(260));
      expect(AppMotion.readerLocateCurve, precise(Curves.easeOutCubic));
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
      expect(AppMotion.pressDownCurve, precise(Curves.easeOut));
    });

    test('列按下的淡墨 200ms', () {
      expect(AppMotion.inkFade, ms(200));
    });
  });
}
