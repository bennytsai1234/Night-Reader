// 開書與返回書架的動畫幀只畫已經建好的東西（ADR 0037 策略一）：開書的
// 換頁只建頁首頁尾、紙與骨架，上下選單等正文掀開、畫面停下才建；返回時
// 畫面上這一頁在返回動畫開始前就記好，拆閱讀頁的那一幀不再量。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/text_view/overlay/loading_veil.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_skeleton_page.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  Future<void> openApp(WidgetTester tester) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    await pumpApp(tester);
    await rest(tester);
  }

  /// 點書架第一本書，推到閱讀頁出現的那一幀（書卡按下的回饋與讀書的資料
  /// 庫要等幾幀才推入）。
  Future<void> tapBook(WidgetTester tester) async {
    await tester.tap(find.text('夜雨聽書').first);
    for (var i = 0; i < 100; i++) {
      if (find.byType(ReaderPage).evaluate().isNotEmpty) return;
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    fail('閱讀頁沒有推入');
  }

  Animation<double> readerRoute(WidgetTester tester) =>
      ModalRoute.of(tester.element(find.byType(ReaderPage)))!.animation!;

  testWidgets('開書的換頁中不建上下選單，正文掀開、畫面停下後才建', (tester) async {
    await openApp(tester);
    await tapBook(tester);

    var frames = 0;
    while (!readerRoute(tester).isCompleted) {
      expect(find.byType(ReaderTopMenu), findsNothing, reason: '換頁中不建上方選單');
      expect(find.byType(ReaderBottomMenu), findsNothing, reason: '換頁中不建下方選單');
      await tester.pump(const Duration(milliseconds: 16));
      frames++;
    }
    expect(frames, greaterThan(5), reason: '換頁真的有播');

    // 進場播完後一幀一幀推：選單建好的那一幀之前，紙已經掀完，畫完的那一幀
    // 也沒有動畫要接著跑（畫面停下）。
    bool paperShown() => find
        .byType(LoadingVeil)
        .evaluate()
        .any((e) => (e.widget as LoadingVeil).controller.isVisible);
    var stillBefore = false;
    var paperBefore = true;
    for (var i = 0; find.byType(ReaderTopMenu).evaluate().isEmpty; i++) {
      expect(i, lessThan(600), reason: '畫面一直沒有停下、選單一直沒建');
      stillBefore = tester.binding.transientCallbackCount == 0;
      paperBefore = paperShown();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(paperBefore, isFalse, reason: '選單等紙掀完才建');
    expect(stillBefore, isTrue, reason: '選單建在畫面停下的那一幀');
    expect(find.byType(ReaderBottomMenu), findsOneWidget);
    await waitForText(tester);
    await tearDownApp(tester);
  });

  testWidgets('換頁中叫出選單：當下建好，下一幀才開始滑入', (tester) async {
    await openApp(tester);
    await tapBook(tester);
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(ReaderBottomMenu), findsNothing);

    tester
        .widget<ReaderPageShell>(find.byType(ReaderPageShell))
        .onShowControls();
    // 下方選單滑到哪裡（0 收著、1 到位）。
    double shown() => tester
        .widget<GlassSlide>(
          find
              .descendant(
                of: find.byType(ReaderBottomMenu),
                matching: find.byType(GlassSlide),
              )
              .first,
        )
        .shown;
    await tester.pump(const Duration(milliseconds: 16));
    expect(find.byType(ReaderBottomMenu), findsOneWidget, reason: '當下就建');
    expect(shown(), 0, reason: '建好的這一幀選單還收著，滑入從畫面外起步');
    for (var frame = 0; frame < 5; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(shown(), allOf(greaterThan(0), lessThan(1)), reason: '接著照常滑入');

    await waitForText(tester);
    expect(find.byType(ReaderBottomMenu), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('按返回時，返回動畫開始前就記下畫面上這一頁', (tester) async {
    await openApp(tester);
    await openReader(tester);
    await rest(tester);
    final url = tester.widget<ReaderPage>(find.byType(ReaderPage)).book.bookUrl;
    await tester.runAsync(
      () => getIt<SharedPreferences>().remove(ReaderSkeletonPageStore.key),
    );
    final store = ReaderSkeletonPageStore(getIt<SharedPreferences>());
    expect(store.read(url), isNull);

    await goBack(tester);
    // 離開前存進度要等資料庫；等到返回動畫開始。
    for (var i = 0; i < 200; i++) {
      if (readerRoute(tester).status == AnimationStatus.reverse) break;
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(readerRoute(tester).status, AnimationStatus.reverse);
    expect(find.byType(ReaderPage), findsOneWidget, reason: '閱讀頁還沒拆');
    expect(store.read(url), isNotNull, reason: '這一頁在返回動畫開始前就記好了');

    await rest(tester);
    await tearDownApp(tester);
  });
}
