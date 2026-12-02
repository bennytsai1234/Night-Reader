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
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/chapter_plan_disk_cache.dart';
import 'package:night_reader/features/reader/text_view/measure/metrics_disk_cache.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(root, 'docs');

  @override
  Future<String?> getApplicationSupportPath() async => p.join(root, 'support');

  @override
  Future<String?> getTemporaryPath() async => p.join(root, 'temp');

  @override
  Future<String?> getApplicationCachePath() async => p.join(root, 'cache');
}

StyleFingerprint _style(double fontSize) => StyleFingerprint(
  contentWidth: 288,
  fontSize: fontSize,
  lineHeight: 1.5,
  letterSpacing: 0,
  paragraphSpacing: 1,
  textIndent: 2,
  bold: false,
  textScaleFactor: 1,
  fontFamilySignature: 'system',
  platformFontSignature: 'test',
);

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
    PathProviderPlatform.instance = _Paths(root.path);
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
    expect(usage.skipped, isEmpty);

    final result = await cleaner().clear();

    expect(coverCacheCleared, 1);
    expect(result.freedBytes, greaterThan(0));
    expect(result.failures, isEmpty);
    expect(result.cleared, containsAll(['封面與圖片快取', '發現頁快取', '閱讀排版快取', '暫存檔']));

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
    final style = _style(18);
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
    expect(usage.skipped, contains('閱讀排版快取'));

    final result = await cleaner().clear();

    expect(result.skipped, contains('閱讀排版快取'));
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

    await cleaner().clear();

    expect(export.existsSync(), isTrue);
    expect(old.existsSync(), isFalse);
  });

  test('背景工作或下載在跑時留著發現頁快取與書源試跑的暫存', () async {
    runningTransfer = true;
    final explore = writeCache('temp/explore/kinds');
    final draft = writeCache('temp/source_file_drafts/draft/1');
    final unzipped = writeCache('temp/source_files/ArchiveTemp/page');
    final export = writeCache('temp/exports/backup.zip');

    final usage = await cleaner().measure();
    expect(usage.skipped, contains('發現頁快取'));
    expect(usage.categories, isNot(contains('發現頁快取')));

    final result = await cleaner().clear();

    expect(result.skipped, contains('發現頁快取'));
    expect(explore.existsSync(), isTrue);
    expect(draft.existsSync(), isTrue);
    expect(unzipped.existsSync(), isTrue);
    expect(export.existsSync(), isFalse);
  });
}
