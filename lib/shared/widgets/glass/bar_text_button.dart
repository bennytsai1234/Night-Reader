import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 多選工具列上寫選了幾個：「2/5」是看得到的清單裡選了幾個，被搜尋或篩選
/// 藏起來的另外寫。一行放不下時分成兩行，不切字。
class SelectionCount extends StatelessWidget {
  const SelectionCount({
    super.key,
    required this.selected,
    required this.visibleSelected,
    required this.visible,
  });

  /// 一共選了幾個，含看不到的。
  final int selected;
  final int visibleSelected;
  final int visible;

  static String _label(int visibleSelected, int visible, int hidden) =>
      visible == 0 && hidden > 0
      ? '已選 $hidden 個（目前篩選無項目）'
      : '$visibleSelected/$visible${hidden > 0 ? '，另選 $hidden 個' : ''}';

  /// 整句放得下要多寬。看得到的當成全部選了來量，勾選途中寬度不變。
  static double widthOf(
    BuildContext context, {
    required int visible,
    required int hidden,
  }) => barLabelWidth(
    context,
    _label(visible, visible, hidden),
    AppTextStyles.uiSm,
  );

  @override
  Widget build(BuildContext context) {
    final hidden = selected - visibleSelected;
    final label = _label(visibleSelected, visible, hidden);
    final style = AppTextStyles.uiSm.copyWith(
      color: AppChrome.of(context).sectionText,
    );
    Widget line(String text) =>
        UiText(text, textAlign: TextAlign.center, maxLines: 1, style: style);
    return LayoutBuilder(
      builder: (context, box) {
        if (barLabelWidth(context, label, style) <= box.maxWidth) {
          return line(label);
        }
        // 動作連看不到的也一起套用，數字一個都不能被切掉：一行排不下時數量與
        // 「另選幾個」各一行（清單是空的時只留選了幾個），再放不下才縮小。
        final lines = [
          if (visible > 0 || hidden == 0) '$visibleSelected/$visible',
          if (hidden > 0) visible == 0 ? '已選 $hidden 個' : '另選 $hidden 個',
        ];
        return Semantics(
          label: UiLanguageText.convert(context, label),
          excludeSemantics: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final text in lines)
                Flexible(
                  child: FittedBox(fit: BoxFit.scaleDown, child: line(text)),
                ),
            ],
          ),
        );
      },
    );
  }
}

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
