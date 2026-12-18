// 固定時鐘調查。先讀 docs/research/reader-bombard.md 的預期與證據界線。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/anchor/anchor_manager.dart';
import 'package:night_reader/features/reader/text_view/paragraph/paragraph_cache.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';

import '../../test/support/reader_interaction.dart';
import '../../test/support/screenshot.dart' show loadScreenshotFonts;
import 'bombard_change.dart';
import 'bombard_motion.dart';
import 'sampling.dart';

const _cost = int.fromEnvironment('READER_FIXED_LAYOUT_COST');
final _scale = stressScale;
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

    RenderReaderPixelAlignment viewport() =>
        tester.renderObject(find.byType(ReaderPixelAlignment));

    // 和 visibleBlocks 一樣量全域實體像素，讓整頁繪製取整在相減時抵消。
    double anchorY(RenderReaderPixelAlignment root) {
      final line = AnchorManager.anchorOffsetInViewport(root.size.height);
      return root.child!.localToGlobal(Offset(0, line)).dy * _scale;
    }

    ParagraphEntry firstParagraph() {
      final widget = tester
          .widgetList<CachedBlockWidget>(find.byType(CachedBlockWidget))
          .firstWhere(
            (w) => w.blockKey.chapterIndex == 3 && w.blockKey.blockIndex == 1,
          );
      return widget.paragraphCache.acquireEntry(widget.blockKey, widget.epoch)!;
    }

    Future<void> snapshot(String name, {Map<String, Object>? sampling}) async {
      final root = viewport();
      final p = firstParagraph().paragraph;
      records[name] = {
        'location': reader.runtime.state.visibleLocation.toJson(),
        'blocks': visibleBlocks(tester, _scale),
        'position': reader.scrollPosition(tester).pixels,
        'alignment': root.child!.localToGlobal(Offset.zero, ancestor: root).dy,
        'anchorY': anchorY(root),
        ...?sampling,
        // 本書縮排兩格。直接量縮排框和第一個字的上緣是否同高。
        'tops': [
          for (final offset in [0, readerTestStyle.textIndent])
            p.getBoxesForRange(offset, offset + 1).first.top,
        ],
      };
      File('${out.path}/$name.png')
          .writeAsBytesSync(await readerPixels(tester, root, _scale));
    }

    // 拖到第一行內四分之一行高，對照組先多捲同段前三行的實際高度。
    for (final steps in ['indent', 'body']) {
      await open();
      final block = visibleBlocks(
        tester,
        _scale,
      ).firstWhere((b) => b[0] == 3 && b[1] == 1);
      final entry = firstParagraph();
      final lines = entry.paragraph.computeLineMetrics();
      double lineTop(int i) =>
          lines[i].baseline - lines[i].ascent - entry.localTop;
      expect(readerTestStyle.textIndent, greaterThan(0));
      expect(lines.length, greaterThanOrEqualTo(4));
      final top = lineTop(0);
      final drag =
          (block[2] - anchorY(viewport())) / _scale +
          top +
          lines.first.height / 4;
      final jump = steps == 'body' ? lineTop(3) - top : 0.0;
      if (jump != 0) {
        final position = reader.scrollPosition(tester);
        position.jumpTo(position.pixels + jump);
        await tester.pumpAndSettle(tickTime(1));
      }
      final gesture = await tester.startGesture(touch(tester));
      await gesture.moveBy(Offset(0, -drag), timeStamp: tickTime(1));
      await tester.pump(tickTime(1));
      await tester.pumpAndSettle(tickTime(1));
      final sampled = reader.runtime.state.visibleLocation;
      final paragraph = reader.runtime.repository
          .cachedContent(3)!
          .paragraphAt(0)!;
      await snapshot(
        '$steps-before',
        sampling: {
          'drag': drag,
          'jump': jump,
          // 相對段落上緣的邏輯像素，另記正文第一段在章內的字號範圍。
          'firstLine': [top, lineTop(1)],
          'targetLine': steps == 'indent'
              ? [top, lineTop(1)]
              : [lineTop(3), lineTop(3) + lines[3].height],
          'paragraph': [paragraph.start, paragraph.end],
        },
      );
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
      jsonEncode({
        'environment': stressEnvironment,
        'width': tester.view.physicalSize.width.ceil(),
        'height': tester.view.physicalSize.height.ceil(),
        'cost': _cost,
        'scale': _scale,
        'samples': records,
      }),
    );
  }, timeout: _timeout);
}
