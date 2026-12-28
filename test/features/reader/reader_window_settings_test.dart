import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/screen/reader_window_settings.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/screen_dim.dart';

import '../../support/picture_bytes.dart';

void main() {
  const channel = MethodChannel('night_reader/reader_device');
  late List<String> calls;

  setUp(() {
    calls = [];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add('${call.method}(${call.arguments})');
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemChrome.setPreferredOrientations') {
        calls.add('orientations(${call.arguments})');
      }
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  testWidgets('a full page on top restores the system; coming back reapplies', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const ReaderWindowSettings(
          keepScreenOn: true,
          backlight: 0.3,
          dim: 0,
          orientation: ReaderOrientation.system,
          child: Scaffold(body: Text('reader')),
        ),
      ),
    );
    expect(calls, ['setKeepScreenOn(true)', 'setWindowBrightness(0.3)']);

    calls.clear();
    unawaited(
      showModalBottomSheet<void>(
        context: navigator.currentContext!,
        builder: (_) => const SizedBox(height: 200),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, isEmpty, reason: 'a sheet over the reader is still reading');
    navigator.currentState!.pop();
    await tester.pumpAndSettle();

    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Scaffold()),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, ['setKeepScreenOn(false)', 'setWindowBrightness(null)']);

    calls.clear();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(calls, ['setKeepScreenOn(true)', 'setWindowBrightness(0.3)']);

    calls.clear();
    await tester.pumpWidget(const SizedBox());
    expect(calls, ['setKeepScreenOn(false)', 'setWindowBrightness(null)']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('following the system never sends a brightness', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: ReaderWindowSettings(
          keepScreenOn: true,
          backlight: null,
          dim: 0,
          orientation: ReaderOrientation.system,
          child: SizedBox(),
        ),
      ),
    );
    await tester.pumpWidget(const SizedBox());
    expect(calls, ['setKeepScreenOn(true)', 'setKeepScreenOn(false)']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('keep-screen-on switched off leaves the screen to the system', (
    tester,
  ) async {
    Widget reader({required bool keepScreenOn}) => MaterialApp(
      home: ReaderWindowSettings(
        keepScreenOn: keepScreenOn,
        backlight: null,
        dim: 0,
        orientation: ReaderOrientation.system,
        child: const SizedBox(),
      ),
    );
    await tester.pumpWidget(reader(keepScreenOn: false));
    expect(calls, isEmpty);

    await tester.pumpWidget(reader(keepScreenOn: true));
    await tester.pumpWidget(reader(keepScreenOn: false));
    expect(calls, ['setKeepScreenOn(true)', 'setKeepScreenOn(false)']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a reader replacing another keeps its own window settings', (
    tester,
  ) async {
    // 換源、從書籍詳情回來時新的閱讀頁取代舊的；舊頁蓋住、拆掉時不能把
    // 新頁的設定恢復成系統設定。動畫中舊頁也會重建。
    final navigator = GlobalKey<NavigatorState>();
    var oldBacklight = 0.3;
    late StateSetter setOld;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: StatefulBuilder(
          builder: (context, setState) {
            setOld = setState;
            return ReaderWindowSettings(
              keepScreenOn: true,
              backlight: oldBacklight,
              dim: 0,
              orientation: ReaderOrientation.landscape,
              child: const Scaffold(body: Text('old')),
            );
          },
        ),
      ),
    );
    calls.clear();

    unawaited(
      navigator.currentState!.pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => const ReaderWindowSettings(
            keepScreenOn: true,
            backlight: 0.5,
            dim: 0,
            orientation: ReaderOrientation.landscape,
            child: Scaffold(body: Text('new')),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    setOld(() => oldBacklight = 0.4);
    await tester.pumpAndSettle();

    expect(find.text('old'), findsNothing);
    expect(calls, ['setWindowBrightness(0.5)']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a locked orientation holds only while the reader shows', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: const ReaderWindowSettings(
          keepScreenOn: false,
          backlight: null,
          dim: 0,
          orientation: ReaderOrientation.landscape,
          child: Scaffold(body: Text('reader')),
        ),
      ),
    );
    const landscape =
        'orientations([DeviceOrientation.landscapeLeft, '
        'DeviceOrientation.landscapeRight])';
    expect(calls, [landscape]);

    calls.clear();
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Scaffold()),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, ['orientations([])']);

    calls.clear();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(calls, [landscape]);

    calls.clear();
    await tester.pumpWidget(const SizedBox());
    expect(calls, ['orientations([])']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  group('加暗', () {
    final navigator = GlobalKey<NavigatorState>();
    final screen = GlobalKey();
    late StateSetter setReader;
    var dim = 0.6;

    Widget app() => RepaintBoundary(
      key: screen,
      child: MaterialApp(
        navigatorKey: navigator,
        builder: (context, child) => ScreenDim(child: child!),
        home: StatefulBuilder(
          builder: (context, setState) {
            setReader = setState;
            return ReaderWindowSettings(
              keepScreenOn: false,
              backlight: null,
              dim: dim,
              orientation: ReaderOrientation.system,
              child: const ColoredBox(
                color: Colors.white,
                child: SizedBox.expand(),
              ),
            );
          },
        ),
      ),
    );

    /// 畫面上 [at] 那一點的灰階（0–255）。
    Future<int> grayAt(WidgetTester tester, Offset at) async {
      final boundary =
          screen.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final width = image.width;
        final bytes = await imageBytesAndDispose(
          image,
          format: ui.ImageByteFormat.rawRgba,
        );
        return bytes[(at.dy.toInt() * width + at.dx.toInt()) * 4];
      }))!;
    }

    const top = Offset(400, 50);
    const bottom = Offset(400, 580);
    final dimmed = closeTo(255 * 0.4, 2);

    setUp(() => dim = 0.6);

    testWidgets('從閱讀器打開的面板和正文一樣暗，正文不會暗兩次', (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(await grayAt(tester, top), dimmed);

      unawaited(
        AppBottomSheet.showCustom<void>(
          context: navigator.currentContext!,
          barrierColor: Colors.transparent,
          backgroundColor: Colors.white,
          raised: false,
          builder: (_) => const SizedBox(height: 200, width: double.infinity),
        ),
      );
      await tester.pumpAndSettle();
      expect(await grayAt(tester, bottom), dimmed, reason: '面板');
      expect(await grayAt(tester, top), dimmed, reason: '面板後面的正文');
    });

    testWidgets('拖亮度條時立刻跟上；被整頁蓋住時恢復，回來再暗', (tester) async {
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      setReader(() => dim = 0.2);
      await tester.pump();
      expect(await grayAt(tester, top), closeTo(255 * 0.8, 2));

      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const ColoredBox(color: Colors.white),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(await grayAt(tester, top), 255, reason: '設定頁照系統亮度');

      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(await grayAt(tester, top), closeTo(255 * 0.8, 2));
    });

    testWidgets('離開閱讀器後，沒有別的動靜也會恢復', (tester) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: screen,
          child: MaterialApp(
            navigatorKey: navigator,
            builder: (context, child) => ScreenDim(child: child!),
            home: const ColoredBox(color: Colors.white),
          ),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          PageRouteBuilder<void>(
            transitionDuration: Duration.zero,
            reverseTransitionDuration: Duration.zero,
            pageBuilder: (_, _, _) => const ReaderWindowSettings(
              keepScreenOn: false,
              backlight: null,
              dim: 0.6,
              orientation: ReaderOrientation.system,
              child: ColoredBox(color: Colors.white, child: SizedBox.expand()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(await grayAt(tester, top), dimmed);
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      expect(await grayAt(tester, top), 255);
    });
  });
}
