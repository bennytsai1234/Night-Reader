import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';

/// 八秒是面板等候的上限。兩千萬 UTF-16 單位約 40 MB，限制巨大書籍的
/// 正文快照；單章讀到後即交給作業 isolate。
const _loadTimeLimit = Duration(seconds: 8);
const _loadTextLimit = 20000000;

typedef ReaderAiReplaceRuleBookTransform = Future<String> Function(
  BookChapter chapter,
  String raw,
  List<ReplaceRule> rules,
  void Function(ReplaceRule) onRuleTimedOut,
);

/// 讀進其他章，回傳有沒有碰到載入上限。本章由選字時的快照提供。
Future<bool> loadAiReplaceRuleChapters({
  required Book book,
  required List<BookChapter> chapters,
  required AiReplaceRuleChapter current,
  required ReaderChapterContentStore store,
  required List<ReplaceRule> enabledRules,
  required int chineseConvertType,
  required CancelToken cancelToken,
  required void Function(AiReplaceRuleChapter) addChapter,
  required void Function(AiReplaceRuleLoadProgress) onProgress,
  Duration timeLimit = _loadTimeLimit,
  int textLimit = _loadTextLimit,
  Duration Function()? elapsed,
  ReaderAiReplaceRuleBookTransform? transform,
}) async {
  final clock = Stopwatch()..start();
  Duration remaining() => timeLimit - (elapsed?.call() ?? clock.elapsed);

  void checkCancelled() {
    if (cancelToken.cancelError case final error?) throw error;
  }

  Future<T> within<T>(Future<T> Function() load) async {
    checkCancelled();
    final left = remaining();
    if (left <= Duration.zero) throw TimeoutException('載入時間到');
    final result = await load().timeout(left);
    checkCancelled();
    if (remaining() <= Duration.zero) throw TimeoutException('載入時間到');
    return result;
  }

  final normalize =
      transform ??
      (chapter, raw, rules, onRuleTimedOut) async =>
          (await ReaderContentTransformer.ruleStageParagraphs(
            book: book,
            chapter: chapter,
            rawContent: raw,
            enabledRules: rules,
            chineseConvertType: chineseConvertType,
            includeSelectionAlignment: false,
            onRuleTimedOut: onRuleTimedOut,
          )).text;

  try {
    final readyUrls = await within(
      () => store.contentDao.getStoredChapterUrls(
        origin: book.origin,
        bookUrl: book.bookUrl,
      ),
    );
    final nearby =
        [
          for (final (index, chapter) in chapters.indexed)
            if (index + 1 != current.number &&
                chapterIsDownloadable(chapter) &&
                readyUrls.contains(chapter.url))
              (number: index + 1, chapter: chapter),
        ]..sort((a, b) {
          final distance = (a.number - current.number).abs().compareTo(
            (b.number - current.number).abs(),
          );
          return distance != 0 ? distance : a.number.compareTo(b.number);
        });
    if (nearby.isEmpty) return false;
    final available = nearby.length + 1;
    onProgress((checked: 1, available: available));
    var textLength = current.text.length;
    var rules = enabledRules;
    for (final (index, (:chapter, :number)) in nearby.indexed) {
      final entry = await within(
        () => store.getContentEntry(book: book, chapter: chapter),
      );
      if (entry != null && entry.isReady && entry.hasDisplayContent) {
        final raw = entry.content!;
        if (textLength + raw.length > textLimit) return true;
        final stage = await within(
          () => normalize(chapter, raw, rules, (expired) {
            rules = [
              for (final rule in rules)
                if (expired.id != 0
                    ? rule.id != expired.id
                    : rule.pattern != expired.pattern ||
                          rule.replacement != expired.replacement)
                  rule,
            ];
          }),
        );
        if (textLength + stage.length > textLimit) return true;
        textLength += stage.length;
        addChapter((number: number, text: stage));
      }
      onProgress((checked: index + 2, available: available));
    }
    return false;
  } on TimeoutException {
    return true;
  }
}
