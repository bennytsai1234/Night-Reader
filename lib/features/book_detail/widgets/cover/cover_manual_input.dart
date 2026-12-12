import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';

import '../../change_cover_sheet.dart';

/// 換封面面板底部：手動輸入網址（分組輸入列）＋「確定」與從相簿選取。
/// 網址欄沒有字時「確定」灰著，鍵盤完成鍵也不送出。
class CoverManualInput extends StatelessWidget {
  final TextEditingController urlController;
  final Future<void> Function() onPickImage;

  const CoverManualInput({
    super.key,
    required this.urlController,
    required this.onPickImage,
  });

  Future<void> _submit(BuildContext context) async {
    if (!urlController.isFilled) return;
    await applyCoverFromSheet(context, urlController.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppGrouped.margin,
        AppSpacing.md,
        AppGrouped.margin,
        AppSpacing.lg,
      ),
      child: Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: AppGrouped.cardRadius,
              child: ColoredBox(
                color: AppChrome.of(context).groupedSurface,
                child: GroupedTextFieldRow(
                  controller: urlController,
                  hintText: 'https://',
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(context),
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          FilledTextBuilder(
            controller: urlController,
            builder: (context, filled) => GlassTextButton(
              label: '確定',
              emphasized: true,
              onPressed: filled ? () => _submit(context) : null,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          GlassIconButton(
            icon: Icons.photo_library_outlined,
            iconSize: 20,
            onPressed: onPickImage,
            tooltip: '從相簿選取',
          ),
        ],
      ),
    );
  }
}
// AI_PORT: GAP-COVER-01 extracted from ChangeCoverSheet
