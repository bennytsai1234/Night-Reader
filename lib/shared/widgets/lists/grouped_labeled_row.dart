import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 卡片內「左側標籤、右側控件」的一列。分段控件在標籤右邊放不下時，改排在
/// 標籤下一行、撐滿整列。
class GroupedLabeledRow extends StatelessWidget implements GroupedSkeletonItem {
  const GroupedLabeledRow({
    super.key,
    required this.label,
    required this.child,
  });

  final String label;
  final Widget child;

  static const EdgeInsets _padding = EdgeInsets.symmetric(
    horizontal: AppGrouped.rowPadding,
    vertical: AppSpacing.xs,
  );
  static const double _minHeight = AppGrouped.rowMinHeight - AppSpacing.xs * 2;
  static final TextStyle _labelStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
  );

  /// 要排到標籤下一行的控件；[inner] 寬的列裡右邊放得下時是 null。
  GlassSegmented<dynamic>? _below(BuildContext context, double inner) {
    final control = child;
    if (control is! GlassSegmented || control.expand) return null;
    final label = GroupedItemShape.text(
      context,
      this.label,
      style: _labelStyle,
      width: inner,
    );
    final room = inner - label.width! - AppSpacing.md;
    return control.naturalWidth(context) > room ? control.expanded() : null;
  }

  /// 排法和 build 一樣：標籤靠左、控件照它本身的大小靠右（放不下時等比縮
  /// 小），分段控件放不下時排到下一行。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final inner = width - _padding.horizontal;
    final label = GroupedItemShape.text(
      context,
      this.label,
      style: _labelStyle,
      width: inner,
    );
    final below = _below(context, inner);
    if (below != null) {
      final control = below.skeletonShape(context, width: inner);
      final top = AppSpacing.xs + label.height + AppSpacing.sm;
      return GroupedItemShape(
        top + control.height + AppSpacing.xs,
        marks: [
          ...label.marksAt(const Offset(0, AppSpacing.xs)),
          ...control.marksAt(Offset(0, top)),
        ],
      ).padded(_padding);
    }
    final control = groupedPartShape(child, context);
    final room = inner - label.width! - AppSpacing.md;
    final scale = math.min(1.0, room / control.width!);
    final height = math.max(
      _minHeight,
      math.max(label.height, control.height * scale),
    );
    final controlLeft = inner - control.width! * scale;
    final controlTop = (height - control.height * scale) / 2;
    return GroupedItemShape(
      height,
      marks: [
        ...label.marksAt(Offset(0, (height - label.height) / 2)),
        for (final mark in control.marks)
          SkeletonShape(
            Rect.fromLTRB(
              controlLeft + mark.rect.left * scale,
              controlTop + mark.rect.top * scale,
              controlLeft + mark.rect.right * scale,
              controlTop + mark.rect.bottom * scale,
            ),
            radius: mark.radius * scale,
          ),
      ],
    ).padded(_padding);
  }

  @override
  Widget build(BuildContext context) {
    return GroupedContent(
      padding: _padding,
      // 控件（36 高的分段）上下的內距也算它的點擊範圍，整列都點得到。
      child: HitSlop(
        inflate: EdgeInsets.symmetric(vertical: _padding.vertical / 2),
        child: LayoutBuilder(
          builder: (context, box) {
            final title = UiText(
              label,
              style: _labelStyle.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            );
            final below = _below(context, box.maxWidth);
            if (below != null) {
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: AppSpacing.xs),
                  title,
                  const SizedBox(height: AppSpacing.sm),
                  below,
                  const SizedBox(height: AppSpacing.xs),
                ],
              );
            }
            return ConstrainedBox(
              constraints: const BoxConstraints(minHeight: _minHeight),
              child: Row(
                children: [
                  title,
                  const SizedBox(width: AppSpacing.md),
                  // 窄螢幕放不下時整個控件等比縮小，不溢出卡片。
                  // 縮小後整列的高度照樣點得到。
                  Expanded(
                    child: HitSlop.toMinSize(
                      const Size(0, AppGrouped.rowMinHeight),
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: FittedBox(fit: BoxFit.scaleDown, child: child),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
