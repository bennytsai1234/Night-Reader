import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../glass/glass.dart';
import '../hit_slop.dart';
import '../skeleton/grouped_list_skeleton.dart';

/// Telegram 式圓角搜尋框：左側放大鏡、有字時右側出現清除鈕。
///
/// 預設為淡墨填色底（放在面板、頁首玻璃上）；浮在捲動內容上方時傳
/// `glass: true` 改用玻璃底。
class SearchField extends StatelessWidget {
  const SearchField({
    super.key,
    required this.controller,
    this.hintText = '搜尋',
    this.onChanged,
    this.onSubmitted,
    this.focusNode,
    this.autofocus = false,
    this.textInputAction = TextInputAction.search,
    this.glass = false,
    this.enabled = true,
  });

  static const double height = 36.0;

  static final TextStyle _textStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.25,
  );

  /// 實際多高：字放大到放不進 [height] 時跟著長高。放在固定高度的地方時照
  /// 這個高度留位置。
  static double heightOf(BuildContext context) =>
      math.max(height, AppTextStyles.lineHeightOf(context, _textStyle));

  static const double _iconSize = 19;
  static const EdgeInsets _iconPadding = EdgeInsets.only(
    left: AppSpacing.md,
    right: AppSpacing.xs,
  );

  /// 提示字只有一行、不能拖：字放大到放不下 [width] 時縮到剛好放得下。
  TextStyle _fitHint(BuildContext context, TextStyle style, double width) {
    // 輸入框在圖示與字之間自己還留一點。
    final room = width - _iconPadding.horizontal - _iconSize - 6;
    final needed = GroupedItemShape.textSize(
      context,
      UiLanguageText.convert(context, hintText),
      style: style,
      maxWidth: double.infinity,
      maxLines: 1,
    ).width;
    if (needed <= room || room <= 0) return style;
    return style.copyWith(fontSize: style.fontSize! * room / needed);
  }

  final TextEditingController controller;
  final String hintText;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final FocusNode? focusNode;
  final bool autofocus;
  final TextInputAction textInputAction;

  /// 以玻璃膠囊取代填色底。
  final bool glass;

  /// 停用時變淡、不能輸入（例如還沒有書源可搜，ADR 0059）。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final chrome = AppChrome.of(context);
    final muted = chrome.sectionText;
    // 放在 44 高的頁首裡時字收緊行高，不被裁掉。
    final textStyle = AppTextStyles.fitLine(
      context,
      _textStyle,
      height: AppGlass.buttonSize,
    );
    final content = Row(
      children: [
        Expanded(
          // 輸入區撐滿整個膠囊高度、放大鏡放在前綴：點膠囊任何地方（清除鈕
          // 以外）都會聚焦，不只中間一條字高。
          child: LayoutBuilder(
            builder: (context, box) => TextField(
              controller: controller,
              focusNode: focusNode,
              enabled: enabled,
              autofocus: autofocus,
              onTapOutside: (_) =>
                  FocusManager.instance.primaryFocus?.unfocus(),
              textInputAction: textInputAction,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              expands: true,
              maxLines: null,
              textAlignVertical: TextAlignVertical.center,
              style: textStyle.copyWith(color: scheme.onSurface),
              decoration: InputDecoration(
                isCollapsed: true,
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                prefixIcon: Padding(
                  padding: _iconPadding,
                  child: Icon(
                    Icons.search_rounded,
                    size: _iconSize,
                    color: muted,
                  ),
                ),
                prefixIconConstraints: const BoxConstraints(),
                hintText: UiLanguageText.convert(context, hintText),
                hintStyle: _fitHint(
                  context,
                  textStyle,
                  box.maxWidth,
                ).copyWith(color: muted.withValues(alpha: 0.8)),
              ),
            ),
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (context, value, _) {
            if (value.text.isEmpty) {
              return const SizedBox(width: AppSpacing.md);
            }
            // 清除鈕 36 見方，寬度往字的那一側補到 44；字放大後框比它高，上下
            // 也補。
            return HitSlop(
              minSize: const Size(0, AppGlass.buttonSize),
              inflate: const EdgeInsets.only(
                left: AppGlass.buttonSize - height,
              ),
              child: Semantics(
                button: true,
                label: UiLanguageText.convert(context, '清除'),
                child: PressScale(
                  onTap: () {
                    controller.clear();
                    onChanged?.call('');
                  },
                  child: SizedBox(
                    width: height,
                    height: height,
                    child: Icon(Icons.cancel_rounded, size: 17, color: muted),
                  ),
                ),
              ),
            );
          },
        ),
      ],
    );
    final field = DisabledDim(
      disabled: !enabled,
      // 清除鈕也屬於搜尋框，清空後可以直接接著打字。
      child: TextFieldTapRegion(child: content),
    );
    // 框高 36，可點的範圍上下各補到 44。
    return HitSlop.toMinSize(
      const Size(0, AppGlass.buttonSize),
      child: SizedBox(
        height: heightOf(context),
        child: glass
            ? GlassSurface(borderRadius: AppRadius.pillShape, child: field)
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(
                    alpha: Theme.of(context).brightness == Brightness.dark
                        ? 0.1
                        : 0.07,
                  ),
                  borderRadius: AppRadius.pillShape,
                ),
                child: field,
              ),
      ),
    );
  }
}
