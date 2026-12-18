// 開 App 到書架換場播完、之後 60 幀的每一幀成本（ADR 0018、0025）。用法見
// `test/support/frame_budget.dart`；帶 `frame_budget` 標籤，平常的全套測試
// 跳過。預設是手機；`FRAME_SIZE=1280x880`（寬x高，邏輯像素）改量平板這類
// 其他尺寸。
@Tags(['frame_budget'])
library;

import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/app_providers.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/main.dart';
import 'package:night_reader/shared/widgets/skeleton/launch_entrance.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
import '../support/frame_budget.dart';
import '../support/screenshot.dart';

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('launch until the shelf has turned into content', (tester) async {
    setUpPhone(
      tester,
      size: switch (Platform.environment['FRAME_SIZE']?.split('x')) {
        [final w, final h] => Size(double.parse(w), double.parse(h)),
        _ => null,
      },
    );
    // 書架上 30 本書，超過一個畫面，都帶手機裡已有的封面：骨架呼吸時底下
    // 建書卡、解碼封面，換場前等它們畫得出來（ADR 0031）。
    final covers = coverDirectory();
    await tester.runAsync(() async {
      await setUpApp(databaseInIsolate: true);
      await seedLibrary();
      await seedMoreBooks(24);
      await seedCovers(covers);
    });
    // 第一次開含 debug 模式第一次執行程式的編譯成本（手機上的正式版沒有），
    // 開兩次，看第二次。
    for (final label in ['開 App（第一次，含編譯）', '開 App']) {
      await tester.pumpWidget(
        MultiProvider(
          providers: AppProviders.providers,
          child: const NightReaderApp(),
        ),
      );
      var sawSkeleton = false;
      LaunchEntranceMotion? launchEntrance() {
        final shelf = find.byType(BookshelfPage).evaluate();
        return shelf.isEmpty ? null : LaunchEntrance.maybeOf(shelf.first);
      }

      final costs = await recordFrames(
        tester,
        realAsync: true,
        // 長完停是預留停頓：拍兩張定格畫面時畫面整個被「之前」那張圖蓋住
        // （ADR 0035），底下建書卡、頁首暫時換成真的都看不到；拍好後到換場
        // 前停著的這一段，畫面也停在骨架。底下重建再多都不是動畫。
        visuallyStill: () {
          final entrance = launchEntrance();
          return (entrance?.preparing ?? false) ||
              (entrance?.screen.captured ?? false);
        },
        // 骨架長完、還沒呼吸的那段（長完停）在底下建書卡、解碼封面、拍兩張
        // 定格畫面（ADR 0035）。書架換場（ADR 0031）只貼兩張圖的那幾格：
        // 頁首與分頁列已經換成真的，但畫面上沒有在畫的背景模糊。
        note: () {
          final entrance = launchEntrance();
          // 長完停拍定格畫面時頁首與分頁列會暫時換成真的（revealed），那
          // 幾幀還在長完停；換場從 revealStarted 起算。
          if (entrance != null &&
              entrance.revealStarted &&
              !entrance.isFinished) {
            return _paintsBlur(tester) ? null : '換場中';
          }
          if (find.byType(SkeletonBox).evaluate().isEmpty) return null;
          // 還沒開始長：畫面只有底色，靜止時可以做事（預留停頓）。
          if (entrance == null || entrance.skeleton.value == 0) return '長出前';
          if (!entrance.skeleton.isCompleted) return '骨架長出';
          return entrance.breathing.value ? '骨架呼吸' : '長完停';
        },
        // 骨架出現過、又全部換成內容，就是整段進場播完；之後再看 60 幀，開
        // App 的背景工作從這時開始。
        until: () {
          final skeletons = find.byType(SkeletonBox).evaluate().isNotEmpty;
          sawSkeleton |= skeletons;
          return sawSkeleton && !skeletons;
        },
        tailFrames: 60,
      );
      // ignore: avoid_print
      print(describeFrames(label, costs));
      // 進場的每一段各列一段，對照表才分得出是哪一段掉幀：長出、呼吸、換場
      // 中要每一幀都在上限內；長完停（建書架、拍圖）是預留停頓，可以重
      // （ADR 0035、0036）。換場中另外列中位數與最大。
      String ms(int us) => (us / 1000).toStringAsFixed(1);
      for (final segment in ['骨架長出', '長完停', '骨架呼吸', '換場中']) {
        final frames = [
          for (final cost in costs)
            if (cost.note == segment) cost,
        ];
        if (frames.isEmpty) continue;
        // ignore: avoid_print
        print(describeFrames('$label：$segment', frames));
      }
      final mixing = [
        for (final cost in costs)
          if (cost.note == '換場中') cost.total,
      ]..sort();
      if (mixing.isNotEmpty) {
        // ignore: avoid_print
        print(
          '  換場中 ${mixing.length} 格，中位數 ${ms(mixing[mixing.length ~/ 2])}ms，'
          '最大 ${ms(mixing.last)}ms',
        );
      }
      expect(sawSkeleton, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      // 下載服務是單例，跨兩次開 App；等上一次開 App 排的下載跑完（測試
      // 沒有網路，立刻失敗），它結束時通知書架重新載入，不然會算進下一次。
      // 30 本書時 5 秒不夠：第二次開 App 的骨架呼吸裡會多出兩格各約 3ms
      // 的上一次剩下的工作（書架檢查與補下載沒有網路，一直重試；2026-10-23
      // 量到，等 40 秒就沒有）。一次推 1 秒：等的是同樣的 40 秒，不用一格
      // 一格推 800 次。
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump(const Duration(seconds: 1));
      }
      await waitForDownloads(tester);
    }

    // 讓 App 留下的計時器（下載排程、重試）跑完，測試才能正常結束。
    await tester.pump(const Duration(minutes: 1));
  });
}

/// 這一格畫面上有在畫的背景模糊。
bool _paintsBlur(WidgetTester tester) {
  bool visit(Layer? layer) {
    for (; layer != null; layer = layer.nextSibling) {
      if (layer is BackdropFilterLayer) return true;
      if (layer is ContainerLayer && visit(layer.firstChild)) return true;
    }
    return false;
  }

  return visit(tester.binding.renderViews.first.debugLayer);
}
