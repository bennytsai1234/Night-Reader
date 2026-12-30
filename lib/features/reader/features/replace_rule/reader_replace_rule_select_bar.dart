import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/glass/bar_text_button.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';

/// 替換規則多選時底部的玻璃工具列：選了幾條、啟用、停用、刪除，「⋯」裡是匯出
/// 選中、分享選中（同書源管理的多選工具列）。數量那句排不下時，啟用、停用也
/// 收進「⋯」。
class ReaderReplaceRuleSelectBar extends StatelessWidget {
  const ReaderReplaceRuleSelectBar({
    super.key,
    required this.selected,
    required this.visibleSelected,
    required this.visible,
    required this.onEnable,
    required this.onDisable,
    required this.onExport,
    required this.onShare,
    required this.onDelete,
  });

  /// 工具列本體高度（不含系統區與上下間距），同書源管理的多選工具列。
  static const double height = AppGlass.buttonSize + AppSpacing.sm * 2;

  /// 選了幾條，見 [SelectionCount]。
  final int selected;
  final int visibleSelected;
  final int visible;
  final VoidCallback onEnable;
  final VoidCallback onDisable;
  final VoidCallback onExport;
  final VoidCallback onShare;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final actionsEnabled = selected > 0;
    return FloatingGlassToolbar(
      height: height,
      slidesIn: true,
      child: LayoutBuilder(
        builder: (context, box) {
          final button =
              scaler.scale(AppTextStyles.uiMd.fontSize!) * 2 +
              AppSpacing.md * 2;
          // 三個動作、「⋯」之外，數量那一格要放得下整句：動作連看不到的也
          // 一起套用，「另選幾個」不能被切掉。
          final roomy =
              box.maxWidth - AppSpacing.md - button * 3 - AppGlass.buttonSize >=
              SelectionCount.widthOf(
                context,
                visible: visible,
                hidden: selected - visibleSelected,
              );
          return Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(left: AppSpacing.md),
                  child: SelectionCount(
                    selected: selected,
                    visibleSelected: visibleSelected,
                    visible: visible,
                  ),
                ),
              ),
              if (roomy) ...[
                BarTextButton(
                  hugLabel: true,
                  label: '啟用',
                  color: scheme.onSurface,
                  onTap: actionsEnabled ? onEnable : null,
                ),
                BarTextButton(
                  hugLabel: true,
                  label: '停用',
                  color: scheme.onSurface,
                  onTap: actionsEnabled ? onDisable : null,
                ),
              ],
              BarTextButton(
                hugLabel: true,
                label: '刪除',
                color: context.danger,
                onTap: actionsEnabled ? onDelete : null,
              ),
              GlassMenuButton<VoidCallback>(
                enabled: actionsEnabled,
                tooltip: '更多批次操作',
                entriesBuilder: (_) => [
                  if (!roomy) ...[
                    GlassMenuItem(
                      value: onEnable,
                      icon: Icons.toggle_on_outlined,
                      label: '啟用選中',
                    ),
                    GlassMenuItem(
                      value: onDisable,
                      icon: Icons.toggle_off_outlined,
                      label: '停用選中',
                    ),
                    const GlassMenuDivider(),
                  ],
                  GlassMenuItem(
                    value: onExport,
                    icon: Icons.file_download_outlined,
                    label: '匯出選中',
                  ),
                  GlassMenuItem(
                    value: onShare,
                    icon: Icons.share_outlined,
                    label: '分享選中',
                  ),
                ],
                onSelected: (action) => action(),
                child: SizedBox.square(
                  dimension: AppGlass.buttonSize,
                  child: Icon(
                    Icons.more_horiz_rounded,
                    size: 22,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
