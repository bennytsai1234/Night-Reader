import 'dart:async';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';

/// 網站先回擋爬蟲頁，之後恢復正常，或整個連不上。
class _Site extends BookSourceService {
  String? body;
  int fetches = 0;
  Future<void> Function()? onFetch;

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    fetches++;
    await onFetch?.call();
    final text = body;
    if (text == null) {
      throw DioException(
        requestOptions: RequestOptions(path: chapter.url),
        response: Response(
          requestOptions: RequestOptions(path: chapter.url),
          statusCode: 503,
        ),
      );
    }
    return text;
  }
}

class _SourceDao extends Fake implements BookSourceDao {
  _SourceDao(this.source);

  final BookSource source;

  @override
  Future<BookSource?> getByUrl(String url) async => source;
}

void main() {
  late AppDatabase db;
  late _Site site;
  late ReaderChapterRepository repository;

  final source = BookSource.fromJson({
    'bookSourceName': '測試',
    'ruleContent': {'content': 'class.text@text'},
    'bookSourceUrl': 'https://s.example',
  });
  final book = Book(
    bookUrl: 'https://s.example/book/1',
    origin: 'https://s.example',
    name: '書',
  );
  final chapter = BookChapter(
    url: 'https://s.example/c/1.html',
    title: '第一章',
    bookUrl: book.bookUrl,
  );

  Future<void> openChapter(BookChapter chapter) async {
    final chapterDao = ChapterDao(db);
    await chapterDao.insertChapters([chapter]);
    repository = ReaderChapterRepository(
      book: book,
      initialChapters: [chapter],
      bookDao: BookDao(db),
      chapterDao: chapterDao,
      sourceDao: _SourceDao(source),
      contentDao: ReaderChapterContentDao(db),
      service: site,
    );
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    site = _Site();
    await openChapter(chapter);
  });

  tearDown(() => db.close());

  test('手動重抓有網址的空卷首只請求一次，不存空白正文', () async {
    final volume = BookChapter(
      url: chapter.url,
      title: '第一卷',
      bookUrl: book.bookUrl,
      isVolume: true,
    );
    await openChapter(volume);
    site.body = '';

    final shown = await repository.reloadContent(0, refetch: true);

    expect(repository.cachedContent(0), same(shown));
    expect(await db.select(db.readerChapterContents).get(), isEmpty);
    expect(site.fetches, 1);
  });

  test('重抓期間讀取同一章共用結果，不回傳舊快取', () async {
    site.body = '舊正文';
    await repository.loadContent(0);
    final started = Completer<void>();
    final release = Completer<void>();
    site.body = '新正文';
    site.onFetch = () {
      if (!started.isCompleted) started.complete();
      return release.future;
    };
    final refresh = repository.reloadContent(0, refetch: true);
    await started.future;
    final reading = repository.loadContent(0);
    release.complete();

    final shown = await refresh;
    expect(await reading, same(shown));
    expect(shown.plainText, contains('新正文'));
    expect(site.fetches, 2);
  });

  test('refetching replaces a stored anti-bot page', () async {
    site.body = '訪問過於頻繁，請稍後再試';
    final before = await repository.loadContent(0);
    expect(before.plainText, contains('訪問過於頻繁'));

    site.body = '夜色漸深，城東的街巷早已沒了人聲。';
    final after = await repository.reloadContent(0, refetch: true);

    expect(after.plainText, contains('夜色漸深'));
    expect(repository.cachedContent(0)?.plainText, contains('夜色漸深'));
  });

  test('a failed refetch keeps the text being read', () async {
    site.body = '只抓到一半的正文';
    final before = await repository.loadContent(0);

    site.body = null;
    await expectLater(
      repository.reloadContent(0, refetch: true),
      throwsA(isA<ReaderContentUnavailableException>()),
    );

    expect(repository.cachedContent(0), same(before));
    // 選字「隱藏」「替換」照樣找得到畫面上那份正文的原文。
    expect(repository.rawContentOf(0, before.contentHash), '只抓到一半的正文');
    // 存著的正文也沒有被失敗蓋掉，下次開書照樣讀得到。
    site.body = '不該被讀到';
    final reopened = await repository.reloadContent(0);
    expect(reopened.plainText, contains('只抓到一半的正文'));
  });

  test('選字找原文用的是排出畫面上那份正文的原文，存著的換了也一樣', () async {
    site.body = '大門尚未打開。';
    final shown = await repository.loadContent(0);
    expect(repository.rawContentOf(0, shown.contentHash), '大門尚未打開。');

    // 網站上的正文換了，畫面還沒重排：找原文照畫面上那份。
    site.body = '城門終於開了。';
    expect(repository.rawContentOf(0, shown.contentHash), '大門尚未打開。');

    final after = await repository.reloadContent(0, refetch: true);
    expect(repository.rawContentOf(0, after.contentHash), '城門終於開了。');
    expect(
      repository.rawContentOf(0, shown.contentHash),
      isNull,
      reason: '舊正文的選取對不上新的原文',
    );
  });
}
