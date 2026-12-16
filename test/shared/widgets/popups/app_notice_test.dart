import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

void main() {
  late BuildContext context;
  late AppNotice notices;
  final bar = find.byType(SnackBar);
  Future<void> open(WidgetTester tester, {ThemeData? theme}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Builder(
            builder: (c) {
              context = c;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );
    notices = AppNotice.of(context);
  }

  testWidgets('連續發出提示，只顯示最後一條，舊操作不能關掉新提示', (tester) async {
    await open(tester);
    final old = notices.show('第一條');
    await tester.pumpAndSettle();
    notices.show('第二條');
    notices.show('第三條');
    old.close();
    await tester.pump();
    expect(find.text('第一條'), findsNothing);
    expect(find.text('第二條'), findsNothing);
    expect(find.text('第三條'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('有按鈕也只停四秒', (tester) async {
    await open(tester);
    notices.show('需要登入', action: (label: '登入', onPressed: () {}));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 3800));
    expect(find.text('登入'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('向下滑會收起提示，不執行按鈕', (tester) async {
    await open(tester);
    var acted = false;
    notices.show('需要登入', action: (label: '登入', onPressed: () => acted = true));
    await tester.pumpAndSettle();
    await tester.drag(find.text('需要登入'), const Offset(0, 140));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(acted, isFalse);
  });

  testWidgets('復原保有完整四秒，等待中的普通訊息只顯示最新一則', (tester) async {
    await open(tester);
    UndoNotice().show(context, message: (_) => '已刪除', undo: () => fail('未按復原'));
    await tester.pumpAndSettle();
    notices.show('舊訊息');
    notices.show('新訊息');
    await tester.pump(const Duration(milliseconds: 3800));
    expect(find.text('復原'), findsOneWidget);
    expect(find.text('新訊息'), findsNothing);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsNothing);
    expect(find.text('舊訊息'), findsNothing);
    expect(find.text('新訊息'), findsOneWidget);
  });

  testWidgets('最後一秒才收到的結果在同一條淡換，還能看足四秒', (tester) async {
    await open(tester);
    final progress = notices.progress('正在檢查');
    await tester.pumpAndSettle();
    final original = tester.element(bar);
    await tester.pump(const Duration(seconds: 29));
    progress.finish('更新完成');
    await tester.pump();
    await tester.pump(AppMotion.fade ~/ 2);
    expect(tester.element(bar), same(original));
    for (final label in ['正在檢查', '更新完成']) {
      final fades = tester.widgetList<FadeTransition>(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(FadeTransition),
        ),
      );
      expect(
        fades.any((f) => f.opacity.value > 0 && f.opacity.value < 1),
        isTrue,
        reason: label,
      );
    }
    await tester.pump(AppMotion.fade);
    expect(find.text('正在檢查'), findsNothing);
    await tester.pump(const Duration(milliseconds: 3650) - AppMotion.fade);
    expect(find.text('更新完成'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  testWidgets('進行中超過三十秒收起，晚回的結果仍有可用按鈕', (tester) async {
    await open(tester);
    final progress = notices.progress('正在讀取');
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 29));
    expect(find.text('正在讀取'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    var called = 0;
    progress.finish('無法讀取', action: (label: '登入', onPressed: () => called++));
    await tester.pumpAndSettle();
    await tester.tap(find.text('登入'));
    await tester.pumpAndSettle();
    expect(called, 1);
    expect(bar, findsNothing);
  });

  testWidgets('進行中被新提示取代後，結果當成新提示', (tester) async {
    await open(tester);
    final progress = notices.progress('正在檢查');
    await tester.pumpAndSettle();
    notices.show('已複製');
    await tester.pumpAndSettle();
    expect(find.text('已複製'), findsOneWidget);
    progress.finish('有更新');
    await tester.pumpAndSettle();
    expect(find.text('有更新'), findsOneWidget);
    expect(find.text('正在檢查'), findsNothing);
    expect(find.text('已複製'), findsNothing);
  });

  testWidgets('按復原時才顯示已完成的結果，不再閃過進行中', (tester) async {
    await open(tester);
    var count = 0;
    UndoNotice().show(context, message: (_) => '已刪除', undo: () => count++);
    await tester.pumpAndSettle();
    notices.progress('進行中').finish('完成');
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(count, 1);
    expect(find.text('進行中'), findsNothing);
    expect(find.text('完成'), findsOneWidget);
  });

  testWidgets('按下動作後立刻出現的新提示不會被一起收掉', (tester) async {
    await open(tester);
    notices.show(
      '需要登入',
      action: (label: '登入', onPressed: () => notices.show('已登入')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('登入'));
    await tester.pumpAndSettle();
    expect(find.text('已登入'), findsOneWidget);
  });
  for (final tap in [true, false]) {
    testWidgets('同步提示${tap ? "按下跳過去" : "六秒到期"}後被取代，不重播', (tester) async {
      await open(tester);
      notices.syncHint(
        '雲端進度',
        action: (label: '跳過去', onPressed: () => notices.show('載入失敗')),
        resume: true,
      );
      await tester.pumpAndSettle();
      if (tap) {
        await tester.tap(find.text('跳過去'));
      } else {
        await tester.pump(const Duration(milliseconds: 6050));
        await tester.pump(const Duration(milliseconds: 50));
        notices.show('下載完成');
      }
      await tester.pumpAndSettle();
      expect(find.text(tap ? '載入失敗' : '下載完成'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('雲端進度'), findsNothing);
    });
  }

  testWidgets('進行中的工作被取代，離頁可收回延後顯示的結果', (tester) async {
    await open(tester);
    final progress = notices.progress('正在重新取得本章');
    await tester.pumpAndSettle();
    UndoNotice().show(context, message: (_) => '已加入書籤', undo: () {});
    progress.finish(
      '未取得本章',
      action: (label: '換源', onPressed: () => fail('離頁後不再換源')),
    );
    progress.close();
    await tester.pumpAndSettle();
    expect(find.text('復原'), findsOneWidget);
    await tester.tap(find.text('復原'));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  Color frameColor(WidgetTester tester) =>
      (tester.widget(
            find.byWidgetPredicate(
              (w) => w.runtimeType.toString() == '_NoticeFramePaint',
            ),
          ) as dynamic).color
          as Color;
  Finder surface() =>
      find.descendant(of: bar, matching: find.byType(Material)).first;
  Finder divider() => find.descendant(
    of: bar,
    matching: find.byWidgetPredicate(
      (w) => w is SizedBox && w.width == 1 && w.height == 18,
    ),
  );

  for (final (style, brightness) in [
    (AppStyle.kraft, Brightness.light),
    (AppStyle.paper, Brightness.light),
    (AppStyle.plain, Brightness.dark),
  ]) {
    testWidgets('${style.name} 提示保留原本寬度、底距和顏色，只有按鈕前有分隔線', (tester) async {
      final theme = buildAppTheme(style, brightness, pureBlack: true);
      final chrome = theme.extension<AppChrome>()!;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 852);
      addTearDown(tester.view.reset);
      await open(tester, theme: theme);
      notices.show('已複製完整日誌');
      await tester.pumpAndSettle();
      final original = tester.getRect(surface());
      expect(original, const Rect.fromLTWH(16, 796, 361, 46));
      expect(divider(), findsNothing);

      UndoNotice().show(context, message: (_) => '已刪除 2 個書籤', undo: () {});
      await tester.pumpAndSettle();
      expect(tester.getRect(surface()), original);
      final material = tester.widget<Material>(surface());
      expect(frameColor(tester), chrome.toastBackground);
      expect(material.elevation, 0);
      expect(
        (material.shape! as RoundedRectangleBorder).borderRadius,
        BorderRadius.circular(12),
      );
      expect(tester.getRect(divider()).center.dy, original.center.dy);
      expect(tester.getSize(find.byType(SnackBarAction)), const Size(56, 44));
      expect(
        tester.getCenter(find.byType(SnackBarAction)).dy,
        original.center.dy,
      );
      expect(
        tester.getCenter(find.text('復原')).dy,
        closeTo(original.center.dy, 2),
      );
      expect(
        tester.getRect(find.byType(SnackBarAction)).left,
        tester.getRect(divider()).right,
      );
      expect(tester.getTopLeft(find.text('已刪除 2 個書籤')).dx, original.left + 16);
      final button = DefaultTextStyle.of(tester.element(find.text('復原'))).style;
      expect(button.fontSize, 14);
      expect(button.fontWeight, FontWeight.w600);
      expect(button.height, 1.25);
      expect(button.color, chrome.toastAction);
      final body = DefaultTextStyle.of(tester.element(find.text('已刪除 2 個書籤')))
          .style;
      expect(body.color, chrome.toastForeground);
      expect(body.fontSize, 15);
    });
  }

  testWidgets('混排只縮小英文字母，保留中文與計數的字級', (tester) async {
    await open(tester, theme: buildAppTheme(AppStyle.kraft, Brightness.light));
    const message = '連線 WebDAV 失敗：已重試 2 次';
    notices.show(message);
    await tester.pumpAndSettle();
    final text = tester.widget<Text>(find.text(message));
    final spans = (text.textSpan! as TextSpan).children!.cast<TextSpan>();
    expect(spans.map((s) => s.text).join(), message);
    expect(spans.singleWhere((s) => s.text == 'WebDAV').style!.fontSize, 14);
    expect(spans.last.style?.fontSize, isNull);
    expect(divider(), findsNothing);
  });

  testWidgets('小螢幕放大字級，結果按鈕與長訊息能換行，位置仍避開鍵盤', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 780);
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(
      tester,
      theme: buildAppTheme(AppStyle.plain, Brightness.dark, pureBlack: true),
    );
    final progress = notices.progress('正在重新取得本章…');
    await tester.pumpAndSettle();
    final original = tester.getRect(surface());
    expect(original.bottom, 490);
    expect(divider(), findsNothing);
    var tapped = false;
    progress.finish(
      '重新取得本章失敗：請先登入書源，再回來讀取本章內容',
      action: (
        label: '前往驗證',
        onPressed: () {
          tapped = true;
        },
      ),
    );
    await tester.pumpAndSettle();
    final result = tester.getRect(surface());
    expect(result.bottom, original.bottom);
    expect(result.height, greaterThan(original.height));
    expect(tester.getRect(find.text('前往驗證')).right, lessThan(result.right));
    expect(divider(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('前往驗證'));
    await tester.pumpAndSettle();
    expect(tapped, isTrue);
    expect(bar, findsNothing);
  });

  group('淺色提示比頁面暗一階，深色照舊', () {
    for (final style in AppStyle.values) {
      for (final contrast in AppContrast.values) {
        test('${style.name} ${contrast.name}', () {
          final light = buildAppTheme(
            style,
            Brightness.light,
            contrast: contrast,
          );
          final chrome = light.extension<AppChrome>()!;
          final palette = light.extension<StylePalette>()!;
          expect(
            AppLayers.lightness(palette.background) -
                AppLayers.lightness(chrome.toastBackground),
            closeTo(AppLayers.cardGapLight * contrast.factor, 0.6),
          );
          expect(chrome.toastForeground, palette.text);
          expect(chrome.toastAction, palette.primary);
          for (final pureBlack in [false, true]) {
            final dark = buildAppTheme(
              style,
              Brightness.dark,
              contrast: contrast,
              pureBlack: pureBlack,
            );
            final darkChrome = dark.extension<AppChrome>()!;
            final darkPalette = dark.extension<StylePalette>()!;
            expect(
              darkChrome.toastBackground,
              Color.alphaBlend(
                darkPalette.text.withValues(alpha: 0.1),
                darkPalette.surface,
              ),
            );
            expect(darkChrome.toastForeground, darkPalette.text);
            expect(
              darkChrome.toastAction,
              Color.lerp(darkPalette.primary, darkPalette.text, 0.3),
            );
          }
        });
      }
    }
  });

  group('點提示以外的地方', () {
    late List<String> log;
    late UndoNotice undo;

    Future<void> page(WidgetTester tester) async {
      log = [];
      undo = UndoNotice();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return ListView(
                  children: [
                    TextButton(
                      onPressed: () => log.add('其他按鈕'),
                      child: const Text('其他按鈕'),
                    ),
                    TextButton(
                      onPressed: () {
                        log.add('刪除');
                        undo.show(
                          c,
                          message: (count) => '已刪除 $count 本書',
                          undo: () => log.add('復原'),
                        );
                      },
                      child: const Text('刪除'),
                    ),
                    TextButton(
                      onPressed: () async {
                        // 存好才出提示（滑開列按刪除）。
                        await Future<void>.delayed(
                          const Duration(milliseconds: 300),
                        );
                        log.add('刪除');
                        if (!c.mounted) return;
                        undo.show(
                          c,
                          message: (count) => '已刪除 $count 本書',
                          undo: () => log.add('復原'),
                        );
                      },
                      child: const Text('存好才刪'),
                    ),
                    Listener(
                      onPointerDown: (_) {
                        log.add('按下就提示');
                        AppNotice.of(c).show('按下就出現');
                      },
                      child: const SizedBox(height: 60, child: Text('按下就提示')),
                    ),
                    for (var i = 0; i < 40; i++)
                      SizedBox(height: 60, child: Text('第 $i 列')),
                  ],
                );
              },
            ),
          ),
        ),
      );
      notices = AppNotice.of(context);
    }

    testWidgets('點了就收起，那一下照樣交給底下的按鈕', (tester) async {
      await page(tester);
      notices.show('已複製');
      await tester.pumpAndSettle();
      await tester.tap(find.text('其他按鈕'));
      await tester.pumpAndSettle();
      expect(log, ['其他按鈕']);
      expect(bar, findsNothing);
    });

    testWidgets('讓提示出現的那一下不會收掉它，點提示本身也不收', (tester) async {
      await page(tester);
      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
      expect(find.text('已刪除 1 本書'), findsOneWidget);
      await tester.tap(find.text('已刪除 1 本書'));
      await tester.pumpAndSettle();
      expect(find.text('已刪除 1 本書'), findsOneWidget);
    });

    testWidgets('捲動與拖動不收', (tester) async {
      await page(tester);
      notices.show('已複製');
      await tester.pumpAndSettle();
      await tester.drag(find.text('第 3 列'), const Offset(0, -200));
      await tester.pumpAndSettle();
      expect(find.text('已複製'), findsOneWidget);
    });

    testWidgets('連點兩次刪除合併成一則復原，按一次全部收回', (tester) async {
      await page(tester);
      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
      expect(find.text('已刪除 2 本書'), findsOneWidget);
      await tester.tap(find.text('復原'));
      await tester.pumpAndSettle();
      expect(log, ['刪除', '刪除', '復原', '復原']);
      expect(bar, findsNothing);
    });

    testWidgets('存好才出提示的刪除連做兩次，也合併成一則', (tester) async {
      await page(tester);
      await tester.tap(find.text('存好才刪'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('已刪除 1 本書'), findsOneWidget);
      await tester.tap(find.text('存好才刪'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('已刪除 2 本書'), findsOneWidget);
      await tester.tap(find.text('復原'));
      await tester.pumpAndSettle();
      expect(log, ['刪除', '刪除', '復原', '復原']);
    });

    testWidgets('存好之前捲動或插進別則提示，仍合併成一則', (tester) async {
      await page(tester);
      await tester.tap(find.text('存好才刪'));
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      await tester.tap(find.text('存好才刪'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.drag(find.text('第 3 列'), const Offset(0, -40));
      notices.show('別的事');
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('已刪除 2 本書'), findsOneWidget);
      await tester.tap(find.text('復原'));
      await tester.pumpAndSettle();
      expect(log, ['刪除', '刪除', '復原', '復原']);
    });

    testWidgets('照裝置的拖動門檻：短距離捲動不收', (tester) async {
      await page(tester);
      tester.view.gestureSettings = ui.GestureSettings(
        physicalTouchSlop: 8 * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetGestureSettings);
      notices.show('已複製');
      await tester.pumpAndSettle();
      await tester.drag(find.text('第 3 列'), const Offset(0, -16));
      await tester.pumpAndSettle();
      expect(find.text('已複製'), findsOneWidget);
    });

    testWidgets('按下當刻叫出的提示，同一次放開不收', (tester) async {
      await page(tester);
      await tester.tap(find.text('按下就提示'));
      await tester.pumpAndSettle();
      expect(find.text('按下就出現'), findsOneWidget);
    });

    testWidgets('點別處收起，過了原本會留著的時間才再刪，另起一則', (tester) async {
      await page(tester);
      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('其他按鈕'));
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      await tester.pump(AppNotice.duration);
      await tester.tap(find.text('刪除'));
      await tester.pumpAndSettle();
      expect(find.text('已刪除 1 本書'), findsOneWidget);
      await tester.tap(find.text('復原'));
      await tester.pumpAndSettle();
      expect(log, ['刪除', '其他按鈕', '刪除', '復原']);
    });
  });

  group('面板開著時提示浮在面板上面', () {
    late BuildContext sheet;
    late bool closed;

    Future<void> openSheet(WidgetTester tester, {bool field = false}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 852);
      addTearDown(tester.view.reset);
      await open(
        tester,
        theme: buildAppTheme(AppStyle.kraft, Brightness.light),
      );
      closed = false;
      unawaited(
        AppBottomSheet.showCustom<void>(
          context: context,
          isScrollControlled: true,
          builder: (c) {
            sheet = c;
            return SizedBox(
              height: 400,
              child: field ? const TextField(autofocus: true) : null,
            );
          },
        ).then((_) => closed = true),
      );
      await tester.pumpAndSettle();
    }

    Finder frames({bool onstage = true}) => find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_NoticeFramePaint',
      skipOffstage: onstage,
    );

    testWidgets('看得到、按鈕點得到，只露出一份', (tester) async {
      await openSheet(tester);
      var acted = false;
      AppNotice.of(
        sheet,
      ).show('套用替換規則失敗', action: (label: '重試', onPressed: () => acted = true));
      await tester.pumpAndSettle();
      expect(frames(onstage: false), findsNWidgets(2));
      expect(frames(), findsOneWidget);
      final hit = tester.hitTestOnBinding(
        tester.getCenter(find.text('重試').last),
      );
      expect(
        hit.path.any(
          (e) => e.target.runtimeType.toString() == '_RenderNoticeFrame',
        ),
        isTrue,
      );
      await tester.tap(find.text('重試').last);
      await tester.pumpAndSettle();
      expect(acted, isTrue);
      expect(closed, isFalse);
    });

    testWidgets('提示已顯示時打開面板：換到面板上面', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 852);
      addTearDown(tester.view.reset);
      await open(
        tester,
        theme: buildAppTheme(AppStyle.kraft, Brightness.light),
      );
      AppNotice.of(context).show('已複製');
      await tester.pumpAndSettle();
      unawaited(
        AppBottomSheet.showCustom<void>(
          context: context,
          isScrollControlled: true,
          builder: (c) => const SizedBox(height: 400),
        ),
      );
      await tester.pumpAndSettle();
      expect(frames(onstage: false), findsNWidgets(2));
      expect(frames(), findsOneWidget);
      final hit = tester.hitTestOnBinding(tester.getCenter(find.text('已複製')));
      expect(
        hit.path.any(
          (e) => e.target.runtimeType.toString() == '_RenderNoticeFrame',
        ),
        isTrue,
      );
    });

    testWidgets('面板收起途中提示仍在最上面，上面再開提示框也只露出一份', (tester) async {
      await openSheet(tester);
      AppNotice.of(sheet).show('已複製');
      await tester.pumpAndSettle();
      unawaited(
        showDialog<void>(
          context: sheet,
          builder: (_) => const AlertDialog(content: Text('對話框')),
        ),
      );
      await tester.pumpAndSettle();
      expect(frames(), findsOneWidget);
      Navigator.pop(tester.element(find.text('對話框')));
      await tester.pumpAndSettle();
      Navigator.pop(sheet);
      for (final ms in [60, 60]) {
        await tester.pump(Duration(milliseconds: ms));
        // 露出的是面板上那一層的，不被滑走的面板蓋住。
        expect(
          find.ancestor(of: frames(), matching: find.byType(NoticeLayer)),
          findsOneWidget,
        );
      }
      await tester.pumpAndSettle();
      expect(frames(), findsOneWidget);
    });

    testWidgets('面板上再推進整頁：提示畫在那一頁上', (tester) async {
      await openSheet(tester);
      late BuildContext pageContext;
      unawaited(
        Navigator.of(sheet).push(
          MaterialPageRoute<void>(
            builder: (c) {
              pageContext = c;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      AppNotice.of(pageContext).show('已複製');
      await tester.pumpAndSettle();
      expect(frames(), findsOneWidget);
      final hit = tester.hitTestOnBinding(tester.getCenter(frames()));
      expect(
        hit.path.any(
          (e) => e.target.runtimeType.toString() == '_RenderNoticeFrame',
        ),
        isTrue,
      );
    });

    testWidgets('離開頁面途中提示跟著那一頁', (tester) async {
      await open(tester);
      late BuildContext pageContext;
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (c) {
              pageContext = c;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      AppNotice.of(pageContext).show('已複製');
      await tester.pumpAndSettle();
      Navigator.pop(pageContext);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      // 換頁時 Flutter 讓提示飛到下一頁，途中一直看得到一份。
      expect(frames(), findsOneWidget);
      expect(find.text('已複製'), findsOneWidget);
    });

    testWidgets('點遮罩照樣收起面板，提示也收起', (tester) async {
      await openSheet(tester);
      AppNotice.of(sheet).show('已複製');
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(200, 100));
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(bar, findsNothing);
    });

    testWidgets('面板關掉後提示留在頁面上', (tester) async {
      await openSheet(tester);
      AppNotice.of(sheet).show('已複製');
      await tester.pumpAndSettle();
      Navigator.pop(sheet);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      expect(frames(onstage: false), findsOneWidget);
      expect(frames(), findsOneWidget);
      expect(find.text('已複製'), findsOneWidget);
      await tester.pump(AppNotice.duration);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
    });

    testWidgets('鍵盤打開時離鍵盤上緣 10，面板照舊讓出鍵盤', (tester) async {
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await openSheet(tester, field: true);
      final sheetBottom = tester.getRect(find.byType(TextField)).bottom;
      AppNotice.of(sheet).show('已複製');
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(TextField)).bottom, sheetBottom);
      expect(tester.getRect(frames()).bottom, 852 - 300 - 10);
    });
  });
}
