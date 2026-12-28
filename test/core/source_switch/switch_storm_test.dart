import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart' show ApplyInterceptor, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/heavy.dart';
import '../../support/shuffled_database.dart';
import '../../test_helper.dart';

/// 兩個網站各自的目錄：章名一樣，乙站前面多一章，同一章的序號不同。
const _sites = {
  'a': ['第一章', '第二章', '第三章', '第四章', '第五章'],
  'b': ['序', '第一章', '第二章', '第三章', '第四章', '第五章', '第六章'],
};

/// 兩個網站都有的章。
const _shared = ['第一章', '第二章', '第三章', '第四章', '第五章'];

String _textOf(String site, String title) => '$site 站的$title：船在夜裡出港，霧從海上來。';

/// 一本網路書的下載、換源、閱讀、改資訊與移出同時發生，每次讀寫資料庫與抓網頁
/// 都隨機快慢；做完看書架、目錄、正文與下載佇列對不對。用來找還沒想到的情況，
/// 找到的另外寫成固定的測試。
void main() {
  NetworkTestBinding.ensureInitialized();

  final rounds = heavyTests ? 400 : 25;
  final shuffle = ShuffledDatabase(Random(0), pauseAfterCommit: false);
  late Random random;
  late AppDatabase db;
  late HttpServer server;
  late Directory root;
  late String base;

  setUpAll(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('nr_switch_storm');
    AppStoragePaths.useRoots((
      documents: p.join(root.path, 'docs'),
      support: p.join(root.path, 'support'),
      temporary: p.join(root.path, 'tmp'),
    ));
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(shuffle));
    registerDatabase(db);
    await NetworkService().init(ephemeral: true);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://${server.address.address}:${server.port}';
    server.listen((request) async {
      await Future<void>.delayed(Duration(milliseconds: random.nextInt(6)));
      final [site, _, page] = request.uri.pathSegments;
      final titles = _sites[site]!;
      request.response.headers.contentType = ContentType.html;
      request.response.write(
        page == 'book'
            ? [
                for (final (i, title) in titles.indexed)
                  '<a href="$i">$title</a>',
              ].join()
            : '<p>${_textOf(site, titles[int.parse(page)])}</p>',
      );
      await request.response.close();
    });
    for (final site in _sites.keys) {
      await db.bookSourceDao.upsert(
        BookSource.fromJson({
          'bookSourceName': '$site 站',
          'bookSourceUrl': '$base/$site',
          'ruleToc': {
            'chapterList': 'tag.a',
            'chapterName': 'text',
            'chapterUrl': 'href',
          },
          'ruleContent': {'content': 'tag.p@text'},
        }),
      );
    }
  });

  tearDownAll(() async {
    await server.close(force: true);
    await db.close();
    await GetIt.instance.reset();
    try {
      await root.delete(recursive: true);
    } on FileSystemException catch (_) {}
  });

  test('換源、下載、閱讀、改資訊與移出同時發生：書架上那一本完整，移出的不留東西', () async {
    for (var round = 0; round < rounds; round++) {
      final seed = testSeed + round;
      random = Random(seed);
      shuffle.random = random;
      final log = <String>[];
      try {
        // 排程每秒看一次還有沒有要下載的，這裡不真的等一秒。
        await runZoned(
          () => _storm(random, log, db, shuffle, '$base/%/$round/book'),
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, run) =>
                parent.createTimer(
                  zone,
                  duration == const Duration(seconds: 1)
                      ? const Duration(milliseconds: 3)
                      : duration,
                  run,
                ),
          ),
        );
      } catch (error, stack) {
        Error.throwWithStackTrace(
          TestFailure('種子 $seed：\n${log.join('\n')}\n$error'),
          stack,
        );
      } finally {
        shuffle.on = false;
      }
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}

/// [address] 是書的網址，`%` 換成網站。
Future<void> _storm(
  Random random,
  List<String> log,
  AppDatabase db,
  ShuffledDatabase shuffle,
  String address,
) async {
  final books = db.bookDao;
  final downloads = DownloadService();
  final storage = BookStorageService();
  final switcher = SourceSwitchService(
    operationQuiescer: downloads.quiesceForSourceSwitch,
    assetRetirer: BookCoverStorageService().handoffSourceSwitchAssets,
    keepShelfDownloaded: downloads.keepShelfBookDownloaded,
  );
  String urlOf(String site) => address.replaceFirst('%', site);
  String originOf(String site) =>
      Uri.parse(urlOf(site)).resolve('/$site').toString();
  String siteOf(Book book) => Uri.parse(book.bookUrl).pathSegments.first;

  // 開著的頁面照這個通知記得手上的書換到哪個網址。
  final moves = <String, String>{};
  final listening = AppEventBus().onName(AppEventBus.bookSwitched).listen((e) {
    final switched = e.data as BookSwitchedEvent;
    moves[switched.fromBookUrl] = switched.toBookUrl;
  });
  addTearDown(listening.cancel);
  String current(String url) {
    var now = url;
    for (final seen = {now}; moves[now] != null;) {
      if (!seen.add(now = moves[now]!)) break;
    }
    return now;
  }

  Future<void> add(String site, String intro) => db.transaction(() async {
    await books.upsert(
      Book(
        bookUrl: urlOf(site),
        tocUrl: urlOf(site),
        origin: originOf(site),
        originName: '$site 站',
        name: '夜航',
        author: '某人',
        customIntro: intro,
        isInBookshelf: true,
        durChapterTitle: _sites[site]!.first,
        totalChapterNum: _sites[site]!.length,
        syncTime: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    await db.chapterDao.insertChapters([
      for (final (i, title) in _sites[site]!.indexed)
        BookChapter(
          url: Uri.parse(urlOf(site)).resolve('$i').toString(),
          title: title,
          bookUrl: urlOf(site),
          index: i,
        ),
    ]);
  });

  final from = _sites.keys.elementAt(random.nextInt(2));
  final to = from == 'a' ? 'b' : 'a';
  final url = urlOf(from);
  await add(from, '原本的');
  final ready = random.nextBool() ? random.nextInt(_sites[from]!.length) : 0;
  for (final chapter in (await db.chapterDao.getByBook(url)).take(ready)) {
    await db.readerChapterContentDao.saveContent(
      contentKey: ReaderChapterContentDao.contentKey(
        origin: originOf(from),
        bookUrl: url,
        chapterUrl: chapter.url,
      ),
      origin: originOf(from),
      bookUrl: url,
      chapterUrl: chapter.url,
      chapterIndex: chapter.index,
      content: _textOf(from, chapter.title),
      updatedAt: 1,
    );
  }
  log.add('書架上有 $from 站的，下載好 $ready 章');

  var onShelf = true;
  var intro = '原本的';
  String? read;
  final marks = <String>[];
  // 讀者停下或刪掉過下載：不要求自己下載完。
  var touchedQueue = false;

  Future<void> change(FutureOr<void> Function(Book book) write) =>
      db.transaction(() async {
        final book = await books.getByUrl(current(url));
        if (book != null) await write(book);
      });

  final jobs = <Future<void> Function()>[
    () => downloads.keepShelfBookDownloaded(url),
  ];
  for (var n = random.nextInt(3); n > 0; n--) {
    log.add('換到 $to 站');
    jobs.add(() async {
      final book = await books.getByUrl(url);
      if (book == null) return;
      try {
        final prepared = await switcher.prepareSwitch(
          book,
          SearchBook(
            bookUrl: urlOf(to),
            tocUrl: urlOf(to),
            name: '夜航',
            author: '某人',
            origin: originOf(to),
            originName: '$to 站',
          ),
        );
        await switcher.commitSwitch(book, prepared);
        log.add('換好了');
      } on SourceException catch (e) {
        log.add('沒換：${e.message}');
      }
    });
  }
  if (random.nextInt(3) > 0) {
    final titles = [
      for (var n = random.nextInt(3); n >= 0; n--)
        _shared[random.nextInt(_shared.length)],
    ];
    log.add('讀 $titles');
    jobs.add(() async {
      for (final title in titles) {
        await shuffle.pause();
        await change((book) async {
          final index = _sites[siteOf(book)]!.indexOf(title);
          await books.updateProgress(book.bookUrl, index, title, 3);
          read = title;
        });
      }
    });
  }
  if (random.nextBool()) {
    final text = '改的${random.nextInt(1000)}';
    log.add('改簡介 $text');
    jobs.add(
      () => change((book) async {
        await books.writeFields(book, BooksCompanion(customIntro: Value(text)));
        intro = text;
      }),
    );
  }
  if (random.nextBool()) {
    final title = _shared[random.nextInt(_shared.length)];
    log.add('在$title加書籤');
    jobs.add(
      () => change((book) async {
        await db.bookmarkDao.add(
          Bookmark(
            id: 0,
            bookName: '夜航',
            bookAuthor: '某人',
            chapterIndex: _sites[siteOf(book)]!.indexOf(title),
            chapterTitle: title,
            excerpt: title,
          ),
        );
        marks.add(title);
      }),
    );
  }
  if (random.nextInt(3) == 0) {
    final again = random.nextBool();
    log.add(again ? '移出又加回' : '移出');
    jobs.add(() async {
      await storage.removeFromShelf(() => current(url));
      onShelf = false;
      intro = '';
      read = null;
      if (!again) return;
      await shuffle.pause();
      moves.clear();
      await add(from, '加回的');
      onShelf = true;
      intro = '加回的';
      unawaited(downloads.keepShelfBookDownloaded(url));
    });
  }
  switch (random.nextInt(5)) {
    case 0:
      log.add('從佇列刪掉');
      touchedQueue = true;
      jobs.add(() async => downloads.removeTask(current(url)));
    case 1:
      log.add('暫停再繼續');
      jobs.add(() async {
        final pausing = downloads.pauseTask(current(url));
        await shuffle.pause();
        await shuffle.pause();
        await Future.wait([pausing, downloads.resumeTask(current(url))]);
      });
  }
  final delays = [for (final _ in jobs) random.nextInt(60)];
  log.add('先後 $delays');

  shuffle.on = true;
  final running = {for (var i = 0; i < jobs.length; i++) i};
  await Future.wait([
    for (final (i, job) in jobs.indexed)
      Future<void>.delayed(
        Duration(milliseconds: delays[i]),
        job,
      ).whenComplete(() => running.remove(i)),
  ]).timeout(
    const Duration(seconds: 20),
    onTimeout: () => fail('卡住了，還沒做完的是第 $running 件'),
  );

  Future<void> idle() async {
    final clock = Stopwatch()..start();
    for (var quiet = 0; quiet < 10; quiet++) {
      if (clock.elapsed > const Duration(seconds: 20)) {
        fail('下載停不下來：${[for (final t in downloads.tasks) t.toJson()]}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 3));
      if (downloads.isDownloading || downloads.activeTaskUrls.isNotEmpty) {
        quiet = 0;
      }
    }
  }

  await idle();
  shuffle.on = false;

  final stored = await books.getAll();
  final contents = await db.select(db.readerChapterContents).get();
  final toc = await db.select(db.chapters).get();
  final queued = {
    for (final task in await db.downloadDao.getAll()) task.bookUrl,
    for (final task in downloads.tasks) task.bookUrl,
  };
  expect(
    [for (final task in downloads.tasks) task.bookUrl],
    unorderedEquals({for (final task in downloads.tasks) task.bookUrl}),
    reason: '同一本書只有一個下載任務',
  );
  if (!onShelf) {
    expect(stored, isEmpty, reason: '移出了');
    expect(toc, isEmpty, reason: '移出的目錄');
    expect(contents, isEmpty, reason: '移出的正文');
    expect(queued, isEmpty, reason: '移出的下載');
  } else {
    expect(stored, hasLength(1), reason: '書架上那一本');
    final book = stored.single;
    final site = siteOf(book);
    final titles = _sites[site]!;
    log.add('最後是 $site 站');
    expect(book.isInBookshelf, isTrue);
    expect(book.origin, originOf(site));
    expect(book.customIntro, intro, reason: '簡介');
    if (read case final title?) {
      expect(book.durChapterTitle, title, reason: '讀到的章');
      expect(book.chapterIndex, titles.indexOf(title), reason: '讀到的章');
    }
    expect(
      [for (final c in toc..sort((a, b) => a.index - b.index)) c.title],
      titles,
      reason: '目錄',
    );
    expect({for (final c in toc) c.bookUrl}, {book.bookUrl}, reason: '目錄');
    expect(queued.difference({book.bookUrl}), isEmpty, reason: '下載佇列');
    for (final content in contents) {
      expect(content.bookUrl, book.bookUrl, reason: '正文屬於現在這一本');
      expect(content.origin, book.origin, reason: '正文屬於現在這一本');
    }
    if (touchedQueue) {
      await downloads.addDownloadTask(
        book,
        await db.chapterDao.getByBook(book.bookUrl),
      );
    }
    // 換好、放行之後才排的下載要先查資料庫，剛才可能還沒開始：等到齊了為止。
    final whole = {for (final c in toc) c.url: _textOf(site, c.title)};
    final clock = Stopwatch()..start();
    Map<String, String?> saved;
    do {
      await idle();
      saved = {
        for (final c in await db.select(db.readerChapterContents).get())
          c.chapterUrl: c.content?.trim(),
      };
    } while (saved.length < whole.length &&
        clock.elapsed < const Duration(seconds: 5));
    expect(saved, whole, reason: '整本都下載好，內容是這個站的');
  }
  final saved = await db.bookmarkDao.getAll();
  expect([for (final mark in saved) mark.chapterTitle], marks, reason: '書籤');
  // 沒移出過的書，書籤的章跟著換到現在的站。
  if (intro != '' && intro != '加回的') {
    final titles = _sites[siteOf(stored.single)]!;
    for (final mark in saved) {
      expect(titles[mark.chapterIndex], mark.chapterTitle, reason: '書籤的章');
    }
  }

  downloads.tasks.clear();
  for (final table in db.allTables) {
    if (table != db.bookSources) await db.delete(table).go();
  }
}
