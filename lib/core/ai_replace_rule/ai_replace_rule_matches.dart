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
});

final _illustrationMarker = RegExp(r'[\uE000-\uF8FF]');
final _visibleCharacter = RegExp(r'[^\s\u200B-\u200D\u2060\uFEFF]');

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
  var touchesSelection = false;
  var touchesIllustration = false;
  var outputLength = text.length;
  var selectionStartAfter = selection.start;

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
    if (end <= selection.start) {
      selectionStartAfter += after.length - before.length;
    } else if (start < selection.start) {
      selectionStartAfter += start - selection.start;
    }
    if (_illustrationMarker.hasMatch(text.substring(start, end))) {
      touchesIllustration = true;
    }
    if (start < selection.end && end > selection.start) {
      final coversSelection = start <= selection.start && end >= selection.end;
      if (!coversSelection ||
          !after
              .substring(prefix, afterEnd)
              .contains(text.substring(selection.start, selection.end))) {
        touchesSelection = true;
      }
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
  return (
    count: count,
    removed: removed,
    touchesSelection: touchesSelection,
    touchesIllustration: touchesIllustration,
    selectionStartAfter: selectionStartAfter,
  );
}

bool _overlaps(Match a, Match b) =>
    a.start < b.end && b.start < a.end ||
    a.start == b.start && (a.start == a.end || b.start == b.end);
