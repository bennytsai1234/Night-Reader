import 'package:flutter/material.dart';

/// 閱讀器面板裡挑顏色的圓點（朗讀高亮、標註）：同一個大小、同一種外框，
/// 選中時外框換成加粗的主色、中間打勾。名稱、點擊範圍與讀屏由外面那一排給。
class ReaderColorDot extends StatelessWidget {
  const ReaderColorDot({
    super.key,
    required this.color,
    required this.selected,
    this.unselectedIcon,
  });

  static const double size = 30;

  final Color color;
  final bool selected;

  /// 沒選中時畫在中間的圖示（「跟隨主題」的調色盤）。
  final IconData? unselectedIcon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(
          color: selected ? scheme.primary : scheme.outlineVariant,
          width: selected ? 2.5 : 1,
        ),
      ),
      child: selected
          ? Icon(
              Icons.check_rounded,
              size: 18,
              color: Colors.black.withValues(alpha: 0.7),
            )
          : unselectedIcon == null
          ? null
          : Icon(
              unselectedIcon,
              size: 16,
              color: Colors.black.withValues(alpha: 0.55),
            ),
    );
  }
}
