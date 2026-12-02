import 'dart:math' as math;

import 'package:night_reader/core/engine/parsers/java_regexp.dart';
import 'package:night_reader/core/models/replace_rule.dart';

typedef ReplaceRuleSelection = ({int start, int end});

typedef AiReplaceRuleChanges = ({
  int count,
  int removed,
  bool touchesSelection,
  bool touchesIllustration,
  int selectionStartAfter,
  String selectionLeftovers,
  bool rewritesSelection,
  bool leavesStandaloneLine,
  bool losesInlineProse,
  ReplaceRuleSelection excerpt,
  List<ReplaceRuleSelection> removedRanges,
});

final _illustrationMarker = RegExp(r'[\uE000-\uF8FF]');
final _visibleCharacter = RegExp(r'[^\s\u200B-\u200D\u2060\uFEFF]');

final _lineBreak = RegExp(r'\r\n|[\r\n\u0085\u2028\u2029]');
final _lineBreakChar = RegExp(r'[\r\n\u0085\u2028\u2029]');
final _prose = RegExp(
  r'[^\p{White_Space}\p{P}\u200B-\u200D\u2060\uFEFF]',
  unicode: true,
);

typedef _Edit = ({int start, int end, String replacement});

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
  List<_Edit> edits, {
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
    !_visibleCharacter.hasMatch(withoutAiReplaceRuleIllustrations(text));

/// 在試跑 isolate 裡計數。照試跑一樣先比字面、再比轉過繁簡的寫法；同一處
/// 重疊時字面優先。把一樣的前後綴留在原位，只有中間變動的字算改到。
AiReplaceRuleChanges measureAiReplaceRuleChanges(
  String text,
  List<ReplaceRule> variants,
  ReplaceRuleSelection selection,
) {
  var count = 0;
  var removed = 0;
  var touchesIllustration = false;
  var outputLength = text.length;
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
  final edits = <_Edit>[];
  var selectionStartAfter = focus.start;

  void measure(ReplaceRule rule, Match match) {
    final before = match.group(0)!;
    final after = rule.isRegex
        ? javaReplacement(rule.replacement, match as RegExpMatch)
        : rule.replacement;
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
    if (end <= focus.start) {
      selectionStartAfter += after.length - before.length;
    } else if (start < focus.start) {
      selectionStartAfter += start - focus.start;
    }
    if (_illustrationMarker.hasMatch(text.substring(start, end))) {
      touchesIllustration = true;
    }
    if (start < inspectEnd && (end > inspectStart || start == inspectStart)) {
      edits.add((
        start: start,
        end: end,
        replacement: after.substring(prefix, afterEnd),
      ));
    }
  }

  Iterable<Match> matchesOf(ReplaceRule rule) =>
      (rule.isRegex ? javaRegExp(rule.pattern) : rule.pattern).allMatches(text);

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
    count: count,
    removed: removed,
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

bool _overlaps(Match a, Match b) =>
    a.start < b.end && b.start < a.end ||
    a.start == b.start && (a.start == a.end || b.start == b.end);
