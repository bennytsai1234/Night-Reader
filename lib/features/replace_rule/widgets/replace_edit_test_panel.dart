import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_switcher.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 規則除錯：輸入測試文字，即時顯示替換結果。交出一組一組的
/// [GroupedSection]，理由同 `replaceEditFormSections`。
///
/// [testResult] 是試跑的結果；第一次試跑還沒跑完時是 null，結果區畫骨架。
/// 規則把字全刪光是空字串，寫「(無結果)」。
List<GroupedSection> replaceEditTestSections(
  BuildContext context, {
  required TextEditingController testInputCtrl,
  required String? testResult,
}) => [
  GroupedSection(
    margin: EdgeInsets.zero,
    children: [
      GroupedRow(title: '測試原文', showChevron: false),
      GroupedTextFieldRow(
        controller: testInputCtrl,
        maxLines: 3,
        style: AppTextStyles.bodySm.copyWith(
          height: 1.3,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
    ],
  ),
  GroupedSection(
    margin: EdgeInsets.zero,
    topGap: AppSpacing.lg,
    children: [
      GroupedContent(
        child: _TestResult(input: testInputCtrl, result: testResult),
      ),
    ],
  ),
];

class _TestResult extends StatelessWidget implements GroupedSkeletonItem {
  const _TestResult({required this.input, required this.result});

  final TextEditingController input;
  final String? result;

  static TextStyle _style(BuildContext context) =>
      AppTextStyles.bodySm.copyWith(
        color: AppChrome.of(context).sectionText,
        fontFamily: 'monospace',
      );

  /// 結果區寫的字；還沒跑完是 null。
  String? _shown(BuildContext context) => switch (result) {
    null => null,
    '' => context.ui('(無結果)'),
    final result => result,
  };

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.text(
    context,
    _shown(context) ?? input.text,
    style: _style(context),
    width: width,
    fill: true,
  );

  @override
  Widget build(BuildContext context) {
    final style = _style(context);
    // 試跑在另一個 isolate，結果一定晚於面板的第一幀：先照測試原文畫骨架
    // （結果多半和原文差不多長），跑完照骨架換場換上結果。
    return SkeletonSwitcher(
      loading: result == null,
      fit: StackFit.loose,
      skeleton: SkeletonText(input.text, style: style),
      // 結果是規則跑出來的字，照原文（ADR 0066）；可以選取、複製。
      builder: (context) => SelectionArea(
        child: UiText(_shown(context)!, translate: false, style: style),
      ),
    );
  }
}
