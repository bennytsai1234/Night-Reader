import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/theme/theme_cover.dart';
import 'package:night_reader/shared/theme/theme_reveal_scope.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 換配色的蓋圖整張蓋著時，看得見的頁面分幾格換（`ThemeCover`）：舊配色絕不
/// 露出來，全部換完圓才開始暈開。
void main() {
  const frame = Duration(milliseconds: 8);

  late ValueNotifier<ThemeMode> mode;
  late BuildContext page;
  setUp(() => mode = ValueNotifier(ThemeMode.light));
  tearDown(() => mode.dispose());

  Future<void> pumpApp(
    WidgetTester tester,
    Widget body, {
    bool disableAnimations = false,
  }) => tester.pumpWidget(
    ValueListenableBuilder(
      valueListenable: mode,
      builder: (context, value, _) => MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        darkTheme: buildAppTheme(AppStyle.paper, Brightness.dark),
        themeMode: value,
        themeAnimationStyle: AnimationStyle.noAnimation,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(disableAnimations: disableAnimations),
          child: ThemeRevealScope(child: child!),
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              page = context;
              return body;
            },
          ),
        ),
      ),
    ),
  );

  void toggle() => ThemeRevealScope.of(page).run(
    change: () => mode.value = mode.value == ThemeMode.light
        ? ThemeMode.dark
        : ThemeMode.light,
  );

  Widget block(String name) => Builder(
    builder: (context) => Text('$name ${Theme.of(context).brightness.name}'),
  );

  /// 圓暈開了多少；沒有蓋圖是 null。
  double? revealed(WidgetTester tester) {
    final cover = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter.runtimeType.toString() == '_InkRevealPainter',
    );
    if (cover.evaluate().isEmpty) return null;
    final painter = tester.widget<CustomPaint>(cover).painter! as dynamic;
    return painter.progress.value as double;
  }

  int count(String text) => find.textContaining(text).evaluate().length;

  final blocks = Column(
    children: [
      block('一'),
      ThemeWhenShown.batch(1, child: block('二')),
      ThemeWhenShown.batch(2, child: block('三')),
      ThemeWhenShown.batch(2, child: block('四')),
    ],
  );

  testWidgets('整張蓋著時一格換一批，都換完圓才開始暈開', (tester) async {
    await pumpApp(tester, blocks);
    toggle();
    final news = <int>[];
    for (var i = 0; i < 6; i++) {
      await tester.pump(frame);
      news.add(count('dark'));
      if (count('light') > 0) {
        expect(revealed(tester), 0, reason: '第 $i 格還有舊配色，蓋圖要整張蓋著');
      }
    }
    expect(news, [1, 2, 4, 4, 4, 4]);
    expect(revealed(tester), greaterThan(0));
    await tester.pumpAndSettle();
    expect(revealed(tester), isNull);
    expect(count('dark'), 4);
  });

  testWidgets('頁面上沒有分批的，和原本一樣換完那一格就開始暈開', (tester) async {
    await pumpApp(tester, block('一'));
    toggle();
    await tester.pump(frame);
    expect(count('dark'), 1);
    expect(revealed(tester), 0);
    await tester.pump(frame);
    await tester.pump(frame);
    expect(revealed(tester), greaterThan(0));
    await tester.pumpAndSettle();
  });

  testWidgets('沒有蓋圖（關閉系統動畫、系統自動換深淺）當格全換', (tester) async {
    await pumpApp(tester, blocks, disableAnimations: true);
    toggle();
    await tester.pump(frame);
    expect(revealed(tester), isNull);
    expect(count('dark'), 4);

    await pumpApp(tester, blocks);
    mode.value = ThemeMode.light;
    await tester.pump(frame);
    expect(revealed(tester), isNull);
    expect(count('light'), 4);
  });

  testWidgets('圓已經在暈開時系統又換深淺：當格全換，不露出舊配色', (tester) async {
    await pumpApp(tester, blocks);
    toggle();
    for (var i = 0; i < 8; i++) {
      await tester.pump(frame);
    }
    expect(revealed(tester), greaterThan(0));
    mode.value = ThemeMode.light;
    await tester.pump(frame);
    expect(count('light'), 4);
    await tester.pumpAndSettle();
  });

  testWidgets('等著換的那一塊在換完之前就拿掉，圓照樣暈開', (tester) async {
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await pumpApp(
      tester,
      ValueListenableBuilder(
        valueListenable: shown,
        builder: (context, value, _) => Column(
          children: [
            block('一'),
            if (value) ThemeWhenShown.batch(3, child: block('二')),
          ],
        ),
      ),
    );
    toggle();
    await tester.pump(frame);
    expect(count('light'), 1);
    shown.value = false;
    for (var i = 0; i < 4; i++) {
      await tester.pump(frame);
    }
    expect(revealed(tester), greaterThan(0));
    await tester.pumpAndSettle();
    expect(revealed(tester), isNull);
  });

  testWidgets('推入的設定頁：一格最多換幾列，全部換完才暈開', (tester) async {
    await pumpApp(tester, const SizedBox());
    unawaited(
      Navigator.of(page).push(
        MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            body: GroupedListView(
              children: [
                for (var s = 0; s < 4; s++)
                  GroupedSection(
                    header: '組$s',
                    children: [
                      for (var i = 0; i < 3; i++)
                        GroupedRow(title: '', titleWidget: block('$s-$i')),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(count('light'), 12);
    toggle();
    final news = <int>[];
    for (var i = 0; i < 6; i++) {
      await tester.pump(frame);
      news.add(count('dark'));
      if (news.last < 12) {
        expect(revealed(tester), 0, reason: '第 $i 格還有舊配色');
      }
    }
    // 一組三列：頭兩格各一組，第三格收下其餘的。
    expect(news, [0, 3, 6, 12, 12, 12]);
    expect(revealed(tester), greaterThan(0));
    await tester.pumpAndSettle();
  });

  group('看得到的重工作（RecolorWork）', () {
    /// 點下去到圓開始暈開過了幾毫秒，每格隔 [gap] 毫秒；途中檢查蓋圖一路整張
    /// 蓋著、還有舊配色時不多留。
    Future<int> untilReveal(
      WidgetTester tester,
      _Work work,
      int gap, {
      required bool batches,
    }) async {
      mode.value = ThemeMode.light;
      await pumpApp(
        tester,
        batches
            ? Column(
                children: [
                  block('一'),
                  for (var i = 1; i <= ThemeWhenShown.pageBatches; i++)
                    ThemeWhenShown.batch(i, child: block('批$i')),
                ],
              )
            : block('一'),
      );
      final cover = ThemeCoverScope.peek(page)!..attach(work);
      expect(count('dark'), 0);
      toggle();
      var elapsed = 0;
      while (cover.stage != ThemeCoverStage.revealing) {
        expect(elapsed, lessThan(1000));
        await tester.pump(Duration(milliseconds: gap));
        elapsed += gap;
        expect(revealed(tester), 0);
        if (cover.stage == ThemeCoverStage.lingering) {
          expect(count('light'), 0, reason: '還有舊配色就先換色，不做重工作');
        }
      }
      expect(count('light'), 0, reason: '圓開始時都是新顏色');
      await tester.pumpAndSettle();
      cover.detach(work);
      return elapsed;
    }

    testWidgets('一直做不完也照樣開始：多留的時間有上限', (tester) async {
      final plain = <int, int>{};
      final batched = <int, int>{};
      for (final gap in [8, 16, 33, 50]) {
        plain[gap] = await untilReveal(
          tester,
          _Work(frames: 99),
          gap,
          batches: false,
        );
        batched[gap] = await untilReveal(
          tester,
          _Work(frames: 99),
          gap,
          batches: true,
        );
      }
      expect(plain, {8: 40, 16: 80, 33: 99, 50: 100});
      expect(batched, {8: 64, 16: 96, 33: 99, 50: 150});
    });

    testWidgets('做完了就開始，不留滿；沒有要做的一格都不多留', (tester) async {
      expect(
        await untilReveal(tester, _Work(frames: 2), 8, batches: false),
        24,
      );
      expect(await untilReveal(tester, _Work(frames: 0), 8, batches: false), 8);
    });

    testWidgets('依序走過四段，暈完才回到沒在換', (tester) async {
      final work = _Work(frames: 1);
      await untilReveal(tester, work, 8, batches: true);
      expect(work.stages, [
        ThemeCoverStage.changing,
        ThemeCoverStage.lingering,
        ThemeCoverStage.revealing,
        ThemeCoverStage.idle,
      ]);
    });
  });
}

/// 多留 [frames] 格才做得完的工作。
class _Work implements RecolorWork {
  _Work({required this.frames});

  int frames;
  final List<ThemeCoverStage> stages = [];

  @override
  bool get visiblePending => frames-- > 0;

  @override
  void onThemeCover(ThemeCoverStage stage) => stages.add(stage);
}
