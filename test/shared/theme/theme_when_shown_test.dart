import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/lists/grouped_row.dart';

/// 換配色時看不見的頁面晚一點補換：露出來的每一幀都已經是新配色。
void main() {
  late ValueNotifier<Color> seed;
  late GlobalKey<NavigatorState> navigator;

  /// 每一頁重建了幾次。
  late Map<String, int> builds;

  setUp(() {
    seed = ValueNotifier(Colors.red);
    navigator = GlobalKey();
    builds = {};
    addTearDown(seed.dispose);
    AppPageTransition.current.value = AppPageTransition.slide;
    addTearDown(
      () => AppPageTransition.current.value = AppPageTransition.slide,
    );
  });

  /// 用主題顏色寫字的一頁。
  Widget page(String name) => Scaffold(
    body: Center(
      child: Builder(
        builder: (context) {
          builds[name] = (builds[name] ?? 0) + 1;
          return Text(
            name,
            style: TextStyle(color: Theme.of(context).primaryColor),
          );
        },
      ),
    ),
  );

  Future<void> pumpApp(
    WidgetTester tester, {
    Widget? home,
    ThemeData? darkTheme,
  }) => tester.pumpWidget(
    ValueListenableBuilder(
      valueListenable: seed,
      builder: (context, color, _) => MaterialApp(
        navigatorKey: navigator,
        themeAnimationStyle: AnimationStyle.noAnimation,
        theme: ThemeData(
          primaryColor: color,
          pageTransitionsTheme: const PageTransitionsTheme(
            builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
          ),
        ),
        darkTheme: darkTheme,
        home: home ?? page('甲'),
      ),
    ),
  );

  Future<void> push(WidgetTester tester, String name) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => page(name)),
    );
    await tester.pumpAndSettle();
  }

  /// 畫面上每一頁的字色（被整頁蓋住的不算）。
  Map<String, Color?> shown(WidgetTester tester) => {
    for (final text in tester.widgetList<Text>(find.byType(Text)))
      text.data!: text.style?.color,
  };

  /// 一幀一幀推到停下，每一幀看得到的頁面都是 [color]；傳回看過哪些頁。
  Future<Set<String>> watch(WidgetTester tester, Color color) async {
    final seen = <String>{};
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = shown(tester);
      seen.addAll(now.keys);
      expect(now.values, everyElement(color), reason: '第 $i 幀露出舊配色：$now');
    }
    return seen;
  }

  testWidgets('換配色那一幀只有看得見的頁面重建，靜止後一幀補一頁', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    await push(tester, '丙');
    builds.clear();

    seed.value = Colors.green;
    await tester.pump();
    expect(builds, {'丙': 1});
    expect(shown(tester), {'丙': Colors.green});

    // 停滿一段才開始，一幀一頁。
    await tester.pump(AppMotion.stillGap ~/ 2);
    expect(builds, {'丙': 1});
    final perFrame = <int>[];
    for (var i = 0; i < 20; i++) {
      final before = builds.values.fold(0, (a, b) => a + b);
      await tester.pump(const Duration(milliseconds: 8));
      perFrame.add(builds.values.fold(0, (a, b) => a + b) - before);
    }
    expect(perFrame, everyElement(lessThanOrEqualTo(1)));
    expect(builds, {'甲': 1, '乙': 1, '丙': 1});
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '補完就停');

    navigator.currentState!.pop();
    expect(await watch(tester, Colors.green), {'乙', '丙'});
    expect(builds['乙'], 1, reason: '返回時已經換好');
  });

  testWidgets('蓋住的頁裡每一段字也不重建：選字的顏色跟著留住，露出來才換', (tester) async {
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: seed,
        builder: (context, color, _) => MaterialApp(
          navigatorKey: navigator,
          themeAnimationStyle: AnimationStyle.noAnimation,
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(seedColor: color),
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
            ),
          ),
          home: const Scaffold(body: Text('甲')),
        ),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('乙'))),
    );
    await tester.pumpAndSettle();

    final rebuilt = <String?>[];
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget case final Text text) rebuilt.add(text.data);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    seed.value = Colors.green;
    await tester.pump();
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, ['乙']);

    navigator.currentState!.pop();
    await tester.pump(const Duration(milliseconds: 8));
    final context = tester.element(find.text('甲', skipOffstage: false));
    expect(
      DefaultSelectionStyle.of(context).cursorColor,
      Theme.of(context).colorScheme.primary,
    );
    expect(
      Theme.of(context).colorScheme.primary,
      ColorScheme.fromSeed(seedColor: Colors.green).primary,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('只推入一頁、配色沒換：底下那頁不排補換，不多畫一幀', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    // 只讓時間過去、不畫幀：有人排了一幀就看得到。
    await tester.binding.delayed(AppMotion.stillGap * 2);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('還沒補換就返回：露出來的第一幀就是新配色', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    await push(tester, '丙');
    seed.value = Colors.green;
    await tester.pump();

    navigator.currentState!.pop();
    expect(await watch(tester, Colors.green), {'乙', '丙'});
    navigator.currentState!.pop();
    expect(await watch(tester, Colors.green), {'甲', '乙'});
  });

  testWidgets('還沒補換就一次退回最底下那一頁', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    await push(tester, '丙');
    seed.value = Colors.green;
    await tester.pump();

    navigator.currentState!.popUntil((route) => route.isFirst);
    expect(await watch(tester, Colors.green), containsAll(['甲', '丙']));
    expect(shown(tester), {'甲': Colors.green});
  });

  testWidgets('還沒補換就開始右滑返回，拖到一半放回去再補', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    builds.clear();
    seed.value = Colors.green;
    await tester.pump();
    expect(builds, {'乙': 1});

    final finger = await tester.startGesture(const Offset(2, 300));
    final seen = <String>{};
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(6, 0));
      await tester.pump(const Duration(milliseconds: 8));
      final now = shown(tester);
      seen.addAll(now.keys);
      expect(now.values, everyElement(Colors.green));
    }
    expect(seen, {'甲', '乙'}, reason: '拖曳時底下那頁露出來');
    await finger.moveBy(const Offset(-100, 0));
    await finger.up();
    await watch(tester, Colors.green);
    expect(shown(tester), {'乙': Colors.green});
  });

  testWidgets('補換前又換一次：直接換成最後的配色；換回原本的也對', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    builds.clear();
    seed.value = Colors.green;
    await tester.pump();
    seed.value = Colors.blue;
    await tester.pump();
    expect(builds['甲'], isNull);
    await watch(tester, Colors.blue);
    expect(builds['甲'], 1);

    seed.value = Colors.green;
    await tester.pump();
    seed.value = Colors.blue;
    await tester.pump();
    await watch(tester, Colors.blue);

    navigator.currentState!.pop();
    await watch(tester, Colors.blue);
    expect(shown(tester), {'甲': Colors.blue});
  });

  testWidgets('系統自動換深淺也一樣', (tester) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await pumpApp(
      tester,
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        primaryColor: Colors.amber,
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
        ),
      ),
    );
    await push(tester, '乙');
    builds.clear();
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pump();
    expect(builds['甲'], isNull);
    expect(shown(tester), {'乙': Colors.amber});

    navigator.currentState!.pop();
    expect(await watch(tester, Colors.amber), {'甲', '乙'});
  });

  // 0 是按返回，其他是右滑時每幀移幾點。
  for (final step in [0, 12, 60]) {
    testWidgets('上層頁有一直在播的動畫：到期補換，返回第一幀沒指定顏色的字就是新色（每幀 $step 點）', (
      tester,
    ) async {
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      ThemeData theme(Brightness brightness, Color text) => ThemeData(
        brightness: brightness,
        textTheme: TextTheme(bodyMedium: TextStyle(color: text)),
        pageTransitionsTheme: const PageTransitionsTheme(
          builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          themeAnimationStyle: AnimationStyle.noAnimation,
          theme: theme(Brightness.light, Colors.red),
          darkTheme: theme(Brightness.dark, Colors.amber),
          home: const Scaffold(body: Text('甲')),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: CircularProgressIndicator()),
        ),
      );
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      Color? text({bool offstage = false}) => tester
          .widget<RichText>(
            find.descendant(
              of: find.text('甲', skipOffstage: !offstage),
              matching: find.byType(RichText, skipOffstage: !offstage),
              skipOffstage: !offstage,
            ),
          )
          .text
          .style
          ?.color;
      expect(text(offstage: true), Colors.red);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pump();
      for (var i = 0; i < 45; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      void check(int frame) =>
          expect(text(), Colors.amber, reason: '返回後第 $frame 幀');

      if (step > 0) {
        final finger = await tester.startGesture(const Offset(2, 300));
        for (var i = 0; i < 240 ~/ step; i++) {
          await finger.moveBy(Offset(step.toDouble(), 0));
          await tester.pump(const Duration(milliseconds: 16));
          check(i);
        }
        await finger.up();
      } else {
        navigator.currentState!.pop();
      }
      for (var i = 0; i < 40; i++) {
        await tester.pump(
          i == 0 ? Duration.zero : const Duration(milliseconds: 16),
        );
        check(i);
      }
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  }

  testWidgets('換配色後返回：圖示鈕、開關、進度條不從舊色漸變過來，看得見的頁照舊漸變', (tester) async {
    ThemeData theme(Brightness brightness) => ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: Colors.teal,
        brightness: brightness,
      ),
    );
    final mode = ValueNotifier(ThemeMode.light);
    addTearDown(mode.dispose);
    final boundary = GlobalKey();
    Widget body() => Scaffold(
      body: Builder(
        builder: (context) {
          final scheme = Theme.of(context).colorScheme;
          return Column(
            children: [
              const Text('沒指定顏色的字'),
              IconButton(onPressed: () {}, icon: const Icon(Icons.search)),
              IconButton.filled(onPressed: () {}, icon: const Icon(Icons.add)),
              FilledButton(onPressed: () {}, child: const Text('按鈕')),
              Switch(value: true, onChanged: (_) {}),
              GroupedSwitch(value: true, onChanged: (_) {}),
              AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: 80,
                height: 20,
                color: scheme.primary,
              ),
              // 外層漸變完，裡面的才跟著換色。
              AnimatedDefaultTextStyle(
                duration: const Duration(milliseconds: 300),
                style: TextStyle(color: scheme.secondary),
                child: Builder(
                  builder: (context) => AnimatedContainer(
                    duration: const Duration(milliseconds: 300),
                    width: 80,
                    height: 20,
                    color: DefaultTextStyle.of(context).style.color,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    await tester.pumpWidget(
      ValueListenableBuilder(
        valueListenable: mode,
        builder: (context, value, _) => RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            navigatorKey: navigator,
            debugShowCheckedModeBanner: false,
            themeAnimationStyle: AnimationStyle.noAnimation,
            theme: theme(Brightness.light),
            darkTheme: theme(Brightness.dark),
            themeMode: value,
            home: ThemeWhenShown(child: body()),
          ),
        ),
      ),
    );
    Future<Uint8List> shot() async => (await tester.runAsync(() async {
      final image =
          (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImageSync();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;

    // 看得見時照舊漸變。
    mode.value = ThemeMode.dark;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    final fading = await shot();
    await tester.pumpAndSettle();
    expect(listEquals(fading, await shot()), isFalse);

    /// 直接蓋上、直接拿掉，返回的第一格就是整頁。蓋著時換成 [to]，[wait] 之後
    /// 返回；過了 [frames] 格要和停下來時一模一樣。
    Future<void> comeBack(
      ThemeMode to,
      Future<void> Function() wait, {
      required int frames,
    }) async {
      navigator.currentState!.push(
        PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => const Scaffold(body: Text('乙')),
        ),
      );
      await tester.pumpAndSettle();
      mode.value = to;
      await wait();
      navigator.currentState!.pop();
      for (var i = 0; i < frames; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      final shown = await shot();
      await tester.pumpAndSettle();
      expect(find.text('乙'), findsNothing);
      expect(listEquals(shown, await shot()), isTrue, reason: '$to');
    }

    // 補換完才返回：露出來的第一格就是新色。
    await comeBack(ThemeMode.light, () async {
      await tester.pump();
      // 上層那頁自己的字也在漸變，停下來才輪到補換。
      await tester.pumpAndSettle();
      await tester.pump(AppMotion.stillGap * 2);
      await tester.pumpAndSettle();
    }, frames: 1);
    // 還沒補換就返回、換配色同一格就返回：返回那一格才換上，那一格真的頁面還
    // 整個被蓋著；外層與裡層各停一次，第三格起就是新色。
    await comeBack(ThemeMode.dark, tester.pump, frames: 3);
    await comeBack(ThemeMode.light, () async {}, frames: 3);
  });

  for (final (moment, late) in [('同一格', false), ('下一格', true)]) {
    testWidgets('換配色後返回，露出來$moment改了資料：大小、位置、淡入照樣慢慢變，顏色已經是新的', (tester) async {
      final mode = ValueNotifier(ThemeMode.light);
      final big = ValueNotifier(false);
      addTearDown(mode.dispose);
      addTearDown(big.dispose);
      const duration = Duration(milliseconds: 200);
      final box = GlobalKey();
      final plain = GlobalKey();
      final grown = GlobalKey();
      final fade = GlobalKey();
      final inner = GlobalKey();
      final body = Scaffold(
        body: ValueListenableBuilder(
          valueListenable: big,
          builder: (context, big, _) {
            final color = Theme.of(context).colorScheme.primary;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnimatedContainer(
                  key: box,
                  duration: duration,
                  width: big ? 200 : 80,
                  height: 20,
                  color: color,
                ),
                AnimatedContainer(
                  key: plain,
                  duration: duration,
                  width: big ? 200 : 80,
                  height: 20,
                ),
                TweenAnimationBuilder(
                  tween: Tween<double>(end: big ? 200 : 80),
                  duration: duration,
                  builder: (_, width, _) =>
                      SizedBox(key: grown, width: width, height: 20),
                ),
                AnimatedOpacity(
                  key: fade,
                  opacity: big ? 1 : 0,
                  duration: duration,
                  child: const SizedBox(width: 20, height: 20),
                ),
                AnimatedPadding(
                  padding: EdgeInsets.only(left: big ? 60 : 0),
                  duration: duration,
                  child: SizedBox(key: inner, width: 20, height: 20),
                ),
              ],
            );
          },
        ),
      );
      await tester.pumpWidget(
        ValueListenableBuilder(
          valueListenable: mode,
          builder: (context, value, _) => MaterialApp(
            navigatorKey: navigator,
            themeAnimationStyle: AnimationStyle.noAnimation,
            theme: ThemeData(colorSchemeSeed: Colors.teal),
            darkTheme: ThemeData(
              colorSchemeSeed: Colors.teal,
              brightness: Brightness.dark,
            ),
            themeMode: value,
            home: ThemeWhenShown(child: body),
          ),
        ),
      );

      Color? colorOf(GlobalKey key) =>
          (tester
                      .widget<DecoratedBox>(
                        find.descendant(
                          of: find.byKey(key),
                          matching: find.byType(DecoratedBox),
                        ),
                      )
                      .decoration
                  as BoxDecoration)
              .color;

      /// 蓋上、（[change] 時）換配色、返回並改資料，每一格各在哪裡。
      Future<(List<List<double>>, List<Color?>)> comeBack({
        required bool change,
      }) async {
        big.value = false;
        await tester.pumpAndSettle();
        navigator.currentState!.push(
          PageRouteBuilder<void>(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => const Scaffold(body: Text('乙')),
          ),
        );
        await tester.pumpAndSettle();
        if (change) {
          mode.value = mode.value == ThemeMode.light
              ? ThemeMode.dark
              : ThemeMode.light;
        }
        await tester.pump();
        navigator.currentState!.pop();
        if (late) await tester.pump(const Duration(milliseconds: 8));
        big.value = true;
        final steps = <List<double>>[];
        final colors = <Color?>[];
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 8));
          steps.add([
            for (final key in [box, plain, grown])
              tester.getSize(find.byKey(key)).width,
            tester
                .renderObject<RenderAnimatedOpacity>(
                  find.descendant(
                    of: find.byKey(fade),
                    matching: find.byType(FadeTransition),
                  ),
                )
                .opacity
                .value,
            tester.getTopLeft(find.byKey(inner)).dx,
          ]);
          colors.add(colorOf(box));
        }
        await tester.pumpAndSettle();
        return (steps, [...colors, colorOf(box)]);
      }

      final (usual, old) = await comeBack(change: false);
      expect(usual[5].first, inExclusiveRange(80, 200));
      final (steps, colors) = await comeBack(change: true);
      expect(steps, usual);
      // 外層與裡層各停一次，第三格起就是新色。
      expect(colors.skip(2).map((c) => c!.toARGB32()).toSet(), hasLength(1));
      expect(colors.last, isNot(old.last));
    });
  }

  group('換書名的繁簡', () {
    setUp(() {
      ChineseDisplay.mode.value = 0;
      addTearDown(() => ChineseDisplay.mode.value = 0);
    });

    /// 寫著目前繁簡模式的一頁。
    Widget titles(String name) => Scaffold(
      body: Builder(
        builder: (context) {
          builds[name] = (builds[name] ?? 0) + 1;
          return Text(context.zh('$name ${ChineseDisplay.mode.value}'));
        },
      ),
    );

    Future<void> pumpTitles(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: ThemeData(
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
            ),
          ),
          builder: (context, child) => ChineseDisplayScope(child: child!),
          home: titles('甲'),
        ),
      );
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => titles('乙')),
      );
      await tester.pumpAndSettle();
      builds.clear();
    }

    List<String> visible(WidgetTester tester) => [
      for (final text in tester.widgetList<Text>(find.byType(Text))) text.data!,
    ];

    testWidgets('點下去那一幀只換看得見的頁面，靜止後補換', (tester) async {
      await pumpTitles(tester);
      ChineseDisplay.mode.value = 2;
      await tester.pump();
      expect(builds, {'乙': 1});
      expect(visible(tester), ['乙 2']);

      await tester.pump(AppMotion.stillGap * 2);
      await tester.pumpAndSettle();
      expect(builds, {'甲': 1, '乙': 1});
      expect(tester.binding.hasScheduledFrame, isFalse, reason: '補完就停');
    });

    testWidgets('還沒補換就返回：露出來的每一幀都已經換好', (tester) async {
      await pumpTitles(tester);
      ChineseDisplay.mode.value = 2;
      await tester.pump();
      expect(builds['甲'], isNull);

      navigator.currentState!.pop();
      final seen = <String>{};
      for (var i = 0; i < 100; i++) {
        await tester.pump(const Duration(milliseconds: 8));
        seen.addAll(visible(tester));
      }
      expect(seen, {'甲 2', '乙 2'});
    });
  });

  for (final batched in [false, true]) {
    group('一頁裡各包一層的部分${batched ? "（分批的卡片）" : ""}', () {
      const parts = 6;

      Widget part(int i, Widget child) => batched
          ? ThemeWhenShown.batch(
              1 + i % ThemeWhenShown.pageBatches,
              child: child,
            )
          : ThemeWhenShown(child: child);

      /// 骨幹與六塊各記重建次數；[note] 是這一頁現在的內容。
      Widget pieces(ValueNotifier<String> note) => Scaffold(
        body: ValueListenableBuilder(
          valueListenable: note,
          builder: (context, note, _) {
            builds['骨幹'] = (builds['骨幹'] ?? 0) + 1;
            final color = Theme.of(context).primaryColor;
            return Column(
              children: [
                Text('骨幹', style: TextStyle(color: color)),
                for (var i = 0; i < parts; i++)
                  part(
                    i,
                    Builder(
                      builder: (context) {
                        builds['$i'] = (builds['$i'] ?? 0) + 1;
                        return Text(
                          '$i$note',
                          style: TextStyle(
                            color: Theme.of(context).primaryColor,
                          ),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      );

      Future<ValueNotifier<String>> covered(WidgetTester tester) async {
        final note = ValueNotifier('');
        addTearDown(note.dispose);
        await pumpApp(tester, home: pieces(note));
        await push(tester, '乙');
        builds.clear();
        return note;
      }

      /// 補換 [frames] 幀：骨幹一幀，再等一次靜止，之後一幀一塊。
      Future<void> catchUp(WidgetTester tester, int frames) async {
        builds.clear();
        for (var i = 0; i < frames; i++) {
          await tester.pump(
            i < 2 ? AppMotion.stillGap : const Duration(milliseconds: 8),
          );
        }
        expect(builds, hasLength(frames.clamp(0, parts + 1)));
      }

      int total() => builds.values.fold(0, (a, b) => a + b);

      testWidgets('一幀換一塊，每塊只換一次，換完就停', (tester) async {
        await covered(tester);
        seed.value = Colors.green;
        await tester.pump();
        expect(builds, {'乙': 1});
        for (var i = 0; i < 40; i++) {
          final before = total();
          await tester.pump(const Duration(milliseconds: 8));
          expect(total() - before, lessThanOrEqualTo(1), reason: '第 $i 幀');
        }
        expect(builds, {
          '乙': 1,
          '骨幹': 1,
          for (var i = 0; i < parts; i++) '$i': 1,
        });
        expect(tester.binding.hasScheduledFrame, isFalse, reason: '補完就停');
      });

      for (var frames = 0; frames <= parts + 1; frames++) {
        testWidgets('補了 $frames 幀就返回：露出來的每一幀都是新的，內容也是新的', (tester) async {
          final note = await covered(tester);
          seed.value = Colors.green;
          await tester.pump();
          note.value = '改';
          await tester.pump();
          await catchUp(tester, frames);
          navigator.currentState!.pop();
          expect(await watch(tester, Colors.green), {
            '乙',
            '骨幹',
            for (var i = 0; i < parts; i++) '$i改',
          });
        });
      }

      testWidgets('換到一半又換：每一塊都停在最後的配色', (tester) async {
        await covered(tester);
        seed.value = Colors.green;
        await tester.pump();
        await catchUp(tester, 3);
        seed.value = Colors.blue;
        await tester.pump();
        for (var i = 0; i < 60; i++) {
          await tester.pump(const Duration(milliseconds: 8));
        }
        builds.clear();
        navigator.currentState!.pop();
        await watch(tester, Colors.blue);
        expect(builds, isEmpty, reason: '返回時已經全換好');
      });
    });
  }

  testWidgets('手指按著或動畫在播時讓路，停了再補', (tester) async {
    await pumpApp(tester);
    await push(tester, '乙');
    builds.clear();
    seed.value = Colors.green;
    await tester.pump();

    final finger = await tester.startGesture(const Offset(400, 100));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(builds['甲'], isNull, reason: '手指按著');
    await finger.up();

    final spin = AnimationController(
      vsync: tester,
      duration: AppMotion.latencySettle,
    );
    addTearDown(spin.dispose);
    spin.forward();
    for (var i = 0; i < AppMotion.latencySettle.inMilliseconds ~/ 16; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(builds['甲'], isNull, reason: '動畫在播');
    }
    await watch(tester, Colors.green);
    expect(builds['甲'], 1);
  });

  testWidgets('一頁裡沒露出來的分頁分開補，左右滑動剛露出就是新配色', (tester) async {
    final pages = PageController();
    addTearDown(pages.dispose);
    Widget tab(int index, String name) => ListenableBuilder(
      listenable: pages,
      builder: (context, child) => TickerMode(
        enabled:
            ((pages.hasClients && pages.position.hasContentDimensions
                        ? pages.page!
                        : 0) -
                    index)
                .abs() <
            1,
        child: child!,
      ),
      child: _KeepAlive(child: ThemeWhenShown(child: page(name))),
    );
    await pumpApp(
      tester,
      home: PageView(
        controller: pages,
        children: [tab(0, '一'), tab(1, '二'), tab(2, '三')],
      ),
    );
    pages.jumpToPage(1);
    await tester.pumpAndSettle();
    pages.jumpToPage(2);
    await tester.pumpAndSettle();
    pages.jumpToPage(0);
    await tester.pumpAndSettle();

    builds.clear();
    seed.value = Colors.green;
    await tester.pump();
    expect(builds, {'一': 1});

    final finger = await tester.startGesture(const Offset(600, 300));
    for (var i = 0; i < 20; i++) {
      await finger.moveBy(const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 8));
      expect(shown(tester).values, everyElement(Colors.green));
    }
    expect(builds, {'一': 1, '二': 1}, reason: '還在畫面外的分頁不跟著換');
    await finger.up();
    expect(await watch(tester, Colors.green), contains('二'));
    pages.jumpToPage(2);
    expect(await watch(tester, Colors.green), contains('三'));
    expect(builds, {'一': 1, '二': 1, '三': 1});

    // 整頁被蓋住時，外框與各分頁也是一幀補一個。
    await push(tester, '乙');
    builds.clear();
    seed.value = Colors.blue;
    await tester.pump();
    expect(builds, {'乙': 1});
    for (var i = 0; i < 40; i++) {
      final before = builds.length;
      await tester.pump(const Duration(milliseconds: 8));
      expect(builds.length - before, lessThanOrEqualTo(1));
    }
    expect(builds, {'一': 1, '二': 1, '三': 1, '乙': 1});
  });
}

class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});

  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
