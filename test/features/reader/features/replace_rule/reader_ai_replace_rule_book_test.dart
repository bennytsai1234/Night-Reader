import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_book.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_ai_replace_rule_book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ReaderChapterContentStore store;
  final book = Book(
    bookUrl: 'https://book.test',
    origin: 'https://source.test',
  );
  final chapters = [
    for (var i = 0; i < 6; i++)
      BookChapter(url: 'https://book.test/$i', bookUrl: book.bookUrl, index: i),
  ];
  const current = (number: 3, text: '本章正在讀');
  final expired = ReplaceRule(id: 7, pattern: '已逾時');
  final active = ReplaceRule(id: 8, pattern: '未逾時');

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    final chapterDao = ChapterDao(db);
    store = ReaderChapterContentStore(
      chapterDao: chapterDao,
      contentDao: ReaderChapterContentDao(db),
    );
    await chapterDao.insertChapters(chapters);
    for (final chapter in chapters.take(5)) {
      await store.saveRawContent(
        book: book,
        chapter: chapter,
        content: '第一句押韻',
        saveChapterMetadata: false,
      );
    }
  });
  tearDown(() => db.close());

  test('其他章與閱讀器共用分段前的文字，已套用的規則只跑一次', () async {
    final loaded = <AiReplaceRuleChapter>[];
    final reading = Book(
      bookUrl: book.bookUrl,
      origin: book.origin,
      name: '測試書',
    )..readConfig = ReadConfig(useReplaceRule: true, reSegment: true);
    expect(
      await store.saveRawContent(
        book: reading,
        chapter: chapters[1],
        content: '【閒話區】留言領取\n正文仍在。',
        saveChapterMetadata: false,
        replaceStored: true,
      ),
      isTrue,
    );
    await loadAiReplaceRuleChapters(
      book: reading,
      chapters: chapters,
      current: current,
      store: store,
      enabledRules: [ReplaceRule(pattern: '正文', replacement: '這句正文')],
      chineseConvertType: 0,
      cancelToken: CancelToken(),
      addChapter: loaded.add,
      onProgress: (_) {},
    );
    expect(loaded.first, (number: 2, text: '【閒話區】留言領取\n這句正文仍在。'));
  });

  test('從本章往前後讀，字量達上限停下，逾時規則只遇到一次', () async {
    final loaded = <AiReplaceRuleChapter>[];
    final progress = <AiReplaceRuleLoadProgress>[];
    final transforms = <(int, List<int>)>[];
    final limited = await loadAiReplaceRuleChapters(
      book: book,
      chapters: chapters,
      current: current,
      store: store,
      enabledRules: [expired, active],
      chineseConvertType: 0,
      cancelToken: CancelToken(),
      addChapter: loaded.add,
      onProgress: progress.add,
      textLimit: 15,
      elapsed: () => Duration.zero,
      transform: (chapter, raw, rules, onRuleTimedOut) async {
        transforms.add((
          chapter.index + 1,
          rules.map((rule) => rule.id).toList(),
        ));
        if (chapter.index == 1) onRuleTimedOut(expired);
        return raw;
      },
    );
    expect(limited, isTrue);
    expect(loaded.map((chapter) => chapter.number), [2, 4]);
    expect(transforms.map((step) => step.$1), [2, 4]);
    expect(transforms.map((step) => step.$2), [
      [7, 8],
      [8],
    ]);
    expect(progress, [
      (checked: 1, available: 5),
      (checked: 2, available: 5),
      (checked: 3, available: 5),
    ]);
  });

  test('時限到時只保留已完成的章節，未下載的第六章不計', () async {
    final loaded = <AiReplaceRuleChapter>[];
    final progress = <AiReplaceRuleLoadProgress>[];
    var elapsed = Duration.zero;
    final limited = await loadAiReplaceRuleChapters(
      book: book,
      chapters: chapters,
      current: current,
      store: store,
      enabledRules: const [],
      chineseConvertType: 0,
      cancelToken: CancelToken(),
      addChapter: loaded.add,
      onProgress: progress.add,
      elapsed: () => elapsed,
      transform: (chapter, raw, _, _) async {
        if (chapter.index == 3) elapsed = const Duration(seconds: 8);
        return raw;
      },
    );
    expect(limited, isTrue);
    expect(loaded.map((chapter) => chapter.number), [2]);
    expect(progress.last, (checked: 2, available: 5));
  });
}
