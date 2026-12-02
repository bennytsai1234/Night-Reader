import 'package:dio/dio.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/chapter/reader_content_transformer.dart';

/// 按目前目錄順序只讀已有的正文。本章用排出畫面上那份正文時的文字。
Future<List<AiReplaceRuleChapter>> loadAiReplaceRuleChapters({
  required Book book,
  required List<BookChapter> chapters,
  required AiReplaceRuleChapter current,
  required ReaderChapterContentStore store,
  required List<ReplaceRule> enabledRules,
  required int chineseConvertType,
  required CancelToken cancelToken,
}) async {
  final readyUrls = await store.contentDao.getStoredChapterUrls(
    origin: book.origin,
    bookUrl: book.bookUrl,
  );
  final loaded = <AiReplaceRuleChapter>[current];
  for (final (index, chapter) in chapters.indexed) {
    if (cancelToken.cancelError case final error?) throw error;
    final number = index + 1;
    if (number == current.number ||
        !chapterIsDownloadable(chapter) ||
        !readyUrls.contains(chapter.url)) {
      continue;
    }
    final entry = await store.getContentEntry(book: book, chapter: chapter);
    if (entry == null || !entry.isReady || !entry.hasDisplayContent) continue;
    final stage = await ReaderContentTransformer.ruleStageParagraphs(
      book: book,
      chapter: chapter,
      rawContent: entry.content!,
      enabledRules: enabledRules,
      chineseConvertType: chineseConvertType,
      includeSelectionAlignment: false,
    );
    loaded.add((number: number, text: stage.text));
  }
  return loaded..sort((a, b) => a.number.compareTo(b.number));
}
