import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_matches.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_haptics.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import 'replace_rule_preview.dart';

Future<AiService?> aiReplaceRuleService(
  BuildContext context, {
  AiRepairSettings? settings,
}) async {
  final service = await (settings ?? AiRepairSettings()).service();
  if (service != null || !context.mounted) return service;
  final goToSettings = await showAppConfirm(
    context: context,
    title: aiReplaceRuleTitle,
    message: '還沒設定 AI 服務。',
    confirmLabel: '設定 AI 服務',
  );
  if (goToSettings && context.mounted) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const AiRepairSettingsPage()),
    );
  }
  return null;
}

typedef AiReplaceRuleSheetGenerate = Future<AiReplaceRuleResult> Function(
  CancelToken cancelToken,
  void Function(AiReplaceRuleLoadProgress?) showLoadProgress,
);

/// 這次開著面板才分析。選到的規則一起存，面板關閉時讓閱讀器重排。
class AiReplaceRuleSheet extends StatefulWidget {
  const AiReplaceRuleSheet({
    super.key,
    required this.request,
    required this.cancelToken,
    required this.generate,
    required this.onSave,
  });

  final AiReplaceRuleRequest request;
  final CancelToken cancelToken;
  final AiReplaceRuleSheetGenerate generate;
  final Future<void> Function(List<ReplaceRule>) onSave;

  static Future<bool> show(
    BuildContext context, {
    required AiReplaceRuleRequest request,
    required AiReplaceRuleSheetGenerate generate,
    required Future<void> Function(List<ReplaceRule>) onSave,
    BoxConstraints? constraints,
  }) async {
    final cancelToken = CancelToken();
    Future<void>? saving;
    try {
      await AppBottomSheet.showCustom<void>(
        context: context,
        constraints: constraints,
        isScrollControlled: true,
        builder: (_) => AiReplaceRuleSheet(
          request: request,
          cancelToken: cancelToken,
          generate: generate,
          onSave: (rules) => saving = onSave(rules),
        ),
      );
    } finally {
      // 路由已收起即停止，離場動畫結束前 widget 可能還沒 dispose。
      if (!cancelToken.isCancelled) cancelToken.cancel();
    }
    if (saving == null) return false;
    try {
      await saving;
      return true;
    } catch (_) {
      // 儲存錯誤由面板顯示。
      return false;
    }
  }

  @override
  State<AiReplaceRuleSheet> createState() => _AiReplaceRuleSheetState();
}

enum _RuleScope {
  source('同一書源'),
  book('同名書'),
  all('所有書');

  const _RuleScope(this.label);
  final String label;
}

class _AiReplaceRuleSheetState extends State<AiReplaceRuleSheet> {
  AiReplaceRuleResult? _result;
  AiReplaceRuleLoadProgress? _loadProgress;
  String? _error;
  String? _saveError;
  bool _saving = false;
  final _checked = <int>{};
  final _initialChecked = <int>{};
  late _RuleScope _scope = _initialScope;
  _RuleScope get _initialScope =>
      widget.request.isLocal ? _RuleScope.book : _RuleScope.source;
  final _savePreview = ReplaceRulePreview();
  AiReplaceRuleSuggestion? _preview;
  static final _han = RegExp(r'\p{Script=Han}', unicode: true);

  @override
  void initState() {
    super.initState();
    unawaited(widget.cancelToken.whenCancel.then((_) => _savePreview.cancel()));
    unawaited(_generate());
  }

  @override
  void dispose() {
    if (!widget.cancelToken.isCancelled) widget.cancelToken.cancel();
    super.dispose();
  }

  Future<void> _generate() async {
    try {
      final result = await widget.generate(widget.cancelToken, (progress) {
        if (!mounted || widget.cancelToken.isCancelled) return;
        setState(() => _loadProgress = progress);
      });
      if (!mounted || widget.cancelToken.isCancelled) return;
      setState(() {
        _result = result;
        for (var i = 0; i < result.suggestions.length; i++) {
          final suggestion = result.suggestions[i];
          if (suggestion.canSave && suggestion.warning == null) {
            _initialChecked.add(i);
          }
        }
        _checked.addAll(_initialChecked);
      });
    } catch (error) {
      if (!mounted || widget.cancelToken.isCancelled) return;
      // 共用服務的中文原因後面可能附服務商原始回覆。
      final reason = error is AiServiceException
          ? error.message.split('：').first
          : '';
      setState(
        () => _error = _han.hasMatch(reason) ? reason : '無法完成規則分析，請再試一次',
      );
    }
  }

  Future<void> _selectScope() async {
    final picked = await showAppActionSheet<_RuleScope>(
      context: context,
      title: '套用範圍',
      actions: [
        for (final scope in _RuleScope.values)
          if (scope != _RuleScope.source || !widget.request.isLocal)
            AppSheetAction(
              label: scope.label,
              value: scope,
              selected: _scope == scope,
              enabled:
                  scope != _RuleScope.book ||
                  widget.request.bookName.trim().isNotEmpty,
            ),
      ],
    );
    if (mounted && picked != null) setState(() => _scope = picked);
  }

  Future<void> _save() async {
    final result = _result;
    if (result == null || _checked.isEmpty || _saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final scope = switch (_scope) {
        _RuleScope.source => widget.request.scope,
        _RuleScope.book => widget.request.bookName,
        _RuleScope.all => null,
      };
      final rules = [
        for (var i = 0; i < result.suggestions.length; i++)
          if (_checked.contains(i) && result.suggestions[i].canSave)
            ReplaceRule.fromJson(result.suggestions[i].rule.toJson())
              ..scope = scope,
      ];
      if (rules.length > 1) {
        final combined = await _savePreview.run(
          rules,
          widget.request.chapter,
          chineseConvertType: widget.request.chineseConvertType,
        );
        if (!mounted || widget.cancelToken.isCancelled || combined == null) {
          return;
        }
        final message = switch (combined) {
          ReplaceRulePreviewDone(:final text) =>
            aiReplaceRuleChapterIsEmpty(text) ? '勾選的規則一起套用會清空本章' : null,
          _ => combined.display,
        };
        if (message != null) {
          setState(() {
            _saving = false;
            _saveError = message;
          });
          return;
        }
      }
      await widget.onSave(rules);
      if (!mounted || widget.cancelToken.isCancelled) return;
      if (ModalRoute.of(context)?.isCurrent == true) Navigator.pop(context);
    } catch (error) {
      if (!mounted || widget.cancelToken.isCancelled) return;
      setState(() {
        _saving = false;
        _saveError = failureMessage('儲存規則', error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_preview case final suggestion?) {
      void back() => setState(() => _preview = null);
      return PopScope<void>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) back();
        },
        child: _DeletionPreview(suggestion: suggestion, onBack: back),
      );
    }
    final result = _result;
    final error = _error;
    return AppBottomSheet(
      key: const PageStorageKey('ai-rule-list'),
      dirty: _scope != _initialScope || !setEquals(_checked, _initialChecked),
      saving: _saving,
      title: aiReplaceRuleTitle,
      leading: result == null
          ? null
          : GlassTextButton(
              label: '取消',
              onPressed: _saving ? null : () => Navigator.maybePop(context),
            ),
      trailing: result == null
          ? null
          : GlassTextButton(
              label: _saving
                  ? '儲存中…'
                  : _checked.isEmpty
                  ? '儲存'
                  : '儲存 ${_checked.length} 條',
              emphasized: true,
              onPressed: _checked.isEmpty || _saving ? null : _save,
            ),
      children: [
        if (result == null)
          GroupedSection(
            margin: EdgeInsets.zero,
            children: [
              GroupedRow(
                title:
                    error ??
                    switch (_loadProgress) {
                      final progress? =>
                        '正在讀已下載的章節 ${_number(progress.checked)}／${_number(progress.available)}',
                      null => '正在分析替換規則…',
                    },
                showChevron: false,
              ),
              if (error == null)
                GroupedRow(
                  title: '取消',
                  accent: true,
                  showChevron: false,
                  onTap: () => Navigator.pop(context),
                ),
            ],
          )
        else
          GroupedSection(
            margin: EdgeInsets.zero,
            children: [
              if (result.suggestions.isNotEmpty)
                GroupedRow(
                  title: '套用範圍',
                  value: switch (_scope) {
                    _RuleScope.source =>
                      widget.request.sourceName.isEmpty
                          ? context.ui('目前書源')
                          : '${context.ui('書源')}「${widget.request.sourceName}」',
                    _RuleScope.book =>
                      '${context.ui('同名書')}「${widget.request.bookName}」',
                    _RuleScope.all => context.ui('所有書'),
                  },
                  translateValue: false,
                  subtitle: _scope == _RuleScope.all ? '只在這本書試套' : null,
                  maxTitleLines: 1,
                  maxSubtitleLines: 1,
                  onTap: _selectScope,
                  enabled: !_saving,
                ),
              for (final (i, suggestion) in result.suggestions.indexed)
                _suggestionRow(context, i, suggestion),
              for (final failure in result.failures)
                GroupedRow(title: failure, showChevron: false),
              if (_saveError case final message?)
                GroupedRow(title: message, showChevron: false),
            ],
          ),
      ],
    );
  }

  Widget _suggestionRow(
    BuildContext context,
    int index,
    AiReplaceRuleSuggestion suggestion,
  ) {
    return GroupedRow(
      title: suggestion.rule.name,
      translateTitle: false,
      maxTitleLines: 1,
      subtitle: _summary(suggestion),
      maxSubtitleLines: 1,
      showChevron: true,
      onTap: _saving ? null : () => setState(() => _preview = suggestion),
      trailing: Semantics(
        label: '${context.ui('選取規則')}「${suggestion.rule.name}」',
        child: Checkbox(
          value: _checked.contains(index),
          onChanged: _saving || !suggestion.canSave
              ? null
              : (checked) {
                  AppHaptics.select();
                  setState(() {
                    if (checked == true) {
                      _checked.add(index);
                    } else {
                      _checked.remove(index);
                    }
                  });
                },
        ),
      ),
    );
  }

  String _summary(AiReplaceRuleSuggestion suggestion) {
    if (!suggestion.canSave) return '無法儲存';
    if (suggestion.bookReview?.possibleProse.isNotEmpty ?? false) {
      return AiReplaceRuleBookReview.proseWarning;
    }
    if (suggestion.warning case final warning?) {
      return warning.split('\n').first.split('，').first;
    }
    return _impact(suggestion);
  }
}

String _number(int value) => NumberFormat.decimalPattern().format(value);

String _impact(AiReplaceRuleSuggestion suggestion) {
  final book = suggestion.bookReview;
  final changes = book?.changedCount ?? suggestion.changedCount;
  final affected = book?.changedChapters ?? (changes > 0 ? 1 : 0);
  return '${_number(affected)} 章 · ${_number(changes)} 處';
}

class _DeletionPreview extends StatefulWidget {
  const _DeletionPreview({required this.suggestion, required this.onBack});

  final AiReplaceRuleSuggestion suggestion;
  final VoidCallback onBack;

  @override
  State<_DeletionPreview> createState() => _DeletionPreviewState();
}

class _DeletionPreviewState extends State<_DeletionPreview> {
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
              title: '已試套 ${_number(book?.checked ?? 1)} 章',
              value: '影響 ${_impact(suggestion)}',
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
                title: '另有 ${_number(remaining)} 種',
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
    final chapter = '第 ${_number(item.firstChapter)} 章';
    final label = item.count > 1
        ? '首見$chapter · ${_number(item.count)} 次'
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
                  suspect ? '可能是正文 · $label' : label,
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
