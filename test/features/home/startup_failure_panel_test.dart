import 'package:drift/native.dart' show SqliteException;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/home/startup_failure_panel.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/clipboard.dart';

void main() {
  testWidgets('複製的錯誤詳情不帶當時要寫的內容，原因與位置還在', (tester) async {
    final clipboard = useClipboard(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: StartupFailurePanel(
            details: StartupFailurePanel.detailsOf(
              SqliteException(
                extendedResultCode: 13,
                message: 'database or disk is full',
                causingStatement: 'UPDATE "highlights" SET "note" = ?',
                parametersToStatement: ['合成備忘'],
              ),
              StackTrace.fromString('#0 save (package:a.dart:1:2)'),
            ),
            onRetry: () {},
          ),
        ),
      ),
    );

    await tester.tap(find.text('複製錯誤詳情'));
    await tester.pump();

    expect(clipboard.text, contains('SqliteException(13)'));
    expect(clipboard.text, contains('#0 save (package:a.dart:1:2)'));
    expect(clipboard.text, isNot(contains('合成備忘')));
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });
}
