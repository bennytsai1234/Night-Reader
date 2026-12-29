import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/features/reader/features/tts/tts_settings_notice.dart';
import 'package:night_reader/features/reader/screen/listen_select.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/settings/reader_highlight_style.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/mark_shape.dart';
import 'package:night_reader/features/reader/text_view/overlay/mark_edges.dart';
import 'package:night_reader/features/reader/features/settings/reader_settings_controller.dart';
import 'package:night_reader/core/playback/sleep_timer.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/lists/number_stepper_row.dart';
import 'package:night_reader/shared/widgets/sleep_timer_section.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_phase.dart';

abstract class ReaderTtsSheetController extends Listenable {
  ReaderTtsPhase get phase;
  double get rate;
  SleepTimer get sleepTimer;

  Future<void> toggle();
  Future<void> stop();
  Future<void> setRate(double value);
}

/// 閱讀器內的朗讀面板內容；由 ReaderMenuSheet 以選單配色開啟。
class ReaderTtsPanel extends StatelessWidget {
  const ReaderTtsPanel({super.key, required this.tts, required this.settings});

  final ReaderTtsSheetController tts;
  final ReaderSettingsController settings;

  @override
  Widget build(BuildContext context) {
    return ReaderSheetScaffold(
      title: '朗讀',
      children: [
        // 分組卡片，和閱讀器其他面板一致（DESIGN 不再使用 ListTile）。
        GroupedSection(
          children: [
            _LiveRow(
              listenable: tts,
              select: () => tts.phase,
              hasLeading: true,
              row: (phase) => GroupedRow(
                leading: GroupedIconTile(
                  phase == ReaderTtsPhase.reading
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                  tint: AppTint.azurite,
                ),
                title: switch (phase) {
                  ReaderTtsPhase.idle => '開始朗讀',
                  ReaderTtsPhase.reading => '暫停朗讀',
                  ReaderTtsPhase.paused => '繼續朗讀',
                },
                showChevron: false,
                onTap: () => unawaited(tts.toggle()),
              ),
            ),
            _LiveRow(
              listenable: tts,
              select: () => tts.phase != ReaderTtsPhase.idle,
              hasLeading: true,
              row: (enabled) => GroupedRow(
                leading: const GroupedIconTile(
                  Icons.stop_rounded,
                  tint: AppTint.rust,
                ),
                title: '結束朗讀',
                showChevron: false,
                enabled: enabled,
                onTap: () => unawaited(tts.stop()),
              ),
            ),
          ],
        ),
        SleepTimerSection.card(tts.sleepTimer),
        GroupedSection(
          // 步進列包在自己聽值的外框裡，卡片認不出來。
          controls: true,
          children: [
            _LiveRow(
              listenable: tts,
              select: () => tts.rate,
              row: (rate) => GroupedContent(
                padding: GroupedContent.stepperPadding,
                child: NumberStepperRow(
                  label: '語速',
                  valueWidthSample: SleepTimerSection.valueWidthSample,
                  value: rate,
                  min: TTSService.minRate,
                  max: TTSService.maxRate,
                  step: TTSService.rateStep,
                  fractionDigits: 1,
                  unit: '倍',
                  onChanged: (value) =>
                      reportTtsSaveFailure(context, tts.setRate(value)),
                ),
              ),
            ),
            // 音調是挑聲音時才調的，和引擎、音色一起放在「我的 → 朗讀與
            // 語音」；朗讀中的面板只留語速（ADR 0030）。
          ],
        ),
        GroupedSection(
          children: [
            _LiveRow(
              listenable: settings,
              select: () =>
                  (settings.highlightColor, settings.highlightStrength),
              row: (_) => GroupedContent(
                // 最後一列「深淺」比字高很多，自己就留了底下的空白。
                padding: const EdgeInsets.only(top: AppSpacing.md),
                child: _HighlightSection(settings: settings),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// 自己聽控制器的一列：選到的值變了才重建這一列。朗讀每念一句都會通知，
/// 整個面板跟著重建的話，按下去和換句那一格都要重排所有的列。
class _LiveRow<T> extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const _LiveRow({
    required this.listenable,
    required this.select,
    required this.row,
    this.hasLeading = false,
  });

  final Listenable listenable;
  final T Function() select;
  final Widget Function(T value) row;

  @override
  final bool hasLeading;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape.of(row(select()), context: context, width: width);

  @override
  Widget build(BuildContext context) => ListenSelect<T>(
    listenable: listenable,
    select: select,
    builder: (_, value, _) => row(value),
  );
}

/// 高亮預覽、色票與深淺。拖動深淺時只更新面板內的暫存值與預覽，放開才
/// 寫入偏好：每一格都寫入會連帶整個閱讀器重建。
class _HighlightSection extends StatefulWidget implements GroupedSkeletonItem {
  const _HighlightSection({required this.settings});

  final ReaderSettingsController settings;

  static const _inset = EdgeInsets.symmetric(horizontal: AppGrouped.rowPadding);

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    width -= _inset.horizontal;
    // 預覽的字（底色太大，不畫）。
    final text = GroupedItemShape.rich(
      context,
      _HighlightPreview.span(_HighlightPreview.textStyle),
      width: width - _HighlightPreview.padding.horizontal,
    ).padded(_HighlightPreview.padding);
    // 色票一格是色點與名稱疊起來、取較寬的那個，幾格頭尾對齊、平均分開。
    const swatch = _HighlightColorRow._swatchSize;
    final labelWidth = _HighlightColorRow.labelWidthOf(context, width);
    final labels = [
      for (final option in ReaderHighlightColor.values)
        GroupedItemShape.text(
          context,
          option.label,
          style: _HighlightColorRow.labelStyle,
          width: labelWidth,
        ),
    ];
    final cellWidths = [
      for (final label in labels) math.max(swatch, label.width!),
    ];
    final gap =
        (width - cellWidths.reduce((a, b) => a + b)) / (labels.length - 1);
    final colorTop = text.height + _previewGap;
    final colorHeight = labels
        .map((label) => swatch + _HighlightColorRow.labelGap + label.height)
        .reduce(math.max);
    final marks = [...text.marks];
    var left = 0.0;
    for (final (index, label) in labels.indexed) {
      final cell = cellWidths[index];
      final align = _HighlightColorRow.alignOf(index);
      marks
        ..add(
          SkeletonShape(
            Rect.fromLTWH(
              left + align.alongOffset(Offset(cell - swatch, 0)).dx,
              colorTop,
              swatch,
              swatch,
            ),
            radius: AppRadius.pillShape,
          ),
        )
        ..addAll(
          label.marksAt(
            Offset(
              label.width! < swatch
                  ? left + (cell - label.width!) / 2
                  : left + align.alongOffset(Offset(cell - label.width!, 0)).dx,
              colorTop + swatch + _HighlightColorRow.labelGap,
            ),
          ),
        );
      left += cell + gap;
    }
    // 「深淺」兩個字（拉桿很細，不畫）。
    final strengthTop = colorTop + colorHeight;
    final strength = GroupedItemShape.text(
      context,
      _strengthLabel,
      style: _strengthStyle,
      width: width,
    );
    marks.addAll(
      strength.marksAt(
        Offset(0, strengthTop + (_strengthRowHeight - strength.height) / 2),
      ),
    );
    return GroupedItemShape(
      strengthTop + _strengthRowHeight,
      marks: marks,
    ).padded(_inset);
  }

  static const String _strengthLabel = '深淺';
  static const TextStyle _strengthStyle = AppTextStyles.uiMd;

  /// 預覽與色票之間的間距。
  static const double _previewGap = AppSpacing.md;

  /// 「深淺」拉桿那一列的高度（拉桿的點擊範圍）。
  static const double _strengthRowHeight = kMinInteractiveDimension;

  @override
  State<_HighlightSection> createState() => _HighlightSectionState();
}

class _HighlightSectionState extends State<_HighlightSection> {
  double? _dragging;

  @override
  Widget build(BuildContext context) {
    final settings = widget.settings;
    final strength = _dragging ?? settings.highlightStrength;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: _HighlightSection._inset,
          child: _HighlightPreview(settings: settings, strength: strength),
        ),
        const SizedBox(height: _HighlightSection._previewGap),
        Padding(
          padding: _HighlightSection._inset,
          // 最右一格延伸進卡片內距的部分交給整排接。
          child: HitSlop(
            inflate: const EdgeInsets.only(
              right: (AppGlass.buttonSize - _HighlightColorRow._swatchSize) / 2,
            ),
            child: _HighlightColorRow(settings: settings),
          ),
        ),
        Container(
          padding: _HighlightSection._inset,
          height: _HighlightSection._strengthRowHeight,
          child: Row(
            children: [
              const ExcludeSemantics(
                child: UiText(
                  _HighlightSection._strengthLabel,
                  style: _HighlightSection._strengthStyle,
                ),
              ),
              Expanded(
                child: Semantics(
                  label: context.ui('高亮深淺'),
                  // 軌道右端和卡片內容切齊；拖到底時手把超出去的那一截由
                  // 右邊的內距接。
                  child: Slider(
                    padding: const EdgeInsets.only(left: AppSpacing.xl),
                    // 和閱讀選單的拖動條同一種淡軌道；預設的和卡片同色，看
                    // 不出右端在哪裡。
                    inactiveColor: AppChrome.of(context).sectionText
                        .withValues(alpha: 0.24),
                    value: strength,
                    min: ReaderHighlightStrength.min,
                    max: ReaderHighlightStrength.max,
                    onChanged: (value) => setState(() => _dragging = value),
                    onChangeEnd: (value) {
                      setState(() => _dragging = null);
                      settings.setHighlightStrength(value);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 一段以目前閱讀配色呈現的範例文字，中間一句套用高亮；調整顏色與
/// 深淺時即時反映。
class _HighlightPreview extends StatelessWidget {
  const _HighlightPreview({required this.settings, required this.strength});

  final ReaderSettingsController settings;

  /// 預覽用的深淺；拖動中是尚未寫入的暫存值。
  final double strength;

  static const before = '夜深了，屋外的雨聲漸漸停歇。';
  static const sentence = '他放下手中的書，望向窗外的月光。';
  static const after = '遠處傳來幾聲犬吠。';
  static const textStyle = TextStyle(fontSize: 17, height: 1.6);
  static const padding = EdgeInsets.all(AppSpacing.lg);

  /// 範例文字；骨架照同一段排。
  static TextSpan span(TextStyle style) =>
      TextSpan(style: style, text: '$before$sentence$after');

  @override
  Widget build(BuildContext context) {
    final palette = StylePalette.of(context);
    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: palette.readerBackground,
        borderRadius: AppRadius.cardMd,
      ),
      child: _SentenceBehind(
        start: before.length,
        end: before.length + sentence.length,
        color: palette.highlightFill(
          settings.highlightColor.resolve(palette),
          strength,
        ),
        child: UiText.rich(span(textStyle.copyWith(color: palette.readerText))),
      ),
    );
  }
}

/// 在 [child] 那段字的 [start, end) 底下鋪高亮，和正文同一種畫法
/// （[MarkShape]），調的深淺就是正文上看到的。
class _SentenceBehind extends SingleChildRenderObjectWidget {
  const _SentenceBehind({
    required this.start,
    required this.end,
    required this.color,
    required Widget super.child,
  });

  final int start;
  final int end;
  final Color color;

  @override
  _RenderSentenceBehind createRenderObject(BuildContext context) =>
      _RenderSentenceBehind(start, end, color);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSentenceBehind renderObject,
  ) => renderObject.update(start, end, color);
}

class _RenderSentenceBehind extends RenderProxyBox {
  _RenderSentenceBehind(this._start, this._end, this._color);

  int _start;
  int _end;
  Color _color;

  void update(int start, int end, Color color) {
    if (start == _start && end == _end && color == _color) return;
    _start = start;
    _end = end;
    _color = color;
    markNeedsPaint();
  }

  /// 第一行的基線；排版時才能問。
  double? _baseline;

  @override
  void performLayout() {
    super.performLayout();
    _baseline = child?.getDistanceToBaseline(TextBaseline.alphabetic);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final paragraph = _paragraphIn(this);
    final baseline = _baseline;
    if (paragraph != null && baseline != null) {
      final origin = MatrixUtils.transformPoint(
        paragraph.getTransformTo(this),
        Offset.zero,
      );
      final lines = _linesOf(paragraph, baseline - origin.dy);
      context.canvas.drawPath(
        MarkShape.pathOf(MarkShape.rowsOf(lines)).shift(offset + origin),
        Paint()..color = _color,
      );
    }
    super.paint(context, offset);
  }

  /// 那一句每一行底色的框（[paragraph] 座標）；[baseline] 是第一行的基線。
  List<LineBox> _linesOf(RenderParagraph paragraph, double baseline) {
    final text = paragraph.text.toPlainText();
    const style = _HighlightPreview.textStyle;
    final em = paragraph.textScaler.scale(style.fontSize!);
    Iterable<TextBox> boxesOf(int start, int end) =>
        paragraph.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        );
    // 標點和漢字是不同的字型，同一行的框高低差一點，用行高分行。
    final firstTop = boxesOf(0, 1).firstOrNull?.top ?? 0;
    final nominal = em * style.height!;
    int lineOf(TextBox box) => ((box.top - firstTop) / nominal).round();
    int? lineAt(int offset) => offset < 0 || offset >= text.length
        ? null
        : switch (boxesOf(offset, offset + 1).firstOrNull) {
            final box? => lineOf(box),
            null => null,
          };

    // 排版會把每一行的高度進位，用排好的高度算，上下兩行才接得上。
    final lineHeight =
        paragraph.size.height / ((lineAt(text.length - 1) ?? 0) + 1);

    final spans = <int, ({double left, double right})>{};
    for (final box in boxesOf(_start, _end)) {
      spans.update(
        lineOf(box),
        (span) => (
          left: math.min(span.left, box.left),
          right: math.max(span.right, box.right),
        ),
        ifAbsent: () => (left: box.left, right: box.right),
      );
    }
    if (spans.isEmpty) return const [];
    final first = spans.keys.reduce(math.min);
    final last = spans.keys.reduce(math.max);
    return [
      for (final MapEntry(key: line, value: span) in spans.entries)
        () {
          final (:top, :bottom) = MarkEdges.around(
            baseline: baseline + line * lineHeight,
            em: em,
            lineHeight: lineHeight,
          );
          final before = line == first
              ? MarkEdges.before(
                  text,
                  _start,
                  em: em,
                  atLineStart: lineAt(_start - 1) != line,
                )
              : MarkEdges.pad;
          final after = line == last
              ? MarkEdges.after(
                  text,
                  _end,
                  em: em,
                  atLineEnd: lineAt(_end) != line,
                )
              : MarkEdges.pad;
          return LineBox(
            left: span.left - before,
            top: top,
            right: span.right + after,
            bottom: bottom,
          );
        }(),
    ];
  }

  static RenderParagraph? _paragraphIn(RenderObject node) {
    if (node is RenderParagraph) return node;
    RenderParagraph? found;
    node.visitChildren((child) => found ??= _paragraphIn(child));
    return found;
  }
}

class _HighlightColorRow extends StatelessWidget {
  const _HighlightColorRow({required this.settings});

  final ReaderSettingsController settings;

  static const double _swatchSize = 30;

  /// 色票下方名稱的字樣與間距。
  static const TextStyle labelStyle = AppTextStyles.labelSm;
  static const double labelGap = AppSpacing.xs;

  /// 名稱比色點寬時，最左一格的色點與名稱靠左、最右一格靠右，整排的左右緣
  /// 才和卡片裡其他內容切齊；中間幾格置中。
  static Alignment alignOf(int index) => switch (index) {
    0 => Alignment.centerLeft,
    _ when index == ReaderHighlightColor.values.length - 1 =>
      Alignment.centerRight,
    _ => Alignment.center,
  };

  /// 名稱最多多寬：字放大到格子之間留不出補到 44 的空白時，四個字的名稱排成
  /// 兩行。[width] 是整排的寬度。
  static double labelWidthOf(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    if (scaler.scale(1) <= 1) return double.infinity;
    const options = ReaderHighlightColor.values;
    var gaps = width;
    for (final option in options) {
      gaps -= math.max(
        _swatchSize,
        GroupedItemShape.textSize(
          context,
          option.label,
          style: labelStyle,
          maxWidth: double.infinity,
        ).width,
      );
    }
    return gaps / (options.length - 1) >= AppGlass.buttonSize - _swatchSize
        ? double.infinity
        : scaler.scale(labelStyle.fontSize!) * 2 + 1;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) =>
        _row(context, labelWidthOf(context, box.maxWidth)),
  );

  Widget _row(BuildContext context, double labelWidth) {
    final scheme = Theme.of(context).colorScheme;
    final palette = StylePalette.of(context);
    // 只有色票寬（30）的格子左右各補到 44；格子已經比 44 高，上下不用補。
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      // 名稱行數不同時色點仍在同一條線上。
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (index, option) in ReaderHighlightColor.values.indexed)
          HitSlop.toMinSize(
            const Size.square(AppGlass.buttonSize),
            child: Semantics(
              button: true,
              selected: option == settings.highlightColor,
              label: context.ui(option.label),
              // 色票下方的文字和這個標籤相同，排除子樹才不會念兩次；點擊動作
              // 也跟著被排除，要在這裡補上。
              excludeSemantics: true,
              onTap: () => settings.setHighlightColor(option),
              child: PressScale(
                onTap: () => settings.setHighlightColor(option),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: switch (alignOf(index).x) {
                    < 0 => CrossAxisAlignment.start,
                    > 0 => CrossAxisAlignment.end,
                    _ => CrossAxisAlignment.center,
                  },
                  children: [
                    Container(
                      width: _swatchSize,
                      height: _swatchSize,
                      decoration: BoxDecoration(
                        color: option.resolve(palette),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: option == settings.highlightColor
                              ? scheme.primary
                              : scheme.outlineVariant,
                          width: option == settings.highlightColor ? 2.5 : 1,
                        ),
                      ),
                      // 「跟隨主題」在有些風格剛好和某個固定色同色，沒選時也畫
                      // 一個調色盤，看得出它不是單一顏色。
                      child: option == settings.highlightColor
                          ? Icon(
                              Icons.check_rounded,
                              size: 18,
                              color: Colors.black.withValues(alpha: 0.7),
                            )
                          : option == ReaderHighlightColor.theme
                          ? Icon(
                              Icons.palette_outlined,
                              size: 16,
                              color: Colors.black.withValues(alpha: 0.55),
                            )
                          : null,
                    ),
                    const SizedBox(height: labelGap),
                    ConstrainedBox(
                      // 比色點窄的名稱對著色點置中。
                      constraints: BoxConstraints(
                        minWidth: math.min(_swatchSize, labelWidth),
                        maxWidth: labelWidth,
                      ),
                      child: UiText(
                        option.label,
                        textAlign: TextAlign.center,
                        style: labelStyle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}
