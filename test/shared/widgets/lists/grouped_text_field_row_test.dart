import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';

void main() {
  Future<void> pumpRow(
    WidgetTester tester,
    Widget row, {
    double textScale = 1,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(body: Center(child: row)),
        ),
      ),
    );
  }

  Rect rowRect(WidgetTester tester) =>
      tester.getRect(find.byType(GroupedTextFieldRow));

  /// 列裡某個元件的範圍，以列的左上角為原點。
  Rect local(WidgetTester tester, Finder finder) =>
      tester.getRect(finder).shift(-rowRect(tester).topLeft);

  /// 骨架裡左緣落在 [left]～[right] 之間的形狀（標籤欄、輸入欄、按鈕各一欄）。
  List<Rect> marksIn(GroupedItemShape shape, double left, double right) => [
    for (final mark in shape.marks)
      if (mark.rect.left >= left - 0.5 && mark.rect.left < right) mark.rect,
  ];

  GroupedItemShape skeletonOf(WidgetTester tester) {
    final element = tester.element(find.byType(GroupedTextFieldRow));
    return (element.widget as GroupedTextFieldRow).skeletonShape(
      element,
      width: rowRect(tester).width,
    );
  }

  GroupedTextFieldRow keyRow({String? errorText}) => GroupedTextFieldRow(
    label: '金鑰',
    controller: TextEditingController(text: 'sk-abcdef'),
    obscureText: true,
    errorText: errorText,
    suffix: PasswordRevealButton(revealed: false, onPressed: () {}),
  );

  testWidgets('填了字以後，放不下一行的提示字不把列撐高', (tester) async {
    Future<double> heightOf(String? hint, double textScale) async {
      await pumpRow(
        tester,
        GroupedTextFieldRow(
          label: '網址',
          controller: TextEditingController(text: 'https://dav.example'),
          hintText: hint,
        ),
        textScale: textScale,
      );
      return rowRect(tester).height;
    }

    final long = 'https://dav.example.com/dav/' * 4;
    for (final scale in [1.0, 2.0]) {
      expect(await heightOf(long, scale), await heightOf(null, scale));
    }
  });

  testWidgets('一般字級的窄螢幕，提示字放不下時也換行、不截斷，骨架一樣高', (tester) async {
    const hint = '例如: https://example.com';
    GroupedTextFieldRow row(String text) => GroupedTextFieldRow(
      label: '書源網址',
      controller: TextEditingController(text: text),
      hintText: hint,
    );
    Future<double> heightAt(double width, String text) async {
      await pumpRow(tester, SizedBox(width: width, child: row(text)));
      return rowRect(tester).height;
    }

    final typed = await heightAt(288, 'https://a.example');
    final shown = await heightAt(288, '');
    expect(shown, greaterThan(typed));
    expect(
      tester.renderObject<RenderParagraph>(find.text(hint)).didExceedMaxLines,
      isFalse,
    );
    expect(skeletonOf(tester).height, moreOrLessEquals(shown, epsilon: 0.5));

    // 放得下的寬度照舊一行。
    expect(await heightAt(600, ''), typed);
  });

  testWidgets('大字級的提示字換行時，骨架和內容一樣高，標籤位置也一樣', (tester) async {
    for (final suffix in [
      null,
      PasswordRevealButton(revealed: false, onPressed: () {}),
    ]) {
      await pumpRow(
        tester,
        GroupedTextFieldRow(
          label: '網址',
          controller: TextEditingController(),
          hintText: '例如 https://dav.example.com/dav/，沒有就留空',
          suffix: suffix,
        ),
        textScale: 2,
      );
      final shape = skeletonOf(tester);
      expect(
        shape.height,
        moreOrLessEquals(rowRect(tester).height, epsilon: 0.5),
      );
      expect(
        shape.marks.first.rect.center.dy,
        moreOrLessEquals(local(tester, find.text('網址')).center.dy, epsilon: 1),
      );
    }
  });

  testWidgets('單行輸入框被右側按鈕撐高時，標籤、字與按鈕都在列的中線上', (tester) async {
    await pumpRow(tester, keyRow());
    final row = rowRect(tester).height / 2;
    for (final part in [
      find.text('金鑰'),
      find.byType(EditableText),
      find.byType(Icon),
    ]) {
      expect(
        local(tester, part).center.dy,
        moreOrLessEquals(row, epsilon: 0.5),
      );
    }
  });

  testWidgets('單行輸入框列的骨架：標籤、字、按鈕各一欄，位置和內容一樣', (tester) async {
    await pumpRow(tester, keyRow());
    final shape = skeletonOf(tester);
    expect(
      shape.height,
      moreOrLessEquals(rowRect(tester).height, epsilon: 0.5),
    );
    final label = local(tester, find.text('金鑰'));
    final field = local(tester, find.byType(EditableText));
    final icon = local(tester, find.byType(Icon));
    const labelLeft = AppGrouped.rowPadding;
    const fieldLeft = AppGrouped.rowPadding + 96;
    final labelMarks = marksIn(shape, labelLeft, fieldLeft);
    final fieldMarks = marksIn(shape, fieldLeft, icon.left - 1);
    final iconMarks = marksIn(shape, icon.left - 1, double.infinity);
    expect(labelMarks, hasLength(1));
    expect(fieldMarks, hasLength(1));
    expect(iconMarks, hasLength(1));
    expect(
      labelMarks.single.center.dy,
      moreOrLessEquals(label.center.dy, epsilon: 0.5),
    );
    expect(
      fieldMarks.single.center.dy,
      moreOrLessEquals(field.center.dy, epsilon: 0.5),
    );
    expect(
      iconMarks.single.center.dy,
      moreOrLessEquals(icon.center.dy, epsilon: 0.5),
    );
  });

  testWidgets('單行輸入框出現錯誤訊息時，標籤仍和字同一條中線', (tester) async {
    await pumpRow(tester, keyRow(errorText: '金鑰格式不對'));
    final label = local(tester, find.text('金鑰'));
    final field = local(tester, find.byType(EditableText));
    expect(label.center.dy, moreOrLessEquals(field.center.dy, epsilon: 0.5));
    expect(find.text('金鑰格式不對'), findsOneWidget, reason: '錯誤訊息排在輸入框下面');
    expect(local(tester, find.text('金鑰格式不對')).top, greaterThan(field.bottom));
  });

  testWidgets('大字級時標籤換成兩行：骨架和內容一樣高，標籤與字都置中', (tester) async {
    await pumpRow(
      tester,
      GroupedTextFieldRow(
        label: '書源分組名稱',
        controller: TextEditingController(text: '分組'),
      ),
      textScale: 2,
    );
    final label = local(tester, find.text('書源分組名稱'));
    final field = local(tester, find.byType(EditableText));
    expect(label.height, greaterThan(field.height), reason: '這個情境要讓標籤換行、比輸入框高');
    final shape = skeletonOf(tester);
    final height = rowRect(tester).height;
    expect(shape.height, moreOrLessEquals(height, epsilon: 0.5));
    expect(label.center.dy, moreOrLessEquals(height / 2, epsilon: 0.5));
    expect(field.center.dy, moreOrLessEquals(height / 2, epsilon: 0.5));
  });

  testWidgets('沒有標籤的單行輸入框：骨架的字條和提示字同一條中線', (tester) async {
    await pumpRow(tester, const GroupedTextFieldRow(hintText: '搜尋書源'));
    final hint = local(tester, find.text('搜尋書源'));
    final shape = skeletonOf(tester);
    expect(
      shape.height,
      moreOrLessEquals(rowRect(tester).height, epsilon: 0.5),
    );
    expect(shape.marks, hasLength(1));
    expect(
      shape.marks.single.rect.center.dy,
      moreOrLessEquals(hint.center.dy, epsilon: 0.5),
    );
  });

  testWidgets('多行輸入框不帶左欄標籤：框從列的內距起撐滿，骨架和內容一樣高', (tester) async {
    await pumpRow(
      tester,
      GroupedTextFieldRow(
        controller: TextEditingController(text: '一\n二\n三'),
        minLines: 3,
        maxLines: 3,
      ),
    );
    final field = local(tester, find.byType(EditableText));
    expect(field.left, moreOrLessEquals(AppGrouped.rowPadding, epsilon: 0.5));
    expect(
      skeletonOf(tester).height,
      moreOrLessEquals(rowRect(tester).height, epsilon: 0.5),
    );
    expect(
      () => GroupedTextFieldRow(label: '備註', maxLines: 3),
      throwsAssertionError,
      reason: '多行框的欄位名放在上面單獨一列',
    );
  });

  for (final scale in [1.0, 1.15, 1.3, 2.0]) {
    testWidgets('多行輸入框剛好排滿一行時，骨架和內容一樣高：字級 $scale', (tester) async {
      final text = TextEditingController();
      addTearDown(text.dispose);
      // 各種手機寬度；行尾剩下的空間不到游標寬時，最後一個字換到下一行。
      for (var width = 384.0; width <= 412; width++) {
        await pumpRow(
          tester,
          SizedBox(
            width: width,
            child: GroupedTextFieldRow(
              controller: text,
              minLines: 1,
              maxLines: 8,
            ),
          ),
          textScale: scale,
        );
        for (var i = 8; i <= 56; i++) {
          text.text = '字' * i;
          await tester.pump();
          expect(
            skeletonOf(tester).height,
            moreOrLessEquals(rowRect(tester).height, epsilon: 0.5),
            reason: '寬 $width、$i 個字',
          );
        }
      }
    });
  }

  testWidgets('多行輸入框的提示字換行時，骨架和內容一樣高，字條對著每一行', (tester) async {
    final hint = '想去掉什麼，例如：網站自己加的廣告、網址與求票的話';
    for (final scale in [1.0, 1.3, 2.0]) {
      for (final (minLines, maxLines) in [(1, 5), (3, 6), (null, 3)]) {
        for (final text in ['', '短']) {
          await pumpRow(
            tester,
            SizedBox(
              width: 288,
              child: GroupedTextFieldRow(
                controller: TextEditingController(text: text),
                hintText: hint,
                minLines: minLines,
                maxLines: maxLines,
              ),
            ),
            textScale: scale,
          );
          final shape = skeletonOf(tester);
          final reason = '字級 $scale、$minLines～$maxLines 行、「$text」';
          expect(
            shape.height,
            moreOrLessEquals(rowRect(tester).height, epsilon: 0.5),
            reason: reason,
          );
          if (text.isNotEmpty) continue;
          final shown = local(tester, find.text(hint));
          final marks = [for (final mark in shape.marks) mark.rect];
          expect(marks.length, greaterThan(1), reason: reason);
          final line = shown.height / marks.length;
          for (final (i, mark) in marks.indexed) {
            expect(
              mark.center.dy,
              moreOrLessEquals(shown.top + line * (i + 0.5), epsilon: 1),
              reason: '$reason 第 ${i + 1} 行',
            );
          }
        }
      }
    }
  });

  testWidgets('同字級的輸入框共用量過的行高；行數不固定的才照字算', (tester) async {
    final scaler = _CountingScaler();
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(textScaler: scaler),
          child: Builder(
            builder: (inner) {
              context = inner;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    const style = TextStyle(fontSize: 17, height: 1.3);
    double height(String text, {int? maxLines, int? minLines}) =>
        groupedTextFieldShape(
          context,
          style: style,
          width: 100,
          text: text,
          maxLines: maxLines,
          minLines: minLines,
        ).height;

    final line = height('', maxLines: 1);
    scaler.asked.clear();
    // 換算一次字號算條的粗細，除此之外不再排字。
    expect(height('', maxLines: 1), line);
    expect(height('', maxLines: 4, minLines: 4), closeTo(line * 4, 0.01));
    expect(scaler.asked, hasLength(2));

    final long = '字' * 60;
    expect(height(long, maxLines: 1), line);
    expect(height(long, maxLines: 3, minLines: 1), closeTo(line * 3, 0.01));
    expect(height(long), greaterThan(line * 3));
    expect(height('字', maxLines: 6, minLines: 2), closeTo(line * 2, 0.01));
  });
}

class _CountingScaler extends TextScaler {
  final List<double> asked = [];

  @override
  double scale(double fontSize) {
    asked.add(fontSize);
    return fontSize;
  }

  @override
  double get textScaleFactor => 1;
}
