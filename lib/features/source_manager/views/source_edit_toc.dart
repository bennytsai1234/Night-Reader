import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';

import '../widgets/rule_field_list.dart';
import '../widgets/rule_text_field.dart';

class SourceEditToc extends StatelessWidget {
  final Map<String, TextEditingController> controllers;

  const SourceEditToc({super.key, required this.controllers});

  @override
  Widget build(BuildContext context) {
    return RuleFieldList(
      children: [
        GroupedSection(
          children: [
            RuleTextField(
              controller: controllers['ruleTocChapterList']!,
              label: '目錄列表規則',
            ),
            RuleTextField(
              controller: controllers['ruleTocChapterName']!,
              label: '章節名稱規則',
            ),
            RuleTextField(
              controller: controllers['ruleTocChapterUrl']!,
              label: '章節網址規則',
            ),
            RuleTextField(
              controller: controllers['ruleTocNextPage']!,
              label: '下一頁規則',
            ),
          ],
        ),
      ],
    );
  }
}
