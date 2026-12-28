import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_matches.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

import 'ai_replace_rule_suggestion_view.dart';
import 'replace_rule_preview.dart';

Future<AiService?> aiReplaceRuleService(BuildContext context) async {
  final service = await AiRepairSettings().service();
  if (service != null || !context.mounted) return service;
  final goToSettings = await showAppConfirm(
    context: context,
    title: aiReplaceRuleTitle,
    message: '還沒設定 AI 服務。',
    confirmLabel: '設定 AI 服務',
  );
  if (goToSettings && context.mounted) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AiRepairSettingsPage(showAssistant: false),
      ),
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

class _AiReplaceRuleSheetState extends State<AiReplaceRuleSheet> {
  AiReplaceRuleResult? _result;
  AiReplaceRuleLoadProgress? _loadProgress;
  String? _error;
  String? _saveError;
  bool _saving = false;
  final _checked = <int>{};
  final _initialChecked = <int>{};
  late AiReplaceRuleScope _scope = _initialScope;
  AiReplaceRuleScope get _initialScope => widget.request.isLocal
      ? AiReplaceRuleScope.book
      : AiReplaceRuleScope.source;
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
    final picked = await pickAiReplaceRuleScope(
      context,
      selected: _scope,
      hasSource: !widget.request.isLocal,
      hasBook: widget.request.bookName.trim().isNotEmpty,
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
        AiReplaceRuleScope.source => widget.request.scope,
        AiReplaceRuleScope.book => widget.request.bookName,
        AiReplaceRuleScope.all => null,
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
        child: AiReplaceRuleSuggestionView(
          suggestion: suggestion,
          onBack: back,
        ),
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
                        '正在讀已下載的章節 ${formatReplaceRuleCount(progress.checked)}／${formatReplaceRuleCount(progress.available)}',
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
                    AiReplaceRuleScope.source =>
                      widget.request.sourceName.isEmpty
                          ? context.ui('目前書源')
                          : '${context.ui('書源')}「${widget.request.sourceName}」',
                    AiReplaceRuleScope.book =>
                      '${context.ui('同名書')}「${widget.request.bookName}」',
                    AiReplaceRuleScope.all => context.ui('所有書'),
                  },
                  translateValue: false,
                  subtitle: _scope == AiReplaceRuleScope.all ? '只在這本書試套' : null,
                  maxTitleLines: 1,
                  maxSubtitleLines: 1,
                  onTap: _selectScope,
                  enabled: !_saving,
                ),
              for (final (i, suggestion) in result.suggestions.indexed)
                aiReplaceRuleSuggestionRow(
                  context,
                  suggestion,
                  checked: _checked.contains(i),
                  enabled: !_saving,
                  onOpen: () => setState(() => _preview = suggestion),
                  onChecked: (checked) => setState(
                    () => checked ? _checked.add(i) : _checked.remove(i),
                  ),
                ),
              for (final failure in result.failures)
                GroupedRow(title: failure, showChevron: false),
              if (_saveError case final message?)
                GroupedRow(title: message, showChevron: false),
            ],
          ),
      ],
    );
  }
}
