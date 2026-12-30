import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 寫著 [key] 的那一行字往下移了多少。
double shift(WidgetTester tester, String key) {
  final centered = tester.renderObject<RenderInkCentered>(
    find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(InkCentered),
    ),
  );
  return (centered.child!.parentData! as BoxParentData).offset.dy;
}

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

  testWidgets('欄寬一格一格在變時不重新量字；字或字級變了才量', (tester) async {
    final width = ValueNotifier<double>(200);
    final look = ValueNotifier((text: '小標籤', size: 20.0));
    addTearDown(width.dispose);
    addTearDown(look.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: ListenableBuilder(
              listenable: Listenable.merge([width, look]),
              builder: (context, _) => SizedBox(
                width: width.value,
                child: InkCentered(
                  child: _CountedText(
                    look.value.text,
                    style: TextStyle(fontSize: look.value.size),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final centered = tester.renderObject<RenderInkCentered>(
      find.byType(InkCentered),
    );
    double offset() => (centered.child!.parentData! as BoxParentData).offset.dy;
    final paragraph = centered.child! as _CountedParagraph;
    final first = offset();
    expect(paragraph.measured, 1);

    for (final next in [190.0, 180.0, 170.0]) {
      width.value = next;
      await tester.pump();
      expect(paragraph.size.width, lessThanOrEqualTo(next));
      expect(offset(), first);
    }
    expect(paragraph.measured, 1);

    look.value = (text: '小標籤', size: 40);
    await tester.pump();
    expect(paragraph.measured, 2);
    expect(offset(), moreOrLessEquals(first * 2));

    look.value = (text: '別的字', size: 40);
    await tester.pump();
    expect(paragraph.measured, 3);
  });

  testWidgets('窄到一個字都放不下的單行字，變寬後和一開始就這麼寬的一樣高', (tester) async {
    final width = ValueNotifier<double>(300);
    addTearDown(width.dispose);
    Future<double> widened(double from) async {
      await tester.pumpWidget(const SizedBox.shrink());
      width.value = from;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: ValueListenableBuilder(
                valueListenable: width,
                builder: (context, value, _) => SizedBox(
                  width: value,
                  child: const UiText(
                    '日常用字',
                    key: ValueKey('ui'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 17, height: 1.3),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      width.value = 300;
      await tester.pump();
      return shift(tester, 'ui');
    }

    final whole = await widened(300);
    expect(whole, isNot(0));
    for (final narrow in [0.0, 6.0, 20.0]) {
      expect(await widened(narrow), whole, reason: '從 $narrow 寬拉開');
    }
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

    expect(shift(tester, 'cjk'), isNot(0));
    expect(shift(tester, 'emoji'), moreOrLessEquals(shift(tester, 'cjk')));
    expect(shift(tester, 'joined'), moreOrLessEquals(shift(tester, 'cjk')));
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

    expect(shift(tester, 'cjk'), isNot(0));
    expect(shift(tester, 'shorter'), moreOrLessEquals(shift(tester, 'cjk')));
    expect(shift(tester, 'empty'), moreOrLessEquals(shift(tester, 'cjk')));
  });
}

/// 數量過幾次字框的一段字。
class _CountedText extends RichText {
  _CountedText(String text, {required TextStyle style})
    : super(
        text: TextSpan(text: text, style: style),
      );

  @override
  RenderParagraph createRenderObject(BuildContext context) =>
      _CountedParagraph(text, textDirection: TextDirection.ltr);
}

class _CountedParagraph extends RenderParagraph {
  _CountedParagraph(super.text, {required super.textDirection});

  int measured = 0;

  @override
  List<TextBox> getBoxesForSelection(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
    ui.BoxWidthStyle boxWidthStyle = ui.BoxWidthStyle.tight,
  }) {
    measured++;
    return super.getBoxesForSelection(
      selection,
      boxHeightStyle: boxHeightStyle,
      boxWidthStyle: boxWidthStyle,
    );
  }
}
