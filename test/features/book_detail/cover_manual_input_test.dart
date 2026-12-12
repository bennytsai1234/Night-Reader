import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/cover/cover_manual_input.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

void main() {
  testWidgets('網址欄沒有字時「確定」灰著、完成鍵不送出；有字才能按', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: CoverManualInput(
            urlController: controller,
            onPickImage: () async {},
          ),
        ),
      ),
    );

    VoidCallback? confirmPressed() => tester
        .widget<GlassTextButton>(find.widgetWithText(GlassTextButton, '確定'))
        .onPressed;
    expect(confirmPressed(), isNull);

    // 空的時候完成鍵不送出（送出會要 Provider，沒有的話會丟錯）。
    await tester.showKeyboard(find.byType(TextField));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(confirmPressed(), isNull);

    await tester.enterText(find.byType(TextField), 'https://a.example/c.jpg');
    await tester.pump();
    expect(confirmPressed(), isNotNull);
  });
}
