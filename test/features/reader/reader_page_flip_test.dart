import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_effect.dart';
import 'package:night_reader/features/reader/text_view/view/reader_page_flip.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

// 閱讀器翻頁效果：九宮格點擊與音量鍵都走同一條視口快照翻頁，設定換效果、
// 系統關閉動畫時照樣翻頁。
void main() {
  const channel = MethodChannel('night_reader/reader_device');
  TestDefaultBinaryMessenger messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger().setMockMethodCallHandler(channel, (call) async => null);
  });
  tearDown(() => messenger().setMockMethodCallHandler(channel, null));

  // 左欄上一頁、中欄喚起選單、右欄下一頁。
  final pagingGrid = [
    for (var row = 0; row < 3; row++) ...[
      ReaderTapAction.prevPage.code,
      ReaderTapAction.menu.code,
      ReaderTapAction.nextPage.code,
    ],
  ].join(',');

  Future<ScrollPosition Function()> open(
    WidgetTester tester,
    Map<String, Object> prefs,
  ) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(
        prefs: {PreferKey.readerClickActions: pagingGrid, ...prefs},
      );
      await seedLibrary();
    });
    await pumpApp(tester);
    await openReader(tester);
    await rest(tester);
    return () =>
        tester.state<ScrollableState>(find.byType(Scrollable).first).position;
  }

  Future<void> pressVolume(WidgetTester tester, {required bool down}) async {
    await messenger().handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('volumeKey', down)),
      (_) {},
    );
  }

  testWidgets('預設仿真：點右欄翻下一頁播仿真快照，播完落到下一頁', (tester) async {
    final position = await open(tester, const <String, Object>{});
    final start = position().pixels;

    await tester.tapAt(const Offset(340, 420));
    await tester.pump(const Duration(milliseconds: 20));
    final overlay = tester.widget<ReaderPageFlipOverlay>(
      find.byType(ReaderPageFlipOverlay),
    );
    expect(overlay.effect, ReaderPageTurnEffect.simulated);
    expect(overlay.forward, isTrue);

    await rest(tester);
    expect(find.byType(ReaderPageFlipOverlay), findsNothing);
    expect(
      position().pixels - start,
      closeTo(position().viewportDimension - 8, 0.5),
    );

    await tearDownApp(tester);
  });

  testWidgets('選覆蓋時下一頁從右蓋上、上一頁往右滑開', (tester) async {
    final position = await open(tester, {
      PreferKey.readerPageTurnEffect: ReaderPageTurnEffect.cover.name,
    });
    final start = position().pixels;

    await tester.tapAt(const Offset(340, 420));
    await tester.pump(const Duration(milliseconds: 20));
    var overlay = tester.widget<ReaderPageFlipOverlay>(
      find.byType(ReaderPageFlipOverlay),
    );
    expect(overlay.effect, ReaderPageTurnEffect.cover);
    expect(overlay.forward, isTrue);
    await rest(tester);
    final afterNext = position().pixels;
    expect(afterNext - start, closeTo(position().viewportDimension - 8, 0.5));

    await tester.tapAt(const Offset(50, 420));
    await tester.pump(const Duration(milliseconds: 20));
    overlay = tester.widget<ReaderPageFlipOverlay>(
      find.byType(ReaderPageFlipOverlay),
    );
    expect(overlay.effect, ReaderPageTurnEffect.cover);
    expect(overlay.forward, isFalse);
    await rest(tester);
    expect(position().pixels, closeTo(start, 0.5));

    await tearDownApp(tester);
  });

  testWidgets('音量鍵翻頁也播同一種快照翻頁', (tester) async {
    final position = await open(tester, {PreferKey.readerVolumeKeyPage: true});
    final start = position().pixels;

    await pressVolume(tester, down: true);
    await tester.pump(const Duration(milliseconds: 20));
    final overlay = tester.widget<ReaderPageFlipOverlay>(
      find.byType(ReaderPageFlipOverlay),
    );
    expect(overlay.effect, ReaderPageTurnEffect.simulated);
    expect(overlay.forward, isTrue);
    await rest(tester);
    expect(
      position().pixels - start,
      closeTo(position().viewportDimension - 8, 0.5),
    );

    await tearDownApp(tester);
  });

  testWidgets('系統關閉動畫時不播翻頁畫面，但照樣翻頁', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

    final position = await open(tester, const <String, Object>{});
    final start = position().pixels;

    await tester.tapAt(const Offset(340, 420));
    await tester.pump();
    expect(find.byType(ReaderPageFlipOverlay), findsNothing);
    await rest(tester);
    expect(find.byType(ReaderPageFlipOverlay), findsNothing);
    expect(
      position().pixels - start,
      closeTo(position().viewportDimension - 8, 0.5),
    );

    await tearDownApp(tester);
  });
}
