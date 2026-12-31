import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../glass/glass.dart';

import '../../../core/chinese/ui_language.dart';
import '../../theme/app_chrome.dart';
import '../../theme/app_text_styles.dart';
import '../../theme/app_tokens.dart';
import '../hit_slop.dart';
import '../skeleton/grouped_list_skeleton.dart';
import '../skeleton/skeleton.dart';
import '../text/ui_text.dart';
import 'grouped_row.dart';

/// 分組卡片內的單行輸入列（Telegram ItemListSingleLineInputItem）。
class GroupedTextFieldRow extends StatelessWidget
    implements GroupedSkeletonItem {
  const GroupedTextFieldRow({
    super.key,
    this.label,
    this.controller,
    this.hintText,
    this.onChanged,
    this.keyboardType,
    this.maxLines = 1,
    this.minLines,
    this.style,
    this.autofocus = false,
    this.obscureText = false,
    this.suffix,
    this.focusNode,
    this.textInputAction,
    this.onSubmitted,
    this.errorText,
  }) : assert(
         label == null || maxLines == 1 || obscureText,
         '多行輸入框的欄位名放在上面單獨一列（GroupedRow），不放左欄',
       );

  /// 左側固定標籤（只給單行的框）；為 null 時輸入框佔滿整列。多行的框
  /// 欄位名在上面單獨一列，框佔滿下一列。
  final String? label;

  /// 標籤欄寬度。
  static const double _labelWidth = 96;

  /// 顯示在輸入框下方的錯誤文字。
  final String? errorText;
  final TextEditingController? controller;
  final String? hintText;
  final ValueChanged<String>? onChanged;
  final TextInputType? keyboardType;
  final int? maxLines;
  final int? minLines;
  final TextStyle? style;
  final bool autofocus;
  final bool obscureText;
  final Widget? suffix;
  final FocusNode? focusNode;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;

  static final TextStyle _labelStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
  );

  static final TextStyle _hintStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
  );

  double _lineHeight(BuildContext context) =>
      GroupedItemShape.strutHeight(context, ' ', style: _textStyle(context));

  int? _hintLines(BuildContext context) =>
      _single ? AppTextStyles.hintLines(context, 6) : null;

  /// 標籤照字排在左欄，輸入框見 [groupedTextFieldShape]。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final labelWidth = this.label == null ? 0.0 : _labelWidth;
    final fieldWidth = width - AppGrouped.rowPadding * 2 - labelWidth;
    final suffixWidth = switch (suffix) {
      final suffix? => groupedInputSuffixExtent(suffix),
      null => 0.0,
    };
    final field = groupedTextFieldShape(
      context,
      style: _textStyle(context),
      width: fieldWidth - suffixWidth,
      text: controller?.text ?? '',
      hint: hintText,
      hintStyle: _hintStyle,
      maxLines: _maxLines,
      minLines: minLines,
      hintMaxLines: _hintLines(context),
    );
    // 同 build：標籤照單行框置中，提示字換行時框從原本的上緣往下長。
    final layout = _layout(
      context,
      _single ? _lineHeight(context) : field.height,
    );
    final label = layout.label;
    final box = math.max(layout.box, field.height + _boxInset(context) * 2);
    return GroupedItemShape(
      math.max(layout.height, layout.boxTop + box),
      marks: [
        ...?label?.marksAt(Offset(AppGrouped.rowPadding, layout.labelTop)),
        ...field.marksAt(
          Offset(
            AppGrouped.rowPadding + labelWidth,
            layout.boxTop + (box - field.height) / 2,
          ),
        ),
        if (suffix case final suffix?)
          ...groupedInputSuffixShape(context, suffix, height: box).marksAt(
            Offset(
              AppGrouped.rowPadding + labelWidth + fieldWidth - suffixWidth,
              layout.boxTop,
            ),
          ),
      ],
    );
  }

  /// 列的直向排法，骨架與 build 共用：輸入框（字加上下內距，右側的 [suffix]
  /// 把它撐到至少和它一樣高）與標籤各自從哪裡開始。[fieldHeight] 是框裡字的
  /// 那一塊（[groupedTextFieldShape]）。
  ///
  /// 單行的標籤與輸入框各自置中在列裡，列被按鈕或換行的標籤撐高時三者仍在
  /// 同一條中線；錯誤訊息排在輸入框下面，不推動標籤。多行的沒有標籤，框
  /// 撐滿整列。
  _RowLayout _layout(BuildContext context, double fieldHeight) {
    final label = switch (this.label) {
      final text? => GroupedItemShape.text(
        context,
        text,
        style: _labelStyle,
        width: _labelWidth,
      ),
      null => null,
    };
    final suffixHeight = switch (suffix) {
      final suffix? => groupedInputSuffixExtent(suffix),
      null => 0.0,
    };
    final box = math.max(fieldHeight + _boxInset(context) * 2, suffixHeight);
    final labelHeight = label?.height ?? 0;
    if (!_single) {
      return _RowLayout(
        height: math.max(AppGrouped.rowMinHeight, box),
        label: null,
        labelTop: 0,
        box: box,
        boxTop: 0,
      );
    }
    final height = math.max(
      AppGrouped.rowMinHeight,
      math.max(box, label == null ? 0.0 : labelHeight + AppSpacing.md * 2),
    );
    final boxTop = (height - box) / 2;
    return _RowLayout(
      height: height,
      label: label,
      labelTop: (height - labelHeight) / 2,
      box: box,
      boxTop: boxTop,
    );
  }

  /// 輸入框實際的最多行數（密碼只有一行）；骨架與 build 共用。
  int? get _maxLines => obscureText ? 1 : maxLines;

  /// 只有一行的輸入框：標籤與字置中在列裡，列被右側按鈕撐高時也對著按鈕。
  bool get _single => _maxLines == 1;

  /// 輸入框的上下內距。會跟著字長高的框，內距補到只有一行字時剛好是一列高：
  /// 那一行在正中間，長到第二行時也留在原位。
  double _boxInset(BuildContext context) => _single || minLines != 1
      ? AppSpacing.md
      : math.max(
          AppSpacing.md,
          (AppGrouped.rowMinHeight - _lineHeight(context)) / 2,
        );

  TextStyle _textStyle(BuildContext context) => groupedInputStyle(
    context,
    style ??
        AppTextStyles.bodyBase.copyWith(
          height: 1.3,
          color: Theme.of(context).colorScheme.onSurface,
        ),
  );

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    final hintLines = _hintLines(context);
    final decoration = InputDecoration(
      isDense: true,
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      errorBorder: InputBorder.none,
      focusedErrorBorder: InputBorder.none,
      errorText: UiLanguageText.convertNullable(context, errorText),
      errorMaxLines: 3,
      contentPadding: EdgeInsets.symmetric(vertical: _boxInset(context)),
      hintText: UiLanguageText.convertNullable(context, hintText),
      // 字放大到一行放不下時換行，框跟著長高。
      hintMaxLines: hintLines,
      maintainHintSize: hintLines == null,
      hintStyle: _hintStyle.copyWith(
        color: chrome.sectionText.withValues(alpha: 0.7),
      ),
      suffixIcon: suffix,
      suffixIconConstraints: const BoxConstraints(
        minWidth: AppGlass.buttonSize,
        minHeight: AppGlass.buttonSize,
      ),
    );
    final effectiveStyle = _textStyle(context);
    final effectiveMaxLines = _maxLines;
    final verticalAlign = _single ? TextAlignVertical.center : null;
    final field = TextField(
      controller: controller,
      focusNode: focusNode,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      maxLines: effectiveMaxLines,
      minLines: minLines,
      autofocus: autofocus,
      obscureText: obscureText,
      style: effectiveStyle,
      textAlignVertical: verticalAlign,
      decoration: decoration,
    );
    // 單行框裡字的高度只看行高，不用等量到寬度（對話框會先問最小寬度）。
    final layout = GroupedItemShape.sizesOnly(
      () => _layout(context, _lineHeight(context)),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: layout.height),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppGrouped.rowPadding),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (label case final label?)
              Padding(
                padding: EdgeInsets.only(top: layout.labelTop),
                child: SizedBox(
                  width: _labelWidth,
                  child: UiText(
                    label,
                    style: _labelStyle.copyWith(color: scheme.onSurface),
                  ),
                ),
              ),
            // 輸入框比一列矮（40），上下補到整列都點得到。
            Expanded(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: layout.height),
                child: Padding(
                  padding: EdgeInsets.only(top: layout.boxTop),
                  child: HitSlop(
                    inflate: EdgeInsets.only(top: layout.boxTop),
                    child: field,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [GroupedTextFieldRow] 的直向排法（[GroupedTextFieldRow._layout]）。
class _RowLayout {
  const _RowLayout({
    required this.height,
    required this.label,
    required this.labelTop,
    required this.box,
    required this.boxTop,
  });

  /// 沒有錯誤訊息時的列高。
  final double height;
  final GroupedItemShape? label;
  final double labelTop;

  /// 輸入框（含上下內距與右側按鈕）的高度與上緣。
  final double box;
  final double boxTop;
}

/// [TextField] 實際用的字樣：先合併 Material 的輸入字體再套 [style]；骨架
/// 也從這份字體量行高，不能只用字號乘行高（不同字體的 strut 會得到不同
/// 整數行高）。
TextStyle groupedInputStyle(BuildContext context, TextStyle style) {
  final theme = Theme.of(context);
  return (theme.useMaterial3
          ? theme.textTheme.bodyLarge!
          : theme.textTheme.titleMedium!)
      .merge(style);
}

/// 多行輸入框替游標在行尾留的寬度：[TextField] 預設的游標寬 2，加上
/// [RenderEditable] 留的 1。
const double _caretMargin = 3;

/// 輸入框裡字的那一塊（不含輸入框的內距）。行數固定（最少與最多一樣）的
/// 框只看行數，每一行撐滿一條：字可能之後才填進來；行數會變的框照現在的
/// 字 [text] 排，畫框裡會顯示的字（沒字時是提示字 [hint]）。[style] 是
/// [groupedInputStyle] 合併過的字樣。
GroupedItemShape groupedTextFieldShape(
  BuildContext context, {
  required TextStyle style,
  required double width,
  required String text,
  String? hint,
  TextStyle? hintStyle,
  int? maxLines,
  int? minLines,
  int? hintMaxLines,
}) {
  final scaler = MediaQuery.textScalerOf(context);
  final fixed = maxLines != null && (minLines ?? 1) == maxLines;
  // 會換行的框，字排在扣掉游標之後的寬度裡；提示字不扣。
  final textWidth = math.max(0.0, maxLines == 1 ? width : width - _caretMargin);
  final line = GroupedItemShape.strutHeight(context, ' ', style: style);
  final fontSize = scaler.scale(
    style.fontSize ?? AppTextStyles.bodyBase.fontSize!,
  );
  GroupedItemShape hintShape(String hint) => GroupedItemShape.text(
    context,
    hint,
    style: style.merge(hintStyle),
    width: width,
    maxLines: hintMaxLines ?? maxLines,
    ellipsized: true,
  );
  // 只有會隨字長高的框才要排字，其他的照行數算。
  final double height;
  if (maxLines != null && (minLines ?? maxLines) == maxLines) {
    height = line * maxLines;
  } else {
    final typed =
        GroupedItemShape.strutHeight(
          context,
          text,
          style: style,
          width: textWidth,
        ).clamp(
          line * (minLines ?? 1),
          maxLines == null ? double.infinity : line * maxLines,
        );
    // 會長高的框，換了行的提示字也撐高它，填了字以後照樣占著。
    height = hint == null || hint.isEmpty
        ? typed
        : math.max(typed, hintShape(hint).height);
  }
  // 有字時高度只看字，框裡畫的字不必再排一次。
  if (text.isNotEmpty && GroupedItemShape.onlySizes) {
    return GroupedItemShape(height);
  }
  if (fixed && minLines != null) {
    // 指定了固定行數的框，字之後才填進來：每一行撐滿一條。
    return GroupedItemShape(
      height,
      marks: [
        for (var i = 0; i < maxLines; i++)
          SkeletonShape(
            Rect.fromLTWH(0, i * line + (line - fontSize) / 2, width, fontSize),
          ),
      ],
    );
  }
  // 照框裡會顯示的字畫：有字畫字，沒字畫提示字（提示字的行高不同，置中在
  // 輸入的那一行上）。
  final shown = switch ((text, hint)) {
    (final text, _) when text.isNotEmpty => GroupedItemShape.text(
      context,
      text,
      style: style,
      width: textWidth,
      maxLines: maxLines,
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
      ellipsized: true,
    ),
    (_, final hint?) when hint.isNotEmpty => () {
      final shape = hintShape(hint);
      if (maxLines != 1) {
        // 多行框的提示字從第一行往下排，第一行對齊輸入的第一行。
        final hintLine = shape.height / math.max(1, shape.marks.length);
        return GroupedItemShape(
          height,
          marks: shape.marksAt(Offset(0, (line - hintLine) / 2)),
        );
      }
      // 換了行的提示字比輸入的那一行高，把框撐高。
      final tall = hintMaxLines == null ? line : math.max(line, shape.height);
      return GroupedItemShape(
        math.max(height, tall),
        marks: shape.marksAt(Offset(0, (tall - shape.height) / 2)),
      );
    }(),
    _ => null,
  };
  return GroupedItemShape(
    text.isEmpty ? shown?.height ?? height : height,
    marks: shown?.marks ?? const [],
  );
}

/// 輸入框右側的 [suffix]（[InputDecoration.suffixIcon]）佔的見方：至少
/// [AppGlass.buttonSize]，圖示按鈕照它的點擊範圍。輸入框至少有這麼高。
double groupedInputSuffixExtent(Widget suffix) => switch (suffix) {
  PasswordRevealButton() => PasswordRevealButton.extent,
  _ => AppGlass.buttonSize,
};

/// 輸入框右側的 [suffix] 在高 [height] 的輸入框裡的骨架：置中在它佔的那
/// 一格（[groupedInputSuffixExtent]）。
GroupedItemShape groupedInputSuffixShape(
  BuildContext context,
  Widget suffix, {
  required double height,
}) {
  final part = groupedPartShape(suffix, context);
  final width = groupedInputSuffixExtent(suffix);
  return GroupedItemShape(
    height,
    width: width,
    marks: part.marksAt(
      Offset((width - (part.width ?? width)) / 2, (height - part.height) / 2),
    ),
  );
}

/// 密碼框右側顯示／隱藏密碼的眼睛鈕，放在 [InputDecoration.suffixIcon]。眼睛
/// 靠右，和其他列的值、箭頭同一條右緣；點擊範圍往左補。
class PasswordRevealButton extends StatelessWidget
    implements GroupedSkeletonItem {
  const PasswordRevealButton({
    super.key,
    required this.revealed,
    required this.onPressed,
  });

  /// 密碼現在看得到。
  final bool revealed;
  final VoidCallback onPressed;

  static const double iconSize = 18;

  /// 點擊範圍（[IconButton] 的最小可點範圍），也是它在輸入框裡佔的見方。
  static const double extent = kMinInteractiveDimension;

  static TrailingGlyph _glyph(Widget child) =>
      TrailingGlyph(size: iconSize, drawnTo: 23, child: child);

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final glyph = _glyph(const SizedBox.shrink());
    return GroupedItemShape(
      extent,
      width: extent,
      marks: glyph
          .skeletonShape(context, width: width)
          .marksAt(Offset(extent - glyph.width, (extent - iconSize) / 2)),
    );
  }

  @override
  Widget build(BuildContext context) => PressScaleButton(
    builder: (_, states) => IconButton(
      statesController: states,
      style: PressScaleButton.style,
      constraints: const BoxConstraints.tightFor(width: extent, height: extent),
      padding: EdgeInsets.zero,
      alignment: AlignmentDirectional.centerEnd,

      tooltip: UiLanguageText.convert(context, revealed ? '隱藏密碼' : '顯示密碼'),
      onPressed: onPressed,
      icon: _glyph(
        Icon(
          revealed ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          size: iconSize,
          color: AppChrome.of(context).sectionText,
        ),
      ),
    ),
  );
}
