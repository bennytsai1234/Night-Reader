import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

void main() {
  testWidgets('搜尋框點外面退出輸入並保留內容，點清除仍可接著輸入', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(body: SearchField(controller: controller)),
      ),
    );
    final field = find.byType(TextField);
    await tester.enterText(field, '書');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.cancel_rounded));
    await tester.pump();
    expect(controller.text, isEmpty);
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('書源');
    await tester.pump();
    await tester.tapAt(const Offset(200, 200));
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(controller.text, '書源');
  });

  testWidgets('放不下的字送出或點外面離開輸入後，捲回開頭；再點進去照系統行為', (tester) async {
    for (final direction in TextDirection.values) {
      final controller = TextEditingController();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Directionality(
            textDirection: direction,
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 240,
                  child: SearchField(controller: controller),
                ),
              ),
            ),
          ),
        ),
      );
      final field = find.byType(TextField);
      ScrollPosition position() => tester
          .state<ScrollableState>(
            find.descendant(of: field, matching: find.byType(Scrollable)),
          )
          .position;
      final ltr = direction == TextDirection.ltr;
      for (final leave in [
        () => tester.testTextInput.receiveAction(TextInputAction.search),
        () => tester.tapAt(const Offset(200, 400)),
      ]) {
        await tester.tap(field);
        await tester.enterText(field, '');
        await tester.pump();
        await tester.enterText(field, '很長的書名' * 8);
        await tester.pumpAndSettle();
        expect(position().maxScrollExtent, greaterThan(100));
        final end = ltr ? position().maxScrollExtent : 0.0;
        expect(position().pixels, moreOrLessEquals(end, epsilon: 4));

        await leave();
        await tester.pumpAndSettle();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        expect(position().pixels, ltr ? 0 : position().maxScrollExtent);

        // 輸入法選字和送出落在同一格：系統排在後面的「捲到游標」不能蓋過去。
        await tester.tap(field);
        await tester.pump();
        await tester.enterText(field, '更長的書名' * 9);
        await leave();
        await tester.pumpAndSettle();
        expect(position().pixels, ltr ? 0 : position().maxScrollExtent);
      }
      await tester.pumpWidget(const SizedBox());
      controller.dispose();
    }
  });

  testWidgets('tapping anywhere on the capsule focuses the field', (
    tester,
  ) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: SearchField(controller: controller, hintText: '搜尋'),
          ),
        ),
      ),
    );
    final field = tester.getRect(find.byType(SearchField));
    expect(field.height, SearchField.height);

    // 放大鏡。
    await tester.tap(find.byIcon(Icons.search_rounded));
    await tester.pump();
    expect(tester.binding.focusManager.primaryFocus?.context, isNotNull);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();

    // 膠囊上緣（字高之外）。
    await tester.tapAt(Offset(field.center.dx, field.top + 3));
    await tester.pump();
    expect(
      tester.binding.focusManager.primaryFocus?.context?.widget,
      isA<Focus>(),
    );
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('搜尋中清除鈕的位置原地淡換成「結束」，字的寬度不變', (tester) async {
    final controller = TextEditingController(text: '夜航');
    addTearDown(controller.dispose);
    var stopped = 0;
    Widget page({required bool searching}) => MaterialApp(
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
      home: Scaffold(
        body: SearchField(
          controller: controller,
          onStop: searching ? () => stopped++ : null,
        ),
      ),
    );
    await tester.pumpWidget(page(searching: false));
    final clear = tester.getRect(find.byTooltip('清除'));
    final text = tester.getRect(find.byType(EditableText));

    await tester.pumpWidget(page(searching: true));
    await tester.pump(AppMotion.fade ~/ 2);
    // 淡換途中兩個圖示都在同一格。
    final cross = tester.getRect(find.byIcon(Icons.cancel_rounded));
    final stop = tester.getRect(find.byIcon(Icons.stop_circle_rounded));
    expect(stop.center, cross.center);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byTooltip('結束搜尋')), clear);
    expect(tester.getRect(find.byType(EditableText)), text);
    await tester.tap(find.byTooltip('結束搜尋'));
    expect(stopped, 1);
    expect(controller.text, '夜航');

    // 搜尋中把字刪光，照樣能結束。
    controller.clear();
    await tester.pump();
    expect(find.byTooltip('結束搜尋'), findsOneWidget);
    await tester.pumpWidget(page(searching: false));
    await tester.pumpAndSettle();
    expect(find.byTooltip('結束搜尋'), findsNothing);
    expect(find.byTooltip('清除'), findsNothing);
  });

  testWidgets('字和提示字都只有一行：長字往左捲，放大到最大時提示字縮到放得下', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    for (final scale in [1.0, 1.5, 2.0]) {
      controller.clear();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 224,
                  height: AppGlass.buttonSize,
                  child: SearchField(
                    controller: controller,
                    hintText: '搜尋規則名稱、分組',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final hint = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('搜尋規則名稱、分組'),
          matching: find.byType(RichText),
        ),
      );
      expect(hint.didExceedMaxLines, isFalse, reason: '字級 $scale');
      final field = tester.getRect(find.byType(SearchField));
      final short = tester.getRect(find.byType(EditableText));
      expect(short.center.dy, moreOrLessEquals(field.center.dy, epsilon: 0.5));
      expect(short.height, lessThanOrEqualTo(field.height));

      await tester.enterText(find.byType(TextField), '一個長到放不下的書名' * 3);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byType(EditableText)).height,
        short.height,
        reason: '字級 $scale',
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('放大後縮小的提示字和放大鏡同一個中心，縮到底還放不下就收在「…」', (tester) async {
    const long = '搜尋書源名稱、網址、分組與說明裡的每一個字';
    for (final (scale, hintText, whole) in [
      (1.3, '搜尋書源名稱、網址', true),
      (2.0, '搜尋書源名稱、網址', true),
      (2.0, long, false),
    ]) {
      final reason = '字級 $scale、「$hintText」';
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  // 寬 320 的手機上，兩側圓鈕之間剩的寬度。
                  width: 176,
                  height: AppGlass.buttonSize,
                  child: SearchField(
                    controller: TextEditingController(),
                    hintText: hintText,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final hint = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text(hintText),
          matching: find.byType(RichText),
        ),
      );
      final fontSize = hint.textScaler.scale(hint.text.style!.fontSize!);
      expect(fontSize, lessThan(15 * scale), reason: '$reason：有縮小');
      expect(fontSize, greaterThanOrEqualTo(15 * 0.75 - 0.01), reason: reason);
      expect(hint.didExceedMaxLines, !whole, reason: reason);
      final baseline = hint
          .localToGlobal(
            Offset(
              0,
              hint.getDryBaseline(hint.constraints, TextBaseline.alphabetic)!,
            ),
          )
          .dy;
      final editable = tester.renderObject<RenderBox>(
        find.byType(EditableText),
      );
      final typed = editable
          .localToGlobal(
            Offset(
              0,
              editable.getDryBaseline(
                editable.constraints,
                TextBaseline.alphabetic,
              )!,
            ),
          )
          .dy;
      expect(
        baseline - RenderInkCentered.inkCenter * fontSize,
        moreOrLessEquals(
          typed - RenderInkCentered.inkCenter * 15 * scale,
          epsilon: 0.5,
        ),
        reason: '$reason：字墨和輸入的字同一個中心',
      );
    }
  });
}
