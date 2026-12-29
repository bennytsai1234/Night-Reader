import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/text/filled_text_builder.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// 數值設定列：`標籤 [−] 數值 [+]`。
///
/// - 點擊 −／+ 以 [step] 為單位調整，長按連續調整。
/// - 點擊數值開啟輸入框，直接輸入目標值。
///
/// 所有輸出值都會對齊 `min + n * step` 的格點並限制在 `[min, max]` 內，
/// 呼叫端不會收到拖動條那種任意小數。
///
/// 本身不帶左右內距、高度是一般單行列（48）；放進分組卡片時以
/// `GroupedContent` 提供列內距。看得到的步進鈕與數值膠囊高 32，「＋」的右緣
/// 就是這一列的右緣；點擊範圍上下左右都補到 44（左右超出的部分要卡片的內距
/// 接得住）。
///
/// 數值膠囊的寬度照 [min]–[max] 裡最寬的字定，加減時不左右晃；一般字級下每
/// 一列都是 64，幾列上下對齊。
class NumberStepperRow extends StatefulWidget implements GroupedSkeletonItem {
  const NumberStepperRow({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.step,
    required this.onChanged,
    this.fractionDigits = 0,
    this.displayScale = 1,
    this.unit = '',
    this.trimZeroFraction = false,
    this.leading,
    this.valueWidthSample,
    this.onReselected,
  }) : assert(min < max),
       assert(step > 0),
       assert(displayScale > 0);

  final String label;
  final double value;
  final double min;
  final double max;
  final double step;
  final ValueChanged<double> onChanged;

  /// 用可操作的列首取代文字，標籤仍用於讀屏、加減鈕和輸入框。
  final Widget? leading;

  /// 一組步進列以同一段文字預留數值寬度。
  final String? valueWidthSample;

  /// 在輸入框確認原值時，讓未選用的選項也能套用。
  final VoidCallback? onReselected;

  /// 顯示與輸入時保留的小數位數（以顯示單位計）。
  final int fractionDigits;

  /// 儲存值轉顯示值的倍率，例如 0.12 以 `12%` 呈現時為 100。
  final double displayScale;

  /// 顯示單位，例如 `%`、`倍`；除了 `%` 都和數字隔一格。
  final String unit;

  /// 數值剛好是整數時不寫小數（18、18.5），而不是固定 [fractionDigits] 位。
  final bool trimZeroFraction;

  /// 這一列裡 [height] 高的控件離列的上下緣多遠（列的內距加上控件上下的
  /// 點擊範圍）。
  static double insetOf(double height) =>
      _kRowPadding + (_kStepperTapTarget - height) / 2;

  /// 標題與數值的字樣；骨架照同一份量高度。
  static final TextStyle _labelStyle = AppTextStyles.bodyBase.copyWith(
    height: 1.3,
  );
  static final TextStyle _valueStyle = AppTextStyles.uiMd.copyWith(
    fontFeatures: const [FontFeature.tabularFigures()],
  );

  /// 數值鈕上的字（對齊格點、換算顯示單位、接上單位）。
  String get displayText => displayTextOf(snap(value, min, max, step));

  String displayTextOf(double value) => withUnit(_format(value), unit);

  /// 放得下 [text] 的膠囊寬。
  double _capsuleWidthFor(BuildContext context, String text) =>
      GroupedItemShape.textSize(
        context,
        text,
        style: _valueStyle,
        maxWidth: double.infinity,
      ).width.ceilToDouble() +
      _kValuePadding * 2;

  /// 放在 [width] 寬裡的數值膠囊寬。有對齊需求的列（[valueWidthSample]）保留
  /// 那段字的寬度，窄螢幕仍留兩個觸控寬給列首。其他列的基本寬 64 跟著系統
  /// 字級放大，不看自己的字與標題，同一張卡片的每一列才一樣寬；範圍兩端的字
  /// 更寬時才撐開，同一列加減時寬度不變。最寬到兩顆鈕之外還留兩個字給標題。
  /// 兩種列放不下的字都縮小。
  double _valueWidth(BuildContext context, double width) {
    final available = math.max(
      _kValueMinWidth,
      width - 4 * _kStepperTapTarget - 2 * _kValueMargin,
    );
    if (valueWidthSample case final sample?) {
      final ideal = _capsuleWidthFor(context, sample);
      return math.max(_kValueMinWidth, math.min(ideal, available));
    }
    final fontSize = _valueStyle.fontSize!;
    final scale = MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
    // 窄的時候留給標題多一點，仍放得下一般字級裝得進 64 的那些字：只有字跟著
    // 放大，左右內距不變。
    final snug =
        (_kValueMinWidth - _kValuePadding * 2) * scale + _kValuePadding * 2;
    var result = math.max(
      math.max(_kValueMinWidth, snug),
      math.min(_kValueMinWidth * scale, available),
    );
    // 兩端各退一步：小數只在非整數時寫出來的（18.5），最寬的字不在兩端。
    for (final sample in [min, math.min(max, min + step), max - step, max]) {
      result = math.max(
        result,
        _capsuleWidthFor(context, displayTextOf(snap(sample, min, max, step))),
      );
    }
    // 照實際的字量：字距也算，少一點點標題就變成一行一個字。另外和「－」隔開。
    final labelMin =
        GroupedItemShape.textSize(
          context,
          '標題',
          style: _labelStyle,
          maxWidth: double.infinity,
        ).width.ceilToDouble() +
        AppSpacing.xs;
    final most = width - 2 * _kStepperTapTarget - labelMin;
    return math.min(result, math.max(_kValueMinWidth, most));
  }

  String _format(double value) {
    final scaled = value * displayScale;
    if (trimZeroFraction && scaled == scaled.roundToDouble()) {
      return scaled.toStringAsFixed(0);
    }
    return scaled.toStringAsFixed(fractionDigits);
  }

  /// 一列放在 [width] 寬裡的骨架：標題照可用寬度排，「－」、數值膠囊與
  /// 「＋」和 build 裡一樣大，「＋」貼著右緣；標題、步進鈕的點擊範圍與數值
  /// 膠囊取最高，再加上下內距，整列垂直置中。字大時標題會換行、膠囊會變寬
  /// 變高。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final valueWidth = _valueWidth(context, width);
    var valueHeight = _kStepperControlHeight;
    if (valueWidthSample == null) {
      final text = GroupedItemShape.textSize(
        context,
        displayText,
        style: _valueStyle,
        maxWidth: double.infinity,
      );
      // 放不下的字縮小，高度跟著縮。
      final shrink = math.min(
        1.0,
        (valueWidth - _kValuePadding * 2) / text.width,
      );
      valueHeight = math.max(_kStepperControlHeight, text.height * shrink);
    }
    final labelWidth =
        width - _kStepperControlHeight * 2 - valueWidth - _kValueMargin * 2;
    final label = switch (leading) {
      final widget? => GroupedItemShape.of(
        widget,
        context: context,
        width: labelWidth,
      ),
      null => GroupedItemShape.text(
        context,
        this.label,
        style: _labelStyle,
        width: labelWidth,
      ),
    };
    final labelBlock = leading == null
        ? label.height + _kLabelPadding * 2
        : label.height;
    final row = math.max(
      _kStepperTapTarget,
      math.max(labelBlock, valueHeight + _kRowPadding * 2),
    );
    final centre = _kRowPadding + row / 2;
    final valueRight = width - _kStepperControlHeight - _kValueMargin;
    final valueLeft = valueRight - valueWidth;
    SkeletonShape circle(double left) => SkeletonShape(
      Rect.fromLTWH(
        left,
        centre - _kStepperControlHeight / 2,
        _kStepperControlHeight,
        _kStepperControlHeight,
      ),
      radius: BorderRadius.circular(_kStepperControlHeight / 2),
    );
    return GroupedItemShape(
      row + _kRowPadding * 2,
      marks: [
        ...label.marksAt(Offset(0, centre - label.height / 2)),
        circle(valueLeft - _kValueMargin - _kStepperControlHeight),
        SkeletonShape(
          Rect.fromLTRB(
            valueLeft,
            centre - valueHeight / 2,
            valueRight,
            centre + valueHeight / 2,
          ),
          radius: AppRadius.pillShape,
        ),
        circle(width - _kStepperControlHeight),
      ],
    );
  }

  /// 數字接上單位：`%` 緊貼，其他單位隔一格（`1.5 倍`、`2 行`）。
  static String withUnit(String number, String unit) {
    if (unit.isEmpty) return number;
    return unit == '%' ? '$number%' : '$number $unit';
  }

  /// 將任意值對齊到 [step] 格點並限制在範圍內。
  static double snap(double value, double min, double max, double step) {
    if (!value.isFinite) return min;
    final steps = ((value - min) / step).round();
    final snapped = min + steps * step;
    // 以格點精度四捨五入，消除浮點累積誤差（例如 1.2000000000000002）。
    final decimals = _decimalsOf(step) + _decimalsOf(min);
    final factor = math.pow(10, decimals).toDouble();
    final rounded = (snapped * factor).round() / factor;
    return rounded.clamp(min, max).toDouble();
  }

  static int _decimalsOf(double value) {
    var decimals = 0;
    var v = value.abs();
    while (decimals < 6 && (v - v.roundToDouble()).abs() > 1e-9) {
      v *= 10;
      decimals += 1;
    }
    return decimals;
  }

  @override
  State<NumberStepperRow> createState() => _NumberStepperRowState();
}

class _NumberStepperRowState extends State<NumberStepperRow> {
  static const _repeatInterval = Duration(milliseconds: 90);

  Timer? _repeatTimer;
  late double _value;

  @override
  void initState() {
    super.initState();
    _value = _normalized(widget.value);
  }

  @override
  void didUpdateWidget(NumberStepperRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 長按連續調整期間以本地值為準，避免外部延遲提交把數值拉回。
    if (_repeatTimer == null) {
      _value = _normalized(widget.value);
    }
  }

  @override
  void dispose() {
    _repeatTimer?.cancel();
    super.dispose();
  }

  double _normalized(double value) =>
      NumberStepperRow.snap(value, widget.min, widget.max, widget.step);

  bool get _canDecrease => _value > widget.min;
  bool get _canIncrease => _value < widget.max;

  String _format(double value) => widget._format(value);

  String _withUnit(String number) =>
      NumberStepperRow.withUnit(number, widget.unit);

  String get _displayText => widget.displayTextOf(_value);

  void _setValue(double next) {
    final normalized = _normalized(next);
    if (normalized == _value) return;
    setState(() => _value = normalized);
    widget.onChanged(normalized);
  }

  bool _stepBy(int direction) {
    final before = _value;
    _setValue(_value + direction * widget.step);
    return _value != before;
  }

  /// 點一下步進；數值真的變了才給選擇回饋。
  void _tapStep(int direction) {
    if (_stepBy(direction)) AppHaptics.select();
  }

  bool _atLimit(int direction) => direction > 0 ? !_canIncrease : !_canDecrease;

  /// 長按連續步進只在開始與碰到上下限時各回饋一次：每 90ms 一步時每步都震，
  /// 手上是連續的嗡嗡聲，分不出哪一下是重點；碰到上下限那一下告訴使用者
  /// 可以放手了。
  void _startRepeat(int direction) {
    _repeatTimer?.cancel();
    if (!_stepBy(direction)) return;
    AppHaptics.select();
    if (_atLimit(direction)) return;
    _repeatTimer = Timer.periodic(_repeatInterval, (_) {
      if (!mounted || !_stepBy(direction)) {
        _stopRepeat();
      } else if (_atLimit(direction)) {
        AppHaptics.select();
        _stopRepeat();
      }
    });
  }

  void _stopRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  Future<void> _editValue() async {
    final result = await showAppDialog<double>(
      context: context,
      builder: (_) => _NumberInputDialog(
        label: widget.label,
        initialText: _format(_value),
        min: widget.min,
        max: widget.max,
        fractionDigits: widget.fractionDigits,
        displayScale: widget.displayScale,
        unit: widget.unit,
        format: _format,
      ),
    );
    if (result == null || !mounted) return;
    if (_normalized(result) == _value) {
      widget.onReselected?.call();
    } else {
      _setValue(result);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) =>
        _row(context, widget._valueWidth(context, box.maxWidth)),
  );

  Widget _row(BuildContext context, double valueWidth) {
    final colorScheme = Theme.of(context).colorScheme;
    final increased = _normalized(_value + widget.step);
    final decreased = _normalized(_value - widget.step);
    return Semantics(
      container: widget.leading != null,
      explicitChildNodes: widget.leading != null,
      label: UiLanguageText.convert(context, widget.label),
      value: UiLanguageText.convert(context, _displayText),
      increasedValue: _canIncrease ? _withUnit(_format(increased)) : null,
      decreasedValue: _canDecrease ? _withUnit(_format(decreased)) : null,
      onIncrease: _canIncrease ? () => _stepBy(1) : null,
      onDecrease: _canDecrease ? () => _stepBy(-1) : null,
      onTap: widget.leading == null ? null : _editValue,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: _kRowPadding),
        child: Row(
          children: [
            Expanded(
              child:
                  widget.leading ??
                  ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: _kLabelPadding,
                      ),
                      child: UiText(
                        widget.label,
                        style: NumberStepperRow._labelStyle.copyWith(
                          color: colorScheme.onSurface,
                        ),
                      ),
                    ),
                  ),
            ),
            // 兩顆鈕的框貼著數值，圓各靠外側：和數值的間隔一樣，「＋」的
            // 右緣停在列的右緣。
            _StepButton(
              icon: Icons.remove_rounded,
              tooltip: '減少${widget.label}',
              alignment: AlignmentDirectional.centerStart,
              enabled: _canDecrease,
              onTap: () => _tapStep(-1),
              onLongPressStart: () => _startRepeat(-1),
              onLongPressEnd: _stopRepeat,
            ),
            ExcludeSemantics(
              child: _ValueButton(
                text: _displayText,
                onTap: _editValue,
                width: valueWidth,
                fixedHeight: widget.valueWidthSample != null,
              ),
            ),
            _StepButton(
              icon: Icons.add_rounded,
              tooltip: '增加${widget.label}',
              alignment: AlignmentDirectional.centerEnd,
              enabled: _canIncrease,
              onTap: () => _tapStep(1),
              onLongPressStart: () => _startRepeat(1),
              onLongPressEnd: _stopRepeat,
            ),
          ],
        ),
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.tooltip,
    required this.alignment,
    required this.enabled,
    required this.onTap,
    required this.onLongPressStart,
    required this.onLongPressEnd,
  });

  final IconData icon;
  final String tooltip;

  /// 淡墨圓在點擊框裡靠哪一側。
  final AlignmentDirectional alignment;
  final bool enabled;
  final VoidCallback onTap;
  final VoidCallback onLongPressStart;
  final VoidCallback onLongPressEnd;

  @override
  Widget build(BuildContext context) {
    final onSurface = Theme.of(context).colorScheme.onSurface;
    // 原本是 IconButton：每顆各帶一套按鈕樣式解析、主題複本、狀態控制器與
    // 動畫控制器，一列三顆，閱讀偏好一進頁要建二十顆，是那一格最大的一塊。
    // 畫面照 IconButton 的樣子畫：32 的淡墨圓、18 的圖示、按下疊前景色
    // 10%、停用時圖示 38%，點擊範圍 44×44。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPressStart: enabled ? (_) => onLongPressStart() : null,
      onLongPressEnd: enabled ? (_) => onLongPressEnd() : null,
      onLongPressCancel: enabled ? onLongPressEnd : null,
      // 不使用 Tooltip：Tooltip 自帶長按手勢，會與連續調整競爭。
      child: Semantics(
        container: true,
        label: UiLanguageText.convert(context, tooltip),
        button: true,
        enabled: enabled,
        child: SizedBox.square(
          dimension: _kStepperTapTarget,
          // 按下的淡墨畫在所在卡片的 Material 上、淡墨圓的下面；兩層都是
          // 前景色，疊的順序不影響顏色。
          child: PressInk(
            onTap: enabled ? onTap : null,
            customBorder: _InsetCircle(
              _kStepperControlHeight,
              alignment.resolve(Directionality.of(context)),
            ),
            // 和 IconButton.styleFrom 按下時一樣：前景色 10%。
            highlightColor: onSurface.withValues(alpha: 0.1),
            child: Align(
              alignment: alignment,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: _controlFill(context),
                  shape: BoxShape.circle,
                ),
                child: SizedBox.square(
                  dimension: _kStepperControlHeight,
                  child: Icon(
                    icon,
                    size: 18,
                    color: enabled ? onSurface : context.disabledForeground,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 外框裡靠 [alignment] 一側、直徑 [diameter] 的圓：步進鈕的框比圓大，
/// 按下的高亮只畫在圓上。
class _InsetCircle extends ShapeBorder {
  const _InsetCircle(this.diameter, this.alignment);

  final double diameter;
  final Alignment alignment;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  Path _circle(Rect rect) =>
      Path()..addOval(alignment.inscribe(Size.square(diameter), rect));

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) => _circle(rect);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) => _circle(rect);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShapeBorder scale(double t) => _InsetCircle(diameter * t, alignment);
}

/// 看得到的步進鈕與數值膠囊的高度，和面板頁首的圓鈕一樣大。
const double _kStepperControlHeight = 32;

/// 步進鈕與數值膠囊的點擊範圍。
const double _kStepperTapTarget = AppGlass.buttonSize;

/// 列的上下內距：加上 44 高的點擊範圍是單行列高 48。
const double _kRowPadding = (AppGrouped.rowMinHeight - _kStepperTapTarget) / 2;

/// 標題另外的上下留白：字放大、換行時不貼著分隔線。
const double _kLabelPadding = AppSpacing.xs;

/// 數值膠囊最窄的寬度、字左右的內距，以及和步進鈕圓的間距（圓以外的點擊框）。
const double _kValueMinWidth = 64;
const double _kValuePadding = AppSpacing.md;
const double _kValueMargin = _kStepperTapTarget - _kStepperControlHeight;

/// 步進控件的淡墨底：同時適用 App 分組卡片與閱讀器選單主題的面板。
Color _controlFill(BuildContext context) =>
    Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.07);

class _ValueButton extends StatelessWidget {
  const _ValueButton({
    required this.text,
    required this.onTap,
    required this.width,
    required this.fixedHeight,
  });

  final String text;
  final VoidCallback onTap;
  final double width;

  /// 有對齊需求的列固定高度；其他列的高跟著字級。
  final bool fixedHeight;

  @override
  Widget build(BuildContext context) {
    final label = UiText(
      text,
      style: NumberStepperRow._valueStyle.copyWith(
        color: Theme.of(context).colorScheme.onSurface,
      ),
    );
    // 膠囊 32 高，上下的點擊範圍補到 44。
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _kStepperTapTarget),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: HitSlop.toMinSize(
          const Size(0, _kStepperTapTarget),
          child: Material(
            color: _controlFill(context),
            borderRadius: AppRadius.pillShape,
            child: PressInk(
              onTap: onTap,
              borderRadius: AppRadius.pillShape,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: width,
                  maxWidth: width,
                  minHeight: _kStepperControlHeight,
                  maxHeight: fixedHeight
                      ? _kStepperControlHeight
                      : double.infinity,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: _kValuePadding,
                  ),
                  child: FittedBox(fit: BoxFit.scaleDown, child: label),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _NumberInputDialog extends StatefulWidget {
  const _NumberInputDialog({
    required this.label,
    required this.initialText,
    required this.min,
    required this.max,
    required this.fractionDigits,
    required this.displayScale,
    required this.unit,
    required this.format,
  });

  final String label;
  final String initialText;
  final double min;
  final double max;
  final int fractionDigits;
  final double displayScale;
  final String unit;
  final String Function(double value) format;

  @override
  State<_NumberInputDialog> createState() => _NumberInputDialogState();
}

class _NumberInputDialogState extends State<_NumberInputDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialText)
        ..selection = TextSelection(
          baseOffset: 0,
          extentOffset: widget.initialText.length,
        );
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String get _rangeText => NumberStepperRow.withUnit(
    '${widget.format(widget.min)}–${widget.format(widget.max)}',
    widget.unit,
  );

  void _submit() {
    if (!_controller.isFilled) return;
    final parsed = double.tryParse(_controller.text.trim());
    if (parsed == null) {
      setState(() => _errorText = '請輸入數字');
      return;
    }
    final value = parsed / widget.displayScale;
    // 以顯示精度比較，避免 0.45 經倍率換算後的浮點誤差誤判超出範圍。
    const epsilon = 1e-9;
    if (value < widget.min - epsilon || value > widget.max + epsilon) {
      setState(() => _errorText = '超出範圍 $_rangeText');
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) {
    final allowDecimal = widget.fractionDigits > 0;
    return FilledTextBuilder(
      controller: _controller,
      builder: (context, filled) => AppAlert<bool>(
        title: widget.label,
        message: '範圍 $_rangeText',
        onAction: (confirmed) => confirmed ? _submit() : Navigator.pop(context),
        actions: [
          const AppAlertAction(label: '取消', value: false),
          AppAlertAction(label: '確定', value: true, enabled: filled),
        ],
        content: TextField(
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.numberWithOptions(decimal: allowDecimal),
          inputFormatters: [
            FilteringTextInputFormatter.allow(
              allowDecimal ? RegExp(r'[0-9.]') : RegExp(r'[0-9]'),
            ),
          ],
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (_errorText != null) setState(() => _errorText = null);
          },
          onSubmitted: (_) => _submit(),
          textAlign: TextAlign.center,
          // 提示框裡只有 17 與 15 兩種字級；輸入框預設是 17、錯誤訊息 13。
          style: AppTextStyles.bodyBase.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
          // 和 AlertTextField 一樣用分組底色當欄位底：預設的表面色和提示框
          // 幾乎同色，看不出欄位範圍。
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: AppChrome.of(context).groupedBackground,
            border: const OutlineInputBorder(
              borderRadius: AppRadius.cardMd,
              borderSide: BorderSide.none,
            ),
            errorText: UiLanguageText.convertNullable(context, _errorText),
            errorStyle: AppTextStyles.bodyBase.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
            errorMaxLines: 3,
            suffixText: widget.unit.isEmpty ? null : widget.unit,
            suffixStyle: AppTextStyles.bodyBase.copyWith(
              color: AppChrome.of(context).sectionText,
            ),
          ),
        ),
      ),
    );
  }
}
