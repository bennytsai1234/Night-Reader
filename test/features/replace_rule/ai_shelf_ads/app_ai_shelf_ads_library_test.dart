import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_shelf_ads/ai_shelf_ads_library.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/features/replace_rule/ai_shelf_ads/app_ai_shelf_ads_library.dart';

import '../../../support/app_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(setUpApp);

  /// 書架上放一本書與 [stored] 裡那幾章的正文。
  Future<Book> addBook(
    String name, {
    String origin = 'https://a.test',
    BookSourceKind kind = BookSourceKind.novel,
    int chapters = 3,
    Set<int> stored = const {0, 1, 2},
    Set<int> locked = const {},
    bool? useRules = true,
    bool onShelf = true,
    int readAt = 0,
    String text = '正文',
  }) async {
    final book = Book(
      bookUrl: '$origin/$name',
      origin: origin,
      originName: '站名',
      name: name,
      type: kind.bookType,
      durChapterTime: readAt,
      isInBookshelf: onShelf,
    )..readConfig = ReadConfig(useReplaceRule: useRules);
    await getIt<BookDao>().upsertAll([book]);
    final items = [
      for (var i = 0; i < chapters; i++)
        BookChapter(
          url: '${book.bookUrl}/$i',
          title: '第 ${i + 1} 章',
          bookUrl: book.bookUrl,
          index: i,
          isVip: locked.contains(i),
        ),
    ];
    await getIt<ChapterDao>().insertChapters(items);
    final store = ReaderChapterContentStore(
      chapterDao: getIt<ChapterDao>(),
      contentDao: getIt<ReaderChapterContentDao>(),
    );
    for (final chapter in items) {
      if (!stored.contains(chapter.index)) continue;
      await store.saveRawContent(
        book: book,
        chapter: chapter,
        content: '$text ${chapter.index}',
        saveChapterMetadata: false,
      );
    }
    return book;
  }

  Future<List<AiShelfAdsBook>> pick([List<String> urls = const []]) =>
      AppAiShelfAdsLibrary().pick(urls, CancelToken());

  test('憑進度找回同一本和同一章，書名、章名或網址不符時不拿同位置的內容頂替', () async {
    final target = await addBook('夜雨');
    await addBook('別本');
    final picked = (await pick([target.bookUrl])).single;
    final saved = picked.checkpoint();
    final resumed = AiShelfAdsBook.fromJson(saved);
    expect(resumed.checkpoint(), saved, reason: '連著暫停不會再轉一次');
    expect((await pick([resumed.bookUrl])).single.bookUrl, target.bookUrl);
    final library = AppAiShelfAdsLibrary();
    final sample = await library.read([resumed], CancelToken());
    expect(sample.chapters.map((c) => c.number), [1, 2, 3]);
    expect(sample.books.single.bookUrl, target.bookUrl);
    expect(sample.books.single.origin, target.origin);
    expect(sample.books.single.name, target.name);
    expect(sample.chapters.first.title, picked.chapters.first.title);
    expect(sample.chapters.first.text, contains('正文 0'));

    // 第一章換網址、第二章改名，第三章仍在，號碼也不應補到前面。
    final chapters = saved['chapters']! as List;
    (chapters.first as List)[0] = AiShelfAdsBook.keyOf('已移除');
    (chapters[1] as List)[2] = AiShelfAdsBook.keyOf('另一章');
    final partial = await library.read([
      AiShelfAdsBook.fromJson(saved),
    ], CancelToken());
    expect(partial.chapters.map((entry) => entry.number), [3]);
    for (final key in ['name', 'origin', 'bookUrl']) {
      final changed = AiShelfAdsBook.fromJson({
        ...saved,
        key: AiShelfAdsBook.keyOf('另一本'),
      });
      expect((await library.read([changed], CancelToken())).chapters, isEmpty);
    }
    // 第一版存的是原文，仍能接續。
    final old = AiShelfAdsBook.fromJson({
      'bookUrl': picked.bookUrl,
      'origin': picked.origin,
      'name': picked.name,
      'sourceName': picked.sourceName,
      'isLocal': picked.isLocal,
      'chapters': [
        for (final entry in picked.chapters)
          [entry.url, entry.index, entry.title],
      ],
    });
    expect(
      (await library.read([old], CancelToken())).chapters,
      sample.chapters,
    );
  });

  test('沒有小說、都關了替換規則、沒有已下載的章節，各說各的原因', () async {
    final library = AppAiShelfAdsLibrary();
    expect((await library.shelf()).empty, AiShelfAdsEmpty.noNovel);
    await addBook('漫畫', kind: BookSourceKind.comic);
    await addBook('有聲書', kind: BookSourceKind.audio);
    await addBook('只看過', onShelf: false);
    expect((await library.shelf()).empty, AiShelfAdsEmpty.noNovel);
    await addBook('關了規則', useRules: false);
    expect((await library.shelf()).empty, AiShelfAdsEmpty.rulesOff);
    await addBook('沒下載', stored: const {});
    expect((await library.shelf()).empty, AiShelfAdsEmpty.noContent);
    await addBook('可以抽');
    final shelf = await library.shelf();
    expect(shelf.empty, isNull);
    expect(shelf.books.map((book) => book.name), ['可以抽']);
    expect((await pick()).map((book) => book.name), ['可以抽']);
  });

  test('只有空白的正文不算已下載：整本都是的不列，其他書只抽有字的章', () async {
    final contents = getIt<ReaderChapterContentDao>();
    Future<void> store(Book book, int index, String content) =>
        contents.saveContent(
          contentKey: ReaderChapterContentDao.contentKey(
            origin: book.origin,
            bookUrl: book.bookUrl,
            chapterUrl: '${book.bookUrl}/$index',
          ),
          origin: book.origin,
          bookUrl: book.bookUrl,
          chapterUrl: '${book.bookUrl}/$index',
          chapterIndex: index,
          content: content,
          updatedAt: 1,
        );
    final blank = await addBook('全是空白', stored: const {});
    await store(blank, 0, '');
    await store(blank, 1, ' \n\u3000\u00A0\uFEFF\t');
    final library = AppAiShelfAdsLibrary();
    expect((await library.shelf()).empty, AiShelfAdsEmpty.noContent);
    expect(await pick([blank.bookUrl]), isEmpty);

    final mixed = await addBook('有的有字', chapters: 4, stored: const {});
    await store(mixed, 0, '\u3000\n');
    await store(mixed, 1, '\u3000短');
    await store(mixed, 2, '長' * 5000);
    expect((await library.shelf()).books.map((book) => book.name), ['有的有字']);
    expect((await pick()).single.chapters.map((c) => c.index), [1, 2]);
  });

  test('各書源輪流挑，最多十二本；每本平均抽十章，沒存與鎖住的章不抽', () async {
    for (var i = 0; i < 14; i++) {
      await addBook('甲$i', readAt: 100 - i, chapters: 1, stored: const {0});
    }
    await addBook('乙', origin: 'https://b.test', readAt: 1);
    await addBook(
      '丙',
      origin: 'https://c.test',
      chapters: 40,
      stored: {for (var i = 0; i < 40; i++) i}..remove(3),
      locked: const {39},
    );
    final picked = await pick();
    expect(picked, hasLength(aiShelfAdsMaxBooks));
    expect(picked.take(3).map((book) => book.name), ['甲0', '乙', '丙']);
    final chapters = picked[2].chapters.map((chapter) => chapter.index);
    expect(chapters, hasLength(aiShelfAdsChaptersPerBook));
    expect(chapters.first, 0);
    expect(chapters.last, 38);
    expect(chapters, isNot(contains(3)));

    final chosen = await pick(['https://a.test/甲13']);
    expect(chosen.single.name, '甲13');
  });

  test('正文先套既有規則，略過 JavaScript 規則；登入資料列為要遮的字', () async {
    await getIt<BookSourceDao>().upsertAll([
      BookSource(
        bookSourceUrl: 'https://a.test',
        bookSourceName: '甲站',
        header: '{"Authorization":"Bearer secret-token"}',
      ),
    ]);
    await addBook('書', text: '舊廣告 正文');
    await getIt<ReplaceRuleDao>().upsertAll([
      ReplaceRule(id: 1, name: '去舊廣告', pattern: '舊廣告 '),
      ReplaceRule(
        id: 2,
        name: '程式',
        pattern: '正文',
        replacement: '@js:"改過"',
        isRegex: true,
      ),
    ]);
    final books = await pick();
    expect(books.single.sourceName, '甲站');
    final progress = <(int, int)>[];
    final sample = await AppAiShelfAdsLibrary().read(
      books,
      CancelToken(),
      chineseConvertType: 0,
      onProgress: (done, total) => progress.add((done, total)),
    );
    expect(sample.chapters.map((c) => c.text), ['正文 0', '正文 1', '正文 2']);
    expect(sample.skippedJsRules, isTrue);
    expect(sample.secrets.join(), contains('secret-token'));
    expect(progress.last, (3, 3));
  });

  test('接著做時書或章節不見了就略過，其他章的編號不變', () async {
    await addBook('甲', origin: 'https://a.test');
    final second = await addBook('乙', origin: 'https://b.test');
    final books = await pick();
    final gone = books.first;
    await getIt<BookDao>().deleteByUrl(gone.bookUrl);
    final sample = await AppAiShelfAdsLibrary().read(books, CancelToken());
    expect(sample.chapters.map((c) => c.number), [4, 5, 6]);
    expect(sample.chapters.map((c) => c.book), everyElement(1));
    expect(books[1].bookUrl, isNot(gone.bookUrl));
    expect([gone.name, books[1].name], containsAll(['甲', second.name]));
  });

  test('字量到上限就用已經讀到的；取消時停下', () async {
    await addBook('書');
    final books = await pick();
    final sample = await AppAiShelfAdsLibrary(textLimit: 9)
        .read(books, CancelToken());
    expect(sample.chapters, hasLength(2));
    final late = await AppAiShelfAdsLibrary(timeLimit: Duration.zero)
        .read(books, CancelToken());
    expect(late.chapters, isEmpty);
    await expectLater(
      AppAiShelfAdsLibrary().read(books, CancelToken()..cancel()),
      throwsA(isA<DioException>()),
    );
  });
  test('接續時檢查書仍在書架、規則還開著、章節沒有鎖住', () async {
    await addBook('甲');
    await addBook('乙');
    await addBook('丙');
    final books = await pick();
    await addBook('甲', onShelf: false);
    await addBook('乙', useRules: false);
    await addBook('丙', locked: const {0, 1, 2});
    expect(
      (await AppAiShelfAdsLibrary().read(books, CancelToken())).chapters,
      isEmpty,
    );
    expect((await AppAiShelfAdsLibrary().shelf()).books, isEmpty);
  });
  test('既有替換規則放大正文也不能超出總字量', () async {
    await addBook('甲');
    await getIt<ReplaceRuleDao>().upsert(
      ReplaceRule(name: '展開', pattern: '正文', replacement: '文' * 50),
    );
    expect(
      (await AppAiShelfAdsLibrary(
        textLimit: 10,
      ).read(await pick(), CancelToken())).chapters,
      isEmpty,
    );
  });
}
