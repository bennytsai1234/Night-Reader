import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/features/settings/webdav_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 窄手機、一般字級時，填網址的範例文字一行看得完；開始打字、清空時下面的列
/// 都不動。

/// [text] 在手機上大約多寬。測試預設字型的英數字和漢字一樣寬，直接量會寬出
/// 快一倍；用系統的思源黑體量「https://example.com」，一個字平均 0.527 個字級。
double _widthOf(String text, double fontSize) =>
    text.runes.fold(0.0, (sum, rune) => sum + (rune < 0x2E80 ? 0.53 : 1)) *
    fontSize;

void main() {
  late AppDatabase db;

  setUp(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  final pages = <String, (Widget Function(), List<String>)>{
    '新增書源': (() => const SourceEditorPage(), ['書源名稱', '書源網址']),
    'WebDAV': (
      () => WebDavSettingsPage(
        sync: SyncService(
          runner: runSyncWorkInline,
          storeFactory: (_, _, _) => null,
        ),
      ),
      ['網址'],
    ),
    'AI 服務': (
      () => AiRepairSettingsPage(
        settings: AiRepairSettings(GetIt.instance<SharedPreferences>()),
      ),
      ['服務網址'],
    ),
  };

  for (final width in [320.0, 360.0]) {
    for (final MapEntry(key: name, value: (page, labels)) in pages.entries) {
      testWidgets('寬 $width 的$name：範例文字一行看得完，打字與清空時下面不動', (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = Size(width, 844);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: page(),
          ),
        );
        await tester.pumpAndSettle();

        // 列的上緣，由上往下；[GroupedTextFieldRow] 與 [GroupedRow] 都算。
        List<double> tops() => [
          for (final row
              in find
                  .byWidgetPredicate(
                    (widget) =>
                        widget is GroupedTextFieldRow || widget is GroupedRow,
                  )
                  .evaluate())
            tester.getTopLeft(find.byWidget(row.widget)).dy,
        ];

        for (final label in labels) {
          final row = find.ancestor(
            of: find.text(label),
            matching: find.byType(GroupedTextFieldRow),
          );
          final hint = tester.widget<GroupedTextFieldRow>(row).hintText!;
          final text = tester.renderObject<RenderParagraph>(
            find.descendant(of: row, matching: find.text(hint)),
          );
          expect(
            _widthOf(hint, text.text.style!.fontSize!),
            lessThanOrEqualTo(text.constraints.maxWidth),
            reason: '$hint 一行放不下',
          );

          final before = tops();
          expect(before.length, greaterThan(2));
          final field = find.descendant(
            of: row,
            matching: find.byType(TextField),
          );
          for (final typed in ['h', 'https://site.example/a', '']) {
            await tester.enterText(field, typed);
            await tester.pump();
            expect(tops(), before, reason: '$label 填「$typed」');
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      });
    }
  }
}
