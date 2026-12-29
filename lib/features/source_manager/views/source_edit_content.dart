import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../widgets/rule_field_list.dart';
import '../widgets/rule_text_field.dart';

class SourceEditContent extends StatelessWidget {
  final Map<String, TextEditingController> controllers;

  const SourceEditContent({super.key, required this.controllers});

  @override
  Widget build(BuildContext context) {
    return RuleFieldList(
      children: [
        GroupedSection(
          children: [
            RuleTextField(
              controller: controllers['ruleContentContent']!,
              label: '正文規則',
              maxLines: 5,
            ),
            RuleTextField(
              controller: controllers['ruleContentNextPage']!,
              label: '下一頁規則',
            ),
            RuleTextField(
              controller: controllers['ruleContentReplace']!,
              label: '替換規則',
              hint: '##正則##替換內容',
              maxLines: 3,
            ),
          ],
        ),
      ],
    );
  }
}
