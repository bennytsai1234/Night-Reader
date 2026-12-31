import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/layout/readable_width.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_layers.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

late WidgetTester tester_;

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
    await tester.pump(AppMotion.fade);
    expect(find.text('第一條'), findsNothing);
    expect(find.text('第二條'), findsNothing);
    expect(find.text('第三條'), findsOneWidget);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
  });

  group('進退場', () {
    const frame = Duration(microseconds: 8333);

    /// [message] 那一份現在多濃、上緣在哪。底下被蓋過的舊內容不算。
    ({double opacity, double top}) look(WidgetTester tester, String message) {
      final text = find.text(message);
      return (
        opacity: tester
            .widgetList<FadeTransition>(
              find.ancestor(
                of: text,
                matching: find.descendant(
                  of: bar,
                  matching: find.byType(FadeTransition),
                ),
              ),
            )
            .fold(1, (value, fade) => value * fade.opacity.value),
        top: tester.getTopLeft(text).dy,
      );
    }

    /// 長條本身（不管裡面是哪一則字）：最外面那一層淡入淡出與裁圓角的上緣。
    ({double opacity, double top}) strip(WidgetTester tester) {
      final clip = find.descendant(of: bar, matching: find.byType(ClipRRect));
      return (
        opacity: tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: clip.first,
                    matching: find.byType(FadeTransition),
                  )
                  .first,
            )
            .opacity
            .value,
        top: tester.getTopLeft(clip.first).dy,
      );
    }

    /// 逐格記下長條的樣子，直到 [done] 或提示拿掉。
    Future<List<({double opacity, double top})>> film(
      WidgetTester tester, {
      bool Function()? done,
    }) async {
      final frames = <({double opacity, double top})>[];
      while (frames.length < 80 && bar.evaluate().isNotEmpty) {
        frames.add(strip(tester));
        if (done?.call() ?? false) break;
        await tester.pump(frame);
      }
      return frames;
    }

    void expectSmooth(List<({double opacity, double top})> frames) {
      for (var i = 1; i < frames.length; i++) {
        final (a, b) = (frames[i - 1], frames[i]);
        expect((b.opacity - a.opacity).abs(), lessThan(0.1), reason: '$i');
        expect((b.top - a.top).abs(), lessThan(1.5), reason: '$i');
      }
    }

    testWidgets('從下方不遠處浮到定位，收起時微微沉下去，每一格都接得上', (tester) async {
      await open(tester);
      final notice = notices.show('已加入書架');
      await tester.pump();
      final entering = await film(
        tester,
        done: () => notices.presence.value?.animation.isCompleted ?? false,
      );
      final rest = strip(tester).top;
      expect(entering.length, greaterThan(40));
      expect(entering.first.opacity, 0);
      expect(entering.first.top, closeTo(rest + AppMotion.noticeRise, 0.01));
      expect(entering.last.opacity, 1);
      expectSmooth(entering);

      notice.close();
      await tester.pump();
      final leaving = await film(tester);
      expect(leaving.length, greaterThan(25));
      expect(leaving.last.opacity, lessThan(0.1));
      expect(
        leaving.last.top,
        inInclusiveRange(rest + 5, rest + AppMotion.noticeSink),
      );
      expectSmooth(leaving);
      expect(bar, findsNothing);
    });

    testWidgets('換下一則時長條留在原位不變淡，只有字換過去', (tester) async {
      await open(tester);
      notices.show('第一則', action: (label: '復原', onPressed: () {}));
      await tester.pumpAndSettle();
      final before = strip(tester);
      notices.show('第二則', action: (label: '復原', onPressed: () {}));
      await tester.pump();

      expect(find.text('第一則'), findsOneWidget);
      expect(find.text('第一則').hitTestable(), findsNothing);
      expect(look(tester, '第二則').opacity, 0);
      var last = 0.0;
      while (find.text('第一則').evaluate().isNotEmpty) {
        // 舊的整份墊在底下，新的帶底色蓋上去：兩則一樣的字不會變淡再變濃。
        expect(look(tester, '第一則').opacity, 1);
        final text = look(tester, '第二則').opacity;
        expect(text - last, inInclusiveRange(0, 0.1));
        last = text;
        expect(strip(tester), before);
        await tester.pump(frame);
      }
      expect(last, greaterThan(0.9));
      expect(look(tester, '第二則').opacity, 1);
      await tester.pumpAndSettle();
      expect(strip(tester), before);
    });

    testWidgets('換字途中，新的蓋過一半才按得到，不會看著舊的字按到新的動作', (tester) async {
      await open(tester);
      final pressed = <String>[];
      notices.show('第一則', action: (label: '重試', onPressed: () {}));
      await tester.pumpAndSettle();
      final button = tester.getCenter(find.text('重試'));
      notices.show(
        '第二則',
        action: (label: '套用', onPressed: () => pressed.add('套用')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(look(tester, '第二則').opacity, lessThan(0.5));
      await tester.tapAt(button);
      await tester.pump(const Duration(milliseconds: 100));
      expect(pressed, isEmpty);
      expect(look(tester, '第二則').opacity, greaterThan(0.5));
      await tester.tapAt(button);
      await tester.pumpAndSettle();
      expect(pressed, ['套用']);
    });

    testWidgets('進場途中與收起途中換下一則，都從當下的樣子接著浮上來', (tester) async {
      for (final leaving in [false, true]) {
        await open(tester);
        final old = notices.show('第一則');
        await tester.pump();
        if (leaving) {
          await tester.pumpAndSettle();
          old.close();
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 120));
        final before = strip(tester);
        expect(before.opacity, inExclusiveRange(0.1, 0.9));
        final next = notices.show('第二則');
        await tester.pump();
        final frames = await film(
          tester,
          done: () => notices.presence.value?.animation.isCompleted ?? false,
        );
        expect(frames.first.opacity, closeTo(before.opacity, 0.001));
        expect(frames.first.top, closeTo(before.top, 0.001));
        expect(frames.last.opacity, 1);
        expectSmooth(frames);
        next.close();
        await tester.pumpAndSettle();
      }
    });

    testWidgets('同一格連發兩則，仍接著畫面上那一則換字', (tester) async {
      await open(tester);
      notices.show('第一則');
      await tester.pumpAndSettle();
      final before = strip(tester);
      notices.show('第二則');
      notices.show('第三則');
      await tester.pump();
      expect(strip(tester), before);
      expect(find.text('第一則'), findsOneWidget);
      expect(find.text('第二則'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('第一則'), findsNothing);
      expect(look(tester, '第三則').opacity, 1);
    });

    testWidgets('進場或換字途中收起，從當下的樣子退場，不倒回舊的字', (tester) async {
      await open(tester);
      final first = notices.show('第一則');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final half = strip(tester);
      first.close();
      await tester.pump();
      final leaving = await film(tester);
      expect(leaving.first.opacity, closeTo(half.opacity, 0.001));
      expect(leaving.first.top, closeTo(half.top, 0.001));
      expect(leaving.last.top, greaterThan(half.top));
      expect(leaving.last.opacity, lessThan(0.2));

      notices.show('第二則');
      await tester.pumpAndSettle();
      final third = notices.show('第三則');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      final text = tester
          .widget<FadeTransition>(
            find
                .ancestor(
                  of: find.text('第三則'),
                  matching: find.byType(FadeTransition),
                )
                .first,
          )
          .opacity
          .value;
      third.close();
      while (bar.evaluate().isNotEmpty) {
        final now = tester
            .widget<FadeTransition>(
              find
                  .ancestor(
                    of: find.text('第三則'),
                    matching: find.byType(FadeTransition),
                  )
                  .first,
            )
            .opacity
            .value;
        expect(now, greaterThanOrEqualTo(text));
        await tester.pump(frame);
      }
    });

    testWidgets('浮動時只重畫提示，底下的頁面不跟著重畫', (tester) async {
      var painted = 0;
      late BuildContext inside;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomPaint(
              painter: _CountingPainter(() => painted++),
              child: Builder(
                builder: (c) {
                  inside = c;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      );
      AppNotice.of(inside).show('已加入書架');
      await tester.pump();
      await tester.pump(frame);
      final before = painted;
      for (var i = 0; i < 20; i++) {
        await tester.pump(frame);
      }
      expect(painted, before);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('無障礙導覽時直接在定位出現，換下一則也直接換好', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await open(tester);
      notices.show('第一則');
      await tester.pump();
      final first = strip(tester);
      expect(first.opacity, 1);
      notices.show('第二則');
      await tester.pump();
      expect(strip(tester), first);
      expect(find.text('第一則'), findsNothing);
      expect(look(tester, '第二則').opacity, 1);
      await tester.pumpAndSettle();
      expect(strip(tester), first);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });

  testWidgets('收起途中換頁，飛到下一頁的那一份跟著一起淡出', (tester) async {
    await open(tester);
    final notice = notices.show('已加入書架');
    await tester.pumpAndSettle();
    final animation = notices.presence.value!.animation;

    notice.close();
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: SizedBox.expand()),
        ),
      ),
    );
    await tester.pump();
    final text = find.text('已加入書架', skipOffstage: false);
    var flying = 0;
    for (var i = 0; i < 30 && animation.value > 0; i++) {
      await tester.pump(const Duration(microseconds: 8333));
      final expected = AppMotion.fadeCurve.transform(animation.value);
      for (final copy in text.evaluate()) {
        if (copy.findAncestorWidgetOfExactType<SnackBar>() == null) flying++;
        var shown = 1.0;
        copy.visitAncestorElements((element) {
          if (element.widget case final FadeTransition fade) {
            shown *= fade.opacity.value;
          }
          return true;
        });
        expect(shown, lessThanOrEqualTo(expected + 0.001), reason: '$i');
      }
    }
    expect(flying, greaterThan(10));
    await tester.pumpAndSettle();
    expect(text, findsNothing);
  });

  testWidgets('下面那頁還沒畫過時顯示提示，不去量它那一份', (tester) async {
    Widget page(_) => Builder(
      builder: (c) {
        context = c;
        return const Scaffold(body: SizedBox.expand());
      },
    );
    // 一開始就疊兩頁，下面那頁被整頁蓋住，從來沒有排版。
    await tester.pumpWidget(
      MaterialApp(initialRoute: '/top', routes: {'/': page, '/top': page}),
    );
    notices = AppNotice.of(context)..show('已加入書架');
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(bar.hitTestable(), findsOneWidget);
    expect(notices.presence.value!.height, tester.getSize(bar).height);
    await tester.pump(AppNotice.duration);
    await tester.pumpAndSettle();
    expect(notices.presence.value, isNull);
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

  for (final scale in [1.0, 2.0]) {
    testWidgets('字級 $scale 倍時長訊息只排一行，提示條和短訊息一樣高', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 852);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(
        tester,
        theme: buildAppTheme(AppStyle.plain, Brightness.light),
      );
      notices.show('已複製');
      await tester.pumpAndSettle();
      final single = tester.getRect(surface());
      final line = tester.getSize(find.text('已複製')).height;

      Future<void> expectOneLine(String message) async {
        await tester.pumpAndSettle();
        expect(tester.getRect(surface()), single, reason: message);
        expect(
          tester.getSize(find.text(message).last).height,
          closeTo(line, 1),
          reason: message,
        );
        expect(tester.takeException(), isNull);
      }

      const long = '已加入 999 本，999 本失敗：第一本書、第二本書、第三本書、第四本書、第五本書';
      notices.show(long);
      await expectOneLine(long);
      const mixed = '連線 WebDAV 失敗：伺服器回應 HTTP 503，請稍後再試一次，或檢查網址與帳號密碼';
      var retried = false;
      notices.show(
        mixed,
        action: (label: '重試', onPressed: () => retried = true),
      );
      await expectOneLine(mixed);
      // 放不下的那一行可以拖到結尾，拖動不收起提示、不按到按鈕。
      final start = tester.getRect(find.text(mixed).last);
      // 整行比畫面寬，從看得到的開頭拖。
      await tester.dragFrom(
        start.centerLeft + const Offset(40, 0),
        const Offset(-2000, 0),
      );
      await tester.pumpAndSettle();
      final end = tester.getRect(find.text(mixed).last);
      expect(end.left, lessThan(start.left));
      // 結尾露出來：停在訊息欄右緣（收到完整的字，最多少一個字寬）。
      final edge = tester.getRect(divider()).left - AppSpacing.md;
      expect(end.right, lessThanOrEqualTo(edge + 0.5));
      expect(end.right, greaterThan(edge - 15 * scale - 1));
      expect(bar, findsOneWidget);
      expect(retried, isFalse);
      expect(tester.takeException(), isNull);
      UndoNotice().show(context, message: (_) => long, undo: () {});
      await expectOneLine(long);
      await tester.tap(find.text('復原'));
      final progress = notices.progress('$long…');
      await expectOneLine('$long…');
      progress.finish(mixed, action: (label: '前往驗證', onPressed: () {}));
      await expectOneLine(mixed);
      // 按鈕的字也只排一行，不被擠窄。
      final button = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text('前往驗證'), matching: find.byType(RichText)),
      );
      expect(button.maxLines, 1);
      expect(button.softWrap, isFalse);
      expect(
        tester.getSize(find.text('前往驗證')).height,
        lessThan(14 * 1.25 * scale * 1.5),
      );
      expect(
        tester.getRect(find.text('前往驗證')).right,
        lessThan(tester.getRect(surface()).right),
      );
      notices.syncHint(
        long,
        action: (label: '跳過去', onPressed: () {}),
        resume: false,
      );
      await expectOneLine(long);
      // 長訊息往下滑一樣收起。
      await tester.dragFrom(
        tester.getRect(find.text(long).last).centerLeft + const Offset(40, 0),
        const Offset(0, 140),
      );
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
    });
  }

  group('做完打勾', () {
    final tick = find.byIcon(Icons.check_rounded);

    for (final scale in [1.0, 2.0]) {
      testWidgets('字級 $scale 倍：同一條換字打勾，不變高不移位，一秒後收起', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(393, 852);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await open(
          tester,
          theme: buildAppTheme(AppStyle.kraft, Brightness.light),
        );
        final progress = notices.progress('正在檢查更新…');
        await tester.pumpAndSettle();
        final original = tester.element(bar);
        final box = tester.getRect(surface());
        final text = tester.getRect(find.text('正在檢查更新…'));
        expect(tick, findsNothing);

        progress.done('更新完成');
        await tester.pump();
        for (var ms = 0; ms < 900; ms += 50) {
          expect(tester.element(bar), same(original));
          expect(tester.getRect(surface()), box, reason: '$ms ms');
          final done = tester.getRect(find.text('更新完成'));
          expect(done.topLeft, text.topLeft, reason: '$ms ms');
          expect(done.height, text.height, reason: '$ms ms');
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(find.text('正在檢查更新…'), findsNothing);
        expect(tester.getRect(tick).right, box.right - 16);
        expect(tester.getCenter(tick).dy, box.center.dy);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
      });
    }

    testWidgets('勾照提示的底色取成功的綠，淺底深綠、深底淺綠', (tester) async {
      for (final (brightness, color) in [
        (Brightness.light, AppPalette.moss),
        (Brightness.dark, AppPalette.mossDark),
      ]) {
        await open(tester, theme: buildAppTheme(AppStyle.kraft, brightness));
        notices.progress('正在檢查更新…').done('更新完成');
        await tester.pumpAndSettle();
        expect(tester.widget<Icon>(tick).color, color);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    final gone = <String, Future<void> Function(WidgetTester)>{
      '往下滑': (tester) =>
          tester.drag(find.text('正在檢查更新…'), const Offset(0, 140)),
      '點別處': (tester) => tester.tapAt(const Offset(200, 100)),
      '到了三十秒': (tester) => tester.pump(const Duration(seconds: 30)),
    };
    for (final MapEntry(key: how, value: dismiss) in gone.entries) {
      testWidgets('進行中$how收掉後，做完不再跳出來', (tester) async {
        await open(tester);
        final progress = notices.progress('正在檢查更新…');
        await tester.pumpAndSettle();
        await dismiss(tester);
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
        progress.done('更新完成');
        await tester.pumpAndSettle();
        expect(bar, findsNothing);
      });
    }

    testWidgets('被別則取代或還在等復原時做完：不蓋掉、也不留下進行中', (tester) async {
      await open(tester);
      final replaced = notices.progress('正在檢查更新…');
      await tester.pumpAndSettle();
      UndoNotice().show(context, message: (_) => '已刪除', undo: () {});
      final waiting = notices.progress('正在檢查更新…');
      await tester.pumpAndSettle();
      replaced.done('更新完成');
      waiting.done('更新完成');
      await tester.pumpAndSettle();
      expect(find.text('已刪除'), findsOneWidget);
      await tester.tap(find.text('復原'));
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
    });

    testWidgets('讀屏念得出做完；系統關閉動畫時照樣換字、收起', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(
            accessibleNavigation: true,
            disableAnimations: true,
          );
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final semantics = tester.ensureSemantics();
      await open(tester);
      final progress = notices.progress('正在檢查更新…');
      await tester.pumpAndSettle();
      progress.done('更新完成');
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('更新完成'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      semantics.dispose();
    });
  });

  testWidgets('小螢幕放大字級，結果按鈕與長訊息都只排一行，位置仍避開鍵盤', (tester) async {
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
    expect(result.height, original.height);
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
          final gap =
              AppLayers.lightness(palette.background) -
              AppLayers.lightness(chrome.toastBackground);
          expect(chrome.toastForeground, palette.text);
          if (style == AppStyle.kraft) {
            // 牛皮用暖棕定色，差距一樣乘對比；按鈕字在每個強調色下都看得清楚。
            expect(gap, closeTo(7.8 * contrast.factor, 0.6));
            if (contrast == AppContrast.standard) {
              expect(chrome.toastBackground, const Color(0xFFE8CDA8));
            }
            for (final accent in AppAccent.values) {
              final notice = buildAppTheme(
                style,
                Brightness.light,
                accent: accent,
                contrast: contrast,
              ).extension<AppChrome>()!.notice;
              expect(
                AppLayers.contrastRatio(notice.action, notice.background),
                greaterThanOrEqualTo(5),
                reason: accent.label,
              );
            }
          } else {
            expect(gap, closeTo(AppLayers.cardGapLight * contrast.factor, 0.6));
            expect(chrome.toastAction, palette.primary);
          }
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

  // 畫面上實際畫出來的那幾份提示。
  List<Element> painted() => find
      .byWidgetPredicate((w) => w.runtimeType.toString() == '_NoticeFramePaint')
      .evaluate()
      .where((e) => (e.renderObject! as dynamic).shown as bool)
      .toList();

  Rect rectOf(Element e) {
    final box = e.renderObject! as RenderBox;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  group('平板上和內容欄裡的卡片、分頁列一樣寬', () {
    var tapped = 0;

    // 畫出來的每一份都是 608 寬、置中，離底 10。
    void expectAligned(WidgetTester tester, String when) {
      final size = tester.view.physicalSize;
      final cards = ReadableWidth.cardInsetOf(context);
      final copies = painted();
      expect(copies, isNotEmpty, reason: when);
      for (final copy in copies) {
        expect(
          rectOf(copy),
          Rect.fromLTRB(
            cards.left,
            size.height - 56,
            size.width - cards.right,
            size.height - 10,
          ),
          reason: when,
        );
      }
    }

    Future<void> start(WidgetTester tester, Size size) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      tapped = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.kraft, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => tapped++,
                  child: const SizedBox.expand(),
                );
              },
            ),
          ),
        ),
      );
      AppNotice.of(context)
          .show('已刪除書籤', action: (label: '復原', onPressed: () {}));
      await tester.pumpAndSettle();
    }

    testWidgets('直拿、橫拿、面板上', (tester) async {
      await start(tester, const Size(800, 1280));
      expect(rectOf(painted().single).width, 608);
      expectAligned(tester, '直拿');
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pump();
      expectAligned(tester, '轉橫拿');
      unawaited(
        AppBottomSheet.showCustom<void>(
          context: context,
          builder: (_) => const SizedBox(height: 300),
        ),
      );
      await tester.pumpAndSettle();
      expectAligned(tester, '面板上');
    });

    testWidgets('換頁途中改了寬度，每一格都照當下的寬度排', (tester) async {
      for (final (from, to) in [
        (1280.0, 720.0),
        (1280.0, 600.0),
        (800.0, 1280.0),
      ]) {
        await start(tester, Size(from, 900));
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: SizedBox.expand()),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        tester.view.physicalSize = Size(to, 900);
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          expectAligned(tester, '$from → $to 第 $i 格');
        }
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('一側有系統區（橫拿的瀏海）時仍置中；內容欄讓得不夠才再讓', (tester) async {
      await start(tester, const Size(1280, 800));
      tester.view.padding = const FakeViewPadding(left: 42);
      await tester.pump();
      expectAligned(tester, '讓得夠');
      tester.view.physicalSize = const Size(600, 800);
      await tester.pump();
      final rect = rectOf(painted().single);
      expect((rect.left, rect.right), (58, 584));
    });

    testWidgets('有系統區時換頁途中改寬度，每一格都不進系統區、也不跳位置', (tester) async {
      for (final (from, to, right, expected) in [
        (844.0, 640.0, 0.0, (60.0, 624.0)),
        (640.0, 844.0, 0.0, (118.0, 726.0)),
        (844.0, 684.0, 44.0, (60.0, 624.0)),
      ]) {
        tester.view.padding = FakeViewPadding(left: 44, right: right);
        await start(tester, Size(from, 390));
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: SizedBox.expand()),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));
        tester.view.physicalSize = Size(to, 390);
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          for (final copy in painted()) {
            final rect = rectOf(copy);
            expect(
              (rect.left, rect.right),
              expected,
              reason: '$from → $to 第 $i 格',
            );
          }
        }
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      }
    });

    testWidgets('兩旁空著的地方點得到底下的頁面，也收起提示', (tester) async {
      await start(tester, const Size(800, 1280));
      await tester.tapAt(Offset(40, rectOf(painted().single).center.dy));
      await tester.pumpAndSettle();
      expect(tapped, 1);
      expect(bar, findsNothing);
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

    Finder frames() => find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_NoticeFramePaint',
    );

    testWidgets('看得到、按鈕點得到，只露出一份', (tester) async {
      await openSheet(tester);
      var acted = false;
      AppNotice.of(
        sheet,
      ).show('套用替換規則失敗', action: (label: '重試', onPressed: () => acted = true));
      await tester.pumpAndSettle();
      expect(frames(), findsNWidgets(2));
      expect(painted(), hasLength(1));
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
      expect(frames(), findsNWidgets(2));
      expect(painted(), hasLength(1));
      final hit = tester.hitTestOnBinding(rectOf(painted().single).center);
      expect(
        hit.path.any(
          (e) => e.target.runtimeType.toString() == '_RenderNoticeFrame',
        ),
        isTrue,
      );
    });

    testWidgets('面板收起途中露出的是面板上那一份', (tester) async {
      await openSheet(tester);
      AppNotice.of(sheet).show('已複製');
      await tester.pumpAndSettle();
      Navigator.pop(sheet);
      for (final ms in [60, 60]) {
        await tester.pump(Duration(milliseconds: ms));
        // 面板上那一份疊在頁面那一份上面，不被滑走的面板蓋住。
        expect(
          painted().where(
            (e) => find
                .ancestor(
                  of: find.byElementPredicate((x) => x == e),
                  matching: find.byType(NoticeLayer),
                )
                .evaluate()
                .isNotEmpty,
          ),
          hasLength(1),
        );
      }
      await tester.pumpAndSettle();
      expect(painted(), hasLength(1));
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
      expect(painted(), hasLength(1));
      final hit = tester.hitTestOnBinding(rectOf(painted().single).center);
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
      expect(painted(), hasLength(1));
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
      expect(frames(), findsOneWidget);
      expect(painted(), hasLength(1));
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
      expect(rectOf(painted().single).bottom, 852 - 300 - 10);
    });
  });

  group('提示已顯示時切換畫面', () {
    late BuildContext sheet;
    late int acted;
    const step = Duration(milliseconds: 16);

    Future<void> host(WidgetTester tester, {bool bottomBar = false}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(393, 852);
      addTearDown(tester.view.reset);
      acted = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.kraft, Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return const SizedBox.expand();
              },
            ),
            bottomNavigationBar: bottomBar
                ? const SizedBox(
                    height: 80,
                    child: ColoredBox(color: Colors.grey),
                  )
                : null,
          ),
        ),
      );
    }

    void openSheet() => unawaited(
      AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (c) {
          sheet = c;
          return const SizedBox(height: 400);
        },
      ),
    );

    void notify(BuildContext from) =>
        AppNotice.of(from)
            .show('套用替換規則失敗', action: (label: '重試', onPressed: () => acted++));

    // 看起來只有一份：畫出來的每一份都疊在同一個位置。
    void expectOne(Rect at, String when) {
      final copies = painted();
      expect(copies, isNotEmpty, reason: '$when：沒有提示');
      for (final copy in copies) {
        final rect = rectOf(copy);
        expect(
          (rect.topLeft - at.topLeft).distance < 0.5 &&
              (rect.size - at.size as Offset).distance < 0.5,
          isTrue,
          reason: '$when：$rect 不在 $at',
        );
      }
    }

    Offset button() {
      final copy = painted().first;
      return tester_.getCenter(
        find.descendant(
          of: find.byElementPredicate((e) => e == copy),
          matching: find.text('重試'),
        ),
      );
    }

    for (final tapAt in [null, 4]) {
      testWidgets(
        '關面板：收起途中一直只有一份在原處${tapAt == null ? "，交回頁面不空一幀" : "，按鈕點得到"}',
        (tester) async {
          tester_ = tester;
          await host(tester);
          openSheet();
          await tester.pumpAndSettle();
          notify(sheet);
          await tester.pumpAndSettle();
          final at = rectOf(painted().single);
          final target = button();
          Navigator.pop(sheet);
          for (var i = 0; i < 24; i++) {
            await tester.pump(step);
            if (i == tapAt) {
              await tester.tapAt(target);
              await tester.pump();
              expect(acted, 1, reason: '第 $i 幀按下按鈕');
              return;
            }
            expectOne(at, '第 $i 幀');
          }
          expect(find.byType(NoticeLayer), findsNothing);
        },
      );
    }

    for (final onSheet in [true, false]) {
      testWidgets('${onSheet ? "面板上" : "頁面上"}開提示框：提示暫藏，點遮罩只關提示框，回來後按鈕可用', (
        tester,
      ) async {
        tester_ = tester;
        await host(tester);
        if (onSheet) {
          openSheet();
          await tester.pumpAndSettle();
        }
        final from = onSheet ? sheet : context;
        notify(from);
        await tester.pumpAndSettle();
        final at = rectOf(painted().single);
        final target = button();
        unawaited(
          showDialog<void>(
            context: from,
            builder: (_) => const AlertDialog(content: Text('對話框')),
          ),
        );
        for (var i = 0; i < 12; i++) {
          await tester.pump(step);
          expect(painted(), isEmpty, reason: '提示框打開第 $i 幀');
        }
        await tester.tapAt(target);
        await tester.pumpAndSettle();
        expect(find.text('對話框'), findsNothing);
        expect(acted, 0);
        expectOne(at, '提示框關掉後');
        await tester.tapAt(button());
        await tester.pump();
        expect(acted, 1);
      });
    }

    // 提示框蓋住期間不計時，關掉後從那一幀起重給完整時間：期限前 1 毫秒還
    // 看得到，到期那一刻開始收起。
    Future<void> expectFullLife(
      WidgetTester tester,
      NoticeHandle notice,
      Duration life,
    ) async {
      await tester.pump(life - const Duration(milliseconds: 1));
      expect(notice.visible, isTrue, reason: '期限前 1 毫秒');
      expect(painted(), hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(notice.visible, isFalse, reason: '到期');
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    }

    Future<BuildContext> openDialog(WidgetTester tester) async {
      late BuildContext dialog;
      unawaited(
        showDialog<void>(
          context: context,
          builder: (c) {
            dialog = c;
            return const AlertDialog(content: Text('對話框'));
          },
        ),
      );
      await tester.pump();
      return dialog;
    }

    for (final progress in [false, true]) {
      testWidgets('${progress ? "進行中提示" : "提示"}發出後立刻開提示框：暫藏時不計時，關掉後再完整顯示', (
        tester,
      ) async {
        tester_ = tester;
        await host(tester);
        // 和書源登入一樣：發出提示的同一刻就跳出提示框。
        final notice = progress
            ? AppNotice.of(context).progress('正在登入')
            : AppNotice.of(context).show('登入訊息');
        final dialog = await openDialog(tester);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 40));
        expect(painted(), isEmpty, reason: '提示框開著');
        Navigator.pop(dialog);
        await tester.pump();
        await expectFullLife(
          tester,
          notice,
          progress ? const Duration(seconds: 30) : AppNotice.duration,
        );
      });
    }

    testWidgets('提示已顯示三秒才被提示框蓋住，關掉後再完整顯示四秒', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).show('已更新');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      final dialog = await openDialog(tester);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      expect(painted(), isEmpty, reason: '提示框開著');
      Navigator.pop(dialog);
      await tester.pump();
      await expectFullLife(tester, notice, AppNotice.duration);
    });

    testWidgets('進行中提示被提示框蓋住時結果回來，關掉後顯示結果再留四秒', (tester) async {
      tester_ = tester;
      await host(tester);
      final progress = AppNotice.of(context).progress('正在登入');
      final dialog = await openDialog(tester);
      await tester.pumpAndSettle();
      progress.finish('登入成功');
      await tester.pump(const Duration(seconds: 10));
      expect(painted(), isEmpty, reason: '提示框開著');
      Navigator.pop(dialog);
      await tester.pump();
      expect(find.text('登入成功'), findsOneWidget);
      await expectFullLife(tester, progress, AppNotice.duration);
    });

    testWidgets('進行中提示被提示框蓋住時做完，關掉後才看到打勾，再留一秒', (tester) async {
      tester_ = tester;
      await host(tester);
      final progress = AppNotice.of(context).progress('正在檢查更新…');
      final dialog = await openDialog(tester);
      await tester.pumpAndSettle();
      progress.done('更新完成');
      await tester.pump(const Duration(seconds: 10));
      expect(painted(), isEmpty, reason: '提示框開著');
      Navigator.pop(dialog);
      await tester.pump();
      expect(find.text('更新完成'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsOneWidget);
      await expectFullLife(tester, progress, const Duration(seconds: 1));
    });

    const long = '已加入書架：這是一段很長很長的書名，在手機寬度一定放不下，要往左拖才看得完全部的字';

    testWidgets('拖動長訊息時不計時，放手後再完整顯示四秒', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).show(long);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 3));
      final finger = await tester.startGesture(
        tester.getCenter(find.text(long)),
      );
      for (var i = 0; i < 12; i++) {
        await finger.moveBy(const Offset(-20, 0));
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(notice.visible, isTrue, reason: '拖了六秒');
      await finger.up();
      await tester.pump();
      await expectFullLife(tester, notice, AppNotice.duration);
    });

    // 開提示框時 Flutter 取消按著的指頭，等於放手；提示暫藏，關掉才重給完整時間。
    testWidgets('按住提示時開提示框：蓋住期間不計時，關掉後才重給完整時間', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).show(long);
      await tester.pumpAndSettle();
      await tester.startGesture(tester.getCenter(find.text(long)));
      await tester.pump(const Duration(seconds: 5));
      final dialog = await openDialog(tester);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 10));
      expect(painted(), isEmpty, reason: '提示框開著');
      Navigator.pop(dialog);
      await tester.pump();
      await expectFullLife(tester, notice, AppNotice.duration);
    });

    testWidgets('進行中提示按住時不因三十秒上限收起，放手後再留三十秒', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).progress('正在下載');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 29));
      final finger = await tester.startGesture(
        tester.getCenter(find.text('正在下載')),
      );
      await tester.pump(const Duration(seconds: 40));
      expect(notice.visible, isTrue, reason: '按了四十秒');
      await finger.up();
      await tester.pump();
      await expectFullLife(tester, notice, const Duration(seconds: 30));
    });

    // 換頁時 Flutter 取消所有按著的指頭，等於放手：從換頁起重給一次完整時間，
    // 之後真的放開也不再重開。
    testWidgets('按住提示時推頁：換頁算放手，從換頁起再完整顯示四秒', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).show(long);
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(
        tester.getCenter(find.text(long)),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(notice.visible, isTrue, reason: '按了五秒');
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (c) => const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(notice.visible, isTrue, reason: '換頁完成');
      await tester.pump(AppNotice.duration);
      expect(notice.visible, isFalse, reason: '從換頁起四秒');
      await finger.up();
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('兩個視窗各自的提示：按住一邊，另一邊照常收起', (tester) async {
      tester_ = tester;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 852);
      addTearDown(tester.view.reset);
      final sides = <BuildContext>[];
      Widget side() => Expanded(
        child: ScaffoldMessenger(
          child: Scaffold(
            body: Builder(
              builder: (c) {
                sides.add(c);
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.kraft, Brightness.light),
          home: Row(children: [side(), side()]),
        ),
      );
      final left = AppNotice.of(sides[0]).show('左邊');
      final right = AppNotice.of(sides[1]).show('右邊');
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(
        tester.getCenter(find.text('左邊')),
      );
      await tester.pump(AppNotice.duration);
      expect(left.visible, isTrue, reason: '按著的那一邊');
      expect(right.visible, isFalse, reason: '沒按的那一邊');
      await finger.up();
      await tester.pumpAndSettle();
    });

    testWidgets('按住提示一陣子再往下推，照樣收起', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).show(long);
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(
        tester.getCenter(find.text(long)),
      );
      await tester.pump(const Duration(seconds: 5));
      expect(notice.visible, isTrue, reason: '按了五秒');
      for (var i = 0; i < 7; i++) {
        await finger.moveBy(const Offset(0, 20));
        await tester.pump(step);
      }
      await finger.up();
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('提示顯示中推頁、返回、開面板，仍在原本的四秒收起', (tester) async {
      tester_ = tester;
      await host(tester);
      final notice = AppNotice.of(context).show('已更新');
      await tester.pumpAndSettle();
      // 倒數在進場動畫跑完時開始，最晚就是上面等到靜止的那一刻。
      var elapsed = Duration.zero;
      Future<void> wait(Duration duration) async {
        await tester.pump(duration);
        elapsed += duration;
      }

      Future<void> frames() async {
        for (var i = 0; i < 60; i++) {
          await wait(step);
        }
      }

      await wait(const Duration(milliseconds: 400));
      late BuildContext page;
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (c) {
              page = c;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      await frames();
      Navigator.pop(page);
      await frames();
      openSheet();
      await frames();
      expect(painted(), hasLength(1));
      await wait(AppNotice.duration - elapsed);
      expect(notice.visible, isFalse, reason: '原本的四秒');
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('從面板推入整頁：推頁一開始就由新頁接手顯示與點擊', (tester) async {
      tester_ = tester;
      await host(tester);
      openSheet();
      await tester.pumpAndSettle();
      notify(sheet);
      await tester.pumpAndSettle();
      late BuildContext page;
      unawaited(
        Navigator.of(sheet).push(
          MaterialPageRoute<void>(
            builder: (c) {
              page = c;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      var tapped = false;
      for (var i = 0; i < 40 && !tapped; i++) {
        await tester.pump(step);
        final copies = painted();
        expect(copies, hasLength(1), reason: '推頁第 $i 幀');
        expect(
          ModalRoute.of(copies.single),
          ModalRoute.of(page),
          reason: '推頁第 $i 幀畫在新頁上',
        );
        // 新頁滑進畫面、按鈕露出來的那一幀就按，換頁還沒播完。
        final target = button();
        if (target.dx > 360) continue;
        expect(
          (ModalRoute.of(page)! as PageRoute).animation!.isCompleted,
          isFalse,
        );
        await tester.tapAt(target);
        await tester.pump();
        expect(acted, 1, reason: '推頁第 $i 幀按下按鈕');
        tapped = true;
      }
      expect(tapped, isTrue);
    });

    for (final back in [false, true]) {
      testWidgets('頁面推入整頁${back ? "再返回" : ""}：換頁每一幀都看得到提示', (tester) async {
        tester_ = tester;
        await host(tester);
        notify(context);
        await tester.pumpAndSettle();
        late BuildContext page;
        unawaited(
          Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (c) {
                page = c;
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        );
        if (back) {
          await tester.pumpAndSettle();
          Navigator.pop(page);
        }
        for (var i = 0; i < 40; i++) {
          await tester.pump(step);
          expect(painted(), isNotEmpty, reason: '換頁第 $i 幀');
        }
      });
    }

    // 提示還在往上浮時換頁：左右與大小不變，只會往上、不會跳回低處。
    void Function(String when) expectRising(Rect from) {
      var last = from;
      return (when) {
        final copies = painted();
        expect(copies, isNotEmpty, reason: '$when：沒有提示');
        final now = rectOf(copies.first);
        expect(now.left, closeTo(from.left, 0.5), reason: when);
        expect(now.width, closeTo(from.width, 0.5), reason: when);
        expect(now.top, lessThan(last.top + 0.5), reason: when);
        expectOne(now, when);
        last = now;
      };
    }

    // 主頁上再疊兩頁，回傳最上面那一頁。
    Future<BuildContext> stackTwo(WidgetTester tester) async {
      tester_ = tester;
      await host(tester);
      var top = context;
      for (var i = 0; i < 2; i++) {
        unawaited(
          Navigator.of(top).push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: Builder(
                  builder: (c) {
                    top = c;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }
      return top;
    }

    testWidgets('疊著幾頁時跳提示：那一格只建看得到的一份，蓋住的頁之後一格補一份', (tester) async {
      final semantics = tester.ensureSemantics();
      final top = await stackTwo(tester);
      final bars = find.byType(SnackBar, skipOffstage: false);
      notify(top);
      for (final count in [1, 2, 3, 3]) {
        await tester.pump(step);
        expect(bars, findsNWidgets(count));
        expect(painted(), hasLength(1));
      }
      await tester.pumpAndSettle();
      expect(find.semantics.byLabel('套用替換規則失敗'), findsOne);
      await tester.tapAt(button());
      await tester.pumpAndSettle();
      expect(acted, 1);
      expect(bars, findsNothing);
      semantics.dispose();
    });

    for (final wait in [1, 30]) {
      testWidgets('疊著幾頁時連續跳提示，相隔 $wait 格：長條接著動只換字，蓋住的頁照樣一格補一份', (tester) async {
        final semantics = tester.ensureSemantics();
        final top = await stackTwo(tester);
        final bars = find.byType(SnackBar, skipOffstage: false);
        notify(top);
        await tester.pump();
        for (var i = 0; i < wait; i++) {
          await tester.pump(step);
        }
        final check = expectRising(rectOf(painted().single));
        AppNotice.of(top).show('已更新');
        for (var i = 0; i < 40; i++) {
          await tester.pump(step);
          check('換字第 $i 格');
          expect(painted(), hasLength(1));
          expect(bars, findsNWidgets(i < 2 ? i + 1 : 3), reason: '第 $i 格');
        }
        await tester.pumpAndSettle();
        expect(find.text('套用替換規則失敗', skipOffstage: false), findsNothing);
        expect(find.semantics.byLabel('已更新'), findsOne);
        Navigator.pop(top);
        await tester.pumpAndSettle();
        expect(painted(), hasLength(1));
        semantics.dispose();
      });
    }

    testWidgets('帶著提示返回：離開的頁還蓋滿畫面的那一格，提示照樣看得到', (tester) async {
      final top = await stackTwo(tester);
      notify(top);
      await tester.pumpAndSettle();
      final at = rectOf(painted().single);
      final leaving = ModalRoute.of(top)! as PageRoute;
      Navigator.pop(top);
      await tester.pump();
      expect(leaving.animation!.value, 1);
      expect(painted().map(ModalRoute.of), [
        leaving,
      ], reason: '畫在蓋滿畫面的那一頁上才看得到');
      expectOne(at, '返回第 0 格');
      await tester.pump(step);
      expect(painted().map(ModalRoute.of), isNot(contains(leaving)));
      expectOne(at, '返回第 1 格');
      await tester.pumpAndSettle();
      expect(painted(), hasLength(1));
      await tester.tapAt(button());
      expect(acted, 1);
    });

    testWidgets('提示被提示框藏起來時底下整頁拿掉：提示不露出來', (tester) async {
      final top = await stackTwo(tester);
      notify(top);
      await tester.pumpAndSettle();
      final leaving = ModalRoute.of(top)!;
      unawaited(
        showDialog<void>(context: top, builder: (_) => const SizedBox.shrink()),
      );
      await tester.pumpAndSettle();
      expect(painted(), isEmpty);
      Navigator.of(top).removeRoute(leaving);
      await tester.pump();
      expect(painted(), isEmpty);
      await tester.pumpAndSettle();
      expect(painted(), isEmpty);
    });

    for (final wait in [0, 1, 2, 20]) {
      testWidgets('疊著幾頁時跳提示，$wait 格後返回：每一格都只看到一份，回來後按鈕點得到', (tester) async {
        final top = await stackTwo(tester);
        notify(top);
        await tester.pump();
        for (var i = 0; i < wait; i++) {
          await tester.pump(step);
        }
        final check = expectRising(rectOf(painted().single));
        Navigator.pop(top);
        for (var i = 0; i < 40; i++) {
          await tester.pump(step);
          check('返回第 $i 格');
        }
        await tester.pumpAndSettle();
        expect(painted(), hasLength(1));
        await tester.tapAt(button());
        await tester.pumpAndSettle();
        expect(acted, 1);
      });
    }

    testWidgets('面板上再推整頁、跳提示後馬上返回面板：每一格都看得到提示', (tester) async {
      tester_ = tester;
      await host(tester);
      openSheet();
      await tester.pumpAndSettle();
      late BuildContext page;
      unawaited(
        Navigator.of(sheet).push(
          MaterialPageRoute<void>(
            builder: (c) {
              page = c;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      notify(page);
      await tester.pump();
      Navigator.pop(page);
      for (var i = 0; i < 40; i++) {
        await tester.pump(step);
        expect(painted(), isNotEmpty, reason: '返回第 $i 格');
      }
      await tester.pumpAndSettle();
      expect(painted(), hasLength(1));
      await tester.tapAt(button());
      expect(acted, 1);
    });

    testWidgets('疊著幾頁時跳提示，右滑返回：提示停在原處，不跟著頁面滑走', (tester) async {
      final top = await stackTwo(tester);
      notify(top);
      await tester.pump();
      await tester.pump(step);
      await tester.pump(step);
      final check = expectRising(rectOf(painted().single));
      final finger = await tester.startGesture(const Offset(5, 300));
      for (var i = 0; i < 20; i++) {
        await finger.moveBy(const Offset(15, 0));
        await tester.pump(step);
        check('右滑第 $i 格');
      }
      expect(Navigator.of(top).userGestureInProgress, isTrue);
      await finger.up();
      for (var i = 0; i < 40; i++) {
        await tester.pump(step);
        check('放開第 $i 格');
      }
      expect(top.mounted, isFalse);
    });

    testWidgets('提示顯示中左右換分頁：提示停在原處，只有一份', (tester) async {
      tester_ = tester;
      final pages = PageController();
      addTearDown(pages.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PageView(
              controller: pages,
              children: [
                for (var i = 0; i < 3; i++)
                  Scaffold(
                    body: Builder(
                      builder: (c) {
                        if (i == 0) context = c;
                        return const SizedBox.expand();
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
      notify(context);
      await tester.pump();
      await tester.pump(step);
      final check = expectRising(rectOf(painted().single));
      unawaited(
        pages.animateToPage(
          2,
          duration: const Duration(milliseconds: 300),
          curve: Curves.linear,
        ),
      );
      for (var i = 0; i < 25; i++) {
        await tester.pump(step);
        expect(painted(), hasLength(1), reason: '換分頁第 $i 格');
        check('換分頁第 $i 格');
      }
      expect(pages.page, 2);
      await tester.pumpAndSettle();
    });

    testWidgets('整頁換整頁途中點飛行中的提示，不算點別處', (tester) async {
      tester_ = tester;
      await host(tester);
      notify(context);
      await tester.pumpAndSettle();
      unawaited(
        Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: SizedBox.expand()),
          ),
        ),
      );
      await tester.pump(step);
      await tester.pump(step);
      await tester.tapAt(
        rectOf(painted().single).centerLeft + const Offset(40, 0),
      );
      await tester.pumpAndSettle();
      expect(painted(), hasLength(1));
      expect(find.text('套用替換規則失敗'), findsWidgets);
    });

    testWidgets('面板收起途中開提示框：收起中的那一份也藏起來', (tester) async {
      tester_ = tester;
      await host(tester);
      openSheet();
      await tester.pumpAndSettle();
      notify(sheet);
      await tester.pumpAndSettle();
      Navigator.pop(sheet);
      await tester.pump(step);
      await tester.pump(step);
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => const AlertDialog(content: Text('對話框')),
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(step);
        expect(painted(), isEmpty, reason: '提示框打開第 $i 幀');
      }
    });

    testWidgets('整頁返回還開著的面板：每一幀只畫一份', (tester) async {
      tester_ = tester;
      await host(tester);
      openSheet();
      await tester.pumpAndSettle();
      notify(sheet);
      await tester.pumpAndSettle();
      final at = rectOf(painted().single);
      late BuildContext page;
      unawaited(
        Navigator.of(sheet).push(
          MaterialPageRoute<void>(
            builder: (c) {
              page = c;
              return const Scaffold(body: SizedBox.expand());
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      Navigator.pop(page);
      for (var i = 0; i < 40; i++) {
        await tester.pump(step);
        expect(painted(), hasLength(1), reason: '返回第 $i 幀');
      }
      await tester.pumpAndSettle();
      expectOne(at, '回到面板');
      await tester.tapAt(button());
      await tester.pump();
      expect(acted, 1);
    });

    testWidgets('有底列的頁面打開面板：第一幀就只有一份在原處', (tester) async {
      tester_ = tester;
      await host(tester, bottomBar: true);
      notify(context);
      await tester.pumpAndSettle();
      final at = rectOf(painted().single);
      expect(at.bottom, lessThan(852 - 80));
      openSheet();
      await tester.pump();
      expectOne(at, '打開面板第一幀');
      for (var i = 0; i < 20; i++) {
        await tester.pump(step);
        expectOne(at, '打開面板第 $i 幀');
      }
      await tester.pumpAndSettle();
      expectOne(at, '面板開好');
      await tester.tapAt(button());
      await tester.pump();
      expect(acted, 1);
    });
  });
}

class _CountingPainter extends CustomPainter {
  _CountingPainter(this.onPaint);

  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_CountingPainter oldDelegate) => false;
}
