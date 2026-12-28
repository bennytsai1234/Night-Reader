import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<AiRepairSettings> open(
    WidgetTester tester,
    String saved, {
    Future<List<String>> Function(AiService service)? listModels,
    ValueChanged<String>? onCopyToAi,
  }) async {
    SharedPreferences.setMockInitialValues({
      if (saved.isNotEmpty) AiRepairSettings.serviceKey: saved,
    });
    final settings = AiRepairSettings(await SharedPreferences.getInstance());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: AiRepairSettingsPage(
          settings: settings,
          listModels: listModels,
          onCopyToAi: onCopyToAi,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return settings;
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  }

  test('資料說明列出 AI 找替換規則會送出的正文片段與遮蔽項目', () {
    final sent = aiSentSections.singleWhere(
      (section) => section.heading == '按「AI 找替換規則」時送出',
    );
    expect(sent.items, hasLength(5));
    expect(sent.items[3], contains('最多 10 個相似片段'));
    expect(sent.items[4], contains('最多 3 個可能誤刪的片段'));
    final hidden = aiSentSections.singleWhere(
      (section) => section.heading == '找替換規則與找廣告時不送',
    );
    expect(hidden.items.join(), contains('Cookie 的值'));
    expect(hidden.items.join(), contains('本地檔案路徑'));
  });

  testWidgets('only the page opened from an unset AI repair offers the '
      'clipboard way', (tester) async {
    await open(tester, '');
    expect(find.text('改用複製給 AI'), findsNothing);

    var copied = 0;
    await open(tester, '', onCopyToAi: (_) => copied++);
    await tester.scrollUntilVisible(
      find.text('改用複製給 AI'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('改用複製給 AI'));
    expect(copied, 1);
    await leave(tester);
  });

  testWidgets('the test row stays grey without an address or a model', (
    tester,
  ) async {
    Future<bool> enabled(String saved) async {
      await open(tester, saved);
      final row = tester
          .widget<GroupedRow>(
            find.widgetWithText(GroupedRow, '測試連線', skipOffstage: false),
          )
          .enabled;
      await leave(tester);
      return row;
    }

    expect(await enabled(''), isFalse);
    expect(await enabled('{"baseUrl":"https://ai.example/v1"}'), isFalse);
    expect(
      await enabled('{"baseUrl":"https://ai.example/v1","model":"repair"}'),
      isTrue,
    );
    expect(
      await enabled('{"baseUrl":"https://ai.example/v1","findModel":"finder"}'),
      isTrue,
    );
  });

  testWidgets('the test row follows the address while it is typed', (
    tester,
  ) async {
    await open(tester, '{"model":"repair"}');
    bool enabled() => tester
        .widget<GroupedRow>(
          find.widgetWithText(GroupedRow, '測試連線', skipOffstage: false),
        )
        .enabled;
    expect(enabled(), isFalse);

    final address = find.byType(TextField).first;
    await tester.enterText(address, 'https://ai.example/v1');
    await tester.pump();
    expect(enabled(), isTrue);

    await tester.enterText(address, ' ');
    await tester.pump();
    expect(enabled(), isFalse);
    await leave(tester);
  });

  testWidgets('picking a common service fills its address and its tested '
      'model', (tester) async {
    final settings = await open(
      tester,
      '{"baseUrl":"https://api.openai.com/v1","apiKey":"sk-1","model":"gpt"}',
    );
    expect(find.text('OpenAI'), findsOneWidget);

    await tester.tap(find.text('常用服務'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OpenCode Go').last);
    await tester.pumpAndSettle();
    await leave(tester);

    final go = aiServicePresets.first;
    final saved = await settings.read();
    expect(saved.baseUrl, go.baseUrl);
    expect(saved.model, go.model);
    expect(saved.apiKey, 'sk-1');
  });

  testWidgets('a service without a tested model leaves the model to pick', (
    tester,
  ) async {
    final settings = await open(
      tester,
      '{"baseUrl":"https://opencode.ai/inference/go/openai/v1",'
      '"apiKey":"sk-1","model":"deepseek-v4.1-flash"}',
    );
    await tester.tap(find.text('常用服務'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DeepSeek'));
    await tester.pumpAndSettle();
    expect(find.text('選擇'), findsOneWidget);
    await leave(tester);
    expect((await settings.read()).model, '');
  });

  testWidgets('the model for finding books is picked from the same list and '
      'can go back to the repair model', (tester) async {
    final settings = await open(
      tester,
      '{"baseUrl":"https://ai.example/v1","apiKey":"sk-1","model":"repair"}',
      listModels: (_) async => ['repair', 'finder'],
    );
    expect(find.text('同修書源'), findsOneWidget);
    await tester.tap(find.text('找書的模型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('finder'));
    await tester.pumpAndSettle();
    await leave(tester);
    expect(await settings.findModel(), 'finder');
    expect((await settings.read()).model, 'repair');

    await open(
      tester,
      '{"baseUrl":"https://ai.example/v1","apiKey":"sk-1","model":"repair",'
      '"findModel":"finder"}',
      listModels: (_) async => ['repair', 'finder'],
    );
    await tester.tap(find.text('找書的模型'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同修書源').last);
    await tester.pumpAndSettle();
    await leave(tester);
    expect(
      await AiRepairSettings(await SharedPreferences.getInstance()).findModel(),
      '',
    );
  });

  testWidgets('how many sites to repair at once is picked from a menu', (
    tester,
  ) async {
    final settings = await open(tester, '');
    expect(find.text('$aiDefaultConcurrency'), findsOneWidget);
    await tester.tap(find.text('同時修幾個網站'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('6 個'));
    await tester.pumpAndSettle();
    expect(await settings.concurrency(), 6);
  });

  testWidgets('a model list that comes back after the service changed is '
      'dropped', (tester) async {
    // 程式審查：列模型清單還沒回來就換了服務，舊服務的清單照樣跳出來，
    // 選了就把舊服務的模型寫進新服務。
    final pending = Completer<List<String>>();
    final settings = await open(
      tester,
      '{"baseUrl":"https://api.openai.com/v1","apiKey":"sk-1","model":""}',
      listModels: (_) => pending.future,
    );
    await tester.tap(find.text('模型'));
    await tester.pump();
    await tester.tap(find.text('常用服務'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DeepSeek'));
    await tester.pumpAndSettle();

    pending.complete(['gpt-old']);
    await tester.pumpAndSettle();

    expect(find.text('gpt-old'), findsNothing);
    await leave(tester);
    expect((await settings.read()).model, '');
  });
}
