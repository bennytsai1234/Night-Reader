import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/source_switch/chapter_borrow.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/utils/illustration_markers.dart';
import 'package:path/path.dart' as p;

const _borrowed = '借來的這一章正文，字數夠長，讀得到，用來通過可讀性檢查。';
const _image = 'https://img.example/a.png';
const _illustrated = '$_borrowed\n<img src="$_image">';

/// 借的書源：記下抓了哪一本、哪一章、停點是哪裡；規則會改章節的欄位
/// （同真的書源規則寫 variable）。
class _LenderService extends BookSourceService {
  _LenderService({this.content = _borrowed, this.onFetch});

  final String content;
  final void Function()? onFetch;
  final List<(String bookUrl, String chapterUrl, String? stopAt)> fetched = [];

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async {
    fetched.add((book.bookUrl, chapter.url, nextChapterUrl));
    chapter.variable = '{"page":"2"}';
    onFetch?.call();
    return content;
  }
}

/// 查這一章的那一下會先跑 [onGetByUrl]（讀者在等資料庫的這段時間關掉面板）。
class _WatchedChapterDao extends ChapterDao {
  _WatchedChapterDao(super.db);

  void Function(int call)? onGetByUrl;
  int _calls = 0;

  @override
  Future<BookChapter?> getByUrl(String bookUrl, String url) async {
    final result = await super.getByUrl(bookUrl, url);
    onGetByUrl?.call(++_calls);
    return result;
  }
}

/// 抓插圖時真的寫進這本書的插圖資料夾（同書源的 `fetchIllustrations`）。
class _IllustratedLenderService extends _LenderService {
  _IllustratedLenderService({super.content});

  /// 插圖寫好之後跑：模擬讀者這時關掉面板。
  void Function()? onIllustrations;

  @override
  Future<int> fetchIllustrations(
    BookSource source,
    Book book,
    String content, {
    required String dir,
    bool retryMissing = true,
    bool externalContent = false,
    CancelToken? cancelToken,
  }) async {
    for (final src in IllustrationMarkers.sourcesOf(content)) {
      final file = File(BookIllustrationStorage.pathFor(dir, src));
      await file.create(recursive: true);
      await file.writeAsBytes(const [0x89, 0x50, 0x4E, 0x47]);
    }
    onIllustrations?.call();
    return 0;
  }
}

void main() {
  late AppDatabase db;
  late _WatchedChapterDao chapterDao;
  late ReaderChapterContentDao contentDao;

  final book = Book(
    bookUrl: 'https://main.example/book/1',
    origin: 'https://main.example',
    name: '夜雨聽書',
    author: '沈知秋',
  );
  final source = BookSource(
    bookSourceUrl: 'https://lender.example',
    bookSourceName: '借的書源',
  );
  final lenderBook = Book(
    bookUrl: 'https://lender.example/b/9',
    origin: source.bookSourceUrl,
    name: '夜雨聽書',
    author: '沈知秋',
  );

  BookChapter mainChapter({bool locked = false}) => BookChapter(
    url: 'https://main.example/c/412.html',
    title: '第412章 夜雨',
    index: 411,
    bookUrl: book.bookUrl,
    wordCount: '1200',
    isVip: locked,
  );

  List<BookChapter> lenderToc() => [
    for (final (i, title) in [
      '第411章 風起',
      '第412章 夜雨',
      '第二卷',
      '第413章 雲散',
    ].indexed)
      BookChapter(
        url: title == '第二卷' ? '' : 'https://lender.example/c/$i.html',
        title: title,
        index: i,
        bookUrl: lenderBook.bookUrl,
        isVolume: title == '第二卷',
      ),
  ];

  Future<String> borrow(
    BookSourceService service, {
    List<BookChapter>? toc,
    int index = 1,
    CancelToken? cancelToken,
  }) => borrowChapter(
    book: book,
    chapter: mainChapter(),
    source: source,
    lenderBook: lenderBook,
    lenderChapters: toc ?? lenderToc(),
    lenderIndex: index,
    chapterDao: chapterDao,
    contentDao: contentDao,
    service: service,
    cancelToken: cancelToken,
  );

  Future<String?> stored() async => (await ReaderChapterContentStore(
    chapterDao: chapterDao,
    contentDao: contentDao,
  ).getContentEntry(book: book, chapter: mainChapter()))?.content;

  void useTemporaryRoots() {
    final root = Directory.systemTemp.createTempSync('borrow_images_');
    addTearDown(() => root.deleteSync(recursive: true));
    AppStoragePaths.useRoots((
      documents: p.join(root.path, 'docs'),
      support: p.join(root.path, 'support'),
      temporary: p.join(root.path, 'tmp'),
    ));
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    chapterDao = _WatchedChapterDao(db);
    contentDao = ReaderChapterContentDao(db);
    await chapterDao.insertChapters([mainChapter()]);
  });

  tearDown(() => db.close());

  test('借來的正文蓋進主書源這一章，主書源的目錄不動', () async {
    await ReaderChapterContentStore(
      chapterDao: chapterDao,
      contentDao: contentDao,
    ).saveRawContent(book: book, chapter: mainChapter(), content: '防盜章');
    final toc = lenderToc();
    final service = _LenderService();

    expect(await borrow(service, toc: toc), _borrowed);

    expect(await stored(), _borrowed);
    // 抓的是借的書源那本書的那一章，停點是借的書源目錄的下一章（跳過分卷）。
    expect(service.fetched, [
      (
        lenderBook.bookUrl,
        'https://lender.example/c/1.html',
        'https://lender.example/c/3.html',
      ),
    ]);
    final current = await chapterDao.getByUrl(book.bookUrl, mainChapter().url);
    expect(current?.title, '第412章 夜雨');
    expect(current?.wordCount, '1200');
    expect(current?.variable, isNull);
    // 規則改的欄位落在複本上，借的書源的目錄留著原樣。
    expect(toc[1].variable, isNull);
  });

  test('借的是借的書源目錄最後一章時，停點用第一章', () async {
    final service = _LenderService();

    await borrow(service, index: 3);

    expect(service.fetched.single.$3, 'https://lender.example/c/0.html');
  });

  test('借來的正文讀不到時不存', () async {
    await expectLater(
      borrow(_LenderService(content: '短')),
      throwsA(isA<SourceException>()),
    );
    expect(await stored(), isNull);
  });

  test('主書源這一章在抓的期間改成付費章節時不存', () async {
    final service = _LenderService(
      onFetch: () => chapterDao.insertChapters([mainChapter(locked: true)]),
    );

    await expectLater(borrow(service), throwsA(isA<LockedChapterException>()));
    expect(await stored(), isNull);
  });

  test('主書源這一章已經不在目錄裡時不存', () async {
    await chapterDao.deleteByBook(book.bookUrl);

    await expectLater(
      borrow(_LenderService()),
      throwsA(isA<SourceException>()),
    );
    expect(await stored(), isNull);
  });

  test('抓完之前取消（關掉面板）就不存', () async {
    final cancelToken = CancelToken();
    final service = _LenderService(onFetch: cancelToken.cancel);

    await expectLater(
      borrow(service, cancelToken: cancelToken),
      throwsA(isA<DioException>()),
    );
    expect(await stored(), isNull);
  });

  // 寫進去的交易裡要等兩次資料庫（看這一章還在不在目錄、是不是付費），資料庫
  // 在另一個 isolate，等的時候畫面照樣收得到返回鍵。
  for (final (call, step) in [(1, '看這一章還在不在目錄'), (2, '看是不是付費章節')]) {
    test('寫進去的途中（$step時）取消就不存，原本的正文留著', () async {
      await ReaderChapterContentStore(
        chapterDao: chapterDao,
        contentDao: contentDao,
      ).saveRawContent(book: book, chapter: mainChapter(), content: '原本的正文');
      final cancelToken = CancelToken();
      chapterDao.onGetByUrl = (n) {
        if (n == call) cancelToken.cancel();
      };

      await expectLater(
        borrow(_LenderService(), cancelToken: cancelToken),
        throwsA(isA<DioException>()),
      );
      chapterDao.onGetByUrl = null;
      expect(await stored(), '原本的正文');
    });
  }

  test('取消時這次抓下的插圖一起清掉', () async {
    useTemporaryRoots();
    final cancelToken = CancelToken();
    final service = _IllustratedLenderService(content: _illustrated);
    // 插圖抓完、寫正文之前讀者關掉面板。
    service.onIllustrations = cancelToken.cancel;

    await expectLater(
      borrow(service, cancelToken: cancelToken),
      throwsA(isA<DioException>()),
    );

    final dir = await BookIllustrationStorage.dirFor(book);
    expect(
      File(BookIllustrationStorage.pathFor(dir, _image)).existsSync(),
      isFalse,
    );
    expect(await stored(), isNull);
  });

  test('這次抓下的插圖這本書存著的正文也用到時留著', () async {
    useTemporaryRoots();
    // 這一章原本的正文就有同一張圖（取消了，原本的正文留著）。
    await ReaderChapterContentStore(
      chapterDao: chapterDao,
      contentDao: contentDao,
    ).saveRawContent(
      book: book,
      chapter: mainChapter(),
      content: '原本的正文<img src="$_image">',
      saveChapterMetadata: false,
    );
    final cancelToken = CancelToken();
    final service = _IllustratedLenderService(content: _illustrated);
    service.onIllustrations = cancelToken.cancel;

    await expectLater(
      borrow(service, cancelToken: cancelToken),
      throwsA(isA<DioException>()),
    );

    final dir = await BookIllustrationStorage.dirFor(book);
    expect(
      File(BookIllustrationStorage.pathFor(dir, _image)).existsSync(),
      isTrue,
    );
    expect(await stored(), '原本的正文<img src="$_image">');
  });

  test('分卷標題與付費章節不能借', () {
    final toc = lenderToc();
    expect(chapterBorrowable(toc[1]), isTrue);
    expect(chapterBorrowable(toc[2]), isFalse);
    expect(chapterBorrowable(toc[1].copyWith(isVip: true)), isFalse);
  });
}
