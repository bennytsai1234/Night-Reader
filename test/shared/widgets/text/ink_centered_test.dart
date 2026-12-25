import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

void main() {
  testWidgets('字墨中心對到行框中線，版面大小不變', (tester) async {
    const style = TextStyle(fontSize: 20, height: 1.4);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              UiText('日', key: ValueKey('ui'), style: style),
              Text('日', key: ValueKey('plain'), style: style),
            ],
          ),
        ),
      ),
    );

    final centered = tester.renderObject<RenderInkCentered>(
      find.descendant(
        of: find.byKey(const ValueKey('ui')),
        matching: find.byType(InkCentered),
      ),
    );
    final plainSize = tester.getSize(find.byKey(const ValueKey('plain')));
    expect(centered.size, plainSize);

    // 基線在行框中線下方 d：字墨中心在基線上方 0.38 個字高，位移就是兩者的差。
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byKey(const ValueKey('ui')),
        matching: find.byType(RichText),
      ),
    );
    final baseline = paragraph.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    final line = paragraph
        .getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: 1),
          boxHeightStyle: ui.BoxHeightStyle.max,
        )
        .single;
    final expected = baseline - (line.top + line.bottom) / 2 - 0.38 * 20;
    final offset = (paragraph.parentData! as BoxParentData).offset;
    expect(offset.dy, moreOrLessEquals(-expected));
  });

  testWidgets('基線跟著位移，同一排文字照基線對齊時字墨仍在同一條線', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              UiText('甲', style: TextStyle(fontSize: 20)),
              UiText('乙', style: TextStyle(fontSize: 10)),
            ],
          ),
        ),
      ),
    );
    double inkLine(String text) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(text), matching: find.byType(RichText)),
      );
      final baseline = paragraph.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      return paragraph.localToGlobal(Offset(0, baseline)).dy;
    }

    expect(inkLine('甲'), moreOrLessEquals(inkLine('乙')));
  });

  testWidgets('以表情符號開頭的字也照第一個完整的字置中字墨', (tester) async {
    const style = TextStyle(fontSize: 20, height: 1.4);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              UiText('日', key: ValueKey('cjk'), style: style),
              UiText('😀日', key: ValueKey('emoji'), style: style),
              UiText('👨‍👩‍👧日', key: ValueKey('joined'), style: style),
            ],
          ),
        ),
      ),
    );

    double shift(String key) {
      final centered = tester.renderObject<RenderInkCentered>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(InkCentered),
        ),
      );
      return (centered.child!.parentData! as BoxParentData).offset.dy;
    }

    expect(shift('cjk'), isNot(0));
    expect(shift('emoji'), moreOrLessEquals(shift('cjk')));
    expect(shift('joined'), moreOrLessEquals(shift('cjk')));
  });

  testWidgets('朗讀用的替代文字不影響字墨置中', (tester) async {
    const style = TextStyle(fontSize: 20, height: 1.4);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              UiText('日', key: ValueKey('cjk'), style: style),
              UiText.rich(
                TextSpan(text: '👨‍👩‍👧日', semanticsLabel: '家庭'),
                key: ValueKey('shorter'),
                style: style,
              ),
              UiText.rich(
                TextSpan(text: '日', semanticsLabel: ''),
                key: ValueKey('empty'),
                style: style,
              ),
            ],
          ),
        ),
      ),
    );

    double shift(String key) {
      final centered = tester.renderObject<RenderInkCentered>(
        find.descendant(
          of: find.byKey(ValueKey(key)),
          matching: find.byType(InkCentered),
        ),
      );
      return (centered.child!.parentData! as BoxParentData).offset.dy;
    }

    expect(shift('cjk'), isNot(0));
    expect(shift('shorter'), moreOrLessEquals(shift('cjk')));
    expect(shift('empty'), moreOrLessEquals(shift('cjk')));
  });
}
