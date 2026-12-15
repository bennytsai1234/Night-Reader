import 'dart:async';

import 'package:dio/dio.dart';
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
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import 'replace_rule_preview.dart';

Future<AiService?> aiReplaceRuleService(
  BuildContext context, {
  AiRepairSettings? settings,
}) async {
  final service = await (settings ?? AiRepairSettings()).service();
  if (service != null || !context.mounted) return service;
  final goToSettings = await showAppAlert<bool>(
    context: context,
    title: aiReplaceRuleTitle,
    message: '還沒設定 AI 服務。',
    actions: const [
      AppAlertAction(label: '設定 AI 服務', value: true, isDefault: true),
      AppAlertAction(label: '取消', value: false),
    ],
  );
  if (goToSettings == true && context.mounted) {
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
  late _RuleScope _scope = widget.request.isLocal
      ? _RuleScope.book
      : _RuleScope.source;
  final _savePreview = ReplaceRulePreview();
  int? _expanded;
  AiReplaceRuleRemovedText? _openedRemoval;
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
          if (suggestion.canSave && suggestion.warning == null) _checked.add(i);
        }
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
    final result = _result;
    final error = _error;
    return AppBottomSheet(
      title: aiReplaceRuleTitle,
      trailing: result == null
          ? null
          : GlassTextButton(
              label: _saving ? '儲存中…' : '儲存',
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
                  title: switch (_scope) {
                    _RuleScope.source =>
                      widget.request.sourceName.isEmpty
                          ? context.ui('套用到目前書源')
                          : '${context.ui('套用到書源')}「${widget.request.sourceName}」',
                    _RuleScope.book =>
                      '${context.ui('套用到同名書')}「${widget.request.bookName}」',
                    _RuleScope.all => context.ui('套用到所有書'),
                  },
                  translateTitle: false,
                  subtitle: _scope == _RuleScope.all ? '只在這本書試套' : null,
                  onTap: _selectScope,
                  enabled: !_saving,
                ),
              for (var i = 0; i < result.suggestions.length; i++) ...[
                _suggestionRow(context, i, result.suggestions[i]),
                if (_expanded == i) ...[
                  _previewText(
                    context,
                    '替換前',
                    result.suggestions[i].before,
                    removed: result.suggestions[i].beforeRemoved,
                  ),
                  _previewText(context, '替換後', result.suggestions[i].after),
                  if (result.suggestions[i].bookReview case final book?)
                    ..._removedContent(book),
                ],
              ],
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
    final warning = suggestion.warning;
    final book = suggestion.bookReview;
    final checked = book?.checked ?? 1;
    final changes = book?.changedCount ?? suggestion.changedCount;
    final affected = book?.changedChapters ?? (changes > 0 ? 1 : 0);
    final count =
        '檢查了 ${_number(checked)} 章，會改到 ${_number(changes)} 處，涉及 ${_number(affected)} 章';
    return GroupedRow(
      title: suggestion.rule.name,
      translateTitle: false,
      subtitle: [count, ...suggestion.notes, ?warning].join('\n'),
      maxSubtitleLines: 7,
      showChevron: true,
      onTap: () => setState(() {
        _expanded = _expanded == index ? null : index;
        _openedRemoval = null;
      }),
      trailing: Semantics(
        label: '${context.ui('選取規則')}「${suggestion.rule.name}」',
        child: Checkbox(
          value: _checked.contains(index),
          onChanged: _saving || !suggestion.canSave
              ? null
              : (checked) => setState(() {
                  if (checked == true) {
                    _checked.add(index);
                  } else {
                    _checked.remove(index);
                  }
                }),
        ),
      ),
    );
  }

  String _number(int value) => NumberFormat.decimalPattern().format(value);

  Iterable<Widget> _removedContent(AiReplaceRuleBookReview book) sync* {
    if (book.removedText.isEmpty) return;
    // 疑似正文的先列、只列一次：下面的清單不重複同一段字。
    final prose = book.possibleProse.toSet();
    if (book.possibleProse.isNotEmpty) {
      yield const GroupedRow(
        title: '可能是正文',
        heading: true,
        destructive: true,
        showChevron: false,
      );
      for (final excerpt in book.possibleProse) {
        yield* _removalRow(excerpt, '第 ${_number(excerpt.firstChapter)} 章');
      }
    }
    final others = [
      for (final item in book.removedText)
        if (!prose.contains(item)) item,
    ];
    if (others.isNotEmpty) {
      yield const GroupedRow(
        title: '會刪掉的內容',
        heading: true,
        showChevron: false,
      );
    }
    for (final item in others) {
      yield* _removalRow(
        item,
        '${_number(item.count)} 次 · 首次出現在第 ${_number(item.firstChapter)} 章',
      );
    }
    final remaining = book.distinctCount - prose.length - others.length;
    if (remaining > 0) {
      yield GroupedRow(title: '另有 ${_number(remaining)} 種', showChevron: false);
    }
  }

  Iterable<Widget> _removalRow(
    AiReplaceRuleRemovedText item,
    String subtitle,
  ) sync* {
    final isOpen = _openedRemoval == item;
    yield GroupedRow(
      title: item.text,
      translateTitle: false,
      subtitle: subtitle,
      maxTitleLines: 3,
      onTap: () => setState(() => _openedRemoval = isOpen ? null : item),
    );
    if (isOpen) {
      yield _previewText(
        context,
        '前後文',
        item.before + item.text + item.after,
        removed: [
          (
            start: item.before.length,
            end: item.before.length + item.text.length,
          ),
        ],
      );
    }
  }

  Widget _previewText(
    BuildContext context,
    String label,
    String text, {
    List<ReplaceRuleSelection> removed = const [],
  }) => GroupedContent(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        UiText(label, style: AppTextStyles.titleSm),
        if (text.trim().isEmpty)
          const UiText('（無結果）', style: AppTextStyles.bodySm)
        else if (removed.isNotEmpty)
          UiText.rich(
            TextSpan(children: _removedText(context, text, removed)),
            translate: false,
            style: AppTextStyles.bodySm,
          )
        else
          UiText(text, translate: false, style: AppTextStyles.bodySm),
      ],
    ),
  );

  List<TextSpan> _removedText(
    BuildContext context,
    String text,
    List<ReplaceRuleSelection> removed,
  ) {
    final style = TextStyle(
      color: AppChrome.of(context).sectionText,
      decoration: TextDecoration.lineThrough,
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
    return spans;
  }
}
