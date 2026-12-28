import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/opener.dart';

final _source = BookSource(
  bookSourceUrl: 'https://site.example',
  bookSourceName: '範例書閣',
);

void main() {
  final theme = buildAppTheme(AppStyle.paper, Brightness.light);

  Future<AiRepairSettings> settings({bool withPreferences = false}) async {
    SharedPreferences.setMockInitialValues({
      if (withPreferences)
        for (final task in AiTaskPreference.values) task.key: task.title,
    });
    final settings = AiRepairSettings(await SharedPreferences.getInstance());
    await settings.save((
      baseUrl: 'https://ai.example/v1',
      apiKey: '',
      model: 'm',
      effort: '',
    ));
    return settings;
  }

  Future<void> edit(WidgetTester tester, String title, String text) async {
    await tester.tap(find.text(title).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, text);
    await tester.pumpAndSettle();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
  }

  testWidgets('修書源與找替換規則的偏好在 AI 服務頁各一列，存了下次還在、清空就沒了', (tester) async {
    final saved = await settings();
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        MaterialApp(
          theme: theme,
          home: AiRepairSettingsPage(settings: saved),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('找替換規則偏好'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
    }

    await open();
    expect(find.text('未設定'), findsNWidgets(2));
    await edit(tester, '修書源偏好', ' 少用程式 ');
    expect(find.text('少用程式'), findsOneWidget);
    expect(await AiTaskPreference.repair.load(), '少用程式');
    expect(await AiTaskPreference.replaceRule.load(), isEmpty);

    await open();
    expect(find.text('少用程式'), findsOneWidget);
    await edit(tester, '修書源偏好', '');
    expect(find.text('未設定'), findsNWidgets(2));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey(AiTaskPreference.repair.key), isFalse);
  });

  // 開始後不跑：不連真的書源與服務。先放掉佔著的位置，頁面拆掉也不會開始。
  void dropBeforeStart(RepairRuns runs) => runs.current!
    ..disposeWork()
    ..dispose();

  testWidgets('改用複製給 AI 時用剛在設定頁改好的偏好，遮住尚未設完的服務金鑰', (tester) async {
    SharedPreferences.setMockInitialValues({
      AiTaskPreference.repair.key: '改前',
      AiRepairSettings.serviceKey: '{"apiKey":"test-secret-key"}',
    });
    await pumpOpener(
      tester,
      (context) => openAiRepair(context, _source, runs: RepairRuns()),
      label: '修復',
      theme: theme,
    );
    await tester.tap(find.text('修復'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('設定 AI 服務'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('修書源偏好'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await edit(tester, '修書源偏好', '新偏好 test-secret-key');
    await tester.scrollUntilVisible(
      find.text('改用複製給 AI'),
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('改用複製給 AI'));
    // 轉場結束前就拆掉修復頁，不啟動校驗或試抓。
    await tester.pump();
    final page = tester.widget<AiRepairPage>(
      find.byType(AiRepairPage, skipOffstage: false),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(page.session.preference, contains('新偏好'));
    expect(page.session.preference, isNot(contains('test-secret-key')));
  });

  testWidgets('單一與整批的 AI 修復開始時帶著存好的修書源偏好', (tester) async {
    final saved = await settings(withPreferences: true);
    for (final batch in [false, true]) {
      final runs = RepairRuns();
      await pumpOpener(
        tester,
        (context) => batch
            ? openSourceRepair(
                context,
                [_source],
                title: abnormalRepairTitle,
                settings: saved,
                runs: runs,
              )
            : openAiRepair(context, _source, settings: saved, runs: runs),
        label: '修復',
        theme: theme,
      );
      await tester.tap(find.text('修復'));
      for (var i = 0; i < 5 && runs.current == null; i++) {
        await tester.idle();
      }
      expect(switch (runs.current) {
        SingleRepairRun(:final session) => session.preference,
        BatchRepairRun(:final batch) => batch.preference,
        _ => null,
      }, '修書源偏好');
      dropBeforeStart(runs);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('建立書源的開始頁有自己的偏好，按開始時帶著', (tester) async {
    final saved = await settings(withPreferences: true);
    final runs = RepairRuns();
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: AiCreateSourcePage(
          settings: saved,
          runs: runs,
          sources: () async => const [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('建立書源偏好'), findsNWidgets(2), reason: '標題與存好的內容');
    await edit(tester, '建立書源偏好', '優先用手機版網頁');
    await tester.enterText(find.byType(TextField).first, 'site.example');
    await tester.pump();
    await tester.tap(find.text('開始建立'));
    for (var i = 0; i < 10 && runs.current == null; i++) {
      await tester.idle();
    }
    expect((runs.current! as SingleRepairRun).session.preference, '優先用手機版網頁');
    dropBeforeStart(runs);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
