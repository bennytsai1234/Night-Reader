import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/chinese/replace_rule_script.dart';
import 'package:night_reader/core/models/replace_rule.dart';

import 'ai_replace_rule_matches.dart';

typedef AiReplaceRuleChapter = ({int number, String text});
typedef AiReplaceRuleBookExamples = ({
  int chapterCount,
  int hitCount,
  List<AiReplaceRuleChapter> examples,
});
typedef AiReplaceRuleRemovedText = ({String text, int count, int firstChapter});

class AiReplaceRuleBookReview {
  const AiReplaceRuleBookReview({
    required this.available,
    required this.checked,
    required this.changedChapters,
    required this.changedCount,
    required this.removedText,
    required this.distinctCount,
    required this.feedback,
    required this.warnings,
  });

  final int available;
  final int checked;
  final int changedChapters;
  final int changedCount;
  final List<AiReplaceRuleRemovedText> removedText;
  final int distinctCount;
  final List<String> feedback;
  final List<String> warnings;
}

const _maxExamples = 10;
const _maxExcerptChars = 200;
const _maxRemovedText = 20;
const _maxSuspectExamples = 3;
final _lines = RegExp(r'\r\n|[\r\n\u0085\u2028\u2029]');
final _nonLetters = RegExp(r'[^\p{L}]', unicode: true);
final _regexSyntax = RegExp(
  r'\[(?:\\.|[^\]\\])*\]|\\(?:[pP]\{[^}]*\}|[xXu]\{[^}]*\}|'
  r'u[\da-fA-F]{4}|x[\da-fA-F]{2}|k<[^>]*>|.)|\(\?<[^=!>][^>]*>|\(\?[a-zA-Z-]+[:)]',
);
final _fixedWord = RegExp(r'\p{L}{2,}', unicode: true);

/// 固定字樣須是正向比對的字面文字。字元集合、跳脫、群組名稱與反向
/// 判斷裡的文字都不算。
bool hasAiReplaceRuleLineAnchor(ReplaceRule rule) {
  if (!rule.isRegex) return _fixedWord.hasMatch(rule.pattern);
  final pattern = rule.pattern.replaceAllMapped(_regexSyntax, (match) {
    final token = match.group(0)!;
    return token.startsWith('(') && !token.endsWith(')') ? '(' : ' ';
  });
  final literals = StringBuffer();
  var depth = 0;
  int? negativeDepth;
  for (var i = 0; i < pattern.length; i++) {
    final char = pattern.codeUnitAt(i);
    if (char == 0x28) {
      depth++;
      if (pattern.startsWith('(?!', i) || pattern.startsWith('(?<!', i)) {
        negativeDepth ??= depth;
      }
    }
    if (negativeDepth == null) {
      literals.writeCharCode(char);
    }
    if (char == 0x29) {
      if (negativeDepth == depth) {
        negativeDepth = null;
        literals.write(' ');
      }
      depth--;
    }
  }
  return _fixedWord.hasMatch(literals.toString());
}

/// 先挑每種開頭標籤的第一筆，再用其他內容不同的例子補足。
Future<AiReplaceRuleBookExamples> findAiReplaceRuleBookExamples({
  required List<AiReplaceRuleChapter> chapters,
  required int currentChapter,
  required String selection,
  required Set<String> secrets,
  required CancelToken cancelToken,
}) async {
  AiReplaceRuleBookExamples? result;
  await _runBookJob(
    _findExamples,
    (chapters, currentChapter, selection, secrets),
    cancelToken: cancelToken,
    onPart: (AiReplaceRuleBookExamples part) => result = part,
  );
  return result!;
}

void _findExamples(
  (SendPort, (List<AiReplaceRuleChapter>, int, String, Set<String>)) input,
) {
  final (reply, (chapters, current, selection, secrets)) = input;
  final sample = _SelectionShape(selection);
  final firstPerLabel = <String, AiReplaceRuleChapter>{};
  final other = <String, AiReplaceRuleChapter>{};
  final seen = <String>{};
  var chapterCount = 0;
  var hitCount = 0;

  for (final chapter in chapters) {
    if (chapter.number == current) continue;
    chapterCount++;
    void check(int from, int to) {
      final text = chapter.text.substring(from, to).trim();
      if (text.isEmpty) return;
      final shape = _LineShape(text);
      if (!sample.isSimilar(shape)) return;
      hitCount++;
      if (text == selection.trim() || !seen.add(text)) return;
      final example = (
        number: chapter.number,
        text: _shorten(
          withoutAiReplaceRuleIllustrations(
            aiRepairSlice(chapter.text, from, to, secrets).text,
          ).trim(),
        ),
      );
      if (shape.label.isNotEmpty &&
          firstPerLabel.length < _maxExamples &&
          !firstPerLabel.containsKey(shape.label)) {
        firstPerLabel[shape.label] = example;
      } else if (other.length < _maxExamples) {
        other[example.text] = example;
      }
    }

    var start = 0;
    for (final lineEnd in _lines.allMatches(chapter.text)) {
      check(start, lineEnd.start);
      start = lineEnd.end;
    }
    check(start, chapter.text.length);
  }

  reply.send((
    'part',
    (
      chapterCount: chapterCount,
      hitCount: hitCount,
      examples: [
        ...{
          for (final item in [...firstPerLabel.values, ...other.values])
            item.text: item,
        }.values.take(_maxExamples),
      ],
    ),
  ));
  reply.send('done');
}

typedef _Removed = ({String text, int count, int score, String sample});
typedef _ChapterReview = ({
  int number,
  int count,
  int removed,
  int length,
  List<_Removed> values,
  String? warning,
  String? feedback,
});
typedef _ReviewInput = (
  List<AiReplaceRuleChapter>,
  List<ReplaceRule>,
  String,
  Set<String>,
);

Future<AiReplaceRuleBookReview> reviewAiReplaceRuleBook({
  required List<AiReplaceRuleChapter> chapters,
  required ReplaceRule rule,
  required int chineseConvertType,
  required String selection,
  required Set<String> secrets,
  required CancelToken cancelToken,
  Duration timeLimit = const Duration(seconds: 10),
}) async {
  final unique = <String, AiReplaceRuleRemovedText>{};
  final suspects = <String, ({int score, int chapter, String sample})>{};
  String? trialWarning;
  String? trialFeedback;
  var checked = 0;
  var changedChapters = 0;
  var changedCount = 0;
  var highLossCount = 0;
  _ChapterReview? worstLoss;
  final finished = await _runBookJob(
    _reviewChapters,
    (chapters, rule.matchVariants([chineseConvertType]), selection, secrets),
    cancelToken: cancelToken,
    timeout: timeLimit,
    chapterTimeout: Duration(milliseconds: rule.getValidTimeoutMillisecond()),
    onPart: (_ChapterReview part) {
      if (part.warning case final warning?) {
        trialWarning = warning;
        trialFeedback = part.feedback;
        return;
      }
      checked++;
      changedCount += part.count;
      if (part.count > 0) changedChapters++;
      if (part.removed * 100 > part.length * 30) {
        highLossCount++;
        final worst = worstLoss;
        if (worst == null ||
            part.removed * worst.length > worst.removed * part.length) {
          worstLoss = part;
        }
      }
      for (final value in part.values) {
        final earlier = unique[value.text];
        unique[value.text] = (
          text: value.text,
          count: (earlier?.count ?? 0) + value.count,
          firstChapter: earlier?.firstChapter ?? part.number,
        );
        if (value.score > 0) {
          suspects.putIfAbsent(
            value.text,
            () => (
              score: value.score,
              chapter: part.number,
              sample: value.sample,
            ),
          );
        }
      }
    },
  );
  final ranked = unique.values.toList()
    ..sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      if (byCount != 0) return byCount;
      final byChapter = a.firstChapter.compareTo(b.firstChapter);
      return byChapter != 0 ? byChapter : a.text.compareTo(b.text);
    });
  final possibleProse = suspects.values.toList()
    ..sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      final byChapter = a.chapter.compareTo(b.chapter);
      return byChapter != 0 ? byChapter : a.sample.compareTo(b.sample);
    });
  final feedback = <String>[];
  final warnings = <String>[];
  if (worstLoss case final worst?) {
    final percent = (worst.removed * 1000 / worst.length).ceil() / 10;
    final label = percent == percent.toInt()
        ? '${percent.toInt()}'
        : '$percent';
    final more = highLossCount > 1 ? '，另有 ${highLossCount - 1} 章超過 30%' : '';
    final warning = chapters.length == 1
        ? '會刪除本章超過 30% 的文字'
        : '在第 ${worst.number} 章會刪掉 $label%$more';
    warnings.add(warning);
    feedback.add(warning);
  }
  if (possibleProse.isNotEmpty) {
    warnings.add('可能誤刪正文，請查看刪除內容');
    final examples = possibleProse
        .take(_maxSuspectExamples)
        .map((row) => '第 ${row.chapter} 章「${row.sample}」')
        .join('、');
    feedback.add('這幾處看起來是正文，請收窄：$examples');
  }
  if (trialWarning case final warning?) {
    warnings.add(warning);
    feedback.add(trialFeedback == null ? warning : '$warning（$trialFeedback）');
  }
  if (!finished || trialWarning != null) warnings.add('只檢查了前 $checked 章');
  return AiReplaceRuleBookReview(
    available: chapters.length,
    checked: checked,
    changedChapters: changedChapters,
    changedCount: changedCount,
    removedText: [
      for (final row in ranked.take(_maxRemovedText))
        (
          text: _shorten(row.text),
          count: row.count,
          firstChapter: row.firstChapter,
        ),
    ],
    distinctCount: ranked.length,
    feedback: feedback,
    warnings: warnings,
  );
}

void _reviewChapters((SendPort, _ReviewInput) input) {
  final (reply, (chapters, variants, selection, secrets)) = input;
  final sample = _SelectionShape(selection);
  for (final chapter in chapters) {
    reply.send('chapter');
    final values = <String, _Removed>{};
    final body = chapter.text;
    try {
      final stats = visitAiReplaceRuleEdits(body, variants, (edit) {
        if (edit.end <= edit.start) return;
        final text = withoutAiReplaceRuleIllustrations(
          body.substring(edit.start, edit.end),
        ).trim();
        if (text.isEmpty) return;
        if (values[text] case final existing?) {
          values[text] = (
            text: text,
            count: existing.count + 1,
            score: existing.score,
            sample: existing.sample,
          );
          return;
        }
        final score = sample.suspicion(_LineShape(text));
        values[text] = (
          text: text,
          count: 1,
          score: score,
          sample: score == 0
              ? ''
              : _shorten(
                  withoutAiReplaceRuleIllustrations(
                    aiRepairSlice(body, edit.start, edit.end, secrets).text,
                  ).trim(),
                ),
        );
      });
      final _ChapterReview result = (
        number: chapter.number,
        count: stats.count,
        removed: stats.removed,
        length: withoutAiReplaceRuleIllustrations(body).runes.length,
        values: values.values.toList(),
        warning: null,
        feedback: null,
      );
      reply.send(('part', result));
    } on FormatException catch (error) {
      final _ChapterReview result = (
        number: chapter.number,
        count: 0,
        removed: 0,
        length: 0,
        values: [],
        warning: '第 ${chapter.number} 章：${error.message}',
        feedback: error is AiReplaceRuleTrialException ? error.feedback : null,
      );
      reply.send(('part', result));
      break;
    }
  }
  reply.send('done');
}

/// 由接收端計時。正則正在比對時，送停止訊息也收不到，須直接結束 isolate。
Future<bool> _runBookJob<A, P>(
  void Function((SendPort, A)) entry,
  A input, {
  required CancelToken cancelToken,
  required void Function(P part) onPart,
  Duration? timeout,
  Duration? chapterTimeout,
}) async {
  if (cancelToken.cancelError case final error?) throw error;
  final port = ReceivePort();
  final done = Completer<bool>();
  Isolate? isolate;
  Timer? chapterTimer;
  final totalTimer = timeout == null
      ? null
      : Timer(timeout, () {
          if (!done.isCompleted) done.complete(false);
        });
  port.listen((message) {
    if (done.isCompleted) return;
    switch (message) {
      case 'chapter':
        chapterTimer = Timer(chapterTimeout!, () {
          if (!done.isCompleted) done.complete(false);
        });
      case ('part', final P part):
        chapterTimer?.cancel();
        onPart(part);
      case 'done':
        done.complete(true);
      default:
        done.completeError(StateError('已下載章節試跑意外結束'));
    }
  });
  unawaited(
    cancelToken.whenCancel.then((error) {
      if (!done.isCompleted) done.completeError(error);
    }),
  );
  unawaited(
    Isolate.spawn(
      entry,
      (port.sendPort, input),
      onExit: port.sendPort,
      onError: port.sendPort,
      debugName: 'ai-replace-rule-book',
    ).then(
      (worker) {
        if (done.isCompleted) {
          worker.kill(priority: Isolate.immediate);
        } else {
          isolate = worker;
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!done.isCompleted) done.completeError(error, stack);
      },
    ),
  );
  try {
    return await done.future;
  } finally {
    totalTimer?.cancel();
    chapterTimer?.cancel();
    port.close();
    isolate?.kill(priority: Isolate.immediate);
  }
}

String _shorten(String text) => text.runes.length <= _maxExcerptChars
    ? text
    : '${String.fromCharCodes(text.runes.take(_maxExcerptChars - 1))}…';

class _LineShape {
  _LineShape(String text)
    : letters = text.replaceAll(_nonLetters, '').toLowerCase(),
      label = _label(text),
      length = text.runes.length;

  final String letters;
  final String label;
  final int length;

  static String _label(String text) {
    if (text.isEmpty) return '';
    final close = const {
      '【': '】',
      '[': ']',
      '［': '］',
      '〔': '〕',
      '〖': '〗',
    }[text[0]];
    if (close == null) return '';
    final end = text.indexOf(close);
    if (end <= 1 || end > 25) return '';
    return text.substring(1, end).replaceAll(_nonLetters, '').toLowerCase();
  }

  bool sharesAnchor(_LineShape other) {
    if (letters.isNotEmpty && letters == other.letters) return true;
    if (label.isNotEmpty && other.label.isNotEmpty) {
      final runes = label.runes.toList();
      for (var i = 1; i < runes.length; i++) {
        if (other.label.contains(String.fromCharCodes(runes, i - 1, i + 1))) {
          return true;
        }
      }
    }
    final runes = letters.runes.toList();
    if (runes.length < 4) return false;
    return other.letters.startsWith(String.fromCharCodes(runes.take(4))) ||
        other.letters.endsWith(
          String.fromCharCodes(runes.skip(runes.length - 4)),
        );
  }
}

class _SelectionShape {
  _SelectionShape(String selected)
    : lines = [
        for (final text in selected.split(_lines))
          if (text.trim().isNotEmpty) _LineShape(text.trim()),
      ];

  final List<_LineShape> lines;

  bool isSimilar(_LineShape text) =>
      lines.any((line) => line.sharesAnchor(text));

  int suspicion(_LineShape text) {
    if (lines.isEmpty || isSimilar(text)) return 0;
    var lowest = 1000;
    for (final line in lines) {
      final longer = math.max(text.length, line.length);
      final shorter = math.min(text.length, line.length);
      final differentShape = text.label != line.label;
      final differentLength = longer >= shorter * 2 && longer - shorter >= 8;
      if (!differentShape && !differentLength) return 0;
      final score =
          (differentShape ? 100 : 0) + ((longer - shorter) * 100 ~/ longer);
      lowest = math.min(lowest, score);
    }
    return lowest;
  }
}
