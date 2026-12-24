// 停在某一行離開、重開後回到同一行同一高度：存位置與還原位置量同一個字的
// 框。段首那一行左端是縮排，縮排框和正文的字不同高，量錯框整頁會移。

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/text_view/anchor/anchor_manager.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/text_view/view/reader_scroll_view.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

import '../../../support/reader_interaction.dart';

const _step = Duration(microseconds: 8333);

String _sentence(int chapter, int paragraph, int sentence) =>
    'Chapter $chapter paragraph $paragraph line $sentence, the lamp is low '
    'and the pages turn slowly through the quiet night. ';

/// 短段兩三行；長段十二句排成二十多行，會拆成好幾個 block 共用一個
/// Paragraph。每段是一句對白，段首是「。
String _chapter(int chapter, {required bool long}) => [
  for (var p = 0; p < (long ? 12 : 80); p++)
    '「${[for (var k = 0; k < (long ? 12 : 1); k++) _sentence(chapter, p, k)].join().trimRight()}」',
].join('\n');

ReaderRuntime _book({ReaderLocation? at, bool long = false}) =>
    makeReaderRuntime(
      chapterCount: 4,
      initialLocation:
          at ?? const ReaderLocation(chapterIndex: 1, charOffset: 0),
      contentLoader: (_, chapter) =>
          Future<String?>.value(_chapter(chapter.index, long: long)),
    );

/// 測試預設字型的字框和縮排框同高，看不出量錯框。載入內建的標點字型
/// （垂直度量和 Noto Sans CJK 相同，見 `reader_punct_font_test.dart`），
/// 段首的「和手機上一樣比縮排框高；CI 的 Linux 沒有系統中文字型也量得到。
Future<void> _loadPunctuationFont() async {
  final loader = FontLoader(AppTextStyles.punctuationFontFamily)
    ..addFont(
      Future.value(
        ByteData.sublistView(
          File(
            'assets/fonts/${AppTextStyles.punctuationFontFamily}-Regular.ttf',
          ).readAsBytesSync(),
        ),
      ),
    );
  await loader.load();
}

Future<void> _open(
  WidgetTester tester,
  ReaderInteractionHarness reader, {
  ReaderLocation? at,
  bool long = false,
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await reader.pumpReader(
    tester,
    customRuntime: _book(at: at, long: long),
  );
  await reader.settle(tester);
  await tester.pumpAndSettle(_step);
}

/// 畫面上每個 block 扣掉整頁繪製取整後的上緣：重設文件原點只改繪製取整，
/// 扣掉後同一個位置的值相同。
Map<BlockKey, double> _worldTops(WidgetTester tester) {
  final alignment = tester.renderObject<RenderReaderPixelAlignment>(
    find.byType(ReaderPixelAlignment),
  );
  final paint = alignment.child!
      .localToGlobal(Offset.zero, ancestor: alignment)
      .dy;
  final tops = <BlockKey, double>{};
  for (final element in find.byType(CachedBlockWidget).evaluate()) {
    final widget = element.widget as CachedBlockWidget;
    final box = element.renderObject! as RenderBox;
    final top = box.localToGlobal(Offset.zero).dy;
    if (top >= readerTestSize.height || top + box.size.height <= 0) continue;
    tops[widget.blockKey] = top - paint;
  }
  return tops;
}

/// 先捲 [jump]，再拖 [drag] 停住離開；回傳停住時各段的位置與存下的完整
/// 錨點。
Future<(Map<BlockKey, double>, ReaderLocation)> _stopAndLeave(
  WidgetTester tester,
  ReaderInteractionHarness reader, {
  double jump = 0,
  double drag = 32,
}) async {
  if (jump != 0) {
    final position = reader.scrollPosition(tester);
    position.jumpTo(position.pixels + jump);
    await tester.pumpAndSettle(_step);
  }
  final gesture = await tester.startGesture(const Offset(200, 400));
  await gesture.moveBy(Offset(0, -drag));
  await tester.pump(_step);
  await tester.pumpAndSettle(_step);
  final before = _worldTops(tester);
  await gesture.cancel();
  await tester.pumpAndSettle(_step);
  await reader.viewport.settleScroll!();
  final saved = ReaderLocation.fromJson(
    jsonDecode(reader.runtime.book.readerAnchorJson!) as Map<String, dynamic>,
  );
  return (before, saved);
}

void _expectSamePlace(
  Map<BlockKey, double> before,
  Map<BlockKey, double> after,
) {
  final shared = before.keys.where(after.containsKey).toList();
  expect(shared, isNotEmpty);
  for (final key in shared) {
    expect(
      after[key],
      closeTo(before[key]!, 0.01),
      reason: '$key 重開前 ${before[key]} 重開後 ${after[key]}',
    );
  }
}

/// 章首第一段（block 1，縮排兩格）第 [paragraphOffset] 格的上緣，相對
/// viewport 頂端、扣掉整頁繪製取整。
double _firstParagraphGlyphTop(WidgetTester tester, int paragraphOffset) {
  final alignment = tester.renderObject<RenderReaderPixelAlignment>(
    find.byType(ReaderPixelAlignment),
  );
  final paint = alignment.child!
      .localToGlobal(Offset.zero, ancestor: alignment)
      .dy;
  final viewportTop = tester.getTopLeft(find.byType(ReaderPixelAlignment)).dy;
  final element = find.byType(CachedBlockWidget).evaluate().firstWhere((e) {
    final key = (e.widget as CachedBlockWidget).blockKey;
    return key.chapterIndex == 1 && key.blockIndex == 1;
  });
  final widget = element.widget as CachedBlockWidget;
  final entry = widget.paragraphCache.acquireEntry(
    widget.blockKey,
    widget.epoch,
  )!;
  final box = element.renderObject! as RenderBox;
  final glyph = entry.paragraph
      .getBoxesForRange(paragraphOffset, paragraphOffset + 1)
      .first;
  return box.localToGlobal(Offset.zero).dy -
      paint -
      viewportTop +
      glyph.top -
      entry.localTop;
}

void main() {
  setUpAll(_loadPunctuationFont);

  for (final approach in [-180.0, 180.0]) {
    testWidgets('從${approach < 0 ? '上一章往下' : '本章往上'}停在章界，重開回到原位', (
      tester,
    ) async {
      final reader = ReaderInteractionHarness();
      await _open(tester, reader);
      final position = reader.scrollPosition(tester);
      final origin = position.pixels;
      position.jumpTo(origin + approach);
      await tester.pumpAndSettle(_step);
      expect(
        reader.runtime.state.visibleLocation.chapterIndex,
        approach < 0 ? 0 : 1,
      );
      position.jumpTo(origin + 40);
      await tester.pumpAndSettle(_step);
      final before = _worldTops(tester);
      expect(before.keys.map((key) => key.chapterIndex), containsAll([0, 1]));
      await reader.viewport.settleScroll!();
      final saved = ReaderLocation.fromJson(
        jsonDecode(reader.runtime.book.readerAnchorJson!)
            as Map<String, dynamic>,
      );
      await _open(tester, reader, at: saved);
      _expectSamePlace(before, _worldTops(tester));
      expect(saved.chapterIndex, 1);
    });
  }

  testWidgets('一行前言短到錨線落在下一章，開書未捲動仍存前言', (tester) async {
    final reader = ReaderInteractionHarness();
    await reader.pumpReader(
      tester,
      customRuntime: makeReaderRuntime(
        contentLoader: (index, chapter) =>
            Future.value(index == 0 ? '序' : chapter.content),
      ),
    );
    await reader.settle(tester);
    await tester.pumpAndSettle(_step);
    final next = _worldTops(tester).entries
        .firstWhere((e) => e.key.chapterIndex == 1 && e.key.blockIndex == 0);
    final viewport = tester.getRect(find.byType(ReaderPixelAlignment));
    expect(
      next.value - viewport.top,
      lessThan(AnchorManager.anchorOffsetInViewport(viewport.height)),
    );
    await reader.viewport.settleScroll!();
    final saved = ReaderLocation.fromJson(
      jsonDecode(reader.runtime.book.readerAnchorJson!) as Map<String, dynamic>,
    );
    expect(saved.chapterIndex, 0);
  });

  testWidgets('停在段首縮排那一行離開，重開回到同一行同一高度', (tester) async {
    final reader = ReaderInteractionHarness();
    await _open(tester, reader);
    // 前提：縮排框和段首的字不同高，量錯框才看得出來。
    final indentTop = _firstParagraphGlyphTop(tester, 0);
    final headTop = _firstParagraphGlyphTop(tester, 2);
    expect(
      (indentTop - headTop).abs(),
      greaterThan(1),
      reason: '縮排框 $indentTop 段首字 $headTop',
    );
    final (before, saved) = await _stopAndLeave(tester, reader);
    debugPrint('段首 saved=${saved.toJson()} 縮排框 $indentTop 段首字 $headTop');
    expect(saved.anchorBefore, endsWith('\n'), reason: '要停在段首那一行');
    await _open(tester, reader, at: saved);
    _expectSamePlace(before, _worldTops(tester));
    // 再存一次重開也不動。
    await reader.viewport.settleScroll!();
    final again = ReaderLocation.fromJson(
      jsonDecode(reader.runtime.book.readerAnchorJson!) as Map<String, dynamic>,
    );
    await _open(tester, reader, at: again);
    _expectSamePlace(before, _worldTops(tester));
  });

  testWidgets('停在段中沒有縮排的一行離開，重開回到同一行同一高度', (tester) async {
    final reader = ReaderInteractionHarness();
    await _open(tester, reader);
    final (before, saved) = await _stopAndLeave(tester, reader, jump: 40);
    debugPrint('段中 saved=${saved.toJson()}');
    expect(saved.anchorBefore, isNot(endsWith('\n')), reason: '要停在段中');
    await _open(tester, reader, at: saved);
    _expectSamePlace(before, _worldTops(tester));
  });

  for (final jump in [0.0, 300.0]) {
    testWidgets('長段拆成好幾塊，停在第 ${jump == 0 ? '一' : '後面'}塊的行上離開，重開回到原位', (
      tester,
    ) async {
      final reader = ReaderInteractionHarness();
      await _open(tester, reader, long: true);
      final (before, saved) = await _stopAndLeave(tester, reader, jump: jump);
      debugPrint('長段 jump=$jump saved=${saved.toJson()} blocks=${before.keys}');
      await _open(tester, reader, at: saved, long: true);
      _expectSamePlace(before, _worldTops(tester));
    });
  }

  // 改前就存下的錨點（續讀、書籤、朗讀、同步都只給章、字與行內偏移）：
  // 那個字的上緣落在錨線往上行內偏移處，和改前一樣。
  testWidgets('已存的章、字與行內偏移，那個字照舊落在錨線上', (tester) async {
    final reader = ReaderInteractionHarness();
    await _open(tester, reader);
    final (_, saved) = await _stopAndLeave(tester, reader);
    final head = saved.charOffset;
    final height = tester.getSize(find.byType(Scrollable).first).height;
    final anchorLine = AnchorManager.anchorOffsetInViewport(height);
    for (final (char, paragraphOffset) in [(head, 2), (head + 3, 5)]) {
      for (final visual in [0.0, 9.5]) {
        await _open(
          tester,
          reader,
          at: ReaderLocation(
            chapterIndex: 1,
            charOffset: char,
            visualOffsetPx: visual,
          ),
        );
        expect(
          _firstParagraphGlyphTop(tester, paragraphOffset),
          closeTo(anchorLine - visual, 0.01),
          reason: '字 $char 行內偏移 $visual',
        );
      }
    }
  });
}
