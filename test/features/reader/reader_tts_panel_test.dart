import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/features/reader/features/settings/reader_highlight_style.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_sheet.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/tap_reach.dart';

class _FakeTts extends ChangeNotifier implements ReaderTtsSheetController {
  _FakeTts(this.phase);

  @override
  ReaderTtsPhase phase;

  int stopped = 0;

  void become(ReaderTtsPhase next) {
    phase = next;
    notifyListeners();
  }

  @override
  late final SleepTimer sleepTimer = SleepTimer(onExpired: () {});

  @override
  double get rate => 1;

  @override
  Future<void> toggle() async {}

  @override
  Future<void> stop() async => stopped++;

  @override
  Future<void> setRate(double value) async {}

  @override
  void dispose() {
    sleepTimer.dispose();
    super.dispose();
  }
}

void main() {
  late ReaderSettingsController settings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    if (getIt.isRegistered<SharedPreferences>()) {
      getIt.unregister<SharedPreferences>();
    }
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    settings = ReaderSettingsController();
  });

  tearDown(() {
    settings.dispose();
    GetIt.instance.reset();
  });

  Future<void> pumpPanel(WidgetTester tester, _FakeTts tts) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ReaderTtsPanel(tts: tts, settings: settings),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('第一組只有播放列與結束朗讀，沒有上一句、下一句', (tester) async {
    for (final phase in ReaderTtsPhase.values) {
      final tts = _FakeTts(phase);
      addTearDown(tts.dispose);
      await pumpPanel(tester, tts);

      expect(find.text('上一句'), findsNothing, reason: '$phase');
      expect(find.text('下一句'), findsNothing, reason: '$phase');
      final play = tester
          .getTopLeft(
            find.text(switch (phase) {
              ReaderTtsPhase.idle => '開始朗讀',
              ReaderTtsPhase.reading => '暫停朗讀',
              ReaderTtsPhase.paused => '繼續朗讀',
            }),
          )
          .dy;
      expect(tester.getTopLeft(find.text('結束朗讀')).dy, greaterThan(play));
    }
  });

  testWidgets('沒在朗讀時結束朗讀灰著，朗讀中與暫停中按了交給控制器', (tester) async {
    final idle = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(idle.dispose);
    await pumpPanel(tester, idle);
    await tester.tap(find.text('結束朗讀'));
    await tester.pump();
    expect(idle.stopped, 0);

    for (final phase in [ReaderTtsPhase.reading, ReaderTtsPhase.paused]) {
      final tts = _FakeTts(phase);
      addTearDown(tts.dispose);
      await pumpPanel(tester, tts);
      await tester.tap(find.text('結束朗讀'));
      await tester.pump();
      expect(tts.stopped, 1, reason: '$phase');
    }
  });

  testWidgets('按下朗讀只重建播放與結束兩列，念下一句什麼都不重建', (tester) async {
    final tts = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(tts.dispose);
    await pumpPanel(tester, tts);

    Future<List<String>> rebuilt(void Function() change) async {
      final rows = <String>[];
      debugOnRebuildDirtyWidget = (element, _) {
        final widget = element.widget;
        if (widget is GroupedRow) rows.add(widget.title);
        if (widget is NumberStepperRow || widget is Slider) {
          rows.add('${widget.runtimeType}');
        }
      };
      try {
        change();
        await tester.pump();
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      return rows;
    }

    expect(
      await rebuilt(() => tts.become(ReaderTtsPhase.reading)),
      unorderedEquals(['暫停朗讀', '結束朗讀']),
    );
    expect(await rebuilt(() => tts.become(ReaderTtsPhase.reading)), isEmpty);
    expect(await rebuilt(() => tts.become(ReaderTtsPhase.paused)), ['繼續朗讀']);
  });

  testWidgets('範例的高亮跨兩行時正好是兩行高，沒有細縫也不重疊', (tester) async {
    final tts = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(tts.dispose);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    for (final scale in [1.0, 1.3]) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await pumpPanel(tester, tts);
      final sample = find.byWidgetPredicate(
        (widget) => '${widget.runtimeType}' == '_SentenceBehind',
      );
      Path? drawn;
      expect(
        sample,
        paints..something((method, arguments) {
          if (method != #drawPath) return false;
          drawn = arguments.first as Path;
          return true;
        }),
      );
      // 排版會把行高進位到整數，和字級乘行距的數字差一點。
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: sample, matching: find.byType(RichText)),
      );
      final lines = text
          .getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: text.text.toPlainText().length,
            ),
          )
          .map((box) => box.top)
          .toSet()
          .length;
      expect(
        drawn!.getBounds().height,
        closeTo(text.size.height / lines * 2, 0.1),
        reason: '字級 $scale',
      );
    }
  });

  testWidgets('高亮色票只有色票寬的格子，色票之間左右各多 7 點得到（補到 44 寬）', (tester) async {
    final tts = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(tts.dispose);
    await pumpPanel(tester, tts);
    await tester.ensureVisible(find.bySemanticsLabel('灰'));
    await tester.pump();

    for (final label in ['琥珀', '藍', '綠', '粉', '灰']) {
      final cell = find.bySemanticsLabel(label);
      final rect = tester.getRect(cell);
      expect(rect.width, 30, reason: label);
      final r = reach(tester, rect, cell);
      expect(r.left, closeTo(7, 0.5), reason: label);
      expect(r.right, closeTo(7, 0.5), reason: label);
    }

    final blue = tester.getRect(find.bySemanticsLabel('藍'));
    await tester.tapAt(blue.centerLeft - const Offset(6, 0));
    await tester.pump();
    expect(settings.highlightColor, ReaderHighlightColor.blue);

    final gray = tester.getRect(find.bySemanticsLabel('灰'));
    await tester.tapAt(gray.centerRight + const Offset(6.9, 0));
    await tester.pump();
    expect(settings.highlightColor, ReaderHighlightColor.gray);
  });

  for (final scale in [1.0, 1.3, 1.6, 2.0]) {
    testWidgets('320 寬、字級 $scale 的高亮色票每一格點得到的範圍都有 44 寬，不會點到隔壁', (tester) async {
      final tts = _FakeTts(ReaderTtsPhase.idle);
      addTearDown(tts.dispose);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpPanel(tester, tts);
      await tester.ensureVisible(find.bySemanticsLabel('灰'));
      await tester.pump();

      for (final option in ReaderHighlightColor.values) {
        final cell = tester.getRect(find.bySemanticsLabel(option.label));
        final half = math.max(cell.width, 43.5) / 2 - 0.1;
        for (final dx in [-half, half]) {
          // 先換成別的顏色，點到隔壁或沒點到都看得出來。
          settings.setHighlightColor(
            option == ReaderHighlightColor.gray
                ? ReaderHighlightColor.theme
                : ReaderHighlightColor.gray,
          );
          await tester.pump();
          await tester.tapAt(cell.center + Offset(dx, 0));
          await tester.pump();
          expect(
            settings.highlightColor,
            option,
            reason: '${option.label} $dx',
          );
        }
      }
    });
  }

  testWidgets('放得下時「跟隨主題」照舊一行', (tester) async {
    final tts = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(tts.dispose);
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    Future<double> pumpAt(double width) async {
      tester.view.physicalSize = Size(width, 844);
      await pumpPanel(tester, tts);
      return tester.getSize(find.bySemanticsLabel('跟隨主題')).height;
    }

    final one = await pumpAt(390);
    expect(await pumpAt(360), one);
    expect(await pumpAt(320), greaterThan(one));
  });

  testWidgets('每張卡的內容左右和卡片內距切齊，定時卡上下留白一樣', (tester) async {
    final tts = _FakeTts(ReaderTtsPhase.idle);
    addTearDown(tts.dispose);
    await pumpPanel(tester, tts);

    Rect cardOf(Finder inside) => tester.getRect(
      find
          .descendant(
            of: find.ancestor(
              of: inside,
              matching: find.byType(GroupedSection),
            ),
            matching: find.byType(ClipRRect),
          )
          .first,
    );
    const inset = AppGrouped.rowPadding;

    final tracks = find.byWidgetPredicate((w) => w is GlassSegmented);
    final presets = tester.getRect(tracks.first);
    final custom = tester.getRect(tracks.last);
    final timer = cardOf(tracks.first);
    expect(presets.left - timer.left, inset);
    expect(timer.right - presets.right, inset);
    expect(custom.left - timer.left, inset);
    expect(timer.bottom - custom.bottom, presets.top - timer.top);

    final slider = find.byType(Slider);
    final highlight = cardOf(slider);
    expect(tester.getRect(find.text('深淺')).left - highlight.left, inset);
    expect(highlight.right - tester.getRect(slider).right, inset);
    // 軌道從 Slider 的內距畫起；右邊沒有內距，右端就在內容右緣。
    expect(tester.widget<Slider>(slider).padding!.horizontal, AppSpacing.xl);
    expect(
      tester.widget<Slider>(slider).padding!.resolve(TextDirection.ltr).left,
      AppSpacing.xl,
    );
    expect(
      highlight.right - tester.getRect(find.bySemanticsLabel('灰')).right,
      inset,
    );
    expect(
      tester.getRect(find.bySemanticsLabel('跟隨主題')).left - highlight.left,
      inset,
    );
  });
}
