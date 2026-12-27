import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import 'package:night_reader/shared/theme/app_text_styles.dart';

/// 正文取不到、閱讀器沒有東西可畫時，紙中間的提示。
final class ReaderUnavailableMessage extends StatelessWidget {
  const ReaderUnavailableMessage({
    super.key,
    required this.message,
    required this.textColor,
    this.detail,
  });

  final String message;
  final Color textColor;

  /// 診斷出的可能原因與建議動作（例如書源連不上、需要登入）。
  final String? detail;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.error_outline_rounded,
              color: textColor.withValues(alpha: 0.72),
            ),
            const SizedBox(height: 10),
            UiText(
              message,
              style: AppTextStyles.bodyBase.copyWith(color: textColor),
              textAlign: TextAlign.center,
            ),
            if (detail != null && detail!.isNotEmpty) ...[
              const SizedBox(height: 8),
              UiText(
                detail!,
                style: AppTextStyles.bodySm.copyWith(
                  color: textColor.withValues(alpha: 0.72),
                ),
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
