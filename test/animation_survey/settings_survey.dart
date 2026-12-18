import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import 'survey_support.dart';

/// 「我的」兩區共用。先找到懶建的列、捲離浮動頁首，才開始量點擊。
class SettingsSurvey {
  SettingsSurvey(this.tester, this.area, this.prefix);

  final WidgetTester tester;
  final String area;
  final String prefix;
  int _index = 0;

  Finder get list => find.byType(GroupedListView).last;
  Finder text(String name) =>
      find.descendant(of: list, matching: find.text(name));

  Future<void> step(String label, Future<void> Function() action) => surveyStep(
    tester,
    area: area,
    key: '$prefix${(++_index).toString().padLeft(2, '0')}',
    label: label,
    action: action,
  );

  Future<void> open() => step(
    '點分頁：書架→我的',
    () => tester.tap(
      find.descendant(
        of: find.byType(FloatingTabBar),
        matching: find.text('我的'),
      ),
    ),
  );

  Future<void> show(Finder target) async {
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        target,
        100,
        scrollable: find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first,
      );
    }
    await showSurveyTarget(tester, target.first);
  }

  Future<void> tap(String label, Finder target) async {
    await show(target);
    await step(label, () => tester.tap(target.first));
  }

  Future<void> row(String label, String name) => tap(label, text(name));

  /// 選單與確認框的文字可能和底下的列相同，點最上層。
  Future<void> top(String label, String name) =>
      step(label, () => tester.tap(find.text(name).last));
}
