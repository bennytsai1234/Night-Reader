import 'package:flutter/material.dart';

import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 書架選單的連載狀態手動設定；選了才回傳，不選取消回 null。
Future<ShelfStatus?> showShelfStatusPicker(
  BuildContext context, {
  required ShelfStatus initial,
}) {
  return AppBottomSheet.showCustom<ShelfStatus>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ShelfStatusSheet(initial: initial),
  );
}

class _ShelfStatusSheet extends StatefulWidget {
  const _ShelfStatusSheet({required this.initial});

  final ShelfStatus initial;

  @override
  State<_ShelfStatusSheet> createState() => _ShelfStatusSheetState();
}

class _ShelfStatusSheetState extends State<_ShelfStatusSheet> {
  late ShelfStatus _status;

  @override
  void initState() {
    super.initState();
    _status = widget.initial;
  }

  @override
  Widget build(BuildContext context) {
    return AppBottomSheet(
      title: '連載狀態',
      showDragHandle: false,
      trailing: GlassTextButton(
        label: '儲存',
        emphasized: true,
        onPressed: () => Navigator.pop(context, _status),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
          child: UiText(
            '手動儲存後會鎖定這本書的狀態，自動補全與 AI 都不會覆蓋。',
            style: AppTextStyles.bodyXs.copyWith(
              color: AppChrome.of(context).sectionText,
            ),
          ),
        ),
        GroupedSection(
          margin: EdgeInsets.zero,
          topGap: AppSpacing.md,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppGrouped.margin,
                vertical: AppSpacing.sm,
              ),
              child: GlassSegmented<ShelfStatus>(
                segments: [
                  for (final status in const [
                    ShelfStatus.ongoing,
                    ShelfStatus.completed,
                    ShelfStatus.hiatus,
                    ShelfStatus.unknown,
                  ])
                    GlassSegment(status, status.label),
                ],
                selected: _status,
                onChanged: (value) => setState(() => _status = value),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
