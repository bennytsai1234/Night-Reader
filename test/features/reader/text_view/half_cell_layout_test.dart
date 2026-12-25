import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/layout/reader_paragraph_layout.dart';
import 'package:night_reader/features/reader/text_view/layout/visual_line_layout_engine.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';

import '../../../support/text_layout.dart';

/// 英數字段補到半格、emoji 佔一格、行高固定。
///
/// 測試字型（`test/fixtures/fonts/mixed_width_test.ttf`）的字寬：漢字與
/// 全形標點 1000、英文字母 500、i 與 l 250、數字 600、空格 250、😀 1200。
/// 字級 20，所以一格 20px、半格 10px、最小間隙 1/8 格 = 2.5px。
const double _cell = 20;
const _style = BlockTextStyle(
  fontSize: _cell,
  lineHeight: 1.5,
  letterSpacing: 0,
);
const _engine = VisualLineLayoutEngine();
const _layout = ReaderParagraphLayout();

VisualLineBlockPlan _plan(String text, double width, {int indent = 0}) =>
    _engine.planBlock(
      text: text,
      start: 0,
      maxBlockChars: 10000,
      textStyle: _style,
      contentWidth: width,
      cellWidth: _cell,
      indentChars: indent,
    );

/// 補白寬度來自字型量測，各平台差在浮點誤差內（CI 的 Linux 把 5 量成
/// 5.0000076），所以位置照比、寬度比到 0.001px。
Matcher _spacers(List<LineSpacer> expected) =>
    pairwiseCompare<LineSpacer, LineSpacer>(
      expected,
      (e, a) => e.offset == a.offset && (e.width - a.width).abs() < 0.001,
      'spacers within 0.001px of',
    );

/// 依 [plan] 畫出的 Paragraph 與換算表。
({ui.Paragraph paragraph, ParagraphTextMap map}) _draw(
  String text,
  VisualLineBlockPlan plan,
  double width, {
  int indent = 0,
}) {
  final map = ParagraphTextMap(
    sourceLength: text.length,
    indentLength: indent,
    visualLineBreakOffsets: plan.visualLineBreakOffsets,
    spacers: plan.spacers,
  );
  final paragraph = _layout.build(
    sourceText: text,
    textMap: map,
    textStyle: _style,
    contentWidth: width,
    cellWidth: _cell,
    textColor: const ui.Color(0xFF000000),
  );
  expect(
    paragraph.numberOfLines,
    plan.visualLineBreakOffsets.length + 1,
    reason: '畫出來的行數要和換行計畫一致，不能多出自動換行',
  );
  return (paragraph: paragraph, map: map);
}

/// 來源位置 [offset] 起 [length] 個 UTF-16 單位那個字的框。
ui.TextBox _box(
  ({ui.Paragraph paragraph, ParagraphTextMap map}) drawn,
  int offset, {
  int length = 1,
}) {
  final range = drawn.map.paragraphRangeForSourceRange(offset, offset + length);
  return drawn.paragraph.getBoxesForRange(range.start, range.end).first;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final bytes = File('test/fixtures/fonts/mixed_width_test.ttf')
        .readAsBytesSync();
    final loader = FontLoader(AppTextStyles.punctuationFontFamily)
      ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
    await loader.load();
  });

  test('長段依既有換行交付，各字的位置、補白、縮排及總高與整段相同', () {
    final text = '一二三四五六七😀八九一二 three four 五六七八九，甲乙丙丁' * 4;
    const width = 140.0;
    final plan = _plan(text, width, indent: 2);
    final whole = _draw(text, plan, width, indent: 2);
    addTearDown(whole.paragraph.dispose);
    final source = ChapterBlock(
      key: const BlockKey(chapterIndex: 3, blockIndex: 5),
      text: text,
      charRange: ChapterTextRange(30, 30 + text.length),
      sourceParagraphIndex: 2,
      visualLineBreakOffsets: plan.visualLineBreakOffsets,
      visualLineSpacers: plan.spacers,
    );
    final parts = source.drawableParts.toList();
    expect(parts.length, greaterThan(2));
    expect(parts.map((b) => b.text).join(), text);
    var height = 0.0;
    var offset = 0;
    for (final (index, part) in parts.indexed) {
      expect(part.visualLineBreakOffsets.length, lessThan(4));
      expect(part.blockIndex, 5 + index);
      expect(part.sourceParagraphIndex, 2);
      expect(part.isContinuation, index > 0);
      expect(part.layoutBreakBefore, index > 0);
      expect(part.charRange.start, 30 + offset);
      expect(part.drawableParts.single, same(part));
      final drawn = _draw(
        part.text,
        VisualLineBlockPlan(
          end: part.text.length,
          visualLineBreakOffsets: part.visualLineBreakOffsets,
          spacers: part.visualLineSpacers,
        ),
        width,
        indent: index == 0 ? 2 : 0,
      );
      addTearDown(drawn.paragraph.dispose);
      var local = 0;
      for (final rune in part.text.runes) {
        final length = rune > 0xffff ? 2 : 1;
        final expected = _box(whole, offset + local, length: length);
        final actual = _box(drawn, local, length: length);
        expect(actual.left, closeTo(expected.left, 0.001));
        expect(actual.top + height, closeTo(expected.top, 0.001));
        local += length;
      }
      height += drawn.paragraph.height;
      offset += part.text.length;
      expect(part.charRange.end, 30 + offset);
    }
    expect(height, closeTo(whole.paragraph.height, 0.001));
  });

  test('量字讓出幀後接續原字形，中英換行與補白和一次量完一致', () {
    const text = '一二三四五六七😀八九一二 three four 五六七八九，甲乙丙丁';
    final expected = _plan(text, 100);
    final probe = ParagraphProbe(shouldYield: () => true);
    addTearDown(probe.dispose);
    final steps = _engine.planBlockSteps(
      probe: probe,
      text: text,
      start: 0,
      maxBlockChars: 10000,
      textStyle: _style,
      contentWidth: 100,
      cellWidth: _cell,
      indentChars: 0,
    );
    final offsets = <int>[];
    final plans = <VisualLineBlockPlan>[];
    for (final step in steps) {
      if (step == null) {
        offsets.add(probe.glyphs.last.end);
      } else {
        plans.add(step);
      }
    }
    expect(offsets.take(4), [9, 17, 25, 33]);
    // 量完後，每行結束都能接續，過程不重新量字。
    expect(
      offsets.skip(4),
      List.filled(expected.visualLineBreakOffsets.length, text.length),
    );
    expect(plans.single.end, expected.end);
    expect(
      plans.single.visualLineBreakOffsets,
      expected.visualLineBreakOffsets,
    );
    expect(plans.single.spacers, _spacers(expected.spacers));
    expect(probe.glyphs, isEmpty);
  });

  test('量到段尾後分批交出，不再逐批重讀同一段的字形', () {
    for (final length in [230, 321]) {
      final text = '一' * length;
      final measured = <ShapedGrapheme>{};
      final probe = ParagraphProbe(shouldYield: () => true);
      final ends = <int>[];
      for (final plan in _engine.planBlockSteps(
        probe: probe,
        text: text,
        start: 0,
        maxBlockChars: 89,
        textStyle: _style,
        contentWidth: 400,
        cellWidth: _cell,
        indentChars: 2,
      )) {
        if (plan == null) {
          measured.addAll(probe.glyphs);
        } else {
          ends.add(plan.end);
        }
      }
      expect(ends, length == 230 ? [78, 158, 230] : [78, 158, 238, 321]);
      expect(measured.length, length);
      expect(probe.glyphs, isEmpty);
    }
  });

  test('跨量字視窗沿用換行時，字位、首行縮排與每批補白都和逐批重算相同', () {
    for (final text in [
      '一二三四五，六七八九。' * 87,
      '一二三四abc 56，七八「九😀十」……' * 31,
      '${'一二三四五六七八九十' * 27}${'hello ' * 65}九十一二',
    ]) {
      const limit = 67;
      const width = 160.0;
      final probe = ParagraphProbe(shouldYield: () => true);
      var cursor = 0;
      while (cursor < text.length) {
        final start = cursor;
        for (final plan in _engine.planBlockSteps(
          probe: probe,
          text: text,
          start: start,
          maxBlockChars: limit,
          textStyle: _style,
          contentWidth: width,
          cellWidth: _cell,
          indentChars: start == 0 ? 2 : 0,
        )) {
          if (plan == null) continue;
          final expected = _engine.planBlock(
            text: text,
            start: cursor,
            maxBlockChars: limit,
            textStyle: _style,
            contentWidth: width,
            cellWidth: _cell,
            indentChars: cursor == 0 ? 2 : 0,
          );
          expect(plan.end, expected.end, reason: '起點 $cursor');
          expect(plan.visualLineBreakOffsets, expected.visualLineBreakOffsets);
          expect(plan.spacers, _spacers(expected.spacers));
          final drawn = _draw(
            text.substring(cursor, plan.end),
            plan,
            width,
            indent: cursor == 0 ? 2 : 0,
          );
          drawn.paragraph.dispose();
          cursor = plan.end;
        }
        expect(cursor, greaterThan(start));
      }
      expect(cursor, text.length);
      expect(probe.glyphs, isEmpty);
    }
  });

  test('跳章時可以直接釋放讀到一半的段落', () {
    final probe = ParagraphProbe(shouldYield: () => true);
    const text = '一二三四五六七八九十';
    final paragraph = _layout.layoutProbe(text: text, textStyle: _style);
    probe.begin(paragraph);
    expect(probe.advance(text.length), isFalse);
    expect(paragraph.debugDisposed, isFalse);
    probe.dispose();
    expect(paragraph.debugDisposed, isTrue);
    expect(probe.glyphs, isEmpty);
  });

  test('英數字段夾在漢字中間時補到半格，補白平分兩側', () {
    const text = '一二abc三四';
    final plan = _plan(text, 200);
    // abc 寬 30，加上兩側最小間隙 5 是 35，補到 40：每側 5。
    expect(plan.spacers, _spacers(const [LineSpacer(2, 5), LineSpacer(5, 5)]));
    final drawn = _draw(text, plan, 200);
    expect(_box(drawn, 2).left, closeTo(45, 0.01));
    expect(_box(drawn, 5).left, closeTo(80, 0.01), reason: '「三」回到字格上');
  });

  test('補到半格時差在容許誤差內，補白照樣分得出來（不拋例外）', () {
    // i 寬 5，字距 0.005 讓它寬 5.005；加上兩側最小間隙 5 是 10.005，
    // 在容許誤差 0.01 內，補到 10。補白 4.995 比兩側間隙之和少一點點：
    // 原本 clamp 的下限比上限大，閱讀器排版時拋例外（0.3.6-beta.4 的
    // 崩潰日誌）。
    const style = BlockTextStyle(
      fontSize: _cell,
      lineHeight: 1.5,
      letterSpacing: 0.005,
    );
    const text = '一i二';
    final plan = _engine.planBlock(
      text: text,
      start: 0,
      maxBlockChars: 10000,
      textStyle: style,
      contentWidth: 200,
      cellWidth: _cell,
      indentChars: 0,
    );
    expect(plan.visualLineBreakOffsets, isEmpty);
    final total = plan.spacers.fold<double>(0, (sum, s) => sum + s.width);
    expect(total, closeTo(4.995, 0.02));
    expect(plan.spacers.first.width, greaterThanOrEqualTo(2.5 - 0.01));
  });

  test('數字也補到半格', () {
    const text = '一3二';
    final plan = _plan(text, 200);
    // 3 寬 12，加間隙 17，補到 20：每側 4。
    expect(plan.spacers, _spacers(const [LineSpacer(1, 4), LineSpacer(2, 4)]));
    expect(_box(_draw(text, plan, 200), 2).left, closeTo(40, 0.01));
  });

  test('另一側不需要間隙時，漢字側仍至少 1/8 格', () {
    // 123 寬 36：補到 40 共 4，平分是每側 2，低於漢字側的 2.5。
    expect(_plan('一123', 200).spacers, _spacers(const [LineSpacer(1, 2.5)]));
    const text = '「123一';
    final plan = _plan(text, 200);
    expect(
      plan.spacers,
      _spacers(const [LineSpacer(1, 1.5), LineSpacer(4, 2.5)]),
    );
    expect(_box(_draw(text, plan, 200), 4).left, closeTo(60, 0.01));
  });

  test('行首的英數字段貼齊左邊界，補白全放右側', () {
    const text = 'abc一二';
    final plan = _plan(text, 200);
    expect(plan.spacers, _spacers(const [LineSpacer(3, 10)]));
    final drawn = _draw(text, plan, 200);
    expect(_box(drawn, 0).left, closeTo(0, 0.01));
    expect(_box(drawn, 3).left, closeTo(40, 0.01));
  });

  test('段首縮排之後也算行首', () {
    const text = 'abc一';
    final plan = _plan(text, 200, indent: 2);
    expect(plan.spacers, _spacers(const [LineSpacer(3, 10)]));
    final drawn = _draw(text, plan, 200, indent: 2);
    expect(_box(drawn, 0).left, closeTo(40, 0.01), reason: '緊貼兩格縮排');
    expect(_box(drawn, 3).left, closeTo(80, 0.01));
  });

  test('行尾的英數字段不補右側', () {
    const text = '一二三abc四';
    final plan = _plan(text, 100);
    expect(plan.visualLineBreakOffsets, const [6]);
    expect(plan.spacers, _spacers(const [LineSpacer(3, 5)]));
    final drawn = _draw(text, plan, 100);
    expect(_box(drawn, 6).left, closeTo(0, 0.01));
  });

  test('鄰接全形標點的一側不另外留間隙', () {
    const text = '「abc」';
    final plan = _plan(text, 200);
    // 30 已是半格的倍數，兩側都是標點，不補。
    expect(plan.spacers, isEmpty);
    expect(_box(_draw(text, plan, 200), 4).left, closeTo(50, 0.01));
  });

  test('放不下的英文從字的開頭換行，下一行的字仍落在字格上', () {
    const text = '一abcdefgh ijklmn二';
    final plan = _plan(text, 120);
    expect(plan.visualLineBreakOffsets, const [10], reason: '從 ijklmn 開頭換行');
    // 第一行：abcdefgh（+空格）左側補 5；第二行 ijklmn 在行首，寬 50，
    // 右側補到 60。
    expect(
      plan.spacers,
      _spacers(const [LineSpacer(1, 5), LineSpacer(16, 10)]),
    );
    final drawn = _draw(text, plan, 120);
    expect(_box(drawn, 10).left, closeTo(0, 0.01));
    expect(_box(drawn, 16).left, closeTo(60, 0.01));
  });

  test('emoji 縮到剛好一格', () {
    const text = '一\u{1F600}二';
    final plan = _plan(text, 200);
    expect(plan.spacers, isEmpty, reason: 'emoji 佔一格，不當成英數字段');
    final drawn = _draw(text, plan, 200);
    final emoji = _box(drawn, 1, length: 2);
    // 縮小後的字級在 Linux 上量出 19.987；0.05px 仍遠小於沒縮時的 24px。
    expect(emoji.right - emoji.left, closeTo(_cell, 0.05));
    expect(_box(drawn, 3).left, closeTo(40, 0.05));
  });

  test('夾著英數字或 emoji 的行，行高與純中文行相同', () {
    const text = '一二三四五abc六\u{1F600}七八';
    final plan = _plan(text, 100);
    expect(plan.visualLineBreakOffsets, isNotEmpty);
    final drawn = _draw(text, plan, 100);
    final heights = {
      for (final line in drawn.paragraph.computeLineMetrics())
        line.height.toStringAsFixed(3),
    };
    expect(heights, hasLength(1));
    expect(double.parse(heights.single), closeTo(_cell * 1.5, 0.01));
  });

  test('emojiRuns 找出 emoji 的範圍，文字樣式的符號不算', () {
    expect(emojiRuns('a\u{1F600}b'), [(start: 1, end: 3)]);
    expect(emojiRuns('\u{1F44D}\u{1F3FD}'), [(start: 0, end: 4)], reason: '膚色');
    expect(emojiRuns('\u{1F1F9}\u{1F1FC}\u{1F1EF}\u{1F1F5}'), [
      (start: 0, end: 8),
    ], reason: '兩面國旗相連');
    expect(emojiRuns('1️⃣'), [(start: 0, end: 3)], reason: '鍵帽');
    expect(emojiRuns('❤️'), [(start: 0, end: 2)], reason: 'FE0F');
    expect(emojiRuns('© 2024 ™'), isEmpty);
    expect(emojiRuns('第3章'), isEmpty);
  });
}
