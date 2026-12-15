// 回到原處後核對可見範圍和尺寸共用，診斷回收只在各階段停穩後進行。
import 'dart:developer' show Service;
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:vm_service/vm_service_io.dart';

import '../../test/support/reader_interaction.dart';

const _step = Duration(microseconds: 8333);

void main() {
  for (final (distance, stride) in [(2400, 40), (14400, 40), (14400, 320)]) {
    testWidgets('每步 $stride，連續捲動 $distance 再原路回到第一頁', (tester) async {
      const directory = String.fromEnvironment('STRESS_OUTPUT');
      if (directory.isEmpty) throw ArgumentError('請指定 STRESS_OUTPUT');
      final reader = ReaderInteractionHarness();
      // 此書只有文字。統計重播中產生及釋放的影像控制代碼，
      // 不把 Dart 端已釋放當成裝置的繪製記憶體也已回收。
      final onCreate = ui.Image.onCreate;
      final onDispose = ui.Image.onDispose;
      var created = 0;
      var disposed = 0;
      ui.Image.onCreate = (image) {
        created++;
        onCreate?.call(image);
      };
      ui.Image.onDispose = (image) {
        disposed++;
        onDispose?.call(image);
      };
      addTearDown(() {
        ui.Image.onCreate = onCreate;
        ui.Image.onDispose = onDispose;
      });
      await reader.pumpReader(
        tester,
        customRuntime: makeReaderRuntime(chapterCount: 12, paragraphs: 80),
      );
      await reader.settle(tester);
      // 先讓初始字位與回捲都按畫面上的基準線記錄。
      for (final delta in [40.0, -40.0]) {
        await reader.viewport.continuousScrollBy!(delta);
        await tester.pump(_step);
      }
      await reader.viewport.settleScroll!();
      await reader.settle(tester);

      final start = reader.runtime.state.visibleLocation;
      final view = tester.widget<ReaderScrollView>(
        find.byType(ReaderScrollView),
      );
      final cache = view.paragraphCache;
      final pos = reader.scrollPosition(tester);
      final origin = pos.pixels;
      final prefix = '$directory/return-${cache.capacity}-$distance-$stride';
      final path = File('$prefix-path.tsv').openSync(mode: FileMode.write);
      addTearDown(path.closeSync);
      path.writeStringSync(
        'phase\tstep\toffset\tcache\tmeasured\tfirst\tlast\timages_created\timages_disposed\n',
      );
      final objects = File('$prefix-live.tsv').openSync(mode: FileMode.write);
      addTearDown(objects.closeSync);
      objects.writeStringSync(
        'phase\tcache\tclass\tinstances\tshallow_bytes\n',
      );
      final id = Service.getIsolateId(Isolate.current)!;
      final vm = (await tester.runAsync(() async {
        final http = (await Service.getInfo()).serverUri;
        if (http == null) throw StateError('回捲診斷需要 --enable-vmservice');
        final path = http.path.endsWith('/') ? http.path : '${http.path}/';
        return vmServiceConnectUri(
          http.replace(scheme: 'ws', path: '${path}ws').toString(),
        );
      }))!;

      String key(BlockKey k) => '${k.chapterIndex}.${k.blockIndex}';
      List<BlockKey> visible() => view.documentIndex
          .keysInRange(pos.pixels, pos.pixels + pos.viewportDimension)
          .toList();
      var lastCount = 0;
      var peak = 0;
      void sample(String phase, int step) {
        final keys = visible();
        expect(keys, isNotEmpty);
        if (step > 0) {
          final count = created - lastCount;
          if (count > peak) peak = count;
        }
        lastCount = created;
        final count = view.measurementStore.count(view.namespace);
        path.writeStringSync(
          '$phase\t$step\t${pos.pixels}\t${cache.length}\t$count\t${key(keys.first)}\t${key(keys.last)}\t$created\t$disposed\n',
        );
      }

      Future<void> census(String phase) async {
        final profile = (await tester.runAsync(
          () => vm.getAllocationProfile(id, gc: true),
        ))!;
        final classes = profile.members!.where(
          (record) => const {
            '_SharedParagraph',
            'ParagraphEntry',
            'ParagraphLease',
            'BlockMetrics',
          }.contains(record.classRef?.name),
        );
        for (final record in classes) {
          objects.writeStringSync(
            '$phase\t${cache.length}\t${record.classRef!.name}\t${record.instancesCurrent}\t${record.bytesCurrent}\n',
          );
        }
        final live = classes
            .singleWhere((c) => c.classRef?.name == '_SharedParagraph')
            .instancesCurrent!;
        debugPrint(
          'RETURN distance=$distance stride=$stride phase=$phase capacity=${cache.capacity} cache=${cache.length} live=$live images=$created disposed=$disposed peak=$peak',
        );
        if (phase == 'disposed') {
          expect(cache.length, 0);
          expect(live, 0);
          expect(disposed, created);
          // 合成書只往第一章以後捲動，同一次更新只涉及一個正文清單。
          expect(peak, 1, reason: '同一次更新露出的多塊文字應一起製圖');
          return;
        }
        expect(live, greaterThan(0));
        final metrics = view.measurementStore.snapshot(view.namespace);
        for (final entry in metrics.entries) {
          final indexed = view.documentIndex.metricsFor(entry.key);
          if (indexed != null) {
            expect(
              indexed,
              same(entry.value),
              reason: '$phase ${key(entry.key)}',
            );
          }
        }
      }

      try {
        final firstPage = visible();
        sample('start', 0);
        await census('start');
        for (final phase in ['forward', 'reverse']) {
          final target = origin + (phase == 'forward' ? distance : 0);
          var step = 0;
          while ((target - pos.pixels).abs() > .01 && step < 1500) {
            await reader.viewport.continuousScrollBy!(
              (target - pos.pixels).clamp(
                -stride.toDouble(),
                stride.toDouble(),
              ),
            );
            await tester.pump(_step);
            sample(phase, ++step);
          }
          await reader.viewport.settleScroll!();
          for (var i = 0; i < 90; i++) {
            await tester.pump(_step);
            sample(phase, ++step);
          }
          expect(pos.pixels, closeTo(target, .01));
          expect(
            tester
                .widget<ReaderScrollView>(find.byType(ReaderScrollView))
                .paragraphCache,
            same(cache),
          );
          await census(phase);
        }
        expect(visible(), firstPage);
        final end = reader.runtime.state.visibleLocation;
        expect(
          (end.chapterIndex, end.charOffset),
          (start.chapterIndex, start.charOffset),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await census('disposed');
      } finally {
        await tester.runAsync(vm.dispose);
      }
    });
  }
}
