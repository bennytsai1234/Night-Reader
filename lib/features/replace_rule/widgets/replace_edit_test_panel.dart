import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_switcher.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 規則除錯：輸入測試文字，即時顯示替換結果。
class ReplaceEditTestPanel extends StatelessWidget {
  final TextEditingController testInputCtrl;

  /// 試跑的結果；第一次試跑還沒跑完時是 null，結果區畫骨架。規則把字全刪光
  /// 是空字串，寫「(無結果)」。
  final String? testResult;

  /// 分組卡片外距；放在已有左右內距的面板內時傳 [EdgeInsets.zero]。
  final EdgeInsetsGeometry? margin;

  const ReplaceEditTestPanel({
    super.key,
    required this.testInputCtrl,
    required this.testResult,
    this.margin,
  });

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    final resultStyle = AppTextStyles.bodySm.copyWith(
      color: chrome.sectionText,
      fontFamily: 'monospace',
    );
    final result = testResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        GroupedSection(
          margin: margin,
          children: [
            GroupedRow(title: '測試原文', showChevron: false),
            GroupedTextFieldRow(
              controller: testInputCtrl,
              maxLines: 3,
              style: AppTextStyles.bodySm.copyWith(
                height: 1.3,
                color: scheme.onSurface,
              ),
            ),
          ],
        ),
        GroupedSection(
          margin: margin,
          topGap: AppSpacing.lg,
          children: [
            GroupedContent(
              // 試跑在另一個 isolate，結果一定晚於面板的第一幀：先照測試原文
              // 畫骨架（結果多半和原文差不多長），跑完照骨架換場換上結果。
              child: SkeletonSwitcher(
                loading: result == null,
                fit: StackFit.loose,
                skeleton: SkeletonText(testInputCtrl.text, style: resultStyle),
                // 結果是規則跑出來的字，照原文（ADR 0066）；可以選取、複製。
                builder: (context) => SelectionArea(
                  child: UiText(
                    result!.isEmpty ? context.ui('(無結果)') : result,
                    translate: false,
                    style: resultStyle,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
