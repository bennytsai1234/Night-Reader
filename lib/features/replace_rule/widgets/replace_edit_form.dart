import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 替換規則的基本欄位：名稱、分組、超時，以及正則與替換內容。
///
/// 交出一組一組的 [GroupedSection]，不包成一個元件：編輯面板滑入時先畫骨架、
/// 滑到位才逐列建（ADR 0029），要看得到裡面有哪些組與列。
List<GroupedSection> replaceEditFormSections(
  BuildContext context, {
  required TextEditingController nameCtrl,
  required TextEditingController groupCtrl,
  required TextEditingController timeoutCtrl,
  required TextEditingController patternCtrl,
  required TextEditingController replacementCtrl,
}) {
  final mono = _monospaceFieldStyle(context);
  return [
    GroupedSection(
      margin: EdgeInsets.zero,
      topGap: 0,
      children: [
        GroupedTextFieldRow(controller: nameCtrl, label: '規則名稱 *'),
        GroupedTextFieldRow(controller: groupCtrl, label: '分組'),
        GroupedTextFieldRow(
          controller: timeoutCtrl,
          label: '超時 (ms)',
          keyboardType: TextInputType.number,
        ),
      ],
    ),
    GroupedSection(
      margin: EdgeInsets.zero,
      children: [
        GroupedRow(title: '替換正則內容 *', showChevron: false),
        GroupedTextFieldRow(controller: patternCtrl, maxLines: 3, style: mono),
      ],
    ),
    GroupedSection(
      margin: EdgeInsets.zero,
      children: [
        GroupedRow(title: '替換為內容', showChevron: false),
        GroupedTextFieldRow(
          controller: replacementCtrl,
          maxLines: 3,
          style: mono,
        ),
      ],
    ),
  ];
}

/// 正則、替換內容等程式碼欄位的等寬字樣式。
TextStyle _monospaceFieldStyle(BuildContext context) =>
    AppTextStyles.bodySm.copyWith(
      height: 1.3,
      color: Theme.of(context).colorScheme.onSurface,
      fontFamily: 'monospace',
    );
