import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/features/reader/text_view/view/admission_controller.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/features/reader/text_view/measure/chapter_plan_disk_cache.dart';
import 'package:night_reader/features/reader/text_view/measure/document_index.dart';
import 'package:night_reader/features/reader/text_view/text/text_preprocessor.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/pump/budget_governor.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/measurement_store.dart';
import 'package:night_reader/features/reader/text_view/paragraph/paragraph_cache.dart';
import 'package:night_reader/features/reader/text_view/pump/layout_pump.dart';
import 'package:night_reader/features/reader/text_view/overlay/selection_service.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';

import '../../../support/text_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同一半像素的相鄰浮點值在長捲、回捲和負座標共用落點', () {
    const align = RenderReaderPixelAlignment.alignedPhysicalOffset;
    for (final sign in [1.0, -1.0]) {
      for (final (value, below) in [
        (7973.5, 7973.499999999999),
        (1048576.5, 1048576.4999999998),
      ]) {
        expect(align(sign * below), sign * value.ceil());
        expect(align(sign * value), sign * value.ceil());
        expect(align(sign * (value - 0.000001)), sign * value.floor());
        expect(align(sign * (value + 0.000001)), sign * value.ceil());
      }
    }
  });

  test('排版按幀結算，分段、回報延遲和無工作幀不改變其他工作耗時', () {
    ui.FrameTiming timing(int id, int build, int raster) {
      final start = 8333 * id;
      return ui.FrameTiming(
        frameNumber: id,
        vsyncStart: start,
        buildStart: start,
        buildFinish: start + build,
        rasterStart: start + build,
        rasterFinish: start + build + raster,
        rasterFinishWallTime: start + build + raster,
      );
    }

    for (final parts in [1, 4]) {
      final governor = BudgetGovernor();
      for (var i = 0; i < parts; i++) {
        governor.recordPumpWork(7, 2000 ~/ parts);
      }
      governor.recordPumpWork(8, 100);
      governor.recordFrameTimings([
        timing(7, 7000, 2000),
        timing(8, 5100, 4000),
      ]);
      expect(governor.averageWorkMicros, 5000);
      governor.recordFrameTimings([timing(9, 5000, 2000)]);
      expect(governor.averageWorkMicros, 5000);
      governor.recordPumpWork(10, 4000);
      governor.recordFrameTimings([timing(10, 6000, 7000)]);
      expect(governor.averageWorkMicros, 5200);
    }
  });

  group('ParagraphCache', () {
    test('滑過多章後只保留最近的段落，已在畫面的段落直到釋放才消失', () {
      final cache = ParagraphCache();
      const epoch = LayoutEpoch.initial;
      BlockKey key(int chapter) =>
          BlockKey(chapterIndex: chapter, blockIndex: 0);
      final held = cache.retain(key(0), epoch);
      const capacity = ParagraphCache.defaultCapacity;
      for (var i = 0; i < capacity + 2; i++) {
        cache.put(key(i), epoch, _paragraph('第$i章'));
      }
      expect(cache.length, capacity);
      expect(cache.contains(key(1), epoch), isFalse);
      expect(cache.contains(key(2), epoch), isTrue);
      expect(cache.contains(key(capacity + 1), epoch), isTrue);
      expect(held.entry!.paragraph.height, greaterThan(0));
      held.release();
      expect(cache.contains(key(0), epoch), isFalse);
      cache.dispose();
    });

    group('一次丟掉很多段', () {
      BlockKey key(int block) => BlockKey(chapterIndex: 0, blockIndex: block);

      // 前面的測試收掉的快取可能還在等幀，先全部放掉。
      setUp(TestWidgetsFlutterBinding.instance.handleMemoryPressure);

      (ParagraphCache, List<ui.Paragraph>) filled() {
        final cache = ParagraphCache();
        final paragraphs = [for (var i = 0; i < 40; i++) _paragraph('第$i段')];
        for (final (i, paragraph) in paragraphs.indexed) {
          cache.put(key(i), LayoutEpoch.initial, paragraph);
        }
        return (cache, paragraphs);
      }

      int released(List<ui.Paragraph> paragraphs) =>
          paragraphs.where((paragraph) => paragraph.debugDisposed).length;

      Future<void> frame(WidgetTester tester) {
        tester.binding.scheduleFrame();
        return tester.pump();
      }

      for (final (name, discard) in <(String, void Function(ParagraphCache))>[
        ('收掉快取', (cache) => cache.dispose()),
        ('整章作廢', (cache) => cache.invalidateChapter(0)),
      ]) {
        testWidgets('$name的那一幀不釋放，之後每幀放幾段直到放完', (tester) async {
          final (cache, paragraphs) = filled();
          discard(cache);
          expect(released(paragraphs), 0);
          for (var before = 0; before < paragraphs.length;) {
            await frame(tester);
            expect(released(paragraphs) - before, inInclusiveRange(1, 8));
            before = released(paragraphs);
          }
          cache.dispose();
        });
      }

      testWidgets('還沒放完就再開書，新的段落照常能用，新舊合起來不會更多', (tester) async {
        final (cache, old) = filled();
        cache.dispose();
        final next = ParagraphCache();
        final fresh = [for (var i = 0; i < 40; i++) _paragraph('新的第$i段')];
        for (final (i, paragraph) in fresh.indexed) {
          next.put(key(i), LayoutEpoch.initial, paragraph);
          expect(old.length - released(old) + i + 1, old.length);
        }
        await frame(tester);
        expect(released(fresh), 0);
        next.dispose();
        while (released(fresh) < fresh.length) {
          await frame(tester);
        }
      });

      testWidgets('系統記憶體不足就全部放完', (tester) async {
        final (cache, paragraphs) = filled();
        cache.dispose();
        expect(released(paragraphs), 0);
        tester.binding.handleMemoryPressure();
        expect(released(paragraphs), paragraphs.length);
      });

      testWidgets('退到背景就全部放完，在背景收掉的也不留著', (tester) async {
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        final (cache, paragraphs) = filled();
        cache.dispose();
        expect(released(paragraphs), 0);
        tester.binding
          ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
          ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        expect(released(paragraphs), paragraphs.length);

        final (later, others) = filled();
        later.dispose();
        expect(released(others), others.length);
      });
    });

    test('live consumer survives LRU eviction until its lease is released', () {
      final cache = ParagraphCache(capacity: 1);
      const epoch = LayoutEpoch.initial;
      const first = BlockKey(chapterIndex: 0, blockIndex: 0);
      const second = BlockKey(chapterIndex: 0, blockIndex: 1);
      final live = cache.retain(first, epoch);
      final paragraph = _paragraph('first');
      cache.put(first, epoch, paragraph);
      cache.put(second, epoch, _paragraph('second'));
      expect(cache.length, 1);
      expect(live.entry!.paragraph, same(paragraph));
      expect(live.entry!.paragraph.height, greaterThan(0));
      expect(cache.contains(first, epoch), isTrue);
      live.release();
      expect(cache.contains(first, epoch), isFalse);
      cache.dispose();
    });

    test(
      'leases acquired before a group is built survive capacity enforcement',
      () {
        final cache = ParagraphCache(capacity: 1);
        const epoch = LayoutEpoch.initial;
        const first = BlockKey(chapterIndex: 0, blockIndex: 0);
        const second = BlockKey(chapterIndex: 0, blockIndex: 1);
        final a = cache.retain(first, epoch);
        final b = cache.retain(second, epoch);
        cache.putGroup(
          [first, second],
          [0, 20],
          epoch,
          _paragraph('group'),
          bakedColor: const ui.Color(0xFF000000),
        );
        expect(cache.length, 1);
        expect(a.entry!.paragraph, same(b.entry!.paragraph));
        expect(b.entry!.localTop, 20);
        cache.dispose();
        expect(a.entry!.paragraph.height, greaterThan(0));
        a.release();
        expect(b.entry!.paragraph.height, greaterThan(0));
        b.release();
      },
    );

    test(
      'a consumer observes every replacement and stops observing on release',
      () {
        final cache = ParagraphCache();
        const key = BlockKey(chapterIndex: 0, blockIndex: 0);
        var calls = 0;
        final lease = cache.retain(
          key,
          LayoutEpoch.initial,
          onChanged: () => calls++,
        );
        cache.put(key, LayoutEpoch.initial, _paragraph('a'));
        cache.put(key, LayoutEpoch.initial, _paragraph('b'));
        expect(calls, 2);
        lease.release();
        cache.put(key, LayoutEpoch.initial, _paragraph('c'));
        expect(calls, 2);
        cache.dispose();
      },
    );

    test('tracks baked color for the paint fast path', () {
      final cache = ParagraphCache();
      const epoch = LayoutEpoch.initial;
      const key = BlockKey(chapterIndex: 0, blockIndex: 0);
      const black = ui.Color(0xFF000000);
      const sepia = ui.Color(0xFF5B4636);

      cache.put(key, epoch, _paragraph('a'), bakedColor: black);
      expect(cache.acquireEntry(key, epoch)?.bakedColor, black);

      // 換色重建後條目被替換、烘色更新。
      cache.put(key, epoch, _paragraph('a'), bakedColor: sepia);
      expect(cache.acquireEntry(key, epoch)?.bakedColor, sepia);
      cache.dispose();
    });
  });

  group('LayoutPump', () {
    testWidgets('回捲重排沿用同一區塊的尺寸，尺寸改變時才替換', (tester) async {
      final cache = ParagraphCache(capacity: 1);
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
      );
      final ready = <BlockReady>[];
      final events = pump.completed.listen(ready.add);
      addTearDown(() async {
        await events.cancel();
        pump.dispose();
        cache.dispose();
      });
      final task = _ownedTask(0, ns);
      final key = task.block.key;
      pump.submit(task);
      await tester.pump();
      final first = ready.single.metrics;
      expect(store.get(ns, key), same(first));
      pump.submit(_ownedTask(1, ns));
      await tester.pump();
      expect(cache.contains(key, ns.epoch), isFalse);
      pump.submit(task);
      await tester.pump();
      expect(ready, hasLength(3));
      expect(ready.last.metrics, same(first));
      expect(store.get(ns, key), same(first));

      void image(double height) => pump.completeIllustration(
        block: task.block,
        epoch: ns.epoch,
        paint: null,
        height: height,
      );
      image(50);
      expect(
        cache.acquireEntry(key, ns.epoch)!.matches(const ui.Color(0xFF123456)),
        isTrue,
        reason: '插圖沒有字，換字色不用重做',
      );
      final replaced = ready.last.metrics;
      expect(replaced.height, 50);
      expect(replaced.lineCount, 0);
      expect(replaced, isNot(same(first)));
      image(50);
      expect(ready.last.metrics, same(replaced));
      expect(store.get(ns, key), same(replaced));
      image(60);
      expect(store.get(ns, key)!.height, 60);
      expect(ready.last.metrics, same(store.get(ns, key)));
    });

    testWidgets('舊字色的段落先染成新字色，emoji 照自己的顏色畫', (tester) async {
      const green = ui.Color(0xFF00FF00);
      const red = ui.Color(0xFFFF0000);
      const key = BlockKey(chapterIndex: 0, blockIndex: 0);
      final cache = ParagraphCache();
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
      );
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      const text = '一二😀三';
      pump.submit(
        LayoutTask(
          block: const ChapterBlock(
            key: key,
            text: text,
            charRange: ChapterTextRange(0, text.length),
            sourceParagraphIndex: 0,
            // 換行也占一個位置，emoji 的位置要跟著移。
            visualLineBreakOffsets: [1],
          ),
          epoch: ns.epoch,
          fingerprint: ns.fingerprint,
          textStyle: const BlockTextStyle(
            fontSize: 20,
            lineHeight: 1.5,
            letterSpacing: 0,
          ),
          contentWidth: 200,
          indentChars: 2,
          textColor: green,
          readerOwnedLinePlan: true,
        ),
      );
      await pump.pumpPending();
      final paragraph = cache.acquireEntry(key, ns.epoch)!.paragraph;
      final boundary = GlobalKey();
      await tester.pumpWidget(
        Align(
          alignment: Alignment.topLeft,
          child: RepaintBoundary(
            key: boundary,
            child: SizedBox(
              width: 200,
              height: paragraph.height,
              child: CachedBlockWidget(
                blockKey: key,
                epoch: ns.epoch,
                namespace: ns,
                measurementStore: store,
                paragraphCache: cache,
                textColor: red,
              ),
            ),
          ),
        ),
      );
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await tester.runAsync(() => render.toImage());
      final bytes = (await tester.runAsync(() => image!.toByteData()))!;

      /// 這個字畫了哪些顏色（不含邊緣半透明的點）。
      Set<ui.Color> at(int start, int end) {
        final box = paragraph.getBoxesForRange(start, end).single.toRect();
        final colors = <ui.Color>{};
        for (var y = box.top.ceil(); y < box.bottom.floor(); y++) {
          for (var x = box.left.ceil(); x < box.right.floor(); x++) {
            final i = (y * image!.width + x) * 4;
            if (bytes.getUint8(i + 3) != 255) continue;
            colors.add(
              ui.Color.fromARGB(
                255,
                bytes.getUint8(i),
                bytes.getUint8(i + 1),
                bytes.getUint8(i + 2),
              ),
            );
          }
        }
        return colors;
      }

      // 縮排 2 格、「一」、換行、「二」、emoji（兩個位置）、「三」。
      expect(at(2, 3), {red});
      expect(at(4, 5), {red});
      expect(at(5, 7), {green}, reason: '測試字型的 emoji 用排版時的顏色畫');
      expect(at(7, 8), {red});
      image!.dispose();
    });

    testWidgets(
      'pending group identity is deduplicated but a completed group can repaint',
      (tester) async {
        final cache = ParagraphCache();
        final namespace = MeasurementNamespace(
          epoch: LayoutEpoch.initial,
          fingerprint: _fingerprint(),
        );
        final pump = LayoutPump(
          paragraphCache: cache,
          measurementStore: MeasurementStore(),
          namespace: namespace,
        );
        addTearDown(() {
          pump.dispose();
          cache.dispose();
        });
        const key = BlockKey(chapterIndex: 0, blockIndex: 0);
        LayoutTask task(ui.Color color) => LayoutTask(
          block: const ChapterBlock(
            key: key,
            text: 'abcd',
            charRange: ChapterTextRange(0, 4),
            sourceParagraphIndex: 0,
          ),
          epoch: namespace.epoch,
          fingerprint: namespace.fingerprint,
          textStyle: const BlockTextStyle(
            fontSize: 18,
            lineHeight: 1.5,
            letterSpacing: 0,
          ),
          contentWidth: 240,
          textColor: color,
        );
        const black = ui.Color(0xFF000000);
        const green = ui.Color(0xFF244739);
        pump
          ..submit(task(black))
          ..submit(task(green));
        expect(pump.queueDepth, 1);
        expect(await pump.pumpPending(), 1);
        expect(cache.acquireEntry(key, namespace.epoch)?.bakedColor, green);
        pump.submit(task(black));
        await tester.pump(const Duration(milliseconds: 16));
        expect(pump.queueDepth, 0);
        expect(cache.acquireEntry(key, namespace.epoch)?.bakedColor, black);
        pump.submit(task(green));
        pump.invalidateChapter(0);
        expect(pump.queueDepth, 0);
      },
    );

    test('dragging keeps bounded valid work runnable', () async {
      final cache = ParagraphCache();
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
      )..onScrollStateChanged(PumpState.dragging);
      final task = _ownedTask(0, ns);
      pump.submit(task);
      expect(await pump.pumpPending(), 1);
      expect(store.get(ns, task.block.key), isNotNull);
      pump.dispose();
      cache.dispose();
    });

    test('builds paragraph, stores metrics, and emits BlockReady', () async {
      final store = MeasurementStore();
      final cache = ParagraphCache();
      final namespace = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: namespace,
      );
      const key = BlockKey(chapterIndex: 0, blockIndex: 0);
      final ready = expectLater(
        pump.completed,
        emits(isA<BlockReady>().having((event) => event.key, 'key', key)),
      );

      pump.submit(
        LayoutTask(
          block: const ChapterBlock(
            key: key,
            text: '這是一段測試文字。',
            charRange: ChapterTextRange(0, 8),
            sourceParagraphIndex: 0,
          ),
          epoch: LayoutEpoch.initial,
          fingerprint: namespace.fingerprint,
          textStyle: const BlockTextStyle(
            fontSize: 18,
            lineHeight: 1.5,
            letterSpacing: 0,
          ),
          contentWidth: 240,
          textColor: const ui.Color(0xFFEEEEEE),
        ),
      );

      expect(await pump.pumpPending(), 1);
      await ready;
      expect(store.get(namespace, key), isNotNull);
      expect(cache.contains(key, LayoutEpoch.initial), isTrue);
      expect(
        cache.acquireEntry(key, LayoutEpoch.initial)?.bakedColor,
        const ui.Color(0xFFEEEEEE),
        reason: 'pump 必須把 LayoutTask.textColor 烘進快取條目',
      );
      final metrics = store.get(namespace, key)!;
      expect(metrics.lineCount, greaterThan(0));
      pump.dispose();
      cache.dispose();
    });
  });

  group('LayoutPump demand ownership', () {
    test(
      'transferring demand cancels old work before layout and permits re-entry',
      () async {
        final cache = ParagraphCache();
        final store = MeasurementStore();
        final ns = MeasurementNamespace(
          epoch: LayoutEpoch.initial,
          fingerprint: _fingerprint(),
        );
        final pump = LayoutPump(
          paragraphCache: cache,
          measurementStore: store,
          namespace: ns,
        );
        addTearDown(() {
          pump.dispose();
          cache.dispose();
        });
        pump.setDemandRange(8, 12);
        final task = _ownedTask(10, ns);
        pump.submit(task);
        pump.setDemandRange(198, 202);
        expect(pump.queueDepth, 0);
        expect(pump.discardedWorkCount, 1);
        expect(await pump.pumpPending(), 0);
        expect(store.get(ns, task.block.key), isNull);
        pump.setDemandRange(8, 12);
        pump.submit(task);
        expect(await pump.pumpPending(), 1);
        expect(store.get(ns, task.block.key), isNotNull);
      },
    );

    test('overlapping demand preserves useful queued work', () async {
      final cache = ParagraphCache();
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
      );
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      pump.setDemandRange(8, 12);
      pump.submit(_ownedTask(12, ns));
      pump.setDemandRange(9, 13);
      expect(await pump.pumpPending(), 1);
      expect(pump.discardedWorkCount, 0);
    });

    testWidgets('移出視窗丟掉未排的段落，與定位共用的工作則保留', (tester) async {
      final cache = ParagraphCache();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: MeasurementStore(),
        namespace: ns,
      );
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      final completed = <int>[];
      pump.completed.listen((ready) => completed.add(ready.key.chapterIndex));
      pump
        ..submit(_ownedTask(0, ns))
        ..submit(_ownedTask(1, ns, priority: LayoutTaskPriority.anchor))
        ..submit(_ownedTask(1, ns))
        ..submit(_ownedTask(2, ns))
        ..retainViewportLayouts((key) => key.chapterIndex == 2);
      await tester.pumpAndSettle();
      expect(completed, [1, 2]);
    });

    test('foreign namespace is rejected at the owning pump', () async {
      final cache = ParagraphCache();
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
      );
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      pump.submit(
        _ownedTask(
          0,
          MeasurementNamespace(
            epoch: LayoutEpoch.initial,
            fingerprint: _fingerprint(width: 321),
          ),
        ),
      );
      expect(pump.queueDepth, 0);
      expect(await pump.pumpPending(), 0);
    });

    test('demand transfer during dragging does not perform layout', () {
      final cache = ParagraphCache();
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
      )..onScrollStateChanged(PumpState.dragging);
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      pump.submit(_ownedTask(0, ns));
      pump.setDemandRange(10, 12);
      expect(pump.queueDepth, 0);
      expect(pump.discardedWorkCount, 1);
      expect(store.count(ns), 0);
    });

    testWidgets(
      'current demand promotes reusable chapter planning without restart',
      (tester) async {
        final cache = ParagraphCache();
        final store = MeasurementStore();
        final ns = MeasurementNamespace(
          epoch: LayoutEpoch.initial,
          fingerprint: _fingerprint(),
        );
        final pump = LayoutPump(
          paragraphCache: cache,
          measurementStore: store,
          namespace: ns,
          governor: BudgetGovernor(
            ballisticSliceBudget: const Duration(microseconds: 1),
          ),
        )..onScrollStateChanged(PumpState.dragging);
        addTearDown(() {
          pump.dispose();
          cache.dispose();
        });
        pump.setDemandRange(0, 1);

        ChapterBlocks source(int chapter) => ChapterBlocks(
          chapterIndex: chapter,
          title: 'Chapter $chapter',
          displayText: 'abc',
          contentHash: 'source-$chapter',
          blocks: [
            ChapterBlock(
              key: BlockKey(chapterIndex: chapter, blockIndex: 0),
              text: 'abc',
              charRange: const ChapterTextRange(0, 3),
              sourceParagraphIndex: 0,
            ),
          ],
        );

        Future<ChapterBlocks?> plan(int chapter, LayoutTaskPriority priority) =>
            pump.planChapterVisualLines(
              source(chapter),
              maxBlockChars: 40,
              bodyStyle: const BlockTextStyle(
                fontSize: 18,
                lineHeight: 1.5,
                letterSpacing: 0,
              ),
              titleStyle: const BlockTextStyle(
                fontSize: 22,
                lineHeight: 1.5,
                letterSpacing: 0,
                bold: true,
              ),
              contentWidth: 1000,
              cellWidth: null,
              textIndent: 0,
              priority: priority,
            );

        final firstPrefetch = plan(0, LayoutTaskPriority.prefetch);
        final promoted = plan(1, LayoutTaskPriority.prefetch);
        final samePromoted = plan(1, LayoutTaskPriority.anchor);
        expect(identical(promoted, samePromoted), isTrue);
        expect(pump.queueDepth, 2);

        // A 1us dragging budget admits one ChapterWork step per frame.
        // Manual pumping consumes this frame's credit; the next real frame
        // must continue the promoted work instead of returning to the older
        // prefetch task.
        expect(await pump.pumpPending(), 0);
        await tester.pump(const Duration(milliseconds: 16));
        final promotedBlocks = await promoted;
        expect(promotedBlocks, isNotNull);
        expect(promotedBlocks!.chapterIndex, 1);

        pump.invalidateChapter(0);
        expect(await firstPrefetch, isNull);
      },
    );

    testWidgets('章首與章尾共用拖動預算，已交付的文字不因後續排版而改變', (tester) async {
      final cache = ParagraphCache();
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: MeasurementStore(),
        namespace: MeasurementNamespace(
          epoch: LayoutEpoch.initial,
          fingerprint: _fingerprint(),
        ),
        governor: BudgetGovernor(
          ballisticSliceBudget: const Duration(microseconds: 1),
        ),
      )..onScrollStateChanged(PumpState.dragging);
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      const style = BlockTextStyle(
        fontSize: 18,
        lineHeight: 1.5,
        letterSpacing: 0,
      );
      final published = <ChapterBlocks>[];
      Future<ChapterBlocks?> plan(int chapter) => pump.planChapterVisualLines(
        _chapterBlocks(chapter, 4),
        maxBlockChars: 40,
        bodyStyle: style,
        titleStyle: style,
        contentWidth: 1000,
        cellWidth: null,
        textIndent: 0,
        onProgress: published.add,
      );
      final result = plan(0);
      await pump.pumpPending();
      await pump.pumpPending();
      final prefix = published.single;
      expect(prefix.drawableBlockCount, 0);
      expect(prefix.finalBlockCount, isNull);
      expect(() => prefix.layoutIdentity, throwsStateError);
      await tester.pump();
      expect(prefix.drawableBlockCount, 1);
      expect(ReaderTextSelection.bodyOf(prefix), const ChapterTextRange(0, 4));
      final first = prefix.blocks.first;
      await tester.pumpAndSettle();
      expect(await result, same(prefix));
      expect(prefix.blocks.first, same(first));
      expect(prefix.finalBlockCount, 4);
      expect(prefix.drawableBlockCount, 4);
      expect(prefix.layoutIdentity, isNotEmpty);
      expect(published, hasLength(4));

      final cancelled = plan(1);
      await tester.pump();
      await tester.pump();
      final incomplete = published.last;
      expect(incomplete.drawableBlockCount, 1);
      pump.setDemandRange(3, 5);
      expect(await cancelled, isNull);
      await tester.pumpAndSettle();
      expect(incomplete.finalBlockCount, isNull);
      expect(published, hasLength(6));
    });

    test('loading under a still veil uses what the frame has left', () {
      final governor = BudgetGovernor();
      // No vsync samples yet: the period defaults to 120Hz (8333us).
      expect(governor.frameBudgetMicros(PumpState.rebuilding), 6000);
      expect(
        governor.frameBudgetMicros(PumpState.loading),
        AppMotion.readerOpening.loadingFillsFrame ? 6000 : 4000,
      );
    });

    for (final state in [PumpState.dragging, PumpState.ballistic]) {
      test('${state.name}：前面排好的還夠時只補一小片，快追上才用到上限，忙碌時再縮', () {
        final governor = BudgetGovernor();
        expect(governor.frameBudgetMicros(state), 2000);
        expect(governor.frameBudgetMicros(state, urgent: true), 4000);
        governor.recordFrameTimings([
          ui.FrameTiming(
            frameNumber: 1,
            vsyncStart: 0,
            buildStart: 0,
            buildFinish: 4500,
            rasterStart: 4500,
            rasterFinish: 5000,
            rasterFinishWallTime: 5000,
          ),
        ]);
        expect(governor.frameBudgetMicros(state, urgent: true), 2633);
      });
    }

    testWidgets('一章排到夠用就讓出優先，正在跑的那一步也算，還缺的那章先排完', (tester) async {
      final cache = ParagraphCache();
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: MeasurementStore(),
        namespace: MeasurementNamespace(
          epoch: LayoutEpoch.initial,
          fingerprint: _fingerprint(),
        ),
        governor: BudgetGovernor(
          ballisticSliceBudget: const Duration(microseconds: 1),
        ),
      )..onScrollStateChanged(PumpState.dragging);
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      const style = BlockTextStyle(
        fontSize: 18,
        lineHeight: 1.5,
        letterSpacing: 0,
      );
      final finished = <int>[];
      void plan(int chapter, void Function(ChapterBlocks) onProgress) {
        unawaited(
          pump
              .planChapterVisualLines(
                _chapterBlocks(chapter, 4),
                maxBlockChars: 40,
                bodyStyle: style,
                titleStyle: style,
                contentWidth: 1000,
                cellWidth: null,
                textIndent: 0,
                onProgress: onProgress,
              )
              .then((_) => finished.add(chapter)),
        );
      }

      plan(0, (_) => pump.relaxChapterVisualLines(0));
      plan(1, (_) {});
      await tester.pumpAndSettle();
      expect(finished, [1, 0]);
    });

    testWidgets('反向時先交出新方向的段落，原本排在前面的要求仍可接著完成', (tester) async {
      final center = _ready(1, 0);
      final index = DocumentIndex(centerKey: center.key)
        ..admit(center.key, center.metrics);
      final cache = ParagraphCache();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: MeasurementStore(),
        namespace: ns,
      );
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      final order = <int>[];
      pump.completed.listen((ready) => order.add(ready.key.chapterIndex));
      ScrollDemand motion(double step) => ScrollDemand(
        visible: index.window(0, 100),
        step: step,
        remaining: 2000,
        lead: 3000,
        prepareChapter: step > 0 ? 2 : 0,
      );
      pump
        ..scrollDemand = motion(1200)
        ..submit(_ownedTask(2, ns))
        ..submit(_ownedTask(0, ns))
        ..scrollDemand = motion(-1200);
      await tester.pumpAndSettle();
      expect(order, [0, 2]);
    });

    testWidgets('repeated awaits cannot mint a second frame budget', (
      tester,
    ) async {
      final cache = ParagraphCache();
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: store,
        namespace: ns,
        governor: BudgetGovernor(
          ballisticSliceBudget: const Duration(microseconds: 1),
        ),
      )..onScrollStateChanged(PumpState.dragging);
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      pump.submit(_ownedTask(0, ns));
      pump.submit(_ownedTask(1, ns));
      expect(await pump.pumpPending(), 1);
      expect(await pump.pumpPending(), 0);
      expect(await pump.pumpPending(), 0);
      expect(store.count(ns), 1);
      await tester.pump(const Duration(milliseconds: 16));
      expect(store.count(ns), 2);
    });

    testWidgets(
      'queued visual probes share demand cancellation with drawable work',
      (tester) async {
        final cache = ParagraphCache();
        final store = MeasurementStore();
        final ns = MeasurementNamespace(
          epoch: LayoutEpoch.initial,
          fingerprint: _fingerprint(),
        );
        final pump = LayoutPump(
          paragraphCache: cache,
          measurementStore: store,
          namespace: ns,
        );
        addTearDown(() {
          pump.dispose();
          cache.dispose();
        });
        pump.setDemandRange(0, 2);
        final source = ChapterBlocks(
          chapterIndex: 0,
          title: 'Chapter',
          displayText: 'A long paragraph ' * 100,
          contentHash: 'source',
          blocks: [
            ChapterBlock(
              key: const BlockKey(chapterIndex: 0, blockIndex: 0),
              text: 'A long paragraph ' * 100,
              charRange: ChapterTextRange(
                0,
                ('A long paragraph ' * 100).length,
              ),
              sourceParagraphIndex: 0,
            ),
          ],
        );
        final preparation = pump.planChapterVisualLines(
          source,
          maxBlockChars: 40,
          bodyStyle: const BlockTextStyle(
            fontSize: 18,
            lineHeight: 1.5,
            letterSpacing: 0,
          ),
          titleStyle: const BlockTextStyle(
            fontSize: 22,
            lineHeight: 1.5,
            letterSpacing: 0,
            bold: true,
          ),
          contentWidth: 200,
          cellWidth: null,
          textIndent: 0,
        );
        pump.submit(_ownedTask(1, ns));
        expect(pump.queueDepth, 2);
        pump.setDemandRange(10, 12);
        expect(await preparation, isNull);
        expect(pump.queueDepth, 0);
        expect(pump.discardedWorkCount, 2);
        await tester.pump(const Duration(milliseconds: 16));
        expect(store.count(ns), 0);
      },
    );
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  // 4 個句子（各 14 個 CJK 字 + 句號）+ 1 個含 surrogate pair 的片段
  // （不以句號結尾之外的標點）+ 4 個句子。刻意選一個會讓 Skia 換行落在
  // 「非句界」字元上的內容寬度，確保測試涵蓋句中切、代理對旁切、
  // 跨段落中段等情境，而不是只切在天然斷句處。
  const sentenceBody = '夜讀好書真愉快今晚月色真美麗啊'; // 14 CJK chars
  String paragraphText0() {
    final buffer = StringBuffer();
    for (var i = 0; i < 4; i += 1) {
      buffer.write(sentenceBody);
      buffer.write('。');
    }
    buffer.write('驚喜😀連連。'); // 60..67：含 surrogate pair 的片段
    for (var i = 0; i < 4; i += 1) {
      buffer.write(sentenceBody);
      buffer.write('。');
    }
    return buffer.toString();
  }

  final paragraphText = paragraphText0();

  const fontSize = 20.0;
  const contentWidth = fontSize * 6.3; // 非整數行寬比例，避免巧合對齊句界
  const trailingSpacing = 3.0;
  const textStyle = BlockTextStyle(
    fontSize: fontSize,
    lineHeight: 1.5,
    letterSpacing: 0,
  );

  StyleFingerprint fingerprint() => StyleFingerprint(
    contentWidth: contentWidth,
    fontSize: fontSize,
    lineHeight: 1.5,
    letterSpacing: 0,
    paragraphSpacing: 1,
    textIndent: 0,
    bold: false,
    textScaleFactor: 1,
    fontFamilySignature: 'system',
    platformFontSignature: 'test',
  );

  /// 依 [cutPoints]（段落內部切點，須為合法 UTF-16 邊界）手動切出一組
  /// ChapterBlock；不經 TextPreprocessor，讓測試能精準控制切點落於句中／
  /// 行中／代理對旁，不受 `_splitParagraph` 內部啟發式牽動。
  List<ChapterBlock> manualSplit(List<int> cutPoints) {
    final offsets = <int>[0, ...cutPoints, paragraphText.length];
    return <ChapterBlock>[
      for (var i = 0; i < offsets.length - 1; i += 1)
        ChapterBlock(
          key: BlockKey(chapterIndex: 0, blockIndex: i),
          text: paragraphText.substring(offsets[i], offsets[i + 1]),
          charRange: ChapterTextRange(offsets[i], offsets[i + 1]),
          sourceParagraphIndex: 0,
          isContinuation: i > 0,
        ),
    ];
  }

  LayoutTask taskFor(List<ChapterBlock> group, StyleFingerprint fp) {
    return LayoutTask(
      block: group.first,
      continuationBlocks: group.skip(1).toList(growable: false),
      epoch: LayoutEpoch.initial,
      fingerprint: fp,
      textStyle: textStyle,
      contentWidth: contentWidth,
      trailingSpacing: trailingSpacing,
    );
  }

  double? lineTopForOffset(ui.Paragraph paragraph, int offset, int length) {
    if (length <= 0) return 0.0;
    final safe = offset.clamp(0, length).toInt();
    final start = safe >= length ? length - 1 : safe;
    final boxes = paragraph.getBoxesForRange(start, start + 1);
    if (boxes.isEmpty) return null;
    return boxes.first.top;
  }

  /// 黑箱重現 ReaderTextView._visualPositionForChar 的世界座標換算：
  /// 只用 ParagraphCache／MeasurementStore 的公開介面，找出 [chapterOffset]
  /// 視覺上真正落在 group 哪個 block 的 Y 窗、以及該窗內的 local top，
  /// 再累加前面 block 的高度得到世界座標。
  double worldYForOffset({
    required List<ChapterBlock> group,
    required ParagraphCache cache,
    required MeasurementStore store,
    required MeasurementNamespace namespace,
    required int chapterOffset,
  }) {
    final head = group.first;
    final headEntry = cache.acquireEntry(head.key, LayoutEpoch.initial)!;
    final paragraph = headEntry.paragraph;
    final totalLength = group.fold<int>(0, (sum, b) => sum + b.text.length);
    final localOffset = chapterOffset - head.charRange.start;
    final paragraphY =
        lineTopForOffset(paragraph, localOffset, totalLength) ?? 0.0;

    var owningIndex = 0;
    var owningLocalTop = headEntry.localTop;
    for (var i = 0; i < group.length; i += 1) {
      final entry = cache.acquireEntry(group[i].key, LayoutEpoch.initial)!;
      if (entry.localTop <= paragraphY + 0.001) {
        owningIndex = i;
        owningLocalTop = entry.localTop;
      } else {
        break;
      }
    }
    var worldTop = 0.0;
    for (var i = 0; i < owningIndex; i += 1) {
      worldTop += store.get(namespace, group[i].key)!.height;
    }
    return worldTop + (paragraphY - owningLocalTop);
  }

  ({
    ui.Paragraph paragraph,
    ParagraphCache cache,
    MeasurementStore store,
    MeasurementNamespace namespace,
  })
  runSegmentation(List<ChapterBlock> group) {
    final store = MeasurementStore();
    final cache = ParagraphCache();
    final fp = fingerprint();
    final namespace = MeasurementNamespace(
      epoch: LayoutEpoch.initial,
      fingerprint: fp,
    );
    final pump = LayoutPump(
      paragraphCache: cache,
      measurementStore: store,
      namespace: namespace,
    );
    pump.submit(taskFor(group, fp));
    // 整個 group 必須在同一次 pumpPending 完成（連續排版是一次 layout()）。
    expect(pump.pumpPending(), completion(1));
    final paragraph = cache
        .acquireEntry(group.first.key, LayoutEpoch.initial)!
        .paragraph;
    pump.dispose();
    return (
      paragraph: paragraph,
      cache: cache,
      store: store,
      namespace: namespace,
    );
  }

  group('連續段落排版：block 切法不得產生額外硬換行', () {
    late ui.Paragraph reference;
    late List<double> referenceLineTops;

    setUpAll(() {
      final result = runSegmentation(manualSplit(const <int>[]));
      reference = result.paragraph;
      referenceLineTops = [
        for (final line in reference.computeLineMetrics())
          line.baseline - line.ascent,
      ];
    });

    test('測試內容寬度確實讓至少一個切點落在行中（非行首）', () {
      // 取這條測試會用到的其中一個切點（68，緊接 surrogate pair 之後）
      // 驗證它落在某一行的內部，而不是巧合對在行首——否則後面的比較就
      // 測不到「行中切」這個情境。
      var offset = 0;
      var foundMidLine = false;
      for (var i = 0; i < referenceLineTops.length; i += 1) {
        final line = reference.getLineBoundary(ui.TextPosition(offset: offset));
        if (68 > line.start && 68 < line.end) foundMidLine = true;
        offset = line.end;
        if (offset >= paragraphText.length) break;
      }
      expect(foundMidLine, isTrue, reason: '切點 68 應落在某一行中間，才能驗證人工邊界不產生硬換行');
    });

    final segmentations = <String, List<int>>{
      '句界對齊切法（4 塊）': const <int>[32, 71, 103],
      '句中＋代理對旁混合切法（3 塊）': const <int>[55, 68],
      '細切法（6 塊，含多個非句界切點）': const <int>[20, 42, 68, 95, 115],
    };

    for (final entry in segmentations.entries) {
      test('${entry.key}：斷行、總高度與逐行 UTF-16 range 與連續排版完全一致', () {
        final group = manualSplit(entry.value);
        final result = runSegmentation(group);

        // 斷行數與逐行 UTF-16 range 必須逐一相同：human-invisible 的
        // block 邊界不能讓 Skia 多斷或少斷一行。
        expect(
          result.paragraph.numberOfLines,
          reference.numberOfLines,
          reason: '${entry.key}：line count 必須與連續排版一致',
        );
        var refOffset = 0;
        var segOffset = 0;
        for (var i = 0; i < reference.numberOfLines; i += 1) {
          final refLine = reference.getLineBoundary(
            ui.TextPosition(offset: refOffset),
          );
          final segLine = result.paragraph.getLineBoundary(
            ui.TextPosition(offset: segOffset),
          );
          expect(
            segLine.start,
            refLine.start,
            reason: '${entry.key}：第 $i 行起點必須相同',
          );
          expect(segLine.end, refLine.end, reason: '${entry.key}：第 $i 行終點必須相同');
          refOffset = refLine.end;
          segOffset = segLine.end;
        }

        // 總高度：group 內每塊 BlockMetrics.height 加總，必須等於連續排版
        // 的 paragraph.height + trailingSpacing（人工邊界不得新增／遺漏
        // 高度；只有 group 真正最後一塊計入 trailingSpacing）。
        var totalHeight = 0.0;
        var totalLineCount = 0;
        for (var i = 0; i < group.length; i += 1) {
          final metrics = result.store.get(result.namespace, group[i].key)!;
          totalHeight += metrics.height;
          totalLineCount += metrics.lineCount;
        }
        expect(
          totalHeight,
          closeTo(reference.height + trailingSpacing, 0.01),
          reason: '${entry.key}：總高度必須等於連續排版 + trailingSpacing',
        );
        expect(
          totalLineCount,
          reference.numberOfLines,
          reason: '${entry.key}：各切塊 lineCount 加總必須等於連續排版行數',
        );

        // charOffset → 世界座標：涵蓋段落中段、每個人工切點前後、句中切點
        // 與 surrogate pair 緊鄰處，逐一與連續排版比較。
        // 排除落在 low surrogate 上的探測點——查詢單一 code unit 的
        // getBoxesForRange 在那裡沒有意義（不是合法的字元起點）。
        bool isLowSurrogateStart(int offset) {
          if (offset < 0 || offset >= paragraphText.length) return false;
          final unit = paragraphText.codeUnitAt(offset);
          return unit >= 0xDC00 && unit <= 0xDFFF;
        }

        final probeOffsets = <int>{
          10,
          65,
          68,
          75,
          paragraphText.length - 5,
          for (final cut in entry.value) ...[
            (cut - 1).clamp(0, paragraphText.length - 1),
            cut.clamp(0, paragraphText.length - 1),
          ],
        }..removeWhere(isLowSurrogateStart);
        for (final offset in probeOffsets) {
          final refY = lineTopForOffset(
            reference,
            offset,
            paragraphText.length,
          )!;
          final segY = worldYForOffset(
            group: group,
            cache: result.cache,
            store: result.store,
            namespace: result.namespace,
            chapterOffset: offset,
          );
          expect(
            segY,
            closeTo(refY, 0.01),
            reason: '${entry.key}：charOffset=$offset 的世界 Y 必須與連續排版一致',
          );
        }

        result.cache.dispose();
      });
    }

    test('同一行落兩個切點：中間切塊 own height 合法為 0，不得頂到整像素造成總高度偏移', () {
      // 找一條至少有 3 個字元、且不是最後一行的行，把兩個切點都放進同一
      // 行——這是唯一會讓中間切塊的「own height」真正為 0 的情境（見
      // layout_pump.dart _groupSplitYs／_metricsFromSplitYs：兩個切點的
      // line-top 相同時，中間切塊的視窗寬度就是 0）。
      ui.TextRange? targetLine;
      var offset = 0;
      while (offset < paragraphText.length) {
        final boundary = reference.getLineBoundary(
          ui.TextPosition(offset: offset),
        );
        if (boundary.end - boundary.start >= 3 &&
            boundary.end < paragraphText.length) {
          targetLine = boundary;
          break;
        }
        offset = boundary.end;
      }
      expect(targetLine, isNotNull, reason: 'fixture 需要至少一行有 3+ 字元且非最後一行');
      final line = targetLine!;
      final cut1 = line.start + 1;
      final cut2 = line.start + 2;

      final group = manualSplit(<int>[cut1, cut2]);
      final result = runSegmentation(group);

      // 中間切塊（block 1）own height 必須合法為極小正值（BlockMetrics
      // 要求 height > 0），不得像過去的 bug 那樣被頂成一整個 pixel。
      final midMetrics = result.store.get(result.namespace, group[1].key)!;
      expect(midMetrics.height, greaterThan(0));
      expect(
        midMetrics.height,
        lessThan(0.01),
        reason: '同一行多切點的中間切塊視覺上不佔任何高度，不得累積人工像素',
      );
      expect(midMetrics.lineCount, 0);

      // 總高度仍必須等於連續排版 + trailingSpacing——不因中間切塊的極小
      // floor 值而系統性偏移；容差遠低於既有測試的 0.01，確保沒有整像素
      // 被誤加進去。
      var totalHeight = 0.0;
      for (final block in group) {
        totalHeight += result.store.get(result.namespace, block.key)!.height;
      }
      expect(totalHeight, closeTo(reference.height + trailingSpacing, 0.001));

      // 切點之後的世界座標仍須與連續排版一致，不因中間切塊的極小 floor
      // 累積偏移量。
      final probeOffset = (line.end + 2).clamp(0, paragraphText.length - 1);
      final refY = lineTopForOffset(
        reference,
        probeOffset,
        paragraphText.length,
      )!;
      final segY = worldYForOffset(
        group: group,
        cache: result.cache,
        store: result.store,
        namespace: result.namespace,
        chapterOffset: probeOffset,
      );
      expect(segY, closeTo(refY, 0.01));

      result.cache.dispose();
    });
  });

  group('DocumentIndex', () {
    test('maps offsets to exact admitted block extents across center', () {
      final index =
          DocumentIndex(
            centerKey: const BlockKey(chapterIndex: 1, blockIndex: 0),
          )..admitAll({
            const BlockKey(chapterIndex: 0, blockIndex: 0): const BlockMetrics(
              height: 100,
              lineCount: 3,
            ),
            const BlockKey(chapterIndex: 0, blockIndex: 1): const BlockMetrics(
              height: 50,
              lineCount: 2,
            ),
            const BlockKey(chapterIndex: 1, blockIndex: 0): const BlockMetrics(
              height: 80,
              lineCount: 2,
            ),
            const BlockKey(chapterIndex: 1, blockIndex: 1): const BlockMetrics(
              height: 60,
              lineCount: 2,
            ),
          });

      expect(index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 1)), -50);
      expect(index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 0)), -150);
      expect(index.blockAtOffset(-1)?.blockIndex, 1);
      expect(index.blockAtOffset(-50)?.blockIndex, 1);
      expect(index.blockAtOffset(-51)?.blockIndex, 0);
      expect(
        index.blockAtOffset(0),
        const BlockKey(chapterIndex: 1, blockIndex: 0),
      );
      expect(
        index.blockAtOffset(80),
        const BlockKey(chapterIndex: 1, blockIndex: 1),
      );
      expect(index.chapterExtent(0), 150);
    });

    test('incremental edge admits match a bulk rebuild exactly', () {
      const center = BlockKey(chapterIndex: 2, blockIndex: 3);
      final metrics = <BlockKey, BlockMetrics>{};
      var height = 10.0;
      for (var chapter = 0; chapter < 5; chapter += 1) {
        for (var block = 0; block < 7; block += 1) {
          metrics[BlockKey(chapterIndex: chapter, blockIndex: block)] =
              BlockMetrics(height: height, lineCount: 1);
          height += 3.5;
        }
      }
      final sorted = metrics.keys.toList()..sort();
      final centerPos = sorted.indexOf(center);

      final incremental = DocumentIndex(centerKey: center);
      incremental.admit(center, metrics[center]!);
      // 由 center 向兩側交錯放行（I2 的實際運轉方式）。
      var forward = centerPos + 1;
      var backward = centerPos - 1;
      while (forward < sorted.length || backward >= 0) {
        if (forward < sorted.length) {
          incremental.admit(sorted[forward], metrics[sorted[forward]]!);
          forward += 1;
        }
        if (backward >= 0) {
          incremental.admit(sorted[backward], metrics[sorted[backward]]!);
          backward -= 1;
        }
      }

      final bulk = DocumentIndex(centerKey: center)..admitAll(metrics);
      expect(incremental.admittedCount, bulk.admittedCount);
      expect(incremental.beforeExtent, closeTo(bulk.beforeExtent, 1e-6));
      expect(incremental.afterExtent, closeTo(bulk.afterExtent, 1e-6));
      expect(incremental.keys.toList(), bulk.keys.toList());
      expect(incremental.keys.toList(), sorted);
      for (final key in sorted) {
        expect(incremental.topOf(key), closeTo(bulk.topOf(key)!, 1e-6));
        expect(incremental.bottomOf(key), closeTo(bulk.bottomOf(key)!, 1e-6));
      }
      expect(incremental.backwardEdgeKey, sorted.first);
      expect(incremental.forwardEdgeKey, sorted.last);
      for (var chapter = 0; chapter < 5; chapter += 1) {
        expect(
          incremental.chapterExtent(chapter),
          closeTo(bulk.chapterExtent(chapter), 1e-6),
        );
      }
    });

    test('keysInRange returns exactly the intersecting blocks in order', () {
      const center = BlockKey(chapterIndex: 1, blockIndex: 0);
      final index = DocumentIndex(centerKey: center)
        ..admitAll({
          for (var i = 0; i < 4; i += 1)
            BlockKey(chapterIndex: 0, blockIndex: i): const BlockMetrics(
              height: 25,
              lineCount: 1,
            ),
          for (var i = 0; i < 4; i += 1)
            BlockKey(chapterIndex: 1, blockIndex: i): const BlockMetrics(
              height: 25,
              lineCount: 1,
            ),
        });
      // 文檔佔據 [-100, 100)，每塊 25px。
      List<BlockKey> naive(double top, double bottom) {
        if (bottom <= top) return const <BlockKey>[]; // 空區間 → 空（契約）
        return index.keys.where((key) {
          final blockTop = index.topOf(key)!;
          return blockTop + 25 > top && blockTop < bottom;
        }).toList();
      }

      final ranges = <(double, double)>[
        (-100, 100),
        (-60, 60),
        (-25, 25),
        (-1, 1),
        (0, 50),
        (-50, 0),
        (-200, -99),
        (99, 200),
        (-300, -150),
        (150, 300),
        (10, 10),
      ];
      for (final (top, bottom) in ranges) {
        expect(
          index.keysInRange(top, bottom),
          naive(top, bottom),
          reason: 'range [$top, $bottom)',
        );
        final current = index.window(top, bottom);
        for (final (from, to) in ranges) {
          final old = naive(from, to);
          expect(
            current.outside(index.window(from, to)),
            naive(top, bottom).where((key) => !old.contains(key)),
            reason: '[$from, $to) → [$top, $bottom)',
          );
        }
      }
    });

    test('前後接上新章時原區塊不移位，撤銷章節才讓舊範圍失效', () {
      const center = BlockKey(chapterIndex: 1, blockIndex: 0);
      const before = BlockKey(chapterIndex: 0, blockIndex: 0);
      const after = BlockKey(chapterIndex: 2, blockIndex: 0);
      const metrics = BlockMetrics(height: 25, lineCount: 1);
      final index = DocumentIndex(centerKey: center)..admit(center, metrics);
      final old = index.window(-100, 100);
      index
        ..admit(before, metrics)
        ..admit(after, metrics);
      final expanded = index.window(-100, 100);
      expect(expanded.outside(old), [before, after]);
      expect(old.outside(expanded), isEmpty);
      index.invalidateChapter(0);
      expect(expanded.isCurrent, isFalse);
      expect(index.keysInRange(-100, 100), [center, after]);
    });

    test('chapterRange spans both sides when the chapter crosses center', () {
      const center = BlockKey(chapterIndex: 1, blockIndex: 2);
      final index = DocumentIndex(centerKey: center)
        ..admitAll({
          const BlockKey(chapterIndex: 0, blockIndex: 0): const BlockMetrics(
            height: 40,
            lineCount: 1,
          ),
          for (var i = 0; i < 4; i += 1)
            BlockKey(chapterIndex: 1, blockIndex: i): const BlockMetrics(
              height: 30,
              lineCount: 1,
            ),
          const BlockKey(chapterIndex: 2, blockIndex: 0): const BlockMetrics(
            height: 50,
            lineCount: 1,
          ),
        });
      // before: ch0b0(-100..-60) ch1b0(-60..-30) ch1b1(-30..0)
      // after: ch1b2(0..30) ch1b3(30..60) ch2b0(60..110)
      final range = index.chapterRange(1)!;
      expect(range.top, closeTo(-60, 1e-9));
      expect(range.bottom, closeTo(60, 1e-9));
      expect(index.chapterExtent(1), closeTo(120, 1e-9));
      expect(index.chapterRange(0)!.top, closeTo(-100, 1e-9));
      expect(index.chapterRange(0)!.bottom, closeTo(-60, 1e-9));
      expect(index.chapterRange(2)!.top, closeTo(60, 1e-9));
      expect(index.chapterRange(2)!.bottom, closeTo(110, 1e-9));
      expect(index.chapterRange(3), isNull);
    });

    test('invalidateChapter drops only that chapter\'s admitted keys and bumps resetGeneration', () {
      final index =
          DocumentIndex(
            centerKey: const BlockKey(chapterIndex: 1, blockIndex: 0),
          )..admitAll({
            const BlockKey(chapterIndex: 0, blockIndex: 0): const BlockMetrics(
              height: 40,
              lineCount: 1,
            ),
            const BlockKey(chapterIndex: 0, blockIndex: 1): const BlockMetrics(
              height: 30,
              lineCount: 1,
            ),
            const BlockKey(chapterIndex: 1, blockIndex: 0): const BlockMetrics(
              height: 80,
              lineCount: 2,
            ),
            const BlockKey(chapterIndex: 2, blockIndex: 0): const BlockMetrics(
              height: 50,
              lineCount: 1,
            ),
          });
      final generationBefore = index.resetGeneration;

      final changed = index.invalidateChapter(0);

      expect(changed, isTrue);
      expect(
        index.metricsFor(const BlockKey(chapterIndex: 0, blockIndex: 0)),
        isNull,
      );
      expect(
        index.metricsFor(const BlockKey(chapterIndex: 0, blockIndex: 1)),
        isNull,
      );
      expect(
        index.metricsFor(const BlockKey(chapterIndex: 1, blockIndex: 0)),
        isNotNull,
        reason: '未被 invalidate 的章節不得受影響',
      );
      expect(
        index.metricsFor(const BlockKey(chapterIndex: 2, blockIndex: 0)),
        isNotNull,
      );
      expect(index.beforeExtent, 0);
      expect(index.chapterExtent(0), 0);
      expect(
        index.resetGeneration,
        generationBefore + 1,
        reason: 'index→key 映射位移，sliver 需要以 resetGeneration 強制整批重建',
      );

      // 沒有殘留 key 時應是 no-op，不做多餘的 rebuild／revision bump。
      expect(index.invalidateChapter(0), isFalse);
      expect(index.resetGeneration, generationBefore + 1);
    });
  });

  group('MeasurementStore', () {
    test('invalidates only the changed chapter for content updates', () {
      final store = MeasurementStore();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(width: 320),
      );
      final key0 = const BlockKey(chapterIndex: 0, blockIndex: 0);
      final key1 = const BlockKey(chapterIndex: 1, blockIndex: 0);
      store
        ..put(ns, key0, const BlockMetrics(height: 10, lineCount: 1))
        ..put(ns, key1, const BlockMetrics(height: 20, lineCount: 1))
        ..invalidateChapter(0);

      expect(store.get(ns, key0), isNull);
      expect(store.get(ns, key1), isNotNull);
    });
  });

  group('AdmissionController', () {
    test('連續短章也只多接緊鄰的一個章尾', () {
      final index = DocumentIndex(centerKey: _ready(2, 0).key);
      final admission = AdmissionController(documentIndex: index)
        ..reset(epoch: LayoutEpoch.initial, chapterCount: 3)
        ..registerChapter(_chapterBlocks(0, 1))
        ..registerChapter(_chapterBlocks(1, 1))
        ..registerChapter(_chapterBlocks(2, 1))
        ..offer(_ready(2, 0));
      addTearDown(admission.dispose);
      bool needsTail() =>
          admission.needsBackward(index.window(10, 100), 10, -500);
      expect(needsTail(), isTrue);
      admission.offer(_ready(1, 0));
      expect(needsTail(), isFalse);
    });

    test('長度未定的章節只接連續的段落，不能越過章尾或誤認已到書尾', () {
      final index = DocumentIndex(centerKey: _ready(0, 0).key);
      final admission = AdmissionController(documentIndex: index)
        ..reset(epoch: LayoutEpoch.initial, chapterCount: 3)
        ..registerChapter(_chapterBlocks(0, 1))
        ..registerChapter(_chapterBlocks(2, 1))
        ..offer(_ready(0, 0))
        ..offer(_ready(2, 0))
        ..offer(_ready(1, 1));
      addTearDown(admission.dispose);
      expect(index.admittedCount, 1);
      admission.offer(_ready(1, 0));
      expect(index.admittedCount, 3);
      expect(admission.nextForwardKey, _ready(1, 2).key);
      expect(admission.atForwardBookBoundary, isFalse);
      admission.registerChapter(_chapterBlocks(1, 2));
      expect(index.admittedCount, 4);
      expect(admission.atForwardBookBoundary, isTrue);
    });

    test('反向跨章等到前章最後一段接上，不能把先排出的章首當成章尾', () {
      final index = DocumentIndex(centerKey: _ready(1, 0).key);
      final admission = AdmissionController(documentIndex: index)
        ..reset(epoch: LayoutEpoch.initial, chapterCount: 2)
        ..registerChapter(_chapterBlocks(1, 1))
        ..offer(_ready(1, 0))
        ..offer(_ready(0, 0))
        ..offer(_ready(0, 1));
      addTearDown(admission.dispose);
      expect(admission.nextBackwardKey, isNull);
      expect(index.beforeCount, 0);
      admission.registerChapter(_chapterBlocks(0, 3));
      expect(admission.nextBackwardKey, _ready(0, 2).key);
      expect(index.beforeCount, 0);
      admission.offer(_ready(0, 2));
      expect(index.beforeCount, 3);
      expect(index.topOf(_ready(1, 0).key), 0);
      expect(admission.atBackwardBookBoundary, isTrue);
    });

    test('holds out-of-order ready blocks until both sides are contiguous', () {
      final index = DocumentIndex(
        centerKey: const BlockKey(chapterIndex: 0, blockIndex: 1),
      );
      final admission = AdmissionController(documentIndex: index)
        ..reset(epoch: LayoutEpoch.initial, chapterCount: 2)
        ..registerChapter(_chapterBlocks(0, 3))
        ..registerChapter(_chapterBlocks(1, 1));
      addTearDown(admission.dispose);

      admission.offer(_ready(1, 0));
      expect(index.admittedCount, 0);

      admission.offer(_ready(0, 1));
      expect(index.keys, <BlockKey>[
        const BlockKey(chapterIndex: 0, blockIndex: 1),
      ]);

      admission.offer(_ready(0, 2));
      expect(index.keys, <BlockKey>[
        const BlockKey(chapterIndex: 0, blockIndex: 1),
        const BlockKey(chapterIndex: 0, blockIndex: 2),
        const BlockKey(chapterIndex: 1, blockIndex: 0),
      ]);

      admission.offer(_ready(0, 0));
      expect(index.admittedCount, 4);
    });

    test(
      'admits a late exact edge block without moving existing coordinates',
      () {
        final index = DocumentIndex(
          centerKey: const BlockKey(chapterIndex: 0, blockIndex: 0),
        );
        final admission = AdmissionController(documentIndex: index)
          ..reset(epoch: LayoutEpoch.initial, chapterCount: 1)
          ..registerChapter(_chapterBlocks(0, 2))
          ..offer(_ready(0, 0));
        addTearDown(admission.dispose);

        final originalTop = index.topOf(
          const BlockKey(chapterIndex: 0, blockIndex: 0),
        );
        admission.offer(_ready(0, 1));

        expect(index.admittedCount, 2);
        expect(
          index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 0)),
          originalTop,
        );
        expect(
          index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 1)),
          100,
        );
      },
    );

    test('admits a late exact backward edge without moving the center', () {
      final index = DocumentIndex(
        centerKey: const BlockKey(chapterIndex: 0, blockIndex: 1),
      );
      final admission = AdmissionController(documentIndex: index)
        ..reset(epoch: LayoutEpoch.initial, chapterCount: 1)
        ..registerChapter(_chapterBlocks(0, 3))
        ..offer(_ready(0, 1));
      addTearDown(admission.dispose);

      admission.offer(_ready(0, 0));

      expect(index.admittedCount, 2);
      expect(index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 1)), 0);
      expect(index.topOf(const BlockKey(chapterIndex: 0, blockIndex: 0)), -100);
    });

    test('invalidateChapter（連同 DocumentIndex）讓舊 segmentation 重新載入後'
        '不與新高度混疊——重現章節 evicted／invalidated 後 maxBlockChars '
        '改變的實際路徑', () {
      final index = DocumentIndex(
        centerKey: const BlockKey(chapterIndex: 0, blockIndex: 0),
      );
      final admission = AdmissionController(documentIndex: index)
        ..reset(epoch: LayoutEpoch.initial, chapterCount: 1)
        ..registerChapter(_chapterBlocks(0, 3)); // 舊 segmentation：3 塊
      addTearDown(admission.dispose);

      admission
        ..offer(_ready(0, 0))
        ..offer(_ready(0, 1))
        ..offer(_ready(0, 2));
      expect(index.admittedCount, 3);
      expect(index.chapterExtent(0), 300); // _ready 固定 height: 100

      // 章節 evicted／invalidated：與 ReaderTextView._onChapterEvent
      // 同款兩步——DocumentIndex 丟棄已放行座標，AdmissionController 丟棄
      // 記住的舊章節形狀與尚未 admit 的殘留 pending。
      final indexChanged = index.invalidateChapter(0);
      admission.invalidateChapter(0);
      expect(indexChanged, isTrue);
      expect(index.admittedCount, 0);

      // 重新載入：maxBlockChars 變大，chapter 0 只剩 1 塊。
      admission.registerChapter(_chapterBlocks(0, 1));
      admission.offer(
        BlockReady(
          key: const BlockKey(chapterIndex: 0, blockIndex: 0),
          epoch: LayoutEpoch.initial,
          metrics: const BlockMetrics(height: 42, lineCount: 5),
        ),
      );

      // 只有新 segmentation 的高度，沒有舊切法遺留的 blockIndex 1/2。
      expect(index.admittedCount, 1);
      expect(index.chapterExtent(0), 42);
    });
  });

  group('ChapterPlanDiskCache', () {
    final text = ChapterText(
      id: 3,
      title: '第三章',
      paragraphs: const ['第一段文字很長', '第二段文字也很長的內容'],
      displayText: '第三章\n\n第一段文字很長\n\n第二段文字也很長的內容',
      contentHash: 'content-3',
    );
    ChapterBlock block(
      int index,
      int start,
      int end, {
      required int paragraph,
      bool isTitle = false,
      bool continuation = false,
      List<int> breaks = const <int>[],
      List<LineSpacer> spacers = const <LineSpacer>[],
    }) => ChapterBlock(
      key: BlockKey(chapterIndex: 3, blockIndex: index),
      text: (isTitle ? text.title : text.displayText).substring(start, end),
      charRange: ChapterTextRange(start, end),
      sourceParagraphIndex: paragraph,
      isTitle: isTitle,
      isContinuation: continuation,
      layoutBreakBefore: continuation,
      visualLineBreakOffsets: breaks,
      visualLineSpacers: spacers,
    );
    // Line breaks are relative to each block's own text, and the later
    // blocks start well past offset 0 of the chapter.
    final blocks = ChapterBlocks(
      chapterIndex: 3,
      title: text.title,
      displayText: text.displayText,
      contentHash: text.contentHash,
      blocks: [
        block(0, 0, 3, paragraph: -1, isTitle: true),
        block(
          1,
          5,
          12,
          paragraph: 0,
          breaks: const [4],
          spacers: const [LineSpacer(2, 5), LineSpacer(5, 2.5)],
        ),
        block(2, 14, 20, paragraph: 1, breaks: const [3]),
        block(3, 20, 25, paragraph: 1, continuation: true, breaks: const [2]),
      ],
    );

    Future<Directory> tempDir() async {
      final temp = await Directory.systemTemp.createTemp('reader_plans_');
      addTearDown(() => temp.delete(recursive: true));
      return temp;
    }

    test('舊計畫沿用換行和補白，拆分後重編後續區塊，重讀不再切分', () async {
      final cache = ChapterPlanDiskCache(
        baseDirectory: await tempDir(),
        buildSignature: '1.0.0+1',
      );
      var source = ChapterBlocks(
        chapterIndex: 3,
        title: text.title,
        displayText: text.displayText,
        contentHash: text.contentHash,
        blocks: [
          blocks.blocks.first,
          block(
            1,
            5,
            12,
            paragraph: 0,
            breaks: const [1, 2, 3, 4, 6],
            spacers: const [LineSpacer(5, 2.5)],
          ),
          ...blocks.blocks.skip(2),
        ],
      );
      for (var i = 0; i < 2; i++) {
        await cache.write(
          bookUrl: 'book://plans',
          fingerprint: _fingerprint(),
          blocks: source,
        );
        source = (await cache.read(
          bookUrl: 'book://plans',
          fingerprint: _fingerprint(),
          text: text,
        ))!;
        expect(source.blocks.map((b) => b.blockIndex), [0, 1, 2, 3, 4]);
        expect(source.blocks[1].visualLineBreakOffsets, [1, 2, 3]);
        expect(source.blocks[2].visualLineBreakOffsets, [2]);
        expect(source.blocks[2].visualLineSpacers, [const LineSpacer(1, 2.5)]);
        expect(source.blocks[2].charRange, const ChapterTextRange(9, 12));
        expect(source.blocks[3].text, blocks.blocks[2].text);
      }
    });

    test('round-trips the exact segmentation for identical content', () async {
      final cache = ChapterPlanDiskCache(
        baseDirectory: await tempDir(),
        buildSignature: '1.0.0+1',
      );
      final fingerprint = _fingerprint();
      await cache.write(
        bookUrl: 'book://plans',
        fingerprint: fingerprint,
        blocks: blocks,
      );
      final restored = await cache.read(
        bookUrl: 'book://plans',
        fingerprint: fingerprint,
        text: text,
      );
      expect(restored, isNotNull);
      expect(restored!.layoutIdentity, blocks.layoutIdentity);
      expect(restored.blocks.map((block) => block.text), [
        for (final block in blocks.blocks) block.text,
      ]);
      // The drawable paragraph accepts the restored line breaks.
      for (final group in restored.paragraphGroups()) {
        ParagraphTextMap.forBlocks(group, indentLength: 0);
      }
    });

    testWidgets('round-trips a plan produced by the real line planner', (
      tester,
    ) async {
      final paragraphs = [
        for (var i = 0; i < 3; i += 1) '第$i段，夜深人靜時翻開書頁，字句在燈下慢慢展開，' * 3,
      ];
      final chapter = ChapterText(
        id: 3,
        title: '第三章',
        paragraphs: paragraphs,
        displayText: ['第三章', ...paragraphs].join('\n\n'),
        contentHash: 'content-long',
      );
      final cache = ParagraphCache();
      final ns = MeasurementNamespace(
        epoch: LayoutEpoch.initial,
        fingerprint: _fingerprint(),
      );
      final pump = LayoutPump(
        paragraphCache: cache,
        measurementStore: MeasurementStore(),
        namespace: ns,
      );
      addTearDown(() {
        pump.dispose();
        cache.dispose();
      });
      final rough = await const TextPreprocessor(useIsolate: false)
          .process(chapter, maxBlockChars: 20);
      ChapterBlocks? planned;
      unawaited(
        pump
            .planChapterVisualLines(
              rough,
              maxBlockChars: 20,
              bodyStyle: const BlockTextStyle(
                fontSize: 18,
                lineHeight: 1.5,
                letterSpacing: 0,
              ),
              titleStyle: const BlockTextStyle(
                fontSize: 22,
                lineHeight: 1.5,
                letterSpacing: 0,
                bold: true,
              ),
              contentWidth: 120,
              cellWidth: null,
              textIndent: 2,
            )
            .then((value) => planned = value),
      );
      for (var frame = 0; frame < 500 && planned == null; frame += 1) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      final source = planned!;
      expect(
        source.blocks.any(
          (block) =>
              block.charRange.start > 0 &&
              block.visualLineBreakOffsets.isNotEmpty,
        ),
        isTrue,
      );

      final restored = await tester.runAsync(() async {
        final temp = await Directory.systemTemp.createTemp('reader_plans_');
        try {
          final diskCache = ChapterPlanDiskCache(
            baseDirectory: temp,
            buildSignature: '1.0.0+1',
          );
          await diskCache.write(
            bookUrl: 'book://plans',
            fingerprint: _fingerprint(),
            blocks: source,
          );
          return await diskCache.read(
            bookUrl: 'book://plans',
            fingerprint: _fingerprint(),
            text: chapter,
          );
        } finally {
          await temp.delete(recursive: true);
        }
      });
      expect(restored?.layoutIdentity, source.layoutIdentity);
    });

    test('another build, style or content never reuses the plan', () async {
      final directory = await tempDir();
      final fingerprint = _fingerprint();
      await ChapterPlanDiskCache(
        baseDirectory: directory,
        buildSignature: '1.0.0+1',
      ).write(
        bookUrl: 'book://plans',
        fingerprint: fingerprint,
        blocks: blocks,
      );

      final nextBuild = ChapterPlanDiskCache(
        baseDirectory: directory,
        buildSignature: '1.0.0+2',
      );
      expect(
        await nextBuild.read(
          bookUrl: 'book://plans',
          fingerprint: fingerprint,
          text: text,
        ),
        isNull,
      );
      final sameBuild = ChapterPlanDiskCache(
        baseDirectory: directory,
        buildSignature: '1.0.0+1',
      );
      expect(
        await sameBuild.read(
          bookUrl: 'book://plans',
          fingerprint: _fingerprint(width: 400),
          text: text,
        ),
        isNull,
      );
      expect(
        await sameBuild.read(
          bookUrl: 'book://plans',
          fingerprint: fingerprint,
          text: ChapterText(
            id: 3,
            title: text.title,
            paragraphs: text.paragraphs,
            displayText: text.displayText,
            contentHash: 'content-3-edited',
          ),
        ),
        isNull,
      );
    });

    test('a corrupt or out-of-range file is treated as a miss', () async {
      final directory = await tempDir();
      final cache = ChapterPlanDiskCache(
        baseDirectory: directory,
        buildSignature: '1.0.0+1',
      );
      final fingerprint = _fingerprint();
      await cache.write(
        bookUrl: 'book://plans',
        fingerprint: fingerprint,
        blocks: blocks,
      );
      final file = directory.listSync(recursive: true).whereType<File>().single;

      await file.writeAsString('{not json');
      expect(
        await cache.read(
          bookUrl: 'book://plans',
          fingerprint: fingerprint,
          text: text,
        ),
        isNull,
      );

      Future<ChapterBlocks?> readMutated(
        void Function(List<Object?> spans) mutate,
      ) async {
        await cache.write(
          bookUrl: 'book://plans',
          fingerprint: fingerprint,
          blocks: blocks,
        );
        final json =
            jsonDecode(await file.readAsString()) as Map<String, Object?>;
        mutate(json['spans'] as List<Object?>);
        await file.writeAsString(jsonEncode(json));
        return cache.read(
          bookUrl: 'book://plans',
          fingerprint: fingerprint,
          text: text,
        );
      }

      expect(await readMutated((_) {}), isNotNull);
      final cases = <String, void Function(List<Object?> spans)>{
        'range past the text': (spans) => (spans[1] as List<Object?>)[1] = 999,
        'break at the block end': (spans) =>
            (spans[1] as List<Object?>)[4] = [7],
        'break in chapter coordinates': (spans) =>
            (spans[1] as List<Object?>)[4] = [9],
        'title only': (spans) => spans.removeRange(1, spans.length),
        'missing middle block': (spans) => spans.removeAt(2),
        'duplicated block': (spans) => spans.insert(3, spans[2]),
        'continuation flag on a first block': (spans) =>
            (spans[2] as List<Object?>)[3] = 6,
        'spacer on a line break': (spans) =>
            (spans[1] as List<Object?>)[5] = [4, 5.0],
        'spacer without width': (spans) => (spans[1] as List<Object?>)[5] = [2],
        'non-integer break': (spans) => (spans[1] as List<Object?>)[4] = ['4'],
        'short span': (spans) => spans[1] = [5, 12],
      };
      for (final entry in cases.entries) {
        expect(await readMutated(entry.value), isNull, reason: entry.key);
      }
    });
  });

  test('DocumentIndex 隨機交錯放行下與樸素模型全等', () {
    final random = Random(20260710);
    for (var round = 0; round < 30; round += 1) {
      final chapterCount = 1 + random.nextInt(6);
      final blocksPerChapter = List<int>.generate(
        chapterCount,
        (_) => 1 + random.nextInt(9),
      );
      final allKeys = <BlockKey>[
        for (var c = 0; c < chapterCount; c += 1)
          for (var b = 0; b < blocksPerChapter[c]; b += 1)
            BlockKey(chapterIndex: c, blockIndex: b),
      ];
      final heights = <BlockKey, double>{
        for (final key in allKeys) key: 5.0 + random.nextDouble() * 200.0,
      };
      final centerPos = random.nextInt(allKeys.length);
      final center = allKeys[centerPos];
      final index = DocumentIndex(centerKey: center);

      // 由 center 向兩側隨機交錯放行（模擬 admission 的實際順序）。
      var forward = centerPos;
      var backward = centerPos - 1;
      final admitted = <BlockKey>[];
      while (forward < allKeys.length || backward >= 0) {
        final goForward =
            backward < 0 || (forward < allKeys.length && random.nextBool());
        if (goForward) {
          index.admit(
            allKeys[forward],
            BlockMetrics(height: heights[allKeys[forward]]!, lineCount: 1),
          );
          admitted.add(allKeys[forward]);
          forward += 1;
        } else {
          index.admit(
            allKeys[backward],
            BlockMetrics(height: heights[allKeys[backward]]!, lineCount: 1),
          );
          admitted.add(allKeys[backward]);
          backward -= 1;
        }

        // 每次放行後即時對照——增量結構任何一步走樣都會在此暴露。
        final sorted = admitted.toList()..sort();
        // 樸素座標：center 的 top 恆為 0，向兩側累加高度。
        // center 可能尚未放行（backward 先行），以「小於 center 的鍵數」定位。
        final tops = <BlockKey, double>{};
        final centerSortedPos = sorted.where((k) => k < center).length;
        var cursor = 0.0;
        for (var i = centerSortedPos; i < sorted.length; i += 1) {
          tops[sorted[i]] = cursor;
          cursor += heights[sorted[i]]!;
        }
        final afterTotal = cursor;
        cursor = 0.0;
        for (var i = centerSortedPos - 1; i >= 0; i -= 1) {
          cursor -= heights[sorted[i]]!;
          tops[sorted[i]] = cursor;
        }
        final beforeTotal = -cursor;

        expect(index.keys.toList(), sorted);
        expect(index.beforeExtent, closeTo(beforeTotal, 1e-6));
        expect(index.afterExtent, closeTo(afterTotal, 1e-6));
        expect(
          index.backwardEdgeKey,
          centerSortedPos == 0 ? null : sorted.first,
        );
        expect(
          index.forwardEdgeKey,
          centerSortedPos == sorted.length ? null : sorted.last,
        );
        for (final key in sorted) {
          expect(index.topOf(key), closeTo(tops[key]!, 1e-6), reason: '$key');
          expect(
            index.bottomOf(key),
            closeTo(tops[key]! + heights[key]!, 1e-6),
          );
        }

        // blockAtOffset：對每個 block 的內部點與邊界點抽查。
        for (var probe = 0; probe < 8; probe += 1) {
          final offset =
              -beforeTotal -
              10 +
              random.nextDouble() * (beforeTotal + afterTotal + 20);
          BlockKey? expected;
          for (final key in sorted) {
            final top = tops[key]!;
            if (offset >= top && offset < top + heights[key]!) {
              expected = key;
              break;
            }
          }
          expect(
            index.blockAtOffset(offset),
            expected,
            reason: 'offset=$offset round=$round n=${sorted.length}',
          );
        }

        // keysInRange 對照。
        for (var probe = 0; probe < 4; probe += 1) {
          final a =
              -beforeTotal -
              20 +
              random.nextDouble() * (beforeTotal + afterTotal + 40);
          final b = a + random.nextDouble() * 300;
          final expected = sorted.where((key) {
            final top = tops[key]!;
            return top + heights[key]! > a && top < b;
          }).toList();
          expect(index.keysInRange(a, b), expected, reason: '[$a, $b)');
        }
      }

      // sliver 幾何查詢：對照框架 RenderSliverFixedExtentBoxAdaptor 在
      // itemExtentBuilder 模式下的線性演算法（RenderBlockSliver 以
      // Fenwick 取代之，語意必須逐點一致）。Fenwick 與逐項累加的浮點求和
      // 順序不同（誤差 ~1e-13），index 探測避開精確邊界（±1e-6 nudge，
      // 高度 ≥5.0 不會因此跨界），offset 比較用 closeTo。
      {
        final sorted = admitted.toList()..sort();
        final centerSortedPos = sorted.where((k) => k < center).length;
        final beforeList = sorted
            .sublist(0, centerSortedPos)
            .reversed
            .toList(growable: false);
        final afterList = sorted.sublist(centerSortedPos);
        for (final (beforeCenter, list) in <(bool, List<BlockKey>)>[
          (true, beforeList),
          (false, afterList),
        ]) {
          double naiveOffset(int count) {
            var sum = 0.0;
            for (var i = 0; i < count && i < list.length; i += 1) {
              sum += heights[list[i]]!;
            }
            return sum;
          }

          // 框架 _getChildIndexForScrollOffset 的忠實複刻。
          int naiveIndex(double scrollOffset) {
            if (scrollOffset == 0.0) return 0;
            var position = 0.0;
            var i = 0;
            while (position < scrollOffset) {
              if (i > list.length - 1) break;
              position += heights[list[i]]!;
              i += 1;
            }
            return i - 1;
          }

          final side = beforeCenter ? 'before' : 'after';
          final total = naiveOffset(list.length);
          expect(
            index.sliverScrollExtent(beforeCenter: beforeCenter),
            closeTo(total, 1e-6),
            reason: '$side extent',
          );
          for (var i = 0; i <= list.length + 2; i += 1) {
            expect(
              index.sliverLayoutOffset(beforeCenter: beforeCenter, index: i),
              closeTo(naiveOffset(i), 1e-6),
              reason: '$side layoutOffset($i)',
            );
          }
          final probes = <double>[
            0.0,
            total + 25.0,
            for (var i = 0; i < list.length; i += 1) ...<double>[
              // 框架不會傳負 scrollOffset，邊界前緣只在 i>0 時探測。
              if (i > 0) naiveOffset(i) - 1e-6, // 邊界前緣（屬前一子項）
              naiveOffset(i) + 1e-6, // 邊界後緣（屬本子項）
              naiveOffset(i) + heights[list[i]]! * 0.5, // 內部點
            ],
          ];
          for (final offset in probes) {
            expect(
              index.sliverIndexForScrollOffset(
                beforeCenter: beforeCenter,
                scrollOffset: offset,
              ),
              naiveIndex(offset),
              reason: '$side indexFor($offset) n=${list.length}',
            );
          }
        }
      }

      // 全部放行後的章節範圍對照。
      for (var c = 0; c < chapterCount; c += 1) {
        final chapterKeys = allKeys
            .where((key) => key.chapterIndex == c)
            .toList();
        final sorted = admitted.toList()..sort();
        final tops = <BlockKey, double>{};
        final centerSortedPos = sorted.where((k) => k < center).length;
        var cursor = 0.0;
        for (var i = centerSortedPos; i < sorted.length; i += 1) {
          tops[sorted[i]] = cursor;
          cursor += heights[sorted[i]]!;
        }
        cursor = 0.0;
        for (var i = centerSortedPos - 1; i >= 0; i -= 1) {
          cursor -= heights[sorted[i]]!;
          tops[sorted[i]] = cursor;
        }
        final expectedTop = tops[chapterKeys.first]!;
        final expectedBottom =
            tops[chapterKeys.last]! + heights[chapterKeys.last]!;
        final range = index.chapterRange(c)!;
        expect(range.top, closeTo(expectedTop, 1e-6), reason: 'chapter $c');
        expect(range.bottom, closeTo(expectedBottom, 1e-6));
        expect(
          index.chapterExtent(c),
          closeTo(expectedBottom - expectedTop, 1e-6),
        );
      }
    }
  });
}

ui.Paragraph _paragraph(String text) {
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(textDirection: ui.TextDirection.ltr),
  )..addText(text);
  return builder.build()..layout(const ui.ParagraphConstraints(width: 100));
}

StyleFingerprint _fingerprint({double width = 320}) {
  return StyleFingerprint(
    contentWidth: width - 32,
    fontSize: 18,
    lineHeight: 1.5,
    letterSpacing: 0,
    paragraphSpacing: 1,
    textIndent: 2,
    bold: false,
    textScaleFactor: 1,
    fontFamilySignature: 'system',
    platformFontSignature: 'test',
  );
}

ChapterBlocks _chapterBlocks(int chapterIndex, int count) {
  return ChapterBlocks(
    chapterIndex: chapterIndex,
    title: '',
    displayText: 'x' * count,
    contentHash: 'hash-$chapterIndex',
    blocks: List<ChapterBlock>.generate(
      count,
      (index) => ChapterBlock(
        key: BlockKey(chapterIndex: chapterIndex, blockIndex: index),
        text: 'x',
        charRange: ChapterTextRange(index, index + 1),
        sourceParagraphIndex: index,
      ),
    ),
  );
}

BlockReady _ready(int chapterIndex, int blockIndex) {
  return BlockReady(
    key: BlockKey(chapterIndex: chapterIndex, blockIndex: blockIndex),
    epoch: LayoutEpoch.initial,
    metrics: const BlockMetrics(height: 100, lineCount: 1),
  );
}

LayoutTask _ownedTask(
  int chapter,
  MeasurementNamespace ns, {
  LayoutTaskPriority priority = LayoutTaskPriority.prefetch,
}) {
  const text = 'A measured paragraph.';
  return LayoutTask(
    block: ChapterBlock(
      key: BlockKey(chapterIndex: chapter, blockIndex: 0),
      text: text,
      charRange: const ChapterTextRange(0, text.length),
      sourceParagraphIndex: 0,
    ),
    epoch: ns.epoch,
    fingerprint: ns.fingerprint,
    priority: priority,
    textStyle: const BlockTextStyle(
      fontSize: 18,
      lineHeight: 1.5,
      letterSpacing: 0,
    ),
    contentWidth: 288,
  );
}
