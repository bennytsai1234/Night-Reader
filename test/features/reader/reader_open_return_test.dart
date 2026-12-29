// 開書與返回書架的動畫幀只畫已經建好的東西（ADR 0037 策略一）：開書的
// 換頁只建頁首頁尾、紙與骨架，上下選單等正文掀開、畫面停下才建；返回時
// 畫面上這一頁在返回動畫開始前就記好，拆閱讀頁的那一幀不再量。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/screen/reader_page_shell.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_skeleton_page.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';
import 'package:night_reader/shared/widgets/action_tiles.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  Future<void> openApp(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    bool withContent = true,
    bool onlyReadBook = false,
  }) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(prefs: prefs);
      await seedLibrary(withContent: withContent);
      if (onlyReadBook) {
        final books = getIt<BookDao>();
        for (final book in await books.getInBookshelf()) {
          if (book.bookUrl != kBookUrl) await books.deleteByUrl(book.bookUrl);
        }
      }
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
    var stillBefore = false;
    var paperBefore = true;
    for (var i = 0; find.byType(ReaderTopMenu).evaluate().isEmpty; i++) {
      expect(i, lessThan(600), reason: '畫面一直沒有停下、選單一直沒建');
      stillBefore = tester.binding.transientCallbackCount == 0;
      paperBefore = visibleVeil() != null;
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(paperBefore, isFalse, reason: '選單等紙掀完才建');
    expect(stillBefore, isTrue, reason: '選單建在畫面停下的那一幀');
    expect(find.byType(ReaderBottomMenu), findsNothing, reason: '一幀只建一塊');
    await tester.pump(const Duration(milliseconds: 16));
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

  /// 只畫 App 自己排的幀，直到連續 [quiet] 沒有要畫的：多推一幀，本來
  /// 等不到下一幀的檢查就被推過去了。
  Future<void> drawOwnFrames(
    WidgetTester tester, {
    bool Function()? until,
    Duration quiet = const Duration(seconds: 1),
  }) async {
    const step = Duration(milliseconds: 16);
    var idle = Duration.zero;
    for (var i = 0; idle < quiet && !(until?.call() ?? false); i++) {
      expect(i, lessThan(2000), reason: '畫面一直沒有停下');
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      if (tester.binding.hasScheduledFrame) {
        idle = Duration.zero;
        await tester.pump(step);
      } else {
        idle += step;
        await tester.binding.delayed(step);
      }
    }
  }

  testWidgets('頁首頁尾都不顯示、掀紙時重抓這一章又失敗：畫面停下後選單照樣建好', (tester) async {
    await openApp(
      tester,
      // 別的書沒有正文，書架自動下載會替它們重畫，補上這裡要等的那一幀。
      onlyReadBook: true,
      prefs: {
        PreferKey.readerHeaderInfo: '0,0',
        PreferKey.readerFooterInfo: '0,0',
      },
    );
    await tapBook(tester);
    await drawOwnFrames(
      tester,
      until: () => visibleVeil()?.isRevealing ?? false,
    );
    expect(find.byType(ReaderTopMenu), findsNothing);

    // 書源五秒後才回覆找不到這一章。
    await tester.runAsync(() async {
      await getIt<BookSourceDao>().upsertAll([
        BookSource.fromJson({
          'bookSourceUrl': kOrigin,
          'bookSourceName': '範例書閣',
          'ruleContent': {'content': 'id.content@html'},
        }),
      ]);
      await installFakeSite(latency: const Duration(seconds: 5));
    });
    // 重抓期間舊正文留在畫面上，紙照常掀完、畫面停下；這時才知道抓不到，
    // 之後沒有東西要動。
    final runtime = tester
        .widget<ReaderTextView>(find.byType(ReaderTextView))
        .runtime;
    final failed = Completer<bool>();
    final reload = runtime.reloadContentPreservingLocation(
      refetch: true,
      onUnavailable: (_, _) {},
    );
    unawaited(reload.then(failed.complete));
    await drawOwnFrames(tester);
    expect(visibleVeil(), isNull);
    expect(failed.isCompleted, isFalse, reason: '畫面停下時還沒回覆');
    expect(find.byType(ReaderTopMenu), findsNothing);
    await drawOwnFrames(tester, quiet: const Duration(seconds: 6));
    expect(failed.isCompleted, isTrue);
    expect(await failed.future, isFalse, reason: '抓不到');
    expect(visibleVeil(), isNull);
    expect(find.byType(ReaderTopMenu), findsOneWidget);
    expect(find.byType(ReaderBottomMenu), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('開書取不到正文：停在錯誤畫面後選單自己建好', (tester) async {
    await openApp(tester, withContent: false);
    await tapBook(tester);
    await drawOwnFrames(tester);
    expect(find.byType(ReaderUnavailableMessage), findsOneWidget);
    expect(find.byType(ReaderTopMenu), findsOneWidget);
    expect(find.byType(ReaderBottomMenu), findsOneWidget);
    // 三格固定：點動作不會順便叫出選單。
    for (final label in ['重試', '換源', '單章借源']) {
      expect(find.widgetWithText(ActionTile, label), findsOneWidget);
    }
    await tester.tap(find.text('重試'));
    await rest(tester);
    expect(find.byType(ReaderUnavailableMessage), findsOneWidget);
    expect(
      tester
          .widget<ReaderTopMenu>(find.byType(ReaderTopMenu))
          .controlsVisible
          .value,
      isFalse,
    );
    await tester.tap(find.byTooltip('返回').hitTestable());
    await rest(tester);
    expect(find.byType(ReaderPage), findsNothing);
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
