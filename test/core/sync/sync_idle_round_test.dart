import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/sync_store_blobs.dart';

/// 記下查詢；問章名重不重複的另外記問了哪幾本。
class _Queries extends QueryInterceptor {
  int reads = 0;
  final List<String> askedTitles = [];

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    reads++;
    if (statement.contains('WITH asked')) {
      askedTitles.addAll([
        for (final (i, arg) in args.indexed)
          if (i.isEven) '$arg',
      ]);
    }
    return super.runSelect(executor, statement, args);
  }
}

class _Bases extends MemorySyncBases {
  int writes = 0;

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) {
    writes++;
    return super.writeJson(name, json);
  }
}

class _Phone {
  _Phone(MemorySyncStore cloud) {
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(queries));
    sync = SyncService(
      settings: SyncSettings(),
      bases: bases,
      storeFactory: (_, _, _) => cloud,
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      database: db,
      runner: runSyncWorkInline,
      kinds: (service) => [service.progress],
    );
  }

  final queries = _Queries();
  final bases = _Bases();
  late final AppDatabase db;
  late final SyncService sync;

  Future<void> add(
    String url,
    String name, {
    int chapter = 0,
    int time = 0,
    List<String> toc = _toc,
  }) async {
    await db.bookDao.upsert(
      Book(
        bookUrl: url,
        origin: 'src',
        name: name,
        author: '某人',
        isInBookshelf: true,
        chapterIndex: chapter,
        durChapterTitle: toc[chapter],
        progressTime: time,
      ),
    );
    await db.chapterDao.replaceByBook(url, _chapters(url, toc));
  }

  Future<Book> book(String url) async => (await db.bookDao.getByUrl(url))!;

  Future<void> read(String url, int chapter) =>
      db.bookDao.updateProgress(url, chapter, _toc[chapter], 0);

  /// 日常同步一輪，做完才回來。
  Future<void> round() async {
    await sync.start();
    expect(sync.status.value.error, isNull);
  }
}

const _toc = ['序', '第一章', '第二章', '第三章'];

List<BookChapter> _chapters(String url, List<String> toc) => [
  for (final (i, title) in toc.indexed)
    BookChapter(url: '$url/$i', title: title, bookUrl: url, index: i),
];

/// 切換 App、離開閱讀器都會同步一次進度，多半什麼都沒變：不讀書架、不重寫
/// 紀錄；真的有變動時一次都不能漏。
void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late MemorySyncStore cloud;
  late _Phone a;
  late _Phone b;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'sync.space': 'webdav',
      'sync.webdav.url': 'https://one.example/dav',
    });
    cloud = MemorySyncStore();
    a = _Phone(cloud);
    b = _Phone(cloud);
    addTearDown(a.db.close);
    addTearDown(b.db.close);
    for (var i = 0; i < 30; i++) {
      await a.add('a/$i', '第$i本', chapter: 1, time: 100);
    }
  });

  test('兩邊都沒變：不讀書架、不寫紀錄', () async {
    await a.round();
    a.queries.reads = 0;
    a.bases.writes = 0;
    final uploaded = cloud.files['progress.json'];

    for (var i = 0; i < 3; i++) {
      await a.round();
    }

    expect(a.queries.reads, 0);
    expect(a.bases.writes, 0);
    expect(cloud.files['progress.json'], same(uploaded));
  });

  test('讀了一本：照樣送出，只問這一本的章名', () async {
    await a.round();
    a.queries.askedTitles.clear();

    await a.read('a/3', 2);
    await a.round();
    expect(a.queries.askedTitles, ['a/3']);

    await b.add('b/3', '第3本');
    await b.round();
    expect((await b.book('b/3')).chapterIndex, 2);
  });

  test('略過幾輪之後，另一台往後讀了：接得到', () async {
    await b.add('b/3', '第3本');
    await a.round();
    await b.round();
    await a.round();
    await a.round();

    await b.read('b/3', 3);
    await b.round();
    await a.round();

    expect((await a.book('a/3')).chapterIndex, 3);
  });

  test('書開著時另一台往後讀了、這台沒接：關掉後的那一輪接上', () async {
    await b.add('b/3', '第3本');
    await a.round();
    await b.round();
    await a.round();
    final hold = a.sync.openBook(await a.book('a/3'));
    await b.read('b/3', 3);
    await b.round();

    await a.round();
    await a.round();
    expect((await a.book('a/3')).chapterIndex, 1);

    hold.release();
    await a.round();
    expect((await a.book('a/3')).chapterIndex, 3);
  });

  test('同步的途中打開又關掉：之後的那一輪照樣接上', () async {
    await b.add('b/3', '第3本');
    await a.round();
    await b.round();
    await b.read('b/3', 3);
    await b.round();

    final book = await a.book('a/3');
    final round = a.round();
    final hold = a.sync.openBook(book);
    await round;
    hold.release();
    await a.round();

    expect((await a.book('a/3')).chapterIndex, 3);
  });

  test('雲端有、這台沒有的書，之後加進書架：接上進度', () async {
    await b.add('b/x', '只有另一台有', chapter: 3, time: 200);
    await b.round();
    await a.round();
    await a.round();

    await a.add('a/x', '只有另一台有');
    await a.round();

    expect((await a.book('a/x')).chapterIndex, 3);
  });

  test('目錄更新後章名才變成不只一章：沒再翻頁也要送出', () async {
    await a.round();
    await a.round();
    expect(cloud.files['progress.json'], isNot(contains('titleRepeats')));

    await a.db.chapterDao.replaceByBook(
      'a/3',
      _chapters('a/3', ['序', '第一章', '第二章', '第一章']),
    );
    await a.round();

    expect(
      'titleRepeats'.allMatches(cloud.files['progress.json']!),
      hasLength(1),
    );

    // 又換回不重複的目錄。
    await a.db.chapterDao.replaceByBook('a/3', _chapters('a/3', _toc));
    a.queries.askedTitles.clear();
    await a.round();
    expect(a.queries.askedTitles, ['a/3']);
  });

  test('雲端的檔不見了、換了同步空間：重新送上去', () async {
    await a.round();
    await a.round();
    cloud.files.clear();
    await a.round();
    expect(cloud.files, contains('progress.json'));

    cloud.files.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('sync.webdav.url', 'https://two.example/dav');
    await a.round();
    expect(cloud.files, contains('progress.json'));
  });
}
