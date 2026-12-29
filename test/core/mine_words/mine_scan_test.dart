import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/local_book/epub_parser.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/mine_words/mine_scan.dart';
import 'package:night_reader/core/mine_words/mine_words.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_volumes.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ReaderChapterContentStore store;
  final book = Book(bookUrl: 'https://a.test/novel', origin: 'https://a.test');
  BookChapter chapter(int i) =>
      BookChapter(bookUrl: book.bookUrl, index: i, url: '/$i', title: '失憶');
  Future<void> save(Book book, BookChapter chapter, String text) async {
    expect(
      await store.saveRawContent(
        book: book,
        chapter: chapter,
        content: text,
        replaceStored: true,
        saveChapterMetadata: false,
      ),
      isTrue,
    );
  }

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    store = ReaderChapterContentStore(
      chapterDao: db.chapterDao,
      contentDao: db.readerChapterContentDao,
      now: () => DateTime(2026),
    );
  });
  tearDown(() => db.close());

  test('只比對本書本源已有的正文，繁簡與全半形相通，分卷、插圖和錯誤不算命中', () async {
    final toc = List.generate(6, (i) => chapter(i));
    toc.first.isVolume = true;
    toc.last.isVip = true;
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[1], '他失忆了Ａ1。');
    await save(book, toc[2], '風聲<img src="失憶">');
    await store.saveFailure(
      book: book,
      chapter: toc[3],
      message: '失憶',
      saveChapterMetadata: false,
    );
    await save(book.copyWith(origin: 'https://b.test'), toc[4], '失憶');
    expect(await MineScan(db).run(book, ['失憶了A１', '失憶了A１。']), (
      scanned: 2,
      total: 5,
      chapters: '1',
    ));
    expect(await MineScan(db).run(book, ['失憶']), (
      scanned: 2,
      total: 5,
      chapters: '1',
    ));
    expect(await MineScan(db).run(book, ['风声']), (
      scanned: 2,
      total: 5,
      chapters: '2',
    ));
  });

  test('英文不分大小寫，全形也一樣', () async {
    final toc = List.generate(3, (i) => chapter(i));
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[0], '這段有 abc 情節');
    await save(book, toc[1], '這段有 ＡＢＣ 情節');
    await save(book, toc[2], '沒有');
    expect((await MineScan(db).run(book, ['ABC']))!.chapters, '1–2');
    expect((await MineScan(db).run(book, ['ａbc']))!.chapters, '1–2');
  });

  test('章號和隱藏未讀章名時目錄寫的同一章，分卷不算', () async {
    final toc = List.generate(6, (i) => chapter(i));
    toc[0].isVolume = true;
    toc[3].isVolume = true;
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[4], '失憶');
    final number = (await MineScan(db).run(book, ['失憶']))!.chapters;
    expect(TocVolumes(toc).hiddenTitle(4, -1), '第 $number 章');
  });

  test('重新排序、同時同長度重抓、換源與失效的暫存，都照實際正文重算', () async {
    final a = chapter(0);
    final b = chapter(1);
    await db.chapterDao.insertChapters([a, b]);
    await save(book, a, '失憶');
    await save(book, b, '尋人');
    Future<MineResult?> scan(Book b) => MineScan(db).run(b, ['失憶']);
    expect((await scan(book))!.chapters, '1');
    final temp = await AppStoragePaths.temporaryDir();
    final file = Directory('${temp.path}/mine_words')
        .listSync()
        .whereType<File>()
        .single;
    expect(await file.readAsString(), isNot(contains('失憶')));
    await db.chapterDao.insertChapters([
      a.copyWith(index: 1),
      b.copyWith(index: 0),
    ]);
    expect((await scan(book))!.chapters, '2');
    await save(book, a, '尋人');
    expect((await scan(book))!.chapters, isEmpty);
    await file.writeAsString('{');
    await save(book, b, '失憶');
    expect((await scan(book))!.chapters, '1');
    expect((await scan(book.copyWith(origin: 'https://b.test')))!.scanned, 0);
    await store.deleteStoredContentForBook(book: book);
    expect((await scan(book))!.scanned, 0);
  });

  for (final ext in ['txt', 'epub']) {
    test('本地 $ext 還沒開過的章直接讀匯入的文字', () async {
      final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
      final file = File('${dir.path}/novel.$ext');
      final local = Book(bookUrl: 'local://${file.path}', charset: 'utf-8');
      await file.create();
      final body = ext == 'txt'
          ? file
          : File(await LocalBookService.epubTextPath(local));
      await body.create(recursive: true);
      final bytes = utf8.encode('走出迷霧');
      await body.writeAsBytes(bytes);
      await db.chapterDao.insertChapters([
        BookChapter(
          bookUrl: local.bookUrl,
          url: 'chapter',
          start: 0,
          end: bytes.length,
        ),
      ]);
      expect(await MineScan(db).run(local, ['迷雾']), (
        scanned: 1,
        total: 1,
        chapters: '1',
      ));
    });
  }

  test('接著上一輪只補讀換過的章，刪掉、改順序、新增與改範圍都照現在的', () async {
    final toc = List.generate(3, (i) => chapter(i));
    await db.chapterDao.insertChapters(toc);
    await save(book, toc[0], '失憶');
    MineSeen seen = const {};
    Future<MineResult?> next() async {
      final scan = MineScan(db, seen: seen);
      final result = await scan.run(book, ['失憶']);
      seen = scan.seen;
      return result;
    }

    expect(await next(), (scanned: 1, total: 3, chapters: '1'));
    // 沒換過的不重讀：同一輪記著的結果照用。
    seen = {
      '/0': (start: null, size: seen['/0']!.size, version: null, hit: false),
    };
    expect(await next(), (scanned: 1, total: 3, chapters: ''));
    await save(book, toc[0], '他失憶了');
    await save(book, toc[2], '也失憶');
    expect(await next(), (scanned: 2, total: 3, chapters: '1、3'));
    await db.chapterDao.replaceByBook(book.bookUrl, [
      for (final (i, c) in toc.reversed.indexed) c.copyWith(index: i),
    ]);
    await save(book, toc[1], '<img src="a">');
    expect(await next(), (scanned: 2, total: 3, chapters: '1、3'));
    await db.readerChapterContentDao.moveChapters(
      origin: book.origin,
      bookUrl: book.bookUrl,
      moved: {'/0': (url: '/new', index: 2)},
    );
    await db.chapterDao.replaceByBook(book.bookUrl, [
      toc[2].copyWith(index: 0),
      toc[0].copyWith(index: 1, url: '/new'),
    ]);
    expect(await next(), (scanned: 2, total: 2, chapters: '1–2'));
    await store.deleteStoredContentForBook(book: book);
    expect(await next(), (scanned: 0, total: 2, chapters: ''));
  });

  test('其他書下載一章，本地書只重看長度，不重讀已經另存的正文', () async {
    final counter = _ContentsRead();
    final library = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(counter),
    );
    addTearDown(library.close);
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    final file = File('${dir.path}/mixed.txt');
    await file.writeAsString('尋人失憶');
    final local = Book(
      bookUrl: 'local://${file.path}',
      charset: 'utf-8',
      fileFingerprint: 'a' * 64,
    );
    final first = BookChapter(
      bookUrl: local.bookUrl,
      url: 'a',
      start: 0,
      end: 6,
    );
    await library.chapterDao.insertChapters([
      first,
      BookChapter(
        bookUrl: local.bookUrl,
        url: 'b',
        index: 1,
        start: 6,
        end: 12,
      ),
    ]);
    final saved = ReaderChapterContentStore(
      chapterDao: library.chapterDao,
      contentDao: library.readerChapterContentDao,
    );
    await saved.saveRawContent(
      book: local,
      chapter: first,
      content: '尋人',
      saveChapterMetadata: false,
    );
    final scan = MineScan(library, settled: Duration.zero);
    expect((await scan.run(local, ['失憶']))!.chapters, '2');
    expect(counter.count, 1);
    counter.count = 0;
    final changed = scan.changes.first;
    await saved.saveRawContent(
      book: book,
      chapter: chapter(0),
      content: '另一本',
      saveChapterMetadata: false,
    );
    await changed;
    final again = MineScan(library, seen: scan.seen, settled: Duration.zero);
    expect((await again.run(local, ['失憶']))!.chapters, '2');
    expect(counter.count, 0);
  });

  test('本地書重新分章後，接著掃也照新的範圍讀', () async {
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    final file = File('${dir.path}/split.txt');
    await file.writeAsString('失憶尋人');
    final local = Book(bookUrl: 'local://${file.path}', charset: 'utf-8');
    BookChapter part(int start, int end) => BookChapter(
      bookUrl: local.bookUrl,
      url: 'chapter',
      start: start,
      end: end,
    );
    await db.chapterDao.insertChapters([part(0, 6)]);
    final first = MineScan(db);
    expect((await first.run(local, ['失憶']))!.chapters, '1');
    await db.chapterDao.insertChapters([part(6, 12)]);
    final second = MineScan(db, seen: first.seen);
    expect((await second.run(local, ['失憶']))!.chapters, isEmpty);
  });

  for (final ext in ['txt', 'epub']) {
    group('重開本地 $ext', () {
      late Book local;
      late File text;
      setUp(() async {
        // 前面的測試也在同一個暫存資料夾留了各自那本書的。
        final temp = await AppStoragePaths.temporaryDir();
        final cached = Directory('${temp.path}/mine_words');
        if (await cached.exists()) await cached.delete(recursive: true);
        final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
        final file = await File('${dir.path}/again.$ext').create();
        local = Book(
          bookUrl: 'local://${file.path}',
          charset: 'utf-8',
          fileFingerprint: 'a' * 64,
        );
        text = ext == 'txt'
            ? file
            : File(await LocalBookService.epubTextPath(local));
        await text.create(recursive: true);
        await text.writeAsString('失憶尋人');
        if (ext == 'epub') {
          writeChapterRanges(
            EpubParser.chaptersPathFor(text.path),
            EpubParser.textVersion,
            [(title: '一', start: 0, end: 6, isVolume: false)],
          );
        }
        await db.chapterDao.insertChapters([
          BookChapter(bookUrl: local.bookUrl, url: 'a', start: 0, end: 6),
        ]);
      });

      Future<String> scan({
        List<String> words = const ['失憶'],
        Book? book,
        Duration settled = Duration.zero,
      }) async {
        final result = await MineScan(
          db,
          settled: settled,
        ).run(book ?? local, words);
        return result!.chapters;
      }

      Future<File> cache() async =>
          Directory('${(await AppStoragePaths.temporaryDir()).path}/mine_words')
              .listSync()
              .whereType<File>()
              .single;

      /// 把存著的結果全換成 [value]：結果跟著變就是沿用了存著的。
      Future<void> tamper(Object? value) async {
        final file = await cache();
        final stored = jsonDecode(await file.readAsString()) as Map;
        await file.writeAsString(
          jsonEncode({
            ...stored,
            'results': {for (final key in stored['results'].keys) key: value},
          }),
        );
      }

      test('檔案沒換過就沿用上次的結果，不重讀', () async {
        expect(await scan(), '1');
        await tamper(false);
        expect(await scan(), isEmpty);
        expect(await scan(words: ['失憶', '失憶 ']), isEmpty);
        expect(await scan(words: ['尋人', '失憶']), '1');
      });

      test('剛匯入才開始掃，穩定後補讀一次就能沿用本頁的結果', () async {
        final first = MineScan(db, settled: const Duration(hours: 1));
        expect((await first.run(local, ['失憶']))!.chapters, '1');
        expect(first.seen['a']!.version, isNull);
        final stable = MineScan(db, seen: first.seen, settled: Duration.zero);
        expect((await stable.run(local, ['失憶']))!.chapters, '1');
        final read = stable.seen['a']!;
        expect(read.version, isNotNull);
        // 只改這一頁的結果。磁碟上的舊快取與檔案正文都仍然命中。
        final MineSeen page = {
          'a': (
            start: read.start,
            size: read.size,
            version: read.version,
            hit: false,
          ),
        };
        final again = MineScan(db, seen: page, settled: Duration.zero);
        expect((await again.run(local, ['失憶']))!.chapters, isEmpty);
        expect((await again.run(local, ['失憶', '尋人']))!.chapters, '1');
        expect(
          (await MineScan(
            db,
            seen: page,
            settled: const Duration(hours: 1),
          ).run(local, ['失憶']))!.chapters,
          '1',
        );
      }, skip: Platform.isWindows);

      test('同一頁補掃時換了等長的文字，不沿用原本的章號', () async {
        for (final settled in [Duration.zero, const Duration(hours: 1)]) {
          await text.writeAsString('失憶尋人');
          final first = MineScan(db, settled: settled);
          expect((await first.run(local, ['失憶']))!.chapters, '1');
          final replacement = File('${text.path}.next');
          await replacement.writeAsString('尋人失憶', flush: true);
          await replacement.rename(text.path);
          final next = MineScan(db, seen: first.seen, settled: settled);
          expect((await next.run(local, ['失憶']))!.chapters, isEmpty);
          expect(await scan(settled: settled), isEmpty);
        }
      });

      test('大小、時間、指紋都沒變，字換了就照新的', () async {
        expect(await scan(), '1');
        final modified = await text.lastModified();
        await text.writeAsString('尋人失憶');
        await text.setLastModified(modified);
        expect(await text.lastModified(), modified);
        expect(await scan(), isEmpty);
        expect(await scan(words: ['尋人']), '1');
      });

      test('檔案剛動過、沒有指紋、範圍或編碼換過，都重新讀', () async {
        expect(await scan(), '1');
        await tamper(false);
        expect(await scan(settled: const Duration(hours: 1)), '1');
        expect(await scan(), '1');
        await tamper(false);
        expect(await scan(book: local.copyWith(charset: 'gbk')), isNot('1'));
        expect(await scan(), '1');
        await tamper(false);
        final unknown = Book(bookUrl: local.bookUrl, charset: 'utf-8');
        expect(await scan(book: unknown), '1');
        expect(await scan(), '1');
        await tamper(true);
        await db.chapterDao.insertChapters([
          BookChapter(bookUrl: local.bookUrl, url: 'a', start: 6, end: 12),
        ]);
        expect(await scan(), isEmpty);
        if (ext == 'epub') {
          expect(await scan(words: ['尋人']), '1');
          await tamper(false);
          await File(EpubParser.chaptersPathFor(text.path)).delete();
          expect(await scan(words: ['尋人']), '1');
        }
      });

      test('存著的結果型別不對、寫法或字典換過、檔案壞掉，都重新比對', () async {
        for (final broken in ['true', 1, <Object>[], <String, Object>{}]) {
          expect(await scan(), '1');
          await tamper(broken);
          expect(await scan(), '1', reason: '$broken');
        }
        final file = await cache();
        for (final stored in [
          '[]',
          '{"words":1,"results":[]}',
          (await file.readAsString()).replaceFirst(
            RegExp('"words":"[0-9a-f]+"'),
            '"words":"old"',
          ),
        ]) {
          await file.writeAsString(stored);
          expect(await scan(), '1', reason: stored);
        }
      });
    });
  }

  test('開始讀取後才換掉文字檔，當次和重開都要讀到新檔', () async {
    const count = 300;
    final root = await AppStoragePaths.localBooksDir(ensureExists: true);
    final file = File('${root.path}/reading.txt');
    final next = File('${file.path}.next');
    final local = Book(
      bookUrl: 'local://${file.path}',
      charset: 'utf-8',
      fileFingerprint: 'b' * 64,
    );
    await file.writeAsString('失憶${'尋人' * (count - 1)}');
    await next.writeAsString('${'尋人' * (count - 1)}失憶', flush: true);
    await db.chapterDao.insertChapters([
      for (var i = 0; i < count; i++)
        BookChapter(
          bookUrl: local.bookUrl,
          index: i,
          url: '$i',
          start: i * 6,
          end: i * 6 + 6,
        ),
    ]);
    // 等檔案系統確認真的讀過才換。停用存取時間的磁碟無法觀察這個時機。
    final old = DateTime.utc(2000);
    await file.setLastAccessed(old);
    await file.readAsBytes();
    if (file.statSync().accessed.isAtSameMomentAs(old)) {
      markTestSkipped('這個磁碟不記錄讀取時間');
      return;
    }
    await file.setLastAccessed(old);
    var done = false;
    final scan = MineScan(db)
        .run(local, ['失憶'])
        .whenComplete(() => done = true);
    while (!done && file.statSync().accessed.isAtSameMomentAs(old)) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(done, isFalse);
    next.renameSync(file.path);
    expect((await scan)!.chapters, '$count');
    expect((await MineScan(db).run(local, ['失憶']))!.chapters, '$count');
  }, skip: Platform.isWindows);

  test('掃到一半換了檔，不把新舊兩份的章拼在一起', () async {
    const count = 600;
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    final file = File('${dir.path}/swap.txt');
    final local = Book(
      bookUrl: 'local://${file.path}',
      charset: 'utf-8',
      fileFingerprint: 'a' * 64,
    );
    String body(int hit) =>
        [for (var i = 0; i < count; i++) i == hit ? '失憶' : '尋人'].join();
    await file.writeAsString(body(0));
    await db.chapterDao.insertChapters([
      for (var i = 0; i < count; i++)
        BookChapter(
          bookUrl: local.bookUrl,
          index: i,
          url: '$i',
          start: i * 6,
          end: i * 6 + 6,
        ),
    ]);
    final random = Random(3);
    for (var round = 0; round < 8; round++) {
      final last = round.isOdd ? 0 : count - 1;
      final next = File('${file.path}.next');
      await next.writeAsString(body(last), flush: true);
      final scan = MineScan(db).run(local, ['失憶']);
      await Future<void>.delayed(
        Duration(milliseconds: 40 + random.nextInt(200)),
      );
      await next.rename(file.path);
      // 換在掃完之後時是舊的那一份，但不會兩章都有或都沒有。
      expect((await scan)!.chapters, isIn(['1', '$count']));
    }
  });

  test('一次比全部的雷點，和逐詞找的結果一樣', () {
    final random = Random(5);
    const letters = ['一', '二', 'a', ' ', '𠮶', '三'];
    String text(int most) => [
      for (var i = random.nextInt(most) + 1; i > 0; i--)
        letters[random.nextInt(letters.length)],
    ].join();
    for (var i = 0; i < 20000; i++) {
      final terms = {for (var k = random.nextInt(5) + 1; k > 0; k--) text(4)};
      final body = text(12);
      expect(
        MineWords.matcher(terms)(body),
        terms.any(body.contains),
        reason: '$terms ⟶ $body',
      );
    }
  });

  test('沒有雷點、漫畫、有聲書不掃描，取消不回傳結果', () async {
    expect(await MineScan(db).run(book, []), isNull);
    for (final kind in [BookSourceKind.comic, BookSourceKind.audio]) {
      expect(
        await MineScan(db).run(book.copyWith(type: kind.bookType), ['背叛']),
        isNull,
      );
    }
    final scan = MineScan(db);
    final pending = scan.run(book, ['背叛']);
    scan.cancel();
    expect(await pending, isNull);
  });
}

/// 只計實際取回的正文，查長度與章名不算。
class _ContentsRead extends QueryInterceptor {
  int count = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await executor.runSelect(statement, args);
    count += rows
        .where((r) => r.containsKey('contentKey') && r['content'] is String)
        .length;
    return rows;
  }
}
