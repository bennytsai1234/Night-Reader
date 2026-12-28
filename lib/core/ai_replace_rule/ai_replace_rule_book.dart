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
typedef AiReplaceRuleRemovedText = ({
  String text,
  int count,
  int firstChapter,
  int offset,
  String before,
  String after,
});
typedef AiReplaceRuleCurrentTrial = ({int count, int removed, int length});
typedef AiReplaceRuleLoadProgress = ({int checked, int available});

class AiReplaceRuleBookReview {
  static const proseWarning = '可能誤刪正文';

  const AiReplaceRuleBookReview({
    required this.available,
    required this.checked,
    required this.changedChapters,
    required this.changedCount,
    required this.removedText,
    required this.distinctCount,
    required this.feedback,
    required this.warnings,
    required this.notes,
    required this.possibleProse,
    this.changedNumbers = const [],
    this.unsafeChange,
  });

  final int available;
  final int checked;
  final int changedChapters;
  final int changedCount;
  final List<AiReplaceRuleRemovedText> removedText;
  final int distinctCount;
  final List<String> feedback;
  final List<String> warnings;
  final List<String> notes;
  final List<AiReplaceRuleRemovedText> possibleProse;

  /// 改到的是哪幾章（[AiReplaceRuleChapter.number]）。
  final List<int> changedNumbers;
  final String? unsafeChange;
}

const _maxExamples = 10;
const _maxExcerptChars = 200;
const _maxRemovedText = 20;
const _maxSuspectExamples = 3;
const _maxSuspectPreview = 5;
final _lines = RegExp(r'\r\n|[\r\n\u0085\u2028\u2029]');
final _similarityNoise = RegExp(r'[\p{N}\p{P}\p{White_Space}]', unicode: true);
final _regexSyntax = RegExp(
  r'\{\d+(?:,\d*)?\}|\[(?:\\.|[^\]\\])*\]|\\(?:[pP]\{[^}]*\}|[xXu]\{[^}]*\}|'
  r'u[\da-fA-F]{4}|x[\da-fA-F]{2}|k<[^>]*>|.)|\(\?<[^=!>][^>]*>|\(\?[a-zA-Z-]+[:)]',
);
final _fixedWord = RegExp(r'[^\p{White_Space}]{3,}', unicode: true);
const _regexOperators = r'^$.()|+*?[]{}';
final _optionalAtom = RegExp(r'[?*]|\{0(?:,\d*)?\}');
final _quantifier = RegExp(r'\{\d+(?:,\d*)?\}');
final _escapedLiteral = RegExp(
  r'^\\[^\p{L}\p{N}\p{White_Space}]$',
  unicode: true,
);

/// 固定字樣須是連續三個非空白的字面字元。字元集合、群組名稱與反向
/// 判斷裡的文字都不算。
bool hasAiReplaceRuleLineAnchor(ReplaceRule rule) {
  if (!rule.isRegex) return _fixedWord.hasMatch(rule.pattern);
  final pattern = rule.pattern.replaceAllMapped(_regexSyntax, (match) {
    final token = match.group(0)!;
    if (_escapedLiteral.hasMatch(token)) return '\uE000';
    if (token.startsWith('{')) return token;
    return token.startsWith('(') && !token.endsWith(')') ? '(' : ' ';
  });
  final literals = <int>[];
  final groupStarts = <int>[];
  var depth = 0;
  int? negativeDepth;
  for (var i = 0; i < pattern.length; i++) {
    final char = pattern.codeUnitAt(i);
    if (char == 0x28) {
      groupStarts.add(literals.length);
      depth++;
      if (pattern.startsWith('(?!', i) || pattern.startsWith('(?<!', i)) {
        negativeDepth ??= depth;
      }
    }
    final quantifier = char == 0x7B
        ? _quantifier.matchAsPrefix(pattern, i)
        : null;
    final operator = _regexOperators.contains(pattern[i]);
    if (negativeDepth == null) {
      if (!operator && _optionalAtom.matchAsPrefix(pattern, i + 1) == null) {
        literals.add(char);
      } else {
        literals.add(0x20);
      }
    }
    if (quantifier != null) {
      i = quantifier.end - 1;
      continue;
    }
    if (char == 0x29) {
      if (negativeDepth == depth) {
        negativeDepth = null;
        literals.add(0x20);
      }
      if (groupStarts.isEmpty) return false;
      final groupStart = groupStarts.removeLast();
      if (_optionalAtom.matchAsPrefix(pattern, i + 1) != null) {
        literals.removeRange(groupStart, literals.length);
        literals.add(0x20);
      }
      depth--;
    }
  }
  return _fixedWord.hasMatch(String.fromCharCodes(literals));
}

/// 選段作業只把每章正文送進常駐的 isolate 一次。主 isolate 留本章與摘要。
/// 章節來自好幾本書時，[open] 的 `labels` 給每一章的叫法；沒給時是「第 N 章」。
class AiReplaceRuleBookJob {
  AiReplaceRuleBookJob._(this._commands, this._current, this._cancelToken) {
    unawaited(_cancelToken.whenCancel.then((_) => close()));
  }

  final SendPort _commands;
  final int _current;
  final CancelToken _cancelToken;
  final _closed = Completer<void>();
  int chapterCount = 1;

  static Future<AiReplaceRuleBookJob> open(
    AiReplaceRuleChapter current,
    CancelToken cancelToken, {
    Map<int, String> labels = const {},
  }) async {
    final ready = ReceivePort();
    try {
      await Isolate.spawn(
        _bookMain,
        (ready.sendPort, current, labels),
        onError: ready.sendPort,
        onExit: ready.sendPort,
        debugName: 'ai-replace-rule-book',
      );
      final commands = await ready.first;
      if (commands is! SendPort) throw StateError('已下載章節分析無法啟動');
      final job = AiReplaceRuleBookJob._(commands, current.number, cancelToken);
      if (cancelToken.cancelError case final error?) {
        job.close();
        throw error;
      }
      return job;
    } finally {
      ready.close();
    }
  }

  void addChapter(AiReplaceRuleChapter chapter) {
    if (_closed.isCompleted) return;
    _commands.send(chapter);
    chapterCount++;
  }

  Future<AiReplaceRuleBookExamples> examples(
    String selection,
    Set<String> secrets,
  ) => _ask((selection, secrets));

  /// 對每一章試套 [rule]。[number] 是 [current] 那份結果的那一章，沒給時是
  /// [open] 的那一章。
  Future<AiReplaceRuleBookReview> review({
    required ReplaceRule rule,
    required int chineseConvertType,
    required String selection,
    required Set<String> secrets,
    int? number,
    required AiReplaceRuleCurrentTrial current,
    required Duration timeLimit,
  }) => _ask((
    rule.matchVariants([chineseConvertType]),
    selection,
    secrets,
    number ?? _current,
    current,
    timeLimit,
  ));

  Future<T> _ask<T>(Object command) async {
    _checkOpen();
    final reply = ReceivePort();
    try {
      _commands.send((reply.sendPort, command));
      final result = await Future.any<Object?>([
        reply.first,
        _closed.future.then((_) => _checkOpen()),
      ]);
      if (result is T) return result;
      throw StateError('已下載章節試跑意外結束');
    } finally {
      reply.close();
    }
  }

  void _checkOpen() {
    if (_cancelToken.cancelError case final error?) throw error;
    if (_closed.isCompleted) throw StateError('已下載章節分析已結束');
  }

  void close() {
    if (_closed.isCompleted) return;
    _commands.send('close');
    _closed.complete();
  }
}

typedef _TrialRequest = (
  List<ReplaceRule>,
  String,
  Set<String>,
  int,
  AiReplaceRuleCurrentTrial,
  Duration,
);

void _bookMain((SendPort, AiReplaceRuleChapter, Map<int, String>) input) {
  final (ready, current, labels) = input;
  final chapters = [current];
  final commands = ReceivePort();
  _BookTrialWorker? worker;
  ready.send(commands.sendPort);
  commands.listen((message) async {
    switch (message) {
      case final AiReplaceRuleChapter chapter:
        chapters.add(chapter);
      case (
        final SendPort reply,
        (final String selection, final Set<String> secrets),
      ):
        try {
          reply.send(_findExamples(chapters.skip(1), selection, secrets));
        } catch (_) {
          reply.send(null);
        }
      case (final SendPort reply, final _TrialRequest request):
        try {
          if (worker == null || worker!.closed) {
            worker = _BookTrialWorker(chapters);
          }
          reply.send(await _reviewBook(chapters, labels, worker!, request));
        } catch (_) {
          reply.send(null);
        }
      case 'close':
        worker?.close();
        commands.close();
    }
  });
}

/// 先挑每種開頭標籤的第一筆，再用其他內容不同的例子補足。
AiReplaceRuleBookExamples _findExamples(
  Iterable<AiReplaceRuleChapter> chapters,
  String selection,
  Set<String> secrets,
) {
  final sample = _SelectionShape(selection);
  final firstPerLabel = <String, AiReplaceRuleChapter>{};
  final other = <String, AiReplaceRuleChapter>{};
  final seen = <String>{};
  var chapterCount = 0;
  var hitCount = 0;

  for (final chapter in chapters) {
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

  return (
    chapterCount: chapterCount,
    hitCount: hitCount,
    examples: [
      ...{
        for (final item in [...firstPerLabel.values, ...other.values])
          item.text: item,
      }.values.take(_maxExamples),
    ],
  );
}

typedef _Removed = ({
  String text,
  int count,
  int score,
  String sample,
  int start,
  int end,
});
typedef _FirstRemoval = ({int firstChapter, int count, _Removed first});
typedef _ChapterReview = ({
  int number,
  int count,
  int removed,
  int length,
  List<_Removed> values,
  String? warning,
  String? unsafeChange,
  String? feedback,
});
typedef _ReviewInput = (List<ReplaceRule>, String, Set<String>);

Future<AiReplaceRuleBookReview> _reviewBook(
  List<AiReplaceRuleChapter> chapters,
  Map<int, String> labels,
  _BookTrialWorker worker,
  _TrialRequest request,
) async {
  final (variants, selection, secrets, currentNumber, current, timeLimit) =
      request;
  String label(int number) => labels[number] ?? '第 $number 章';
  final available = chapters.length;
  final unique = <String, _FirstRemoval>{};
  String? unsafeChange;
  String? trialWarning;
  String? trialFeedback;
  // 選段已用閱讀器的同一份正文試套，本章一定算進結果。
  var checked = 1;
  final changed = <int>{if (current.count > 0) currentNumber};
  var changedCount = current.count;
  var highLossCount = 0;
  _ChapterReview? worstLoss;
  void countLoss(_ChapterReview part) {
    if (part.removed * 100 <= part.length * 30) return;
    highLossCount++;
    final worst = worstLoss;
    if (worst == null ||
        part.removed * worst.length > worst.removed * part.length) {
      worstLoss = part;
    }
  }

  countLoss((
    number: currentNumber,
    count: current.count,
    removed: current.removed,
    length: current.length,
    values: const [],
    warning: null,
    unsafeChange: null,
    feedback: null,
  ));
  final finished = await worker.run(
    (variants, selection, secrets),
    timeout: timeLimit,
    chapterTimeout: Duration(
      milliseconds: variants.first.getValidTimeoutMillisecond(),
    ),
    onPart: (part) {
      if (part.warning case final warning?) {
        trialWarning = '${label(part.number)}：$warning';
        trialFeedback = part.feedback;
        return;
      }
      if (part.unsafeChange case final reason?) {
        unsafeChange ??= '${label(part.number)}$reason';
      }
      if (part.number != currentNumber) {
        checked++;
        changedCount += part.count;
        if (part.count > 0) changed.add(part.number);
        countLoss(part);
      }
      for (final value in part.values) {
        final earlier = unique[value.text];
        unique[value.text] = (
          first: earlier == null || part.number < earlier.firstChapter
              ? value
              : earlier.first,
          count: (earlier?.count ?? 0) + value.count,
          firstChapter: math.min(
            earlier?.firstChapter ?? part.number,
            part.number,
          ),
        );
      }
    },
  );
  final ranked = unique.values.toList()
    ..sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      if (byCount != 0) return byCount;
      final byChapter = a.firstChapter.compareTo(b.firstChapter);
      return byChapter != 0 ? byChapter : a.first.text.compareTo(b.first.text);
    });
  final possibleProse = ranked.where((row) => row.first.score > 0).toList()
    ..sort((a, b) {
      final byScore = b.first.score.compareTo(a.first.score);
      if (byScore != 0) return byScore;
      final byChapter = a.firstChapter.compareTo(b.firstChapter);
      return byChapter != 0
          ? byChapter
          : a.first.sample.compareTo(b.first.sample);
    });
  final feedback = <String>[];
  final warnings = <String>[];
  final notes = <String>[];
  if (worstLoss case final worst?) {
    final percent = (worst.removed * 1000 / worst.length).ceil() / 10;
    final loss = percent == percent.toInt() ? '${percent.toInt()}' : '$percent';
    final more = highLossCount > 1 ? '，另有 ${highLossCount - 1} 章超過 30%' : '';
    final warning = available == 1
        ? '會刪除本章超過 30% 的文字'
        : '在${label(worst.number)}會刪掉 $loss%$more';
    warnings.add(warning);
    feedback.add(warning);
  }
  if (possibleProse.isNotEmpty) {
    warnings.add(AiReplaceRuleBookReview.proseWarning);
    final examples = possibleProse
        .take(_maxSuspectExamples)
        .map((row) => '${label(row.firstChapter)}「${row.first.sample}」')
        .join('、');
    feedback.add('這幾處看起來是正文，請收窄：$examples');
  }
  if (trialWarning case final warning?) {
    notes.add(warning);
    feedback.add(trialFeedback == null ? warning : '$warning（$trialFeedback）');
  }
  if ((!finished || trialWarning != null) && checked < available) {
    notes.add('試套已停止，完成 $checked 章');
  }
  // 只為清單裡的項目取前後文。章節依距離載入，先試到的不一定是書中最早的一處。
  final bodies = {for (final chapter in chapters) chapter.number: chapter.text};
  AiReplaceRuleRemovedText preview(_FirstRemoval row) {
    final hit = row.first;
    final body = bodies[row.firstChapter]!;
    final original = body.substring(hit.start, hit.end);
    final start = hit.end - original.trimLeft().length;
    final end = hit.start + original.trimRight().length;
    final context = aiReplaceRuleContext(body, start, end);
    return (
      text: hit.score > 0 ? hit.sample : _shorten(hit.text),
      count: row.count,
      firstChapter: row.firstChapter,
      offset: hit.start,
      before: context.before,
      after: context.after,
    );
  }

  return AiReplaceRuleBookReview(
    available: available,
    checked: checked,
    unsafeChange: unsafeChange,
    changedChapters: changed.length,
    changedNumbers: changed.toList()..sort(),
    changedCount: changedCount,
    removedText: ranked.take(_maxRemovedText).map(preview).toList(),
    distinctCount: ranked.length,
    feedback: feedback,
    warnings: warnings,
    notes: notes,
    possibleProse: possibleProse.take(_maxSuspectPreview).map(preview).toList(),
  );
}

void _reviewChapters(
  SendPort reply,
  List<AiReplaceRuleChapter> chapters,
  _ReviewInput input,
) {
  final (variants, selection, secrets) = input;
  final sample = _SelectionShape(selection);
  for (final chapter in chapters) {
    reply.send('chapter');
    final values = <String, _Removed>{};
    final body = chapter.text;
    try {
      var removedVisible = 0;
      String? unsafe;
      final stats = visitAiReplaceRuleEdits(body, variants, (edit) {
        if (edit.end <= edit.start) return;
        final original = body.substring(edit.start, edit.end);
        final plain = withoutAiReplaceRuleIllustrations(original);
        if (plain != original) unsafe = '會改到插圖';
        removedVisible += aiReplaceRuleVisibleLength(plain);
        final text = plain.trim();
        if (text.isEmpty) return;
        final existing = values[text];
        // 字面和繁簡變體分兩輪找，位置未必遞增。
        if (existing != null && existing.start <= edit.start) {
          values[text] = (
            text: text,
            start: existing.start,
            end: existing.end,
            count: existing.count + 1,
            score: existing.score,
            sample: existing.sample,
          );
          return;
        }
        final score = sample.suspicion(_LineShape(text));
        values[text] = (
          text: text,
          start: edit.start,
          end: edit.end,
          count: (existing?.count ?? 0) + 1,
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
        unsafeChange:
            removedVisible > 0 &&
                removedVisible >= aiReplaceRuleVisibleLength(body)
            ? '會清空整章'
            : unsafe,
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
        warning: error.message,
        unsafeChange: null,
        feedback: error is AiReplaceRuleTrialException ? error.feedback : null,
      );
      reply.send(('part', result));
      break;
    }
  }
  reply.send('done');
}

/// 同一個比對 isolate 重複用於各條規則。正則逾時時結束它，保留在作業
/// isolate 的章節可交給下一個比對 isolate，畫面端無須重新讀取。
class _BookTrialWorker {
  _BookTrialWorker(List<AiReplaceRuleChapter> chapters) {
    final ready = ReceivePort();
    ready.listen((message) {
      ready.close();
      if (_ready.isCompleted) return;
      if (message is SendPort) {
        _ready.complete(message);
      } else {
        _ready.complete(null);
      }
    });
    unawaited(
      Isolate.spawn(
        _trialMain,
        (ready.sendPort, chapters),
        onError: ready.sendPort,
        onExit: ready.sendPort,
        debugName: 'ai-replace-rule-trial',
      ).then(
        (isolate) {
          _isolate = isolate;
          if (closed) {
            isolate.kill(priority: Isolate.immediate);
            ready.close();
          }
        },
        onError: (Object error) {
          ready.close();
          if (!_ready.isCompleted) _ready.complete(null);
        },
      ),
    );
  }

  final _ready = Completer<SendPort?>();
  Isolate? _isolate;
  Completer<bool>? _running;
  bool closed = false;

  Future<bool> run(
    _ReviewInput input, {
    required Duration timeout,
    required Duration chapterTimeout,
    required void Function(_ChapterReview) onPart,
  }) async {
    if (closed || timeout <= Duration.zero) {
      close();
      return false;
    }
    final port = ReceivePort();
    final done = _running = Completer<bool>();
    final total = Timer(timeout, close);
    Timer? chapter;
    port.listen((message) {
      if (done.isCompleted) return;
      switch (message) {
        case 'chapter':
          chapter = Timer(chapterTimeout, close);
        case ('part', final _ChapterReview part):
          chapter?.cancel();
          onPart(part);
        case 'done':
          done.complete(true);
      }
    });
    unawaited(
      _ready.future.then((commands) {
        if (done.isCompleted) return;
        if (commands == null) {
          close();
        } else {
          commands.send((port.sendPort, input));
        }
      }),
    );
    try {
      return await done.future;
    } finally {
      _running = null;
      total.cancel();
      chapter?.cancel();
      port.close();
    }
  }

  void close() {
    if (closed) return;
    closed = true;
    if (_running case final running? when !running.isCompleted) {
      running.complete(false);
    }
    if (!_ready.isCompleted) _ready.complete(null);
    _isolate?.kill(priority: Isolate.immediate);
  }
}

void _trialMain((SendPort, List<AiReplaceRuleChapter>) input) {
  final (ready, chapters) = input;
  final commands = ReceivePort();
  ready.send(commands.sendPort);
  commands.listen((message) {
    if (message case (final SendPort reply, final _ReviewInput review)) {
      _reviewChapters(reply, chapters, review);
    }
  });
}

String _shorten(String text) => text.runes.length <= _maxExcerptChars
    ? text
    : '${String.fromCharCodes(text.runes.take(_maxExcerptChars - 1))}…';

class _LineShape {
  _LineShape(String text)
    : normalized = text.replaceAll(_similarityNoise, '').toLowerCase(),
      label = _label(text),
      length = text.runes.length;

  final String normalized;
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
    return text
        .substring(1, end)
        .replaceAll(_similarityNoise, '')
        .toLowerCase();
  }

  bool sharesAnchor(_LineShape other) {
    final runes = normalized.runes.toList();
    final otherRunes = other.normalized.runes.toList();
    final minimum = math.min(3, runes.length);
    if (minimum == 0 || otherRunes.length < minimum) return false;
    var prefix = 0;
    while (prefix < runes.length &&
        prefix < otherRunes.length &&
        runes[prefix] == otherRunes[prefix]) {
      prefix++;
    }
    if (prefix >= minimum &&
        (prefix == runes.length ||
            prefix * 2 > math.max(runes.length, otherRunes.length) ||
            (label.runes.length >= minimum &&
                other.label.runes.length >= minimum))) {
      return true;
    }
    // 剛好從同一個常見開頭起筆，剩下又大多不同時，仍須在開頭以外對到。
    final afterPrefix = math.max(0, prefix - minimum + 1);
    final otherOffset = String.fromCharCodes(otherRunes.take(afterPrefix))
        .length;
    for (var start = 0; start <= runes.length - minimum; start++) {
      final token = String.fromCharCodes(runes, start, start + minimum);
      if (other.normalized.contains(
        token,
        start < afterPrefix ? otherOffset : 0,
      )) {
        return true;
      }
    }
    return false;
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
