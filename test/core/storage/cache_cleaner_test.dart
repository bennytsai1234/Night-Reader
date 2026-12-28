import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/app_cache.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/cache_cleaner.dart';
import 'package:night_reader/core/storage/storage_metrics.dart';
import 'package:night_reader/core/storage/temp_files.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/chapter_plan_disk_cache.dart';
import 'package:night_reader/features/reader/text_view/measure/metrics_disk_cache.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/path_providers.dart';
import '../../support/text_layout.dart';

final _blocks = ChapterBlocks(
  chapterIndex: 0,
  title: '第一章',
  displayText: '第一章\n\n正文',
  contentHash: 'content-0',
  blocks: const [
    ChapterBlock(
      key: BlockKey(chapterIndex: 0, blockIndex: 0),
      text: '第一章',
      charRange: ChapterTextRange(0, 3),
      sourceParagraphIndex: -1,
      isTitle: true,
    ),
    ChapterBlock(
      key: BlockKey(chapterIndex: 0, blockIndex: 1),
      text: '正文',
      charRange: ChapterTextRange(5, 7),
      sourceParagraphIndex: 0,
    ),
  ],
);

void main() {
  late Directory root;
  late Directory temp;
  late Directory support;
  late AppDatabase db;
  late BookDao books;
  late ChapterDao chapters;
  late ReaderChapterContentDao contents;
  var coverCacheCleared = 0;
  var openBook = false;
  var runningTransfer = false;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cache_cleaner_test');
    temp = Directory(p.join(root.path, 'temp'))..createSync(recursive: true);
    support = Directory(p.join(root.path, 'support'))
      ..createSync(recursive: true);
    Directory(p.join(root.path, 'docs')).createSync(recursive: true);
    PathProviderPlatform.instance = RootPaths(root.path);
    SharedPreferences.setMockInitialValues({'reader.font_size': '21'});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    books = BookDao(db);
    chapters = ChapterDao(db);
    contents = ReaderChapterContentDao(db);
    coverCacheCleared = 0;
    openBook = false;
    runningTransfer = false;
  });

  tearDown(() async {
    await db.close();
    await root.delete(recursive: true);
  });

  DateTime Function() clock = () =>
      DateTime.now().add(const Duration(hours: 1));

  CacheCleaner cleaner() => CacheCleaner(
    temporaryDir: () async => temp,
    supportDir: () async => support,
    clearCoverCache: () async => coverCacheCleared++,
    hasOpenBook: () => openBook,
    hasRunningTransfer: () => runningTransfer,
    // 測試剛寫的暫存檔不算「還在用」。
    now: () => clock(),
  );

  File writeCache(String path, {String content = 'cache'}) {
    final file = File(p.join(root.path, path))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    return file;
  }

  Future<void> seedBook() async {
    await books.upsert(
      Book(
        bookUrl: 'https://source.example/book',
        origin: 'https://source.example',
        name: '書名',
        isInBookshelf: true,
        charOffset: 42,
      ),
    );
    await chapters.insertChapters([
      BookChapter(
        url: 'https://source.example/book/1',
        title: '第一章',
        bookUrl: 'https://source.example/book',
        index: 0,
      ),
    ]);
    await contents.saveContent(
      contentKey: ReaderChapterContentDao.contentKey(
        origin: 'https://source.example',
        bookUrl: 'https://source.example/book',
        chapterUrl: 'https://source.example/book/1',
      ),
      origin: 'https://source.example',
      bookUrl: 'https://source.example/book',
      chapterUrl: 'https://source.example/book/1',
      chapterIndex: 0,
      content: '已下載的正文',
      updatedAt: 1,
    );
  }

  test('清掉封面、發現頁、排版與暫存；書架、進度、下載的正文、本地書與設定都還在', () async {
    await seedBook();
    final localBooks = await AppStoragePaths.localBooksDir(ensureExists: true);
    final original = File(p.join(localBooks.path, 'book.txt'))
      ..writeAsStringSync('本地書原檔');
    final asset = File(
      p.join(
        (await AppStoragePaths.bookAssetDir('book', ensureExists: true)).path,
        'cover.jpg',
      ),
    )..writeAsStringSync('封面');

    final cover = writeCache('temp/libCachedImageData/cover.jpg');
    final resource = writeCache('support/resource_cache/res.bin');
    final explore = writeCache('temp/explore/kinds');
    final metrics = writeCache('support/hybrid_metrics/book/style.bin');
    final plan = writeCache('support/hybrid_plans/build/book/style/1.json');
    final export = writeCache('temp/exports/backup.zip');
    final picker = writeCache('temp/file_picker/picked.txt');
    final draft = writeCache('temp/source_file_drafts/draft/1');
    final unzipped = writeCache('temp/source_files/ArchiveTemp/page');

    // 不會動的東西：下載好的安裝檔、系統播放封面、書源規則寫的零散檔、
    // 暫停中的工作、同步資料、AI 修改前的備份、字型、快取管理員的資料庫。
    final update = writeCache('temp/updates/night-reader.apk');
    final artwork = writeCache('temp/now_playing_art/cover.png');
    final ruleFile = writeCache('temp/source_files/0123456789.txt');
    final paused = writeCache('support/paused_work/search.json');
    final sync = writeCache('support/sync/base');
    final repairBackup = writeCache('support/ai_repair_backups/source.json');
    final font = writeCache('support/fonts/font.ttf');
    final cacheDb = writeCache('support/libCachedImageData.db');

    final usage = await cleaner().measure();
    expect(usage.bytes, greaterThan(0));
    expect(
      usage.categories,
      containsAll(['封面與圖片快取', '發現頁快取', '閱讀排版快取', '暫存檔']),
    );

    final result = await cleaner().clear();

    expect(coverCacheCleared, 1);
    expect(result.freedBytes, greaterThan(0));
    expect(result.failures, isEmpty);

    for (final file in [
      cover,
      explore,
      metrics,
      plan,
      export,
      picker,
      draft,
      unzipped,
    ]) {
      expect(file.existsSync(), isFalse, reason: file.path);
    }
    expect(
      Directory(p.join(temp.path, 'libCachedImageData')).existsSync(),
      isTrue,
    );
    expect(Directory(p.join(temp.path, 'explore')).existsSync(), isTrue);

    for (final file in [
      resource,
      update,
      artwork,
      ruleFile,
      paused,
      sync,
      repairBackup,
      font,
      cacheDb,
      original,
      asset,
    ]) {
      expect(file.existsSync(), isTrue, reason: file.path);
    }

    final book = await books.getByUrl('https://source.example/book');
    expect(book, isNotNull);
    expect(book!.charOffset, 42);
    expect(
      await chapters.getByBook('https://source.example/book'),
      hasLength(1),
    );
    expect(
      await contents.getContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: 'https://source.example',
          bookUrl: 'https://source.example/book',
          chapterUrl: 'https://source.example/book/1',
        ),
      ),
      '已下載的正文',
    );
    expect(
      (await SharedPreferences.getInstance()).getString('reader.font_size'),
      '21',
    );
  });

  test('清除後發現頁與閱讀排版快取照常重建', () async {
    writeCache('temp/explore/kinds');
    writeCache('support/hybrid_metrics/book/style.bin');
    writeCache('support/hybrid_plans/build/book/style/1.json');

    await cleaner().clear();

    final explore = await AppCache.get(cacheName: exploreCacheName);
    await explore.put('kind', '小說');
    expect(await explore.getAsString('kind'), '小說');

    const bookUrl = 'https://source.example/book';
    final style = styleOfSize(18);
    await MetricsDiskCache(baseDirectory: support).write(
      bookUrl: bookUrl,
      fingerprint: style,
      metrics: {
        const BlockKey(chapterIndex: 0, blockIndex: 0): BlockMetrics(
          height: 30,
          lineCount: 1,
        ),
      },
    );
    await ChapterPlanDiskCache(
      baseDirectory: support,
      buildSignature: 'build',
    ).write(bookUrl: bookUrl, fingerprint: style, blocks: _blocks);
    expect(
      await Directory(p.join(support.path, 'hybrid_metrics')).list().isEmpty,
      isFalse,
    );
    expect(
      await Directory(p.join(support.path, 'hybrid_plans')).list().isEmpty,
      isFalse,
    );
  });

  test('有書開著時留著閱讀排版快取，其他照清', () async {
    openBook = true;
    final metrics = writeCache('support/hybrid_metrics/book/style.bin');
    final plan = writeCache('support/hybrid_plans/build/book/style/1.json');
    final cover = writeCache('temp/libCachedImageData/cover.jpg');

    final usage = await cleaner().measure();
    expect(usage.categories, isNot(contains('閱讀排版快取')));

    await cleaner().clear();

    expect(metrics.existsSync(), isTrue);
    expect(plan.existsSync(), isTrue);
    expect(cover.existsSync(), isFalse);
  });

  test('十分鐘內動過的暫存檔留著：匯出寫到一半時清除不會刪掉它', () async {
    final export = writeCache('temp/exports/bookshelf.json');
    final old = writeCache('temp/share_plus/old.txt');
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
    final later = clock;
    addTearDown(() => clock = later);
    clock = DateTime.now;

    final usage = await cleaner().measure();
    expect(usage.bytes, old.lengthSync());
    expect(usage.categories, ['暫存檔']);
    final result = await cleaner().clear();

    expect(result.freedBytes, usage.bytes);
    expect(export.existsSync(), isTrue);
    expect(old.existsSync(), isFalse);
  });

  test('只有分享中的新檔時不列可清容量，過了十分鐘才列入', () async {
    final shared = writeCache('temp/share_plus/book.txt');
    final later = clock;
    addTearDown(() => clock = later);
    final created = shared.lastModifiedSync();
    clock = () => created.add(const Duration(minutes: 9));

    final usage = await cleaner().measure();
    expect(usage.bytes, 0);
    expect(usage.categories, isEmpty);
    expect((await cleaner().clear()).freedBytes, 0);
    expect(shared.existsSync(), isTrue);

    clock = () => created.add(const Duration(minutes: 11));
    final bytes = shared.lengthSync();
    expect((await cleaner().measure()).bytes, bytes);
    expect((await cleaner().clear()).freedBytes, bytes);
    expect(shared.existsSync(), isFalse);
  });

  test('舊資料夾內有新檔就整項排除，確認前又寫過的檔案也留著', () async {
    final old = writeCache('temp/file_picker/old/data');
    final sibling = writeCache('temp/file_picker/batch/old');
    final fresh = writeCache('temp/file_picker/batch/nested/new')
      ..setLastModifiedSync(clock());
    final changed = writeCache('temp/exports/changed.zip');
    final bytes = old.lengthSync();

    final usage = await cleaner().measure();
    expect(usage.bytes, bytes + changed.lengthSync());
    changed.setLastModifiedSync(clock());
    final result = await cleaner().clear();
    expect(result.freedBytes, bytes);
    expect(old.existsSync(), isFalse);
    for (final file in [sibling, fresh, changed]) {
      expect(file.existsSync(), isTrue, reason: file.path);
    }
  });

  test('清到一半開始下載或開書，還沒清的類別要重新判斷', () async {
    final files = [
      writeCache('temp/explore/kinds'),
      writeCache('support/hybrid_metrics/book/style.bin'),
      writeCache('temp/source_file_drafts/draft/1'),
      writeCache('temp/source_files/ArchiveTemp/page'),
    ];
    writeCache('temp/libCachedImageData/cover.jpg');
    final cache = CacheCleaner(
      clearCoverCache: () async {
        runningTransfer = true;
        openBook = true;
      },
      hasOpenBook: () => openBook,
      hasRunningTransfer: () => runningTransfer,
      now: clock,
    );
    await cache.clear();
    for (final file in files) {
      expect(file.existsSync(), isTrue, reason: file.path);
    }
    expect((await cache.measure()).bytes, 0);
  });

  test('指定的暫存路徑或上層是捷徑時不計入，也不沿著它清除', () async {
    final outside = writeCache('docs/ArchiveTemp/outside');
    for (final path in [
      'temp/exports',
      'temp/source_files',
      'temp/libCachedImageData',
      'support/hybrid_metrics',
    ]) {
      Link(p.join(root.path, path)).createSync(p.join(root.path, 'docs'));
    }
    final inside = writeCache('temp/file_picker/old.txt');
    Link(p.join(temp.path, 'file_picker', 'link')).createSync(outside.path);
    final bytes = inside.lengthSync();
    expect((await cleaner().measure()).bytes, bytes);
    expect((await cleaner().clear()).freedBytes, bytes);
    expect(coverCacheCleared, 0);
    expect(inside.existsSync(), isFalse);
    expect(outside.readAsStringSync(), 'cache');
  }, skip: Platform.isWindows);

  test('清完重新量大小時，快取目錄已換成捷徑也不算外部的檔案', () async {
    final old = writeCache('temp/libCachedImageData/old');
    final bytes = old.lengthSync();
    final outside = writeCache('docs/new', content: 'outside');
    final cache = CacheCleaner(
      clearCoverCache: () async {
        await old.parent.delete(recursive: true);
        await Link(old.parent.path).create(outside.parent.path);
      },
      hasOpenBook: () => false,
      hasRunningTransfer: () => false,
    );
    final result = await cache.clear();
    expect(result.freedBytes, bytes);
    expect(await StorageMetrics.directorySize(old.parent), 0);
    expect(outside.readAsStringSync(), 'outside');
  }, skip: Platform.isWindows);

  test('暫存根目錄被換成捷徑時，手動與啟動清理都不往下走', () async {
    final outside = writeCache('docs/exports/old');
    final image = writeCache('docs/libCachedImageData/old');
    await temp.delete();
    await Link(temp.path).create(p.join(root.path, 'docs'));

    expect((await cleaner().measure()).bytes, 0);
    expect((await cleaner().clear()).freedBytes, 0);
    await TempFiles.sweep(
      root: temp,
      now: clock().add(const Duration(days: 1)),
    );
    expect(coverCacheCleared, 0);
    expect(outside.existsSync(), isTrue);
    expect(image.existsSync(), isTrue);
  }, skip: Platform.isWindows);

  test('一處暫存刪不掉仍清其他目錄，回報失敗與真正釋出的大小', () async {
    final stuck = writeCache('temp/file_picker/picked.txt');
    final other = writeCache('temp/exports/old.zip', content: 'old');
    final bytes = other.lengthSync();
    Future<void> mode(String value) async {
      final result = await Process.run('chmod', [value, stuck.parent.path]);
      expect(result.exitCode, 0);
    }

    await mode('500');
    try {
      final result = await cleaner().clear();
      expect(result.failures, ['暫存檔']);
      expect(result.firstError, isA<FileSystemException>());
      expect(result.freedBytes, bytes);
      expect(stuck.existsSync(), isTrue);
      expect(other.existsSync(), isFalse);
    } finally {
      await mode('700');
    }
  }, skip: Platform.isWindows);

  test('背景工作或下載在跑時留著發現頁快取與書源試跑的暫存', () async {
    runningTransfer = true;
    final explore = writeCache('temp/explore/kinds');
    final draft = writeCache('temp/source_file_drafts/draft/1');
    final unzipped = writeCache('temp/source_files/ArchiveTemp/page');
    final export = writeCache('temp/exports/backup.zip');

    final usage = await cleaner().measure();
    expect(usage.categories, isNot(contains('發現頁快取')));
    expect(usage.bytes, export.lengthSync());

    await cleaner().clear();

    expect(explore.existsSync(), isTrue);
    expect(draft.existsSync(), isTrue);
    expect(unzipped.existsSync(), isTrue);
    expect(export.existsSync(), isFalse);
  });

  test('本地書同步還在用的暫存哪怕超過十分鐘也不計入與清除', () async {
    final novel = writeCache('temp/local_book_sync/upload_old.txt.gz');
    final comic = writeCache('temp/comic_sync/book/00000.cbz.part');
    await TempFiles.withLocalBookSync(() async {
      expect((await cleaner().measure()).bytes, 0);
      expect((await cleaner().clear()).freedBytes, 0);
      expect(comic.existsSync(), isTrue);
      expect(novel.existsSync(), isTrue);
    });

    final bytes = comic.lengthSync() + novel.lengthSync();
    expect((await cleaner().measure()).bytes, bytes);
    expect((await cleaner().clear()).freedBytes, bytes);
  });
}
