import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/search_field.dart';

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
}
