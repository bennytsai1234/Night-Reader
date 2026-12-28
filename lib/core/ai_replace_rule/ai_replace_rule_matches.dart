import 'dart:math' as math;

import 'package:night_reader/core/engine/parsers/java_regexp.dart';
import 'package:night_reader/core/models/replace_rule.dart';

/// 試套失敗的中文說明，以及只交回 AI 的解析器細節。
class AiReplaceRuleTrialException extends FormatException {
  const AiReplaceRuleTrialException(super.message, this.feedback);

  final String feedback;
}

typedef ReplaceRuleSelection = ({int start, int end});

typedef AiReplaceRuleChanges = ({
  int count,
  int chapterLength,
  int removed,
  bool touchesSelection,
  bool touchesIllustration,
  int selectionStartAfter,
  String selectionLeftovers,
  bool rewritesSelection,
  bool leavesStandaloneLine,
  bool losesInlineProse,
  bool removesWholeLine,
  ReplaceRuleSelection excerpt,
  List<ReplaceRuleSelection> removedRanges,
});

final _illustrationMarker = RegExp(r'[\uE000-\uF8FF]');
const _invisible = r'\s\u200B-\u200D\u2060\uFEFF\uE000-\uF8FF';
final _visibleCharacter = RegExp('[^$_invisible]');
final _invisibleCharacters = RegExp('[$_invisible]+');

final _lineBreak = RegExp(r'\r\n|[\r\n\u0085\u2028\u2029]');
final _lineBreakChar = RegExp(r'[\r\n\u0085\u2028\u2029]');
final _prose = RegExp(
  r'[^\p{White_Space}\p{P}\u200B-\u200D\u2060\uFEFF]',
  unicode: true,
);

typedef AiReplaceRuleEdit = ({int start, int end, String replacement});

/// 取刪除範圍兩側各兩行，長行限制字數。保留原換行，插圖記號不進預覽。
({String before, String after}) aiReplaceRuleContext(
  String body,
  int start,
  int end,
) {
  const limit = 120;
  var left = math.max(0, start - limit);
  var right = math.min(body.length, end + limit);
  if (left > 0 && _lowSurrogate(body.codeUnitAt(left))) left++;
  if (right < body.length && _lowSurrogate(body.codeUnitAt(right))) right--;
  final prefix = body.substring(left, start);
  final suffix = body.substring(end, right);
  final breaks = _lineBreak.allMatches(prefix).toList();
  final first = breaks.length > 2 ? breaks[breaks.length - 3].end : 0;
  final last =
      _lineBreak.allMatches(suffix).skip(2).firstOrNull?.start ?? suffix.length;
  return (
    before:
        (left + first > 0 ? '…' : '') +
        withoutAiReplaceRuleIllustrations(prefix.substring(first)),
    after:
        withoutAiReplaceRuleIllustrations(suffix.substring(0, last)) +
        (end + last < body.length ? '…' : ''),
  );
}

bool _lowSurrogate(int unit) => unit >= 0xDC00 && unit <= 0xDFFF;

/// 最多取焦點前後各兩行，長行再按字數截短。
ReplaceRuleSelection aiReplaceRuleExcerpt(String text, int focus) {
  focus = focus.clamp(0, text.length);
  final before = _lineBreak
      .allMatches(text, math.max(0, focus - 100))
      .takeWhile((match) => match.end <= focus)
      .toList();
  final start = before.length > 2
      ? before[before.length - 3].end
      : math.max(0, focus - 100);
  final end = math.min(text.length, start + 260);
  final next = _lineBreak
      .allMatches(text.substring(focus, end))
      .skip(2)
      .firstOrNull;
  return (start: start, end: next == null ? end : focus + next.start);
}

typedef _SelectedLine = ({ReplaceRuleSelection range, bool standalone});

/// 選取之外只剩空白或標點時，整行算雜訊。
Iterable<_SelectedLine> _selectedLines(
  String text,
  ReplaceRuleSelection selection,
) sync* {
  var start = selection.start == 0
      ? 0
      : text.lastIndexOf(_lineBreakChar, selection.start - 1) + 1;
  _SelectedLine line(int bodyEnd, int end) {
    final hasProseOutside =
        _prose.hasMatch(
          text.substring(start, selection.start.clamp(start, bodyEnd)),
        ) ||
        _prose.hasMatch(
          text.substring(selection.end.clamp(start, bodyEnd), bodyEnd),
        );
    return (range: (start: start, end: end), standalone: !hasProseOutside);
  }

  for (final lineBreak in _lineBreak.allMatches(text, start)) {
    yield line(lineBreak.start, lineBreak.end);
    start = lineBreak.end;
    if (start >= selection.end) return;
  }
  yield line(text.length, text.length);
}

/// 以原文位置查剩下的字。同樣的字出現在別處時不會算到這次的選段。
String _remaining(
  String text,
  ReplaceRuleSelection range,
  List<AiReplaceRuleEdit> edits, {
  bool includeReplacement = true,
}) {
  final out = StringBuffer();
  var offset = range.start;
  for (final edit in edits) {
    if (edit.start >= range.end) break;
    if (edit.end < range.start ||
        (edit.end == range.start && edit.start < edit.end)) {
      continue;
    }
    if (edit.start > offset) out.write(text.substring(offset, edit.start));
    if (includeReplacement) out.write(edit.replacement);
    offset = math.max(offset, edit.end);
  }
  if (offset < range.end) out.write(text.substring(offset, range.end));
  return out.toString();
}

String withoutAiReplaceRuleIllustrations(String text) =>
    text.replaceAll(_illustrationMarker, '');

bool aiReplaceRuleChapterIsEmpty(String text) =>
    !_visibleCharacter.hasMatch(text);

/// 可見文字的長度供跨章試套累計，與清空本章的判斷一致。
int aiReplaceRuleVisibleLength(String text) =>
    text.replaceAll(_invisibleCharacters, '').length;

/// 在試跑 isolate 裡計數。照試跑一樣先比字面、再比轉過繁簡的寫法；同一處
/// 重疊時字面優先。把一樣的前後綴留在原位，只有中間變動的字算改到。
AiReplaceRuleChanges measureAiReplaceRuleChanges(
  String text,
  List<ReplaceRule> variants,
  ReplaceRuleSelection selection,
) {
  var touchesIllustration = false;
  final selected = text.substring(selection.start, selection.end);
  final focus = (
    start: selection.end - selected.trimLeft().length,
    end: selection.start + selected.trimRight().length,
  );
  final excerpt = aiReplaceRuleExcerpt(text, focus.start);
  final lines = focus.start >= focus.end
      ? const <_SelectedLine>[]
      : _selectedLines(text, focus).toList();
  final inspectStart = math.min(
    excerpt.start,
    lines.firstOrNull?.range.start ?? focus.start,
  );
  final inspectEnd = math.max(
    excerpt.end,
    lines.lastOrNull?.range.end ?? focus.end,
  );
  final edits = <AiReplaceRuleEdit>[];
  var selectionStartAfter = focus.start;

  final measured = visitAiReplaceRuleEdits(text, variants, (edit) {
    final (:start, :end, :replacement) = edit;
    if (end <= focus.start) {
      selectionStartAfter += replacement.length - (end - start);
    } else if (start < focus.start) {
      selectionStartAfter += start - focus.start;
    }
    if (_illustrationMarker.hasMatch(text.substring(start, end))) {
      touchesIllustration = true;
    }
    if (start < inspectEnd && (end > inspectStart || start == inspectStart)) {
      edits.add(edit);
    }
  });
  edits.sort((a, b) => a.start.compareTo(b.start));
  final untouched = _remaining(text, focus, edits, includeReplacement: false);
  var leavesStandaloneLine = false;
  var losesInlineProse = false;
  for (final (:range, :standalone) in lines) {
    final remaining = _remaining(text, range, edits);
    if (standalone) {
      leavesStandaloneLine |= remaining.isNotEmpty;
    } else {
      losesInlineProse |= !_prose.hasMatch(remaining);
    }
  }
  return (
    count: measured.count,
    chapterLength: withoutAiReplaceRuleIllustrations(text).runes.length,
    removed: measured.removed,
    touchesSelection:
        focus.start < focus.end &&
        untouched != text.substring(focus.start, focus.end),
    touchesIllustration: touchesIllustration,
    selectionStartAfter: selectionStartAfter,
    selectionLeftovers: untouched,
    rewritesSelection:
        untouched.isEmpty && _remaining(text, focus, edits).isNotEmpty,
    leavesStandaloneLine: leavesStandaloneLine,
    losesInlineProse: losesInlineProse,
    removesWholeLine:
        lines.any((line) => line.standalone) && !leavesStandaloneLine,
    excerpt: excerpt,
    removedRanges: [
      for (final edit in edits)
        if (edit.start < edit.end &&
            edit.start < excerpt.end &&
            edit.end > excerpt.start)
          (
            start: math.max(edit.start, excerpt.start),
            end: math.min(edit.end, excerpt.end),
          ),
    ],
  );
}

/// 逐處交出與正文替換相同的改動。字面優先於繁簡變體，重疊只換一次。
({int count, int removed}) visitAiReplaceRuleEdits(
  String text,
  List<ReplaceRule> variants,
  void Function(AiReplaceRuleEdit) onEdit,
) {
  var count = 0;
  var removed = 0;
  var outputLength = text.length;

  void measure(ReplaceRule rule, Match match) {
    final before = match.group(0)!;
    final String after;
    try {
      after = rule.isRegex
          ? javaReplacement(rule.replacement, match as RegExpMatch)
          : rule.replacement;
    } on FormatException catch (error) {
      throw AiReplaceRuleTrialException('替換文字的正則群組引用無效', error.message);
    }
    if (before == after) return;
    count++;
    outputLength += after.length - before.length;
    if (outputLength > text.length + 100000) {
      throw const FormatException('替換後的正文太長');
    }
    removed += math.max(0, before.runes.length - after.runes.length);
    var prefix = 0;
    var beforeEnd = before.length;
    var afterEnd = after.length;
    while (prefix < beforeEnd &&
        prefix < afterEnd &&
        before.codeUnitAt(prefix) == after.codeUnitAt(prefix)) {
      prefix++;
    }
    while (beforeEnd > prefix &&
        afterEnd > prefix &&
        before.codeUnitAt(beforeEnd - 1) == after.codeUnitAt(afterEnd - 1)) {
      beforeEnd--;
      afterEnd--;
    }
    final start = match.start + prefix;
    final end = match.start + beforeEnd;
    onEdit((
      start: start,
      end: end,
      replacement: after.substring(prefix, afterEnd),
    ));
  }

  Iterable<Match> matchesOf(ReplaceRule rule) {
    try {
      return (rule.isRegex ? javaRegExp(rule.pattern) : rule.pattern)
          .allMatches(text);
    } on FormatException catch (error) {
      throw AiReplaceRuleTrialException('正規表示式無效，請檢查樣式', error.message);
    }
  }

  final primary = variants.first;
  final alternate = variants.length > 1 ? variants[1] : null;
  final primaryMatches = <Match>[];
  for (final match in matchesOf(primary)) {
    if (alternate != null) primaryMatches.add(match);
    measure(primary, match);
  }
  if (alternate != null) {
    var next = 0;
    for (final match in matchesOf(alternate)) {
      while (next < primaryMatches.length &&
          primaryMatches[next].start < match.start) {
        next++;
      }
      if (next > 0 && _overlaps(primaryMatches[next - 1], match) ||
          next < primaryMatches.length &&
              _overlaps(primaryMatches[next], match)) {
        continue;
      }
      measure(alternate, match);
    }
  }
  return (count: count, removed: removed);
}

bool _overlaps(Match a, Match b) =>
    a.start < b.end && b.start < a.end ||
    a.start == b.start && (a.start == a.end || b.start == b.end);
