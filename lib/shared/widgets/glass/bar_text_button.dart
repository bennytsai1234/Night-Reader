import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 多選工具列上的文字動作；[onTap] 是 null 時灰掉。
class BarTextButton extends StatelessWidget {
  const BarTextButton({
    super.key,
    required this.label,
    required this.color,
    required this.onTap,
    this.hugLabel = false,
  });

  final String label;
  final Color color;
  final VoidCallback? onTap;

  /// 寬度照字寬加左右留白；否則撐滿父層給的寬度。
  final bool hugLabel;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      child: PressScale(
        onTap: onTap,
        child: SizedBox(
          height: AppGlass.buttonSize,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: hugLabel ? AppSpacing.md : 0,
            ),
            child: Center(
              widthFactor: hugLabel ? 1 : null,
              child: UiText(
                label,
                style: AppTextStyles.uiMd.copyWith(
                  color: context.actionColor(color, enabled: enabled),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
