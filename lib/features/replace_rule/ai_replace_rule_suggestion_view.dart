import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_matches.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/fade_switch.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

/// 選字找規則與全書架找廣告共用的候選規則畫面：套用範圍、勾選列與刪除預覽
/// （ADR 0091、0107）。
enum AiReplaceRuleScope {
  source('同一書源'),
  book('同名書'),
  all('所有書');

  const AiReplaceRuleScope(this.label);
  final String label;
}

Future<AiReplaceRuleScope?> pickAiReplaceRuleScope(
  BuildContext context, {
  required AiReplaceRuleScope selected,
  required bool hasSource,
  required bool hasBook,
}) => showAppActionSheet<AiReplaceRuleScope>(
  context: context,
  title: '套用範圍',
  actions: [
    for (final scope in AiReplaceRuleScope.values)
      if (scope != AiReplaceRuleScope.source || hasSource)
        AppSheetAction(
          label: scope.label,
          value: scope,
          selected: selected == scope,
          enabled: scope != AiReplaceRuleScope.book || hasBook,
        ),
  ],
);

String formatReplaceRuleCount(int value) =>
    NumberFormat.decimalPattern().format(value);

/// 「12 章 · 15 處」。
String aiReplaceRuleImpact(AiReplaceRuleSuggestion suggestion) {
  final book = suggestion.bookReview;
  final changes = book?.changedCount ?? suggestion.changedCount;
  final affected = book?.changedChapters ?? (changes > 0 ? 1 : 0);
  return '${formatReplaceRuleCount(affected)} 章 · '
      '${formatReplaceRuleCount(changes)} 處';
}

/// 一條候選規則；[books] 是改到幾本書（全書架找廣告），寫在影響的前面。
Widget aiReplaceRuleSuggestionRow(
  AiReplaceRuleSuggestion suggestion, {
  required bool checked,
  required bool enabled,
  required VoidCallback onOpen,
  required ValueChanged<bool> onChecked,
  int? books,
}) => _RuleRow(
  suggestion: suggestion,
  books: books,
  checked: checked,
  enabled: enabled,
  onOpen: onOpen,
  onChecked: onChecked,
);

/// 一條候選規則：左邊圓勾決定要不要存（整個左側都點得到），其餘點了看全部
/// 會刪掉的字。名稱下面直接列一句會刪掉的字，不必點進去就能判斷。
class _RuleRow extends StatelessWidget
    implements GroupedRowLike, GroupedSkeletonItem {
  const _RuleRow({
    required this.suggestion,
    required this.books,
    required this.checked,
    required this.enabled,
    required this.onOpen,
    required this.onChecked,
  });

  final AiReplaceRuleSuggestion suggestion;
  final int? books;
  final bool checked;
  final bool enabled;
  final VoidCallback onOpen;
  final ValueChanged<bool> onChecked;

  /// 圓勾那一欄：和其他有列首圖示的列對齊，字與分隔線從同一條線開始。
  static const double _checkColumn = AppGrouped.separatorIndentWithIcon;

  @override
  bool get hasLeading => true;

  bool get _clean => suggestion.canSave && suggestion.isClean;

  /// 列在名稱下面的那一句：有像正文的先列它，最該看的就是它。存不了的規則
  /// 不會刪任何字，不列。
  String? get _sample {
    if (!suggestion.canSave) return null;
    final review = suggestion.bookReview;
    final text =
        (review?.possibleProse.firstOrNull ?? review?.removedText.firstOrNull)
            ?.text ??
        switch (suggestion.beforeRemoved.firstOrNull) {
          (:final start, :final end) => suggestion.before.substring(start, end),
          null => '',
        };
    final line = text.trim().replaceAll(RegExp(r'\s*\n\s*'), ' ');
    return line.isEmpty ? null : line;
  }

  Widget _row(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;
    final sample = _sample;
    final summary = _summary(suggestion, books);
    final small = AppTextStyles.bodySm.copyWith(height: 1.3);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: AppGrouped.rowTallMinHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          _checkColumn,
          AppSpacing.md,
          AppGrouped.rowPadding,
          AppSpacing.md,
        ),
        child: Row(
          spacing: AppSpacing.sm,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: AppSpacing.xs,
                children: [
                  DragOverflowText(
                    child: UiText(
                      suggestion.rule.name,
                      translate: false,
                      maxLines: 1,
                      style: AppTextStyles.bodyBase.copyWith(
                        height: 1.3,
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                  if (sample != null)
                    // 刪除線畫在字上，拖著看會跟著跑：放不下的收在「…」，點進去
                    // 看全部。
                    Semantics(
                      label: '${context.ui('會刪掉')}「$sample」',
                      excludeSemantics: true,
                      child: UiText(
                        sample,
                        translate: false,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small.merge(_removedStyle(context)),
                      ),
                    ),
                  DragOverflowText(
                    child: UiText(
                      summary,
                      maxLines: 1,
                      // 有疑慮的用警示色，和沒有疑慮的一眼分得出來。
                      style: small.copyWith(
                        color: _clean ? chrome.sectionText : context.warning,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            GroupedRow.chevron,
          ],
        ),
      ),
    );
  }

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final right = AppGrouped.rowPadding + GroupedRow.chevron.width;
    final textWidth = width - _checkColumn - right - AppSpacing.sm;
    final small = AppTextStyles.bodySm.copyWith(height: 1.3);
    final lines = [
      (suggestion.rule.name, AppTextStyles.bodyBase.copyWith(height: 1.3)),
      if (_sample case final sample?) (sample, small),
      (_summary(suggestion, books), small),
    ];
    var text = 0.0;
    final marks = <SkeletonShape>[];
    for (final (i, (line, style)) in lines.indexed) {
      if (i > 0) text += AppSpacing.xs;
      final shape = GroupedItemShape.text(
        context,
        line,
        style: style,
        width: textWidth,
        maxLines: 1,
        ellipsized: true,
      );
      marks.addAll(shape.marksAt(Offset(_checkColumn, text)));
      text += shape.height;
    }
    final height = math.max(
      AppGrouped.rowTallMinHeight,
      text + AppSpacing.md * 2,
    );
    SkeletonShape glyph(double left, double size) => SkeletonShape(
      Rect.fromLTWH(left, (height - size) / 2, size, size),
      radius: BorderRadius.circular(size / 2),
    );
    return GroupedItemShape(
      height,
      marks: [
        glyph(AppGrouped.rowPadding, SelectionCircle.size),
        for (final mark in marks) mark.shift(Offset(0, (height - text) / 2)),
        glyph(width - right, GroupedRow.chevronSize),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final canCheck = enabled && suggestion.canSave;
    final circle = SelectionCircle(selected: checked);
    void toggle() {
      AppHaptics.select();
      onChecked(!checked);
    }

    return Stack(
      children: [
        PressInk(onTap: enabled ? onOpen : null, child: _row(context)),
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          width: _checkColumn,
          child: Semantics(
            label: '${context.ui('選取規則')}「${suggestion.rule.name}」',
            checked: checked,
            enabled: canCheck,
            onTap: canCheck ? toggle : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: canCheck ? toggle : null,
              child: Padding(
                padding: const EdgeInsets.only(
                  left: AppGrouped.rowPadding,
                  right: AppGrouped.iconGap,
                ),
                child: canCheck
                    ? circle
                    : Opacity(opacity: AppDisabled.opacity, child: circle),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// 會刪掉的字：退成次要字色、墊一層淡淡的赭石，一條細線劃過去。
TextStyle _removedStyle(BuildContext context) {
  final danger = context.danger;
  return TextStyle(
    // 標點另用一套字型時，刪除線走到標點那幾個字會掉一階；整段用同一套。
    fontFamily: 'sans-serif',
    // 深色的次要字色墊上底色後看不清楚，改從正文字色退下來。
    color: context.isDark
        ? Color.lerp(Theme.of(context).colorScheme.onSurface, danger, 0.75)
        : Color.lerp(AppChrome.of(context).sectionText, danger, 0.35),
    backgroundColor: danger.withValues(alpha: context.isDark ? 0.14 : 0.1),
    decoration: TextDecoration.lineThrough,
    decorationColor: danger.withValues(alpha: 0.7),
    decorationThickness: 1,
  );
}

String _summary(AiReplaceRuleSuggestion suggestion, int? books) {
  if (!suggestion.canSave) return '無法儲存';
  if (suggestion.bookReview?.possibleProse.isNotEmpty ?? false) {
    return AiReplaceRuleBookReview.proseWarning;
  }
  if (suggestion.warning case final warning?) {
    return warning.split('\n').first.split('，').first;
  }
  final impact = aiReplaceRuleImpact(suggestion);
  return books == null
      ? impact
      : '${formatReplaceRuleCount(books)} 本 · $impact';
}

/// 一條規則會刪掉的字，一次看一筆。
class AiReplaceRuleSuggestionView extends StatefulWidget {
  const AiReplaceRuleSuggestionView({
    super.key,
    required this.suggestion,
    required this.onBack,
    this.chapterLabel,
  });

  final AiReplaceRuleSuggestion suggestion;
  final VoidCallback onBack;

  /// 章節的叫法，沒給時是「第 N 章」。帶書名的照原文顯示，不轉介面語言。
  final String Function(int number)? chapterLabel;

  @override
  State<AiReplaceRuleSuggestionView> createState() =>
      _AiReplaceRuleSuggestionViewState();
}

class _AiReplaceRuleSuggestionViewState
    extends State<AiReplaceRuleSuggestionView> {
  int _index = 0;

  // 試套已依次數、首次章序排好。另附的疑似正文只補清單外的樣本。
  late final _book = widget.suggestion.bookReview;
  late final _samples = <AiReplaceRuleRemovedText>{
    ...?_book?.removedText,
    ...?_book?.possibleProse,
  }.toList();

  @override
  Widget build(BuildContext context) {
    final suggestion = widget.suggestion;
    final book = _book;
    final remaining = (book?.distinctCount ?? 0) - _samples.length;
    // 疑似正文標在對應的那一筆，避免把其他樣本也標成誤刪。
    final warnings = suggestion.warning
        ?.split('\n')
        .where((message) => message != AiReplaceRuleBookReview.proseWarning);
    return AppBottomSheet(
      title: suggestion.rule.name,
      translateTitle: false,
      leading: GlassTextButton(label: '返回', onPressed: widget.onBack),
      children: [
        GroupedSection(
          children: [
            GroupedRow(
              title: '已試套 ${formatReplaceRuleCount(book?.checked ?? 1)} 章',
              value: '影響 ${aiReplaceRuleImpact(suggestion)}',
              maxTitleLines: 1,
              showChevron: false,
            ),
            if (warnings != null && warnings.isNotEmpty)
              GroupedRow(
                title: warnings.join('\n'),
                destructive: true,
                showChevron: false,
              ),
            if (_samples.isEmpty)
              // 跨章試套沒有樣本時，仍有本章驗證留下的選段。
              _excerpt(suggestion.before, suggestion.beforeRemoved)
            else ...[
              _sampleHeader(_samples[_index]),
              _sampleText(_samples[_index]),
            ],
            if (remaining > 0)
              GroupedRow(
                title: '另有 ${formatReplaceRuleCount(remaining)} 種',
                showChevron: false,
              ),
            for (final note in suggestion.notes)
              GroupedRow(title: note, showChevron: false),
          ],
        ),
      ],
    );
  }

  static const double _pagerIcon = 24;

  /// 翻筆的鈕（48 見方、圖示置中）貼著卡片右邊：圖示往外移到字形右緣離卡片邊
  /// [AppGrouped.rowPadding]（字形在 24 格裡畫到 15.6）。
  static const double _pagerShift =
      (kMinInteractiveDimension - AppGrouped.rowPadding) -
      ((kMinInteractiveDimension + _pagerIcon) / 2 - (24 - 15.6));

  Widget _sampleHeader(AiReplaceRuleRemovedText item) {
    final named = widget.chapterLabel?.call(item.firstChapter);
    final chapter =
        named ?? context.ui('第 ${formatReplaceRuleCount(item.firstChapter)} 章');
    final label = item.count > 1
        ? '${context.ui('首見')}$chapter · '
              '${context.ui('${formatReplaceRuleCount(item.count)} 次')}'
        : chapter;
    final suspect = _book!.possibleProse.contains(item);
    final color = AppChrome.of(context).sectionText;
    final style = AppTextStyles.bodySm.copyWith(color: color);
    Widget arrow(int step) {
      final next = _index + step;
      return PressScaleButton(
        builder: (_, states) => IconButton(
          statesController: states,
          style: PressScaleButton.style,
          tooltip: context.ui(step < 0 ? '上一筆' : '下一筆'),
          // 右邊那顆的字形右緣和其他列切齊，左邊那顆退開一樣多。
          icon: Transform.translate(
            offset: Offset(step * _pagerShift, 0),
            child: Icon(
              step < 0
                  ? Icons.chevron_left_rounded
                  : Icons.chevron_right_rounded,
              size: _pagerIcon,
            ),
          ),
          onPressed: next < 0 || next >= _samples.length
              ? null
              : () => setState(() => _index = next),
        ),
      );
    }

    return GroupedContent(
      padding: const EdgeInsets.only(left: AppGrouped.rowPadding),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppGrouped.rowMinHeight),
        child: Row(
          children: [
            Expanded(
              child: DragOverflowText(
                child: UiText(
                  suspect ? '${context.ui('可能是正文')} · $label' : label,
                  translate: false,
                  maxLines: 1,
                  style: suspect
                      ? style.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        )
                      : style,
                ),
              ),
            ),
            if (_samples.length > 1) ...[
              arrow(-1),
              UiText('${_index + 1} / ${_samples.length}', style: style),
              arrow(1),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sampleText(AiReplaceRuleRemovedText item) => _excerpt(
    item.before + item.text + item.after,
    [(start: item.before.length, end: item.before.length + item.text.length)],
  );

  Widget _excerpt(String text, List<ReplaceRuleSelection> removed) {
    final style = _removedStyle(context);
    final spans = <TextSpan>[];
    var offset = 0;
    for (final (:start, :end) in removed) {
      if (offset < start) {
        spans.add(TextSpan(text: text.substring(offset, start)));
      }
      spans.add(TextSpan(text: text.substring(start, end), style: style));
      offset = end;
    }
    if (offset < text.length) spans.add(TextSpan(text: text.substring(offset)));
    final excerpt = UiText.rich(
      TextSpan(children: spans),
      translate: false,
      style: AppTextStyles.bodyBase.copyWith(height: 1.7),
    );
    // 換一筆時整段淡換，面板的高度跟著滑到位，不跳。
    return GroupedContent(
      child: Semantics(
        label: text,
        excludeSemantics: true,
        child: SwapSwitcher(
          value: text,
          decorative: true,
          inCurve: AppMotion.textSwapInCurve,
          outCurve: AppMotion.textSwapOutCurve,
          alignment: Alignment.topLeft,
          stretch: true,
          resize: true,
          child: excerpt,
        ),
      ),
    );
  }
}
