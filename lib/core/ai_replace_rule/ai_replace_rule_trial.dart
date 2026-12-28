import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/replace_rule/replace_rule_preview.dart';

import 'ai_replace_rule_book.dart';
import 'ai_replace_rule_matches.dart';

/// AI 交回的規則一條最多跑多久。
const aiReplaceRuleTimeoutMs = 3000;

class AiReplaceRuleSuggestion {
  const AiReplaceRuleSuggestion({
    required this.rule,
    required this.changedCount,
    required this.before,
    required this.after,
    this.beforeRemoved = const [],
    this.warning,
    this.notes = const [],
    this.bookReview,
    this.repairFeedback = const [],
    this.canSave = true,
  });

  final ReplaceRule rule;
  final int changedCount;
  final String before;
  final List<ReplaceRuleSelection> beforeRemoved;
  final String after;
  final String? warning;
  final List<String> notes;
  final AiReplaceRuleBookReview? bookReview;
  final List<String> repairFeedback;
  final bool canSave;

  /// 沒有任何警告：面板與結果頁預設勾起來的是這些。
  bool get isClean => canSave && warning == null;

  /// 要交回 AI 收窄的原因。
  List<String> get problems => [
    if (!canSave) warning!,
    for (final issue in repairFeedback) '規則「${rule.name}」：$issue',
  ];
}

/// 讀 AI 交回的一條規則；[expectedScope] 有值時，AI 填的範圍要一樣。存檔時
/// 用的範圍一律是 [scope]，由 App 決定。
ReplaceRule readAiReplaceRule(
  Object? data, {
  required String? scope,
  String? expectedScope,
}) {
  if (data
      case {
        'name': final String name,
        'pattern': final String pattern,
        'isRegex': final bool isRegex,
        'replacement': final String replacement,
      }
      when expectedScope == null || data['scope'] is String) {
    if (expectedScope != null && data['scope'] != expectedScope) {
      throw const FormatException('規則的作用範圍不符');
    }
    if (name.trim().isEmpty ||
        name.length > 80 ||
        pattern.isEmpty ||
        pattern.length > 1000 ||
        replacement.length > 1000) {
      throw const FormatException('規則名稱、比對樣式或替換文字的長度不符');
    }
    if (isRegex && replacement.startsWith('@js:')) {
      throw const FormatException('替換文字須用一般文字或正則的群組引用');
    }
    if (withoutAiReplaceRuleIllustrations(replacement) != replacement) {
      throw const FormatException('替換文字含有插圖記號');
    }
    final rule = ReplaceRule(
      name: name.trim(),
      group: 'AI 產生替換規則',
      pattern: pattern,
      replacement: replacement,
      isRegex: isRegex,
      scope: scope,
      timeoutMillisecond: aiReplaceRuleTimeoutMs,
    );
    if (!rule.isValid()) {
      throw const FormatException('正規表示式無效，請檢查樣式');
    }
    return rule;
  }
  throw const FormatException('規則欄位不完整，或值的類型不符');
}

/// AI 規則的試套與防誤刪：先在雜訊所在的那一章核對刪得乾不乾淨、有沒有
/// 碰到正文與插圖，再對 [book] 裡的每一章試套。選字找規則與全書架找廣告共用
/// 同一份，標準一樣（ADR 0091、0107）。
class AiReplaceRuleTrial {
  const AiReplaceRuleTrial({
    required this.preview,
    required this.book,
    required this.cancelToken,
    required this.chineseConvertType,
    this.secrets = const {},
    this.skippedJsRules = false,
    this.limited = false,
    this.aiSelected = false,
    this.timeLimit = const Duration(seconds: 10),
  });

  final ReplaceRulePreview preview;
  final AiReplaceRuleBookJob book;
  final CancelToken cancelToken;
  final int chineseConvertType;
  final Set<String> secrets;

  /// 試套其他章時略過了既有的 JavaScript 規則。
  final bool skippedJsRules;

  /// 其他章只讀了一部分。
  final bool limited;

  /// 例子由 AI 挑選，讀者沒有親自指認這段是廣告。
  final bool aiSelected;
  final Duration timeLimit;

  /// 試套 [rule]：[selection] 是它在 [chapter]（第 [number] 章）裡要刪的那一處。
  /// 不合格時丟 [FormatException]，訊息是交回 AI 的原因。
  Future<AiReplaceRuleSuggestion> run(
    ReplaceRule rule, {
    required String chapter,
    required int number,
    required ReplaceRuleSelection selection,
  }) async {
    final outcome = await preview.run(
      [rule],
      chapter,
      selection: selection,
      chineseConvertType: chineseConvertType,
    );
    _checkCancelled();
    if (outcome is! ReplaceRulePreviewDone) {
      final reason = outcome is ReplaceRulePreviewTimedOut
          ? '規則執行超過 ${aiReplaceRuleTimeoutMs ~/ 1000} 秒'
          : outcome?.display ?? '規則試跑已停止';
      if (outcome case ReplaceRulePreviewInvalid(feedback: final detail?)) {
        throw AiReplaceRuleTrialException(reason, detail);
      }
      throw FormatException(reason);
    }
    final changes = outcome.changes!;
    if (changes.touchesIllustration) {
      throw const FormatException('會改到插圖');
    }
    if (!changes.touchesSelection || outcome.text == chapter) {
      throw const FormatException('沒有改到選取的文字');
    }
    final (:start, :end) = selection;
    if (changes.selectionLeftovers.isNotEmpty) {
      // 剩下的字可能只是秘密的一截，須在選段被遮蔽時一起遮掉。
      final selectionIsRedacted =
          aiRepairSlice(chapter, start, end, secrets).text !=
          chapter.substring(start, end);
      final leftover = changes.selectionLeftovers.trim();
      final remaining = selectionIsRedacted
          ? aiRepairRedacted
          : leftover.isEmpty
          ? '空白或換行'
          : redactAiRepairSecrets(leftover, secrets);
      final sample = String.fromCharCodes(remaining.runes.take(28));
      throw FormatException(
        '選到的字還有留下：『$sample${sample.length < remaining.length ? '…' : ''}』',
      );
    }
    if (changes.leavesStandaloneLine) {
      throw const FormatException('留下了空行或殘字，請連同整行與換行一起刪');
    }
    final empty = aiReplaceRuleChapterIsEmpty(outcome.text);
    if (changes.rewritesSelection || (!empty && changes.losesInlineProse)) {
      throw const FormatException('請刪除選到的字，並保留周圍正文');
    }
    final before = _excerpt(chapter, changes.excerpt, changes.removedRanges);
    final bookReview = empty
        ? null
        : await book.review(
            rule: rule,
            chineseConvertType: chineseConvertType,
            selection: chapter.substring(start, end),
            secrets: secrets,
            number: number,
            current: (
              count: changes.count,
              removed: changes.removed,
              length: changes.chapterLength,
            ),
            timeLimit: timeLimit,
          );
    final needsAnchor =
        !empty && changes.removesWholeLine && !hasAiReplaceRuleLineAnchor(rule);
    const anchorWarning = '整行刪除需加上固定字樣';
    final unsafe = !aiSelected || bookReview == null
        ? null
        : bookReview.unsafeChange ??
              (bookReview.checked < bookReview.available ? '有章節未完成試套' : null);
    final possibleProse =
        aiSelected &&
        !empty &&
        _mayRemoveProse(rule, chapter.substring(start, end));
    final warnings = [
      ?unsafe,
      if (possibleProse) AiReplaceRuleBookReview.proseWarning,
      if (empty) '會清空本章',
      if (needsAnchor) anchorWarning,
      ...?bookReview?.warnings,
    ];
    return AiReplaceRuleSuggestion(
      rule: rule,
      changedCount: changes.count,
      before: before.text,
      beforeRemoved: before.removed,
      after: empty
          ? ''
          : _excerpt(
              outcome.text,
              aiReplaceRuleExcerpt(outcome.text, changes.selectionStartAfter),
            ).text,
      canSave: !empty && unsafe == null,
      warning: warnings.isEmpty ? null : warnings.toSet().join('\n'),
      notes: [
        ...?bookReview?.notes,
        if (limited) '檢查了這一章前後的 ${(bookReview?.checked ?? 1) - 1} 章',
        if (bookReview != null && bookReview.checked > 1 && skippedJsRules)
          '其他章未計入既有的 JavaScript 規則',
      ],
      bookReview: bookReview,
      repairFeedback: [
        if (needsAnchor) anchorWarning,
        if (possibleProse) AiReplaceRuleBookReview.proseWarning,
        ...?bookReview?.feedback,
      ],
    );
  }

  // AI 自選的例子可能剛好只在廣告出現。把缺少固定字樣、也能比到一般
  // 對話或跨段的規則交回收窄，避免抽查時沒遇到就直接勾起來。
  static bool _mayRemoveProse(ReplaceRule rule, String example) {
    if (!hasAiReplaceRuleLineAnchor(rule) ||
        example.runes.length < 3 ||
        RegExp(r'作者(?:[的有][話话]|[說说])|[「」『』“”]').hasMatch(example) ||
        RegExp(
          r'^(?:https?://|www\.)',
          caseSensitive: false,
        ).hasMatch(example)) {
      return true;
    }
    if (!rule.isRegex) return false;
    final pattern = rule.pattern;
    // 例子剛好在行尾時，不能據此認定後面永遠沒有正文。
    if (!RegExp(r'^(?:\(\?[a-zA-Z-]+\))?\^').hasMatch(pattern) &&
        RegExp(r'(?:\.|\[\^|\\[sS]).*?[+*{]').hasMatch(pattern)) {
      return true;
    }
    return RegExp(r'\(\?[a-zA-Z]*s|\[\\[sSdDwW]\\[sSdDwW]\]|\[\^\]')
            .hasMatch(pattern) ||
        RegExp(r'\([^()]*[+*][^()]*\)[+*{]').hasMatch(pattern) ||
        pattern.replaceAll(r'\|', '').replaceAll(r'|$', '').contains('|');
  }

  void _checkCancelled() {
    if (cancelToken.cancelError case final error?) throw error;
  }

  static ({String text, List<ReplaceRuleSelection> removed}) _excerpt(
    String text,
    ReplaceRuleSelection range, [
    List<ReplaceRuleSelection> removedRanges = const [],
  ]) {
    final start = validTextBoundary(text, range.start, moveForward: true);
    final end = validTextBoundary(text, range.end, moveForward: false);
    final out = StringBuffer(start == 0 ? '' : '…\n');
    final removed = <ReplaceRuleSelection>[];
    var offset = start;
    for (final range in removedRanges) {
      final from = range.start.clamp(start, end);
      final to = range.end.clamp(from, end);
      if (to == from) continue;
      out.write(
        withoutAiReplaceRuleIllustrations(text.substring(offset, from)),
      );
      final removedStart = out.length;
      out.write(withoutAiReplaceRuleIllustrations(text.substring(from, to)));
      if (out.length > removedStart) {
        removed.add((start: removedStart, end: out.length));
      }
      offset = to;
    }
    out.write(withoutAiReplaceRuleIllustrations(text.substring(offset, end)));
    if (end < text.length) out.write('\n…');
    return (text: out.toString(), removed: removed);
  }
}

/// 截斷的地方可能落在一個字的代理對中間。
int validTextBoundary(String text, int at, {required bool moveForward}) {
  if (at <= 0 || at >= text.length) return at;
  final unit = text.codeUnitAt(at);
  if (unit < 0xDC00 || unit > 0xDFFF) return at;
  return moveForward ? at + 1 : at - 1;
}
