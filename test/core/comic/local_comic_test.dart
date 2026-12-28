import 'dart:async';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/comic/local_comic_library.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:path/path.dart' as p;

import '../../features/comic_reader/comic_test_pages.dart';
import '../../support/held_discard.dart';

Future<R> _direct<R>(FutureOr<R> Function() work) async => work();

void main() {
  late Directory root;
  late Directory picked;

  setUp(() {
    root = Directory.systemTemp.createTempSync('local_comic_');
    AppStoragePaths.useRoots((
      documents: p.join(root.path, 'docs'),
      support: p.join(root.path, 'support'),
      temporary: p.join(root.path, 'tmp'),
    ));
    picked = Directory(p.join(root.path, 'picked', '夜行'))
      ..createSync(recursive: true);
  });
  tearDown(() => root.deleteSync(recursive: true));

  void imageFolder(String name, List<int> heights) {
    final dir = Directory(p.join(picked.path, name))..createSync();
    for (final (i, h) in heights.indexed) {
      File(p.join(dir.path, '${i + 1}.png'))
          .writeAsBytesSync(stripedPng(4, h, 0x112233, 0x445566));
    }
  }

  void cbz(String name, List<int> heights) {
    final archive = Archive();
    for (final (i, h) in heights.indexed) {
      archive.add(
        ArchiveFile.bytes(
          'p${i + 1}.png',
          stripedPng(4, h, 0x112233, 0x445566),
        ),
      );
    }
    File(p.join(picked.path, name))
        .writeAsBytesSync(ZipEncoder().encode(archive));
  }

  test('作品資料夾：CBZ 與圖片資料夾各是一話，照名稱自然排序', () {
    cbz('第10話.cbz', [4]);
    imageFolder('第2話', [5, 6]);
    imageFolder('空資料夾', []);
    File(p.join(picked.path, '說明.txt')).writeAsStringSync('x');
    expect(LocalComicLibrary.discover(picked.path).map((s) => s.title), [
      '第2話',
      '第10話',
    ]);
  });

  test('資料夾直接放圖時整個資料夾是一話', () {
    File(p.join(picked.path, '1.png')).writeAsBytesSync(stripedPng(4, 4, 0, 0));
    expect(LocalComicLibrary.discover(picked.path).map((s) => s.title), ['夜行']);
  });

  test('沒有副檔名的圖照內容認（同 Mihon）：資料夾裡的圖與直接放的圖都算', () {
    final chapter = Directory(p.join(picked.path, '第1話'))..createSync();
    File(p.join(chapter.path, '001')).writeAsBytesSync(stripedPng(4, 4, 0, 0));
    final notes = Directory(p.join(picked.path, '只有說明'))..createSync();
    File(p.join(notes.path, 'README')).writeAsStringSync('x');
    expect(LocalComicLibrary.discover(picked.path).map((s) => s.title), [
      '第1話',
    ]);

    // JPEG 的寬高常在檔頭 64 個位元組之後（前面是 EXIF 這類資料）。
    final jpeg = Directory(p.join(picked.path, '第2話'))..createSync();
    File(p.join(jpeg.path, '001')).writeAsBytesSync([
      0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0xA0, //
      ...List.filled(0xA0, 0),
    ]);
    expect(LocalComicLibrary.discover(picked.path).map((s) => s.title), [
      '第1話',
      '第2話',
    ]);

    final loose = Directory(p.join(root.path, 'picked', '散圖'))..createSync();
    File(p.join(loose.path, '002')).writeAsBytesSync(stripedPng(4, 4, 0, 0));
    expect(LocalComicLibrary.discover(loose.path).map((s) => s.title), ['散圖']);
  });

  test('章指紋只看圖：同樣的圖放在 CBZ 或資料夾都一樣', () {
    imageFolder('第1話', [5, 6]);
    cbz('第1話.cbz', [5, 6]);
    cbz('第2話.cbz', [5, 7]);
    final folder = LocalComicLibrary.fingerprintOf(p.join(picked.path, '第1話'));
    expect(
      LocalComicLibrary.fingerprintOf(p.join(picked.path, '第1話.cbz')),
      folder,
    );
    expect(
      LocalComicLibrary.fingerprintOf(p.join(picked.path, '第2話.cbz')),
      isNot(folder),
    );
  });

  test('散圖跨過讀取區塊，章指紋和 CBZ 一致，打包後原圖不變', () async {
    final data = [
      ...stripedPng(8, 8, 1, 1),
      for (var i = 0; i < 150000; i++) (i * 31 + i ~/ 8) & 255,
    ];
    final original = File(p.join(picked.path, '1.png'))..writeAsBytesSync(data);
    final zip = File(p.join(root.path, '第1話.cbz'))
      ..writeAsBytesSync(
        ZipEncoder().encode(
          Archive()..add(
            ArchiveFile.bytes('1.png', data)
              ..compression = CompressionType.none,
          ),
        ),
      );
    final fingerprint = LocalComicLibrary.fingerprintOf(zip.path);
    final dest = p.join(root.path, 'library');
    final source = LocalComicLibrary.discover(picked.path).single;
    final stored = LocalComicLibrary.store(source, dest)!;
    expect(stored.fingerprint, fingerprint);
    final saved = await ComicChapterFiles.open(p.join(dest, stored.fileName));
    expect(await saved.read('1.png'), data);
    expect(original.readAsBytesSync(), data);
  });

  test('散圖辨識先檢查一話的大小，打包連章節資訊也算，失敗不留半檔', () {
    imageFolder('第3話', [5, 7]);
    final source = LocalComicLibrary.discover(picked.path).single;
    final dir = Directory(source.path);
    final originals = {
      for (final file in dir.listSync().whereType<File>())
        file: file.readAsBytesSync(),
    };
    final size = originals.values.fold(0, (sum, bytes) => sum + bytes.length);
    final dest = Directory(p.join(root.path, 'library'))..createSync();
    final refused = throwsA(
      isA<ArchiveLimitException>().having(
        (e) => e.message,
        'message',
        contains('第3話'),
      ),
    );
    expect(
      () => LocalComicLibrary.fingerprintOf(
        source.path,
        limits: ArchiveLimit(maxTotalBytes: size - 1, maxEntryBytes: 1024),
      ),
      refused,
    );
    for (final limits in [
      const ArchiveLimit(
        maxTotalBytes: 1024,
        maxEntryBytes: 1024,
        maxEntries: 2,
      ),
      // 單張與產生的章節資訊都合格，加在一起才超過。
      ArchiveLimit(maxTotalBytes: size + 150, maxEntryBytes: 1024),
    ]) {
      expect(
        () => LocalComicLibrary.store(source, dest.path, limits: limits),
        refused,
      );
      expect(dest.listSync(), isEmpty);
      for (final entry in originals.entries) {
        expect(entry.key.readAsBytesSync(), entry.value);
      }
    }
  });

  group('LocalComicService', () {
    late AppDatabase db;
    late LocalComicService service;

    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      service = LocalComicService(
        bookDao: BookDao(db),
        chapterDao: ChapterDao(db),
        run: _direct,
      );
    });
    tearDown(() => db.close());

    test('匯入作品資料夾：一本漫畫、每話一個 CBZ、讀得到圖', () async {
      imageFolder('第1話', [5, 6]);
      cbz('第2話.cbz', [7]);
      final progress = <int>[];
      final book = await service.importPath(
        picked.path,
        onProgress: (done, _) => progress.add(done),
      );

      expect(book, isNotNull);
      expect(book!.name, '夜行');
      expect(book.bookKind, BookSourceKind.comic);
      expect(book.isLocal, isTrue);
      expect(progress, [1, 2]);
      final chapters = await ChapterDao(db).getByBook(book.bookUrl);
      expect(chapters.map((c) => c.title), ['第1話', '第2話']);
      expect(book.fileFingerprint, chapters.first.url);
      final first = LocalComicService.chapterPathOf(book, chapters.first)!;
      expect(
        (await ComicChapterFiles.open(first)).pages.map((page) => page.height),
        [5, 6],
      );
    });

    test('章指紋格式不對時當成讀不到，不拼出書的資料夾外的路徑', () async {
      imageFolder('第1話', [5]);
      final book = await service.importPath(picked.path);
      final chapter = (await ChapterDao(db).getByBook(book!.bookUrl)).single;

      expect(
        LocalComicService.chapterPathOf(book, chapter.copyWith(url: '../../壞')),
        isNull,
      );
      expect(
        LocalComicService.chapterPathOf(book, chapter.copyWith(url: 'a' * 63)),
        isNull,
      );
      expect(
        LocalComicService.chapterPathOf(book, chapter.copyWith(url: 'A' * 64)),
        isNull,
      );
    });

    test('之後補上新的一話：併進同一本，已有的話不重複存', () async {
      imageFolder('第1話', [5]);
      final first = await service.importPath(picked.path);
      imageFolder('第2話', [6]);
      final again = await service.importPath(picked.path);

      expect(again!.bookUrl, first!.bookUrl);
      final chapters = await ChapterDao(db).getByBook(first.bookUrl);
      expect(chapters.map((c) => c.title), ['第1話', '第2話']);
      expect((await BookDao(db).getInBookshelf()), hasLength(1));
      expect(
        Directory(p.join(first.bookUrl.replaceFirst('local://', '')))
            .listSync()
            .whereType<File>()
            .length,
        2,
      );
    });

    test('補進更前面的一話：讀到的那一話與第幾張不變', () async {
      imageFolder('第2話', [6]);
      imageFolder('第3話', [7]);
      final first = await service.importPath(picked.path);
      await BookDao(db).updateProgress(first!.bookUrl, 1, '第3話', 4);
      imageFolder('第1話', [5]);
      final again = await service.importPath(picked.path);

      final book = (await BookDao(db).getByUrl(again!.bookUrl))!;
      final chapters = await ChapterDao(db).getByBook(book.bookUrl);
      expect(chapters.map((c) => c.title), ['第1話', '第2話', '第3話']);
      expect(chapters[book.chapterIndex].title, '第3話');
      expect(book.charOffset, 4);
    });

    test('同一話補上漏掉的頁重新匯入：換成新的那份，不並存', () async {
      imageFolder('第2話', [7]);
      // 舊版匯入時漏了沒有副檔名的圖：這一話只有一張有副檔名的。
      final chapter = Directory(p.join(picked.path, '第1話'))..createSync();
      File(p.join(chapter.path, '002.png'))
          .writeAsBytesSync(stripedPng(4, 6, 0x112233, 0x445566));
      final first = await service.importPath(picked.path);

      File(p.join(chapter.path, '001'))
          .writeAsBytesSync(stripedPng(4, 5, 0x112233, 0x445566));
      final again = await service.importPath(picked.path);

      expect(again!.bookUrl, first!.bookUrl);
      final chapters = await ChapterDao(db).getByBook(first.bookUrl);
      expect(chapters.map((c) => c.title), ['第1話', '第2話']);
      // 書的資料夾裡只剩兩話的兩個 CBZ，舊的缺頁那份刪掉了。
      expect(
        Directory(first.bookUrl.replaceFirst('local://', ''))
            .listSync()
            .whereType<File>(),
        hasLength(2),
      );
      final pages = await ComicChapterFiles.open(
        LocalComicService.chapterPathOf(first, chapters.first)!,
      );
      expect(pages.pages.map((page) => page.height), [5, 6]);
    });

    test('換掉正在讀的那一話時，進度留在同一話', () async {
      imageFolder('第1話', [5]);
      imageFolder('第2話', [6]);
      final first = await service.importPath(picked.path);
      await BookDao(db).updateProgress(first!.bookUrl, 0, '第1話', 0);

      File(p.join(picked.path, '第1話', '2.png'))
          .writeAsBytesSync(stripedPng(4, 7, 0x112233, 0x445566));
      await service.importPath(picked.path);

      final book = (await BookDao(db).getByUrl(first.bookUrl))!;
      final chapters = await ChapterDao(db).getByBook(book.bookUrl);
      expect(chapters[book.chapterIndex].title, '第1話');
    });

    test('同步下載的章不照章名換掉同名的一話', () async {
      imageFolder('番外', [5]);
      final first = await service.importPath(picked.path);
      final printA = (await ChapterDao(db).getByBook(first!.bookUrl))
          .single
          .url;

      // 雲端這本的另一話也叫「番外」、內容不同：下載下來要新增，不是換掉
      // 舊的那一話（同步的章名可以重複）。
      final staging = Directory(p.join(root.path, 'staging'))..createSync();
      final archive = Archive()
        ..add(
          ArchiveFile.bytes('p1.png', stripedPng(4, 9, 0x112233, 0x445566)),
        );
      File(p.join(staging.path, '00001.cbz'))
          .writeAsBytesSync(ZipEncoder().encode(archive));
      final printB = LocalComicLibrary.fingerprintOf(
        p.join(staging.path, '00001.cbz'),
      );
      await service.importPath(
        staging.path,
        name: first.name,
        related: {printA},
        titles: {printB: '番外'},
        fingerprint: printA,
      );

      final chapters = await ChapterDao(db).getByBook(first.bookUrl);
      expect(chapters.map((c) => c.title), ['番外', '番外']);
      expect(chapters.map((c) => c.url), containsAll([printA, printB]));
    });

    /// 存第 [failAt] 話時出錯（手機空間滿了）。
    LocalComicService failing(int failAt) {
      var stored = 0;
      return LocalComicService(
        bookDao: BookDao(db),
        chapterDao: ChapterDao(db),
        run: <R>(work) async {
          final result = await work();
          if (result is LocalComicChapter && ++stored == failAt) {
            throw const FileSystemException('No space left on device');
          }
          return result;
        },
      );
    }

    test('新的一本存到一半失敗：不留下存好的話，再匯入一次是同一個名字', () async {
      imageFolder('第1話', [5]);
      imageFolder('第2話', [6]);
      await expectLater(
        failing(2).importPath(picked.path),
        throwsA(isA<FileSystemException>()),
      );
      final library = await AppStoragePaths.localBooksDir();
      expect(library.listSync(), isEmpty);

      final book = (await service.importPath(picked.path))!;

      expect(p.basename(book.bookUrl), '夜行');
    });

    test('併進書架上那本時存到一半失敗：書照舊，多存的話不留', () async {
      imageFolder('第1話', [5]);
      final book = (await service.importPath(picked.path))!;
      final folder = Directory(book.bookUrl.replaceFirst('local://', ''));
      final before = [for (final file in folder.listSync()) file.path];
      imageFolder('第2話', [6]);
      imageFolder('第3話', [7]);

      await expectLater(
        failing(2).importPath(picked.path),
        throwsA(isA<FileSystemException>()),
      );

      expect([for (final file in folder.listSync()) file.path], before);
      expect(await ChapterDao(db).getByBook(book.bookUrl), hasLength(1));
    });

    test('同一個資料夾同時匯入兩次：書架上只有一本', () async {
      imageFolder('第1話', [5]);

      await Future.wait([
        service.importPath(picked.path),
        service.importPath(picked.path),
      ]);

      expect(await BookDao(db).getInBookshelf(), hasLength(1));
    });

    test('單一個 CBZ 是只有一話的書；沒有圖的不匯入', () async {
      cbz('短篇.cbz', [5]);
      final book = await service.importPath(p.join(picked.path, '短篇.cbz'));
      expect(book!.name, '短篇');
      expect(await ChapterDao(db).getByBook(book.bookUrl), hasLength(1));

      final empty = Directory(p.join(root.path, '空的'))..createSync();
      expect(await service.importPath(empty.path), isNull);
    });

    /// 重新匯入，第一話存好、後面還在存的時候先做 [work]。
    Future<Book?> importAgain(Future<void> Function() work) {
      Future<void>? pending;
      var done = false;
      return LocalComicService(
        bookDao: BookDao(db),
        chapterDao: ChapterDao(db),
        run: <R>(job) async {
          await pending;
          pending = null;
          return job();
        },
      ).importPath(
        picked.path,
        onProgress: (_, _) {
          if (done) return;
          done = true;
          pending = work();
        },
      );
    }

    test('重新匯入的途中同步套用了另一台的進度：照最新的進度對到新目錄', () async {
      imageFolder('第2話', [6]);
      imageFolder('第3話', [7]);
      final first = (await service.importPath(picked.path))!;
      imageFolder('第1話', [5]);
      imageFolder('第4話', [8]);

      await importAgain(
        () => BookDao(db).applySyncedProgress(
          first.bookUrl,
          chapterIndex: 1,
          chapterTitle: '第3話',
          charOffset: 4,
          time: 9000,
        ),
      );

      final book = (await BookDao(db).getByUrl(first.bookUrl))!;
      final chapters = await ChapterDao(db).getByBook(first.bookUrl);
      expect(chapters.map((c) => c.title), ['第1話', '第2話', '第3話', '第4話']);
      expect(chapters[book.chapterIndex].title, '第3話');
      expect(book.durChapterTitle, '第3話');
      expect(book.charOffset, 4);
      expect(book.progressTime, 9000);
      expect(book.totalChapterNum, 4);
    });

    test('正在移出、還沒從書架拿掉時又匯入：等移完再加入，書與每一話都在', () async {
      imageFolder('第1話', [5]);
      final old = (await service.importPath(picked.path))!;

      final book = (await duringDiscard(
        db,
        old,
        () => service.importPath(picked.path),
      ))!;

      expect((await BookDao(db).getAll()).single.bookUrl, book.bookUrl);
      final chapters = await ChapterDao(db).getByBook(book.bookUrl);
      expect(
        File(LocalComicService.chapterPathOf(book, chapters.single)!)
            .existsSync(),
        isTrue,
      );
    });

    test('重新匯入的途中書被移出書架：不加回來，存好的話也不留', () async {
      imageFolder('第1話', [5]);
      final first = (await service.importPath(picked.path))!;
      imageFolder('第2話', [6]);
      imageFolder('第3話', [7]);

      await expectLater(
        importAgain(
          () async => BookStorageService(
            bookDao: BookDao(db),
            chapterDao: ChapterDao(db),
          ).discardBook((await BookDao(db).getByUrl(first.bookUrl))!),
        ),
        throwsA(predicate((Object error) => error.toString() == '書已移出書架')),
      );

      expect(await BookDao(db).getAll(), isEmpty);
      expect(await ChapterDao(db).getByBook(first.bookUrl), isEmpty);
      expect(
        Directory(first.bookUrl.replaceFirst('local://', '')).existsSync(),
        isFalse,
      );
    });
  });
}
