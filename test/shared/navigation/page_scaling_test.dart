// 縮放途中的頁面先照原尺寸畫好再整張縮，字的貼圖才不必每一格重做；停在原
// 尺寸時和沒有這一層時逐像素相同，頭尾不跳。有網頁的頁面照舊直接縮。
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/transition_poses.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

const _screen = Size(400, 850);
const _shot = ValueKey('shot');

class _Page extends StatelessWidget {
  const _Page();

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      children: [
        for (var i = 0; i < 12; i++)
          Positioned(left: 16, top: 70.0 * i, child: Text('第 $i 列的字')),
        const Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: 96,
          child: GlassSurface(child: Center(child: Text('頁首'))),
        ),
      ],
    ),
  );
}

void main() {
  Future<void> show(WidgetTester tester, Widget Function(Color) build) =>
      tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(
            AppStyle.paper,
            Brightness.light,
            glassStrength: GlassStrength.glass,
          ),
          home: RepaintBoundary(
            key: _shot,
            child: Builder(
              builder: (context) =>
                  build(Theme.of(context).scaffoldBackgroundColor),
            ),
          ),
        ),
      );

  int filters(WidgetTester tester) {
    var count = 0;
    void walk(Layer? layer) {
      for (var at = layer; at != null; at = at.nextSibling) {
        if (at is ImageFilterLayer) count++;
        if (at is ContainerLayer) walk(at.firstChild);
      }
    }

    walk(tester.binding.renderViews.first.debugLayer);
    return count;
  }

  TopPose top(AppPageTransition transition, double time) => TopPose.of(
    transition,
    trip: (closing: true, time: time),
    size: _screen,
    origin: null,
  );

  for (final transition in [
    AppPageTransition.cover,
    AppPageTransition.zoom,
    AppPageTransition.expand,
  ]) {
    testWidgets('${transition.label}返回途中縮的是畫好的整頁，停住時不經過這一層', (tester) async {
      tester.view
        ..physicalSize = _screen
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final (time, layers) in [(0.0, 0), (0.1, 1)]) {
        await show(
          tester,
          (_) => top(transition, time).wrap(const _Page(), _screen),
        );
        expect(filters(tester), layers, reason: '時間 $time');
      }
    });
  }

  testWidgets('縮放返回時底下那頁也是畫好再縮，縮完就不經過這一層', (tester) async {
    for (final (time, layers) in [(0.6, 1), (1.0, 0)]) {
      await show(
        tester,
        (background) => UnderPose.of(
          AppPageTransition.zoom,
          trip: (closing: true, time: time),
        ).wrap(const _Page(), background),
      );
      expect(filters(tester), layers, reason: '時間 $time');
    }
  });

  testWidgets('只移動、不縮放的換頁不多這一層', (tester) async {
    for (final transition in [
      AppPageTransition.slide,
      AppPageTransition.glide,
      AppPageTransition.forward,
      AppPageTransition.paper,
    ]) {
      await show(
        tester,
        (_) => top(transition, 0.2).wrap(const _Page(), _screen),
      );
      expect(filters(tester), 0, reason: transition.label);
    }
  });

  testWidgets('停在原尺寸時和頁面本身逐像素相同', (tester) async {
    tester.view
      ..physicalSize = _screen
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<ByteData> pixels() async => (await tester.runAsync(() async {
      final image = await tester
          .renderObject<RenderRepaintBoundary>(find.byKey(_shot))
          .toImage();
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!;
    }))!;
    await show(tester, (_) => const _Page());
    final page = (await pixels()).buffer.asUint8List();
    // 縮到一半和靜止時不同：比的是畫得出東西的頁面，不是空白。
    await show(
      tester,
      (_) => top(AppPageTransition.zoom, 0.1).wrap(const _Page(), _screen),
    );
    expect((await pixels()).buffer.asUint8List(), isNot(equals(page)));
    for (final transition in AppPageTransition.values) {
      await show(
        tester,
        (background) => UnderPose.of(
          transition,
          trip: (closing: true, time: 1),
        ).wrap(top(transition, 0).wrap(const _Page(), _screen), background),
      );
      expect(
        (await pixels()).buffer.asUint8List(),
        page,
        reason: transition.label,
      );
    }
  });

  group('整趟換頁', () {
    late GlobalKey<NavigatorState> navigator;

    Future<void> start(
      WidgetTester tester,
      AppPageTransition transition, {
      bool still = false,
    }) async {
      tester.view
        ..physicalSize = _screen
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppPageTransition.current.value = transition;
      addTearDown(
        () => AppPageTransition.current.value = AppPageTransition.slide,
      );
      navigator = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: still),
            child: RepaintBoundary(key: _shot, child: child),
          ),
          home: const Scaffold(body: Center(child: Text('主頁'))),
        ),
      );
    }

    void push(String name, {bool allowSnapshotting = true}) => unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          allowSnapshotting: allowSnapshotting,
          builder: (_) => Scaffold(body: Center(child: Text(name))),
        ),
      ),
    );

    /// [name] 那一頁外面有幾層「先畫好再縮」。
    int filtersAround(WidgetTester tester, String name) {
      final page = tester.renderObject(find.text(name, skipOffstage: false));
      var count = 0;
      for (RenderObject? at = page; at != null; at = at.parent) {
        if (at is RenderTransform && at.filterQuality != null) count++;
      }
      return count;
    }

    /// 一路跑到停住，途中 [name] 那一頁最多有幾層。
    Future<int> most(WidgetTester tester, String name) async {
      var most = 0;
      await tester.pump();
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (find.text(name, skipOffstage: false).evaluate().isEmpty) break;
        final now = filtersAround(tester, name);
        if (now > most) most = now;
      }
      await tester.pumpAndSettle();
      return most;
    }

    for (final transition in [
      AppPageTransition.cover,
      AppPageTransition.zoom,
      AppPageTransition.expand,
    ]) {
      testWidgets('${transition.label}：有網頁的頁面在上面、在底下都不先畫成一張', (tester) async {
        await start(tester, transition);
        push('網頁', allowSnapshotting: false);
        expect(await most(tester, '網頁'), 0, reason: '開啟');
        // 疊一頁一般的上去再返回：網頁那一頁在底下。
        push('一般');
        expect(await most(tester, '網頁'), 0, reason: '被蓋住');
        navigator.currentState!.pop();
        expect(await most(tester, '網頁'), 0, reason: '露出來');
        navigator.currentState!.pop();
        expect(await most(tester, '網頁'), 0, reason: '返回');
        // 對照：一般的頁面返回時有這一層；底下那頁只有「縮放」會縮。
        push('一般');
        await tester.pumpAndSettle();
        push('再一頁');
        await tester.pumpAndSettle();
        navigator.currentState!.pop();
        expect(
          await most(tester, '一般'),
          transition == AppPageTransition.zoom ? 1 : 0,
        );
        navigator.currentState!.pop();
        expect(await most(tester, '一般'), 1);
      });

      testWidgets('${transition.label}：停住後拿掉這一層；拖著停住再放回，畫面和拖之前相同', (
        tester,
      ) async {
        await start(tester, transition);
        push('新頁');
        await tester.pumpAndSettle();
        expect(filters(tester), 0, reason: '開啟後停住');

        Future<Uint8List> pixels() async => (await tester.runAsync(() async {
          final image = await tester
              .renderObject<RenderRepaintBoundary>(find.byKey(_shot))
              .toImage();
          final bytes = await image.toByteData();
          image.dispose();
          return bytes!.buffer.asUint8List();
        }))!;
        final before = await pixels();

        final gesture = await tester.startGesture(const Offset(5, 300));
        await gesture.moveBy(const Offset(20, 0));
        await tester.pump();
        await gesture.moveBy(const Offset(100, 0));
        await tester.pump();
        expect(filtersAround(tester, '新頁'), 1);
        final held = await pixels();
        expect(held, isNot(equals(before)), reason: '拖著時頁面真的在動');
        // 手指停著不動，畫面也不動。
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(await pixels(), held);
        await gesture.moveBy(const Offset(-100, 0));
        await tester.pump(const Duration(milliseconds: 100));
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text('新頁'), findsOneWidget);
        expect(filters(tester), 0, reason: '放回後停住');
        expect(await pixels(), before);

        navigator.currentState!.pop();
        await tester.pumpAndSettle();
        expect(filters(tester), 0, reason: '返回後停住');
      });

      testWidgets('${transition.label}：移除動畫時從頭到尾沒有這一層', (tester) async {
        await start(tester, transition, still: true);
        push('新頁');
        expect(await most(tester, '新頁'), 0);
        navigator.currentState!.pop();
        expect(await most(tester, '新頁'), 0);
        expect(await most(tester, '主頁'), 0);
      });
    }
  });
}
