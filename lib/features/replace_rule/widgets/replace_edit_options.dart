import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

/// 替換規則的開關選項：啟用、正則、作用於標題、作用於正文。
GroupedSection replaceEditOptionsSection({
  required bool isEnabled,
  required bool isRegex,
  required bool scopeTitle,
  required bool scopeContent,
  required ValueChanged<bool> onEnabledChanged,
  required ValueChanged<bool> onRegexChanged,
  required ValueChanged<bool> onTitleChanged,
  required ValueChanged<bool> onContentChanged,
}) => GroupedSection(
  margin: EdgeInsets.zero,
  children: [
    GroupedSwitchRow(
      title: '啟用規則',
      value: isEnabled,
      onChanged: onEnabledChanged,
    ),
    GroupedSwitchRow(title: '使用正則', value: isRegex, onChanged: onRegexChanged),
    GroupedSwitchRow(
      title: '作用於標題',
      value: scopeTitle,
      onChanged: onTitleChanged,
    ),
    GroupedSwitchRow(
      title: '作用於正文',
      value: scopeContent,
      onChanged: onContentChanged,
    ),
  ],
);
