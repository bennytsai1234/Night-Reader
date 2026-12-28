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
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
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

/// 一條候選規則：點了看會刪掉的字，右邊勾選。[books] 是改到幾本書（全書架
/// 找廣告），寫在影響的前面。
Widget aiReplaceRuleSuggestionRow(
  BuildContext context,
  AiReplaceRuleSuggestion suggestion, {
  required bool checked,
  required bool enabled,
  required VoidCallback onOpen,
  required ValueChanged<bool> onChecked,
  int? books,
}) => GroupedRow(
  title: suggestion.rule.name,
  translateTitle: false,
  maxTitleLines: 1,
  subtitle: _summary(suggestion, books),
  maxSubtitleLines: 1,
  showChevron: true,
  onTap: enabled ? onOpen : null,
  trailing: _RuleCheck(
    name: suggestion.rule.name,
    checked: checked,
    onChecked: enabled && suggestion.canSave ? onChecked : null,
  ),
);

/// 候選規則右邊的勾選格；帶著結果進頁面時先畫骨架（ADR 0029）。
class _RuleCheck extends StatelessWidget implements GroupedSkeletonItem {
  const _RuleCheck({
    required this.name,
    required this.checked,
    required this.onChecked,
  });

  final String name;
  final bool checked;
  final ValueChanged<bool>? onChecked;

  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) => GroupedItemShape(
    kMinInteractiveDimension,
    width: kMinInteractiveDimension,
    marks: [
      SkeletonShape(
        Rect.fromCenter(
          center: const Offset(
            kMinInteractiveDimension / 2,
            kMinInteractiveDimension / 2,
          ),
          width: Checkbox.width,
          height: Checkbox.width,
        ),
        radius: BorderRadius.circular(2),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Semantics(
    label: '${context.ui('選取規則')}「$name」',
    child: SizedBox.square(
      dimension: kMinInteractiveDimension,
      child: Checkbox(
        value: checked,
        onChanged: switch (onChecked) {
          null => null,
          final onChecked => (value) {
            AppHaptics.select();
            onChecked(value ?? false);
          },
        },
      ),
    ),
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
class AiReplaceRuleDeletionPreview extends StatefulWidget {
  const AiReplaceRuleDeletionPreview({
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
  State<AiReplaceRuleDeletionPreview> createState() =>
      _AiReplaceRuleDeletionPreviewState();
}

class _AiReplaceRuleDeletionPreviewState
    extends State<AiReplaceRuleDeletionPreview> {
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
          margin: EdgeInsets.zero,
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
          icon: Icon(
            step < 0 ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
          ),
          onPressed: next < 0 || next >= _samples.length
              ? null
              : () => setState(() => _index = next),
        ),
      );
    }

    return GroupedContent(
      padding: const EdgeInsets.only(
        left: AppGrouped.rowPadding,
        right: AppSpacing.xs,
      ),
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
    final style = TextStyle(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.lineThrough,
      decorationThickness: 1.35,
    );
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
    return GroupedContent(
      child: UiText.rich(
        TextSpan(children: spans),
        translate: false,
        style: AppTextStyles.bodyBase,
      ),
    );
  }
}
