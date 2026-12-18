// 固定時鐘調查。先讀 docs/research/reader-bombard.md 的預期與證據界線。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;
import 'bombard_change.dart';
import 'bombard_motion.dart';
import 'sampling.dart';

const _cost = int.fromEnvironment('READER_FIXED_LAYOUT_COST');
const _scale = 2.625;
const _timeout = Timeout(Duration(minutes: 10));

void main() {
  if (!longParagraphs ||
      const bool.fromEnvironment('DARK') ||
      ![2, 20].contains(_cost)) {
    throw ArgumentError('限淺色、固定成本 2 或 20，須指定 LONG_PARAGRAPHS=true');
  }
  final out = Directory(const String.fromEnvironment('STRESS_OUTPUT'));
  setUpAll(() async {
    if (out.path.isEmpty || out.existsSync()) throw ArgumentError('請指定新目錄');
    out.createSync(recursive: true);
    await loadScreenshotFonts();
  });
  changeTests(out);
  motionTests(out);
  testWidgets('reopen', (tester) async {
    final reader = ReaderInteractionHarness(scale: _scale);
    final records = <String, Object>{};
    Future<void> open([ReaderLocation? at]) async {
      await tester.pumpWidget(const SizedBox.shrink());
      savedReaderProgress = null;
      await reader.pumpReader(
        tester,
        customRuntime: stressBook(start: 3, at: at),
      );
      await reader.settle(tester);
      await tester.pumpAndSettle(tickTime(1));
    }

    Future<void> snapshot(String name) async {
      final root = tester.renderObject<RenderReaderPixelAlignment>(
        find.byType(ReaderPixelAlignment),
      );
      final widget = tester
          .widgetList<CachedBlockWidget>(find.byType(CachedBlockWidget))
          .firstWhere(
            (w) => w.blockKey.chapterIndex == 3 && w.blockKey.blockIndex == 1,
          );
      final p = widget.paragraphCache
          .acquireEntry(widget.blockKey, widget.epoch)!
          .paragraph;
      records[name] = {
        'location': reader.runtime.state.visibleLocation.toJson(),
        'blocks': visibleBlocks(tester, _scale),
        'position': reader.scrollPosition(tester).pixels,
        'alignment': root.child!.localToGlobal(Offset.zero, ancestor: root).dy,
        // 本書縮排兩格。直接量縮排框和第一個字的上緣是否同高。
        'tops': [
          for (final offset in [0, 2])
            p.getBoxesForRange(offset, offset + 1).first.top,
        ],
      };
      File('${out.path}/$name.png')
          .writeAsBytesSync(await readerPixels(tester, root, _scale));
    }

    // 理想輪第 1 步，另取同段中間無縮排的一行作對照。
    for (final steps in ['indent', 'body']) {
      await open();
      if (steps == 'body') {
        final position = reader.scrollPosition(tester);
        position.jumpTo(position.pixels + 81);
        await tester.pumpAndSettle(tickTime(1));
      }
      final gesture = await tester.startGesture(const Offset(160, 510));
      await gesture.moveBy(const Offset(0, -32), timeStamp: tickTime(1));
      await tester.pump(tickTime(1));
      await tester.pumpAndSettle(tickTime(1));
      final sampled = reader.runtime.state.visibleLocation;
      await snapshot('$steps-before');
      await gesture.cancel();
      await tester.pumpAndSettle(tickTime(1));
      await reader.viewport.settleScroll!();
      final saved = ReaderLocation.fromJson(
        jsonDecode(reader.runtime.book.readerAnchorJson!)
            as Map<String, dynamic>,
      );
      await snapshot('$steps-exit');
      records['$steps-saved'] = saved.toJson();
      await open(sampled.copyWith(clearContentIdentity: true));
      await snapshot('$steps-scalar');
      await open(saved);
      await snapshot('$steps-full');
      await reader.viewport.settleScroll!();
      await open(
        ReaderLocation.fromJson(
          jsonDecode(reader.runtime.book.readerAnchorJson!)
              as Map<String, dynamic>,
        ),
      );
      await snapshot('$steps-again');
    }
    File('${out.path}/reopen.json').writeAsStringSync(
      jsonEncode({'cost': _cost, 'scale': _scale, 'samples': records}),
    );
  }, timeout: _timeout);
}
