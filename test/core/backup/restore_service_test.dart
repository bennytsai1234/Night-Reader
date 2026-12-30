import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor, TransactionExecutor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/diagnostics/crash_trail.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/cookie_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlights.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/models/source/source_cache_keys.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/archive_fixtures.dart';
import '../../support/settle_io.dart';

/// 書源一寫進資料庫就執行一次 [run]，下一個檔還沒開始讀。
class _AfterSourceInsert extends QueryInterceptor {
  void Function()? run;

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final id = await executor.runInsert(statement, args);
    if (statement.contains('INTO "book_sources"')) {
      final callback = run;
      run = null;
      callback?.call();
    }
    return id;
  }
}

/// 正文剛還原好、下一個檔還沒開始讀時執行一次 [run]。
class _AfterContentCommit extends QueryInterceptor {
  Future<void> Function()? run;
  bool _wrote = false;

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (run != null && statement.contains('INTO "reader_chapter_contents"')) {
      _wrote = true;
    }
    return executor.runInsert(statement, args);
  }

  @override
  Future<void> commitTransaction(TransactionExecutor inner) async {
    await super.commitTransaction(inner);
    if (!_wrote) return;
    _wrote = false;
    final callback = run;
    run = null;
    await callback?.call();
  }
}

/// 備份檔裡一章下載好的正文；沒給 [bookUrl] 時是 `[origin]/b`。
Map<String, Object> _downloaded(
  String origin,
  String content, {
  String? bookUrl,
  String chapterUrl = 'c1',
}) => {
  'contentKey': ReaderChapterContentDao.contentKey(
    origin: origin,
    bookUrl: bookUrl ?? '$origin/b',
    chapterUrl: chapterUrl,
  ),
  'origin': origin,
  'bookUrl': bookUrl ?? '$origin/b',
  'chapterUrl': chapterUrl,
  'chapterIndex': 0,
  'status': 1,
  'content': content,
  'updatedAt': 1,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final afterSourceInsert = _AfterSourceInsert();
  final afterContentCommit = _AfterContentCommit();
  late AppDatabase db;
  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(
      NativeDatabase.memory()
          .interceptWith(afterSourceInsert)
          .interceptWith(afterContentCommit),
    );
    getIt
      ..registerSingleton<AppDatabase>(db)
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ReplaceRuleDao>(ReplaceRuleDao(db))
      ..registerSingleton<BookGroupDao>(BookGroupDao(db))
      ..registerSingleton<DownloadDao>(DownloadDao(db))
      ..registerSingleton<ReadRecordDao>(ReadRecordDao(db))
      ..registerSingleton<BookmarkDao>(BookmarkDao(db))
      ..registerSingleton<HighlightDao>(HighlightDao(db))
      ..registerSingleton<ChapterTraceDao>(ChapterTraceDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db))
      ..registerSingleton<ReadBookPrintDao>(ReadBookPrintDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db))
      ..registerSingleton<CacheDao>(CacheDao(db))
      ..registerSingleton<CookieDao>(CookieDao(db));
    tempDir = await Directory.systemTemp.createTemp('restore_test');
  });

  tearDownAll(() async {
    await db.close();
    await tempDir.delete(recursive: true);
    await GetIt.instance.reset();
  });

  Future<File> writeZip(
    String name,
    Map<String, String> entries, {
    Uint8List Function(Uint8List bytes)? patch,
  }) async {
    final archive = Archive();
    entries.forEach((fileName, content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
    });
    final file = File('${tempDir.path}/$name');
    final encoded = Uint8List.fromList(ZipEncoder().encode(archive));
    await file.writeAsBytes(patch == null ? encoded : patch(encoded));
    return file;
  }

  // 書源網址不是 `http://` 這類寫法時，書源變數要靠這份備份裡的書源認出；
  // ZIP 裡登入資料排在書源前面也一樣（ADR 0089）。
  test("a source's variables come back even when the login data is listed "
      'before the sources', () async {
    final zip = await writeZip('login-first.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'cache.json': jsonEncode([
        {'key': 'v_my-nas_token', 'value': 't', 'deadline': 0},
      ]),
      'bookSources.json': jsonEncode([
        {'bookSourceUrl': 'my-nas', 'bookSourceName': '家裡'},
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    expect(
      (await CacheDao(db).get(SourceCacheKeys.protect('v_my-nas_token')))
          ?.value,
      't',
    );
    expect(await CacheDao(db).get('v_my-nas_token'), isNull);
  });

  test('舊版正文清單超過單檔上限，逐章讀取並保留字串裡的分隔符號', () async {
    const origin = 'https://old-text.example';
    const url = '$origin/b';
    final dao = db.readerChapterContentDao;
    await db.bookDao.upsert(
      Book(bookUrl: url, origin: origin, name: '長書', isInBookshelf: true),
    );
    addTearDown(() async {
      await db.bookDao.deleteByUrl(url);
      await dao.deleteByBook(origin, url);
    });
    final line = '「}, { \\"],\\n」\n' * 18;
    final rows = [
      for (var i = 0; i < 200; i++)
        {
          ..._downloaded(origin, '$i$line', chapterUrl: 'c$i'),
          'other': [
            1,
            {'a': 'b'},
          ],
        },
    ];
    final zip = await writeZip('large-old.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'readerChapterContent.json': jsonEncode(rows),
    });
    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1250),
    );
    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, isEmpty);
    expect(
      await dao.getStoredChapterUrls(origin: origin, bookUrl: url),
      hasLength(rows.length),
    );
    for (final i in [0, 98, 199]) {
      expect(
        await dao.getContent(contentKey: rows[i]['contentKey'] as String),
        '$i$line',
      );
    }
  });

  test('小份舊版正文仍可讀成清單，但校驗碼不符，保留本機正文', () async {
    const origin = 'https://legacy.example';
    const url = '$origin/b';
    final dao = db.readerChapterContentDao;
    await db.bookDao.upsert(
      Book(bookUrl: url, origin: origin, name: '測試書', isInBookshelf: true),
    );
    addTearDown(() async {
      await db.bookDao.deleteByUrl(url);
      await dao.deleteByBook(origin, url);
    });
    final key = ReaderChapterContentDao.contentKey(
      origin: origin,
      bookUrl: url,
      chapterUrl: 'c1',
    );
    await dao.saveContent(
      contentKey: key,
      origin: origin,
      bookUrl: url,
      chapterUrl: 'c1',
      chapterIndex: 0,
      content: '本機內容',
      updatedAt: 1,
    );
    for (final name in [
      'readerChapterContent.json',
      'readerChapterContents.json',
    ]) {
      final zip = await writeZip('legacy-text.zip', {
        'manifest.json': jsonEncode({'schemaVersion': 24}),
        name: jsonEncode([_downloaded(origin, '已受損的正文')]),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': origin, 'bookSourceName': '測試'},
        ]),
      }, patch: (data) => patchZipEntry(data, name, corruptCrc: true));
      final result = await RestoreService().restoreFromZip(zip);
      expect(await dao.getContent(contentKey: key), '本機內容');
      expect(result.failedFiles, [name]);
      expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    }
  });

  test('分段正文缺一段、內容受損或章數不符，保留整組舊正文，其他類別照常還原', () async {
    const origin = 'https://parts.example';
    const url = '$origin/b';
    final dao = db.readerChapterContentDao;
    await db.bookDao.upsert(
      Book(bookUrl: url, origin: origin, name: '測試書', isInBookshelf: true),
    );
    addTearDown(() async {
      await db.bookDao.deleteByUrl(url);
      await dao.deleteByBook(origin, url);
    });
    final key = ReaderChapterContentDao.contentKey(
      origin: origin,
      bookUrl: url,
      chapterUrl: 'c1',
    );
    await dao.saveContent(
      contentKey: key,
      origin: origin,
      bookUrl: url,
      chapterUrl: 'c1',
      chapterIndex: 0,
      content: '本機內容',
      updatedAt: 1,
    );
    for (final last in [null, '[{', '[]', '[42]']) {
      final zip = await writeZip('partial-text.zip', {
        'manifest.json': jsonEncode({
          'schemaVersion': db.schemaVersion,
          'offlineChapters': [1, 1],
        }),
        'readerChapterContent.json': jsonEncode([_downloaded(origin, '新的一章')]),
        'chapters/1/readerChapterContent.json': ?last,
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': origin, 'bookSourceName': '測試'},
        ]),
      });
      final result = await RestoreService().restoreFromZip(zip);
      expect(result.invalidArchive, isFalse);
      expect(result.failedFiles, ['readerChapterContent.json']);
      expect(await dao.getContent(contentKey: key), '本機內容');
      expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    }
  });

  test('one broken file is reported while the rest is restored', () async {
    final zip = await writeZip('partial.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookSources.json': jsonEncode([
        {'bookSourceUrl': 'https://a.example', 'bookSourceName': '甲'},
      ]),
      'replaceRules.json': '[{合成規則',
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.invalidArchive, isFalse);
    expect(result.restoredAny, isTrue);
    expect(result.failedFiles, ['replaceRules.json']);
    // 日誌只記哪個檔壞了，不帶出檔案內容。
    final logged = CrashTrail.render();
    expect(logged, contains('Restore failed for replaceRules.json'));
    expect(logged, isNot(contains('合成規則')));
    expect(await BookSourceDao(db).getByUrl('https://a.example'), isNotNull);
  });

  test(
    'one file over the size limit is reported while the rest is restored',
    () async {
      final zip = await writeZip('too-big-file.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': 'https://limit.example', 'bookSourceName': '甲'},
        ]),
        'readerChapterContents.json': jsonEncode([
          _downloaded('https://limit.example', 'x' * 5000),
        ]),
      });

      final result = await RestoreService().restoreFromZip(
        zip,
        limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 2048),
      );

      expect(result.invalidArchive, isFalse);
      expect(result.failedFiles, ['readerChapterContents.json']);
      expect(
        await BookSourceDao(db).getByUrl('https://limit.example'),
        isNotNull,
      );
    },
  );

  test('a file that pushes the total over the limit fails while the rest '
      'is restored', () async {
    final zip = await writeZip(
      'too-big-total.zip',
      {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'readerChapterContents.json': jsonEncode([
          _downloaded('https://total.example', 'x' * 3000),
        ]),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': 'https://total.example', 'bookSourceName': '丁'},
        ]),
      },
      patch: (bytes) => patchZipEntry(
        bytes,
        'readerChapterContents.json',
        uncompressedSize: 10,
      ),
    );

    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(maxTotalBytes: 1500, maxEntryBytes: 4096),
    );

    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, ['readerChapterContents.json']);
    expect(
      await BookSourceDao(db).getByUrl('https://total.example'),
      isNotNull,
    );
  });

  test('整包宣告的總量超過上限時整份不還原', () async {
    final zip = await writeZip('declared-total.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookSources.json': jsonEncode([
        {
          'bookSourceUrl': 'https://declared-total.example',
          'bookSourceName': '戊',
        },
      ]),
      'readerChapterContents.json': jsonEncode([
        _downloaded('https://declared-total.example', 'x' * 3000),
      ]),
    });

    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(maxTotalBytes: 1500, maxEntryBytes: 4096),
    );

    expect(result.invalidArchive, isTrue);
    expect(result.failedFiles, isEmpty);
    expect(
      await BookSourceDao(db).getByUrl('https://declared-total.example'),
      isNull,
    );
  });

  test('a file whose header lies about its size is checked by what it '
      'actually expands to', () async {
    final zip = await writeZip(
      'lying-size.zip',
      {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': 'https://lying.example', 'bookSourceName': '乙'},
        ]),
        'readerChapterContents.json': jsonEncode([
          _downloaded('https://lying.example', 'x' * 5000),
        ]),
      },
      patch: (bytes) => patchZipEntry(
        bytes,
        'readerChapterContents.json',
        uncompressedSize: 10,
      ),
    );

    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );

    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, ['readerChapterContents.json']);
    expect(
      await BookSourceDao(db).getByUrl('https://lying.example'),
      isNotNull,
    );
  });

  test('a symlink entry is ignored instead of restored or expanded', () async {
    final zip = await writeZip(
      'symlink.zip',
      {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': 'https://link.example', 'bookSourceName': '丙'},
        ]),
        'readerChapterContents.json': jsonEncode([
          _downloaded('https://link.example', 'x' * 5000),
        ]),
      },
      patch: (bytes) => patchZipEntry(
        bytes,
        'readerChapterContents.json',
        symlink: true,
        uncompressedSize: 100 * 1024 * 1024,
      ),
    );

    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 1024),
    );

    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, isEmpty);
    expect(await BookSourceDao(db).getByUrl('https://link.example'), isNotNull);
  });

  test('a backup that expands too many times is rejected as a whole', () async {
    final zip = await writeZip('ratio.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'readerChapterContents.json': jsonEncode([
        _downloaded('https://ratio.example', 'x' * 200000),
      ]),
    });

    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(
        maxTotalBytes: 1 << 20,
        maxEntryBytes: 1 << 20,
        maxExpansionRatio: 2,
      ),
    );

    expect(result.invalidArchive, isTrue);
    expect(result.failedFiles, isEmpty);
  });

  test('a backup close to the measured maximum restores normally', () async {
    addTearDown(() async {
      await BookDao(db).deleteByUrl('https://large.example/b');
      await ReaderChapterContentDao(db).deleteNotOnShelf();
    });
    final random = Random(7);
    final content = String.fromCharCodes([
      for (var i = 0; i < 40000000; i += 1) 0x21 + random.nextInt(94),
    ]);
    final zip = await writeZip('large-backup.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookshelf.json': jsonEncode([
        {
          'bookUrl': 'https://large.example/b',
          'name': '大書',
          'origin': 'https://large.example',
          'isInBookshelf': true,
        },
      ]),
      'readerChapterContents.json': jsonEncode([
        _downloaded('https://large.example', content),
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, isEmpty);
    final entries = await ReaderChapterContentDao(db)
        .getEntriesByBookUrls(['https://large.example/b']);
    expect(entries.single.content, content);
  });

  test(
    'settings that belong to one phone are not taken from a backup',
    () async {
      final zip = await writeZip('config.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'config.json': jsonEncode({
          'reader.fontSize': 22,
          PreferKey.appLockMode: 'onLeave',
          PreferKey.appCoverOnLeave: true,
          PreferKey.downloadsPausedAll: true,
          PreferKey.webViewUserAgent: 'OtherPhone/1',
          PreferKey.webViewUserAgentSites: ['site.example'],
        }),
      });

      await RestoreService().restoreFromZip(zip);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('reader.fontSize'), 22);
      for (final key in {
        ...BackupService.deviceOnlyKeys,
        PreferKey.webViewUserAgent,
        PreferKey.webViewUserAgentSites,
      }) {
        expect(prefs.containsKey(key), isFalse, reason: key);
      }
    },
  );

  test('a book follows its source kind whichever file comes first in the '
      'backup (ADR 0053)', () async {
    for (final (index, order) in [
      ['bookSource.json', 'bookshelf.json'],
      ['bookshelf.json', 'bookSource.json'],
    ].indexed) {
      final url = 'https://comic$index.example';
      final files = {
        // 舊備份：書源類型寫 0、名稱帶漫畫字樣，還原時補判成漫畫。
        'bookSource.json': jsonEncode([
          {'bookSourceUrl': url, 'bookSourceName': '漫畫站'},
        ]),
        'bookshelf.json': jsonEncode([
          {
            'bookUrl': '$url/b',
            'name': '夜行',
            'origin': url,
            'isInBookshelf': true,
          },
        ]),
      };
      final zip = await writeZip('kind$index.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        for (final name in order) name: files[name]!,
      });

      await RestoreService().restoreFromZip(zip);

      expect(
        (await BookDao(db).getByUrl('$url/b'))!.bookKind,
        BookSourceKind.comic,
        reason: order.join(' → '),
      );
      await BookDao(db).deleteByUrl('$url/b');
      await BookSourceDao(db).deleteByUrl(url);
    }
  });

  test('an old backup\'s "作者：" prefixes are cleaned from the book, its '
      'bookmarks and highlights', () async {
    final zip = await writeZip('author.zip', {
      'manifest.json': jsonEncode({'schemaVersion': 15}),
      'bookshelf.json': jsonEncode([
        {
          'bookUrl': 'https://author.example/b',
          'name': '夜航',
          'author': '作者：某人',
          'origin': 'https://author.example',
          'isInBookshelf': true,
        },
      ]),
      'bookmark.json': jsonEncode([
        {'id': 41, 'bookName': '夜航', 'bookAuthor': '作者：某人'},
      ]),
      'highlight.json': jsonEncode([
        {'id': 42, 'bookName': '夜航', 'bookAuthor': '作者：某人', 'quote': '雨'},
      ]),
    });
    // 資料庫各測試共用：失敗時也清掉，不影響後面的測試。
    addTearDown(() async {
      await BookDao(db).deleteByUrl('https://author.example/b');
      await BookmarkDao(db).deleteByIds([41]);
      await HighlightDao(db).deleteByIds([42]);
    });

    await RestoreService().restoreFromZip(zip);

    expect(
      (await BookDao(db).getByUrl('https://author.example/b'))!.author,
      '某人',
    );
    expect((await BookmarkDao(db).getAll()).single.bookAuthor, '某人');
    expect((await HighlightDao(db).getAll()).single.bookAuthor, '某人');
  });

  test('subscription data in an old backup is skipped silently', () async {
    final zip = await writeZip('with_subscriptions.zip', {
      'manifest.json': jsonEncode({'schemaVersion': 4}),
      'ruleSubs.json': jsonEncode([
        {'id': 1, 'name': '訂閱', 'url': 'https://sub.example'},
      ]),
      'bookSources.json': jsonEncode([
        {'bookSourceUrl': 'https://b.example', 'bookSourceName': '乙'},
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.invalidArchive, isFalse);
    expect(result.restoredAny, isTrue);
    expect(result.failedFiles, isEmpty);
    expect(await BookSourceDao(db).getByUrl('https://b.example'), isNotNull);
  });

  test('bookmarks are restored, including ones from backups made before '
      'bookmarks were rebuilt', () async {
    final zip = await writeZip('bookmarks.zip', {
      'manifest.json': jsonEncode({'schemaVersion': 2}),
      'bookmark.json': jsonEncode([
        // 2026-09 以前的欄位。
        {
          'id': 1,
          'time': 1758000000000,
          'bookName': '夜雨書館',
          'bookAuthor': '沈知秋',
          'chapterIndex': 2,
          'chapterPos': 88,
          'chapterName': '第三章 松煙墨',
          'bookUrl': 'https://old.example/book/1',
          'bookText': '松煙墨',
          'content': '',
        },
        // 現在的欄位。
        {
          'id': 1790000000000,
          'bookName': '夜雨書館',
          'bookAuthor': '沈知秋',
          'chapterIndex': 4,
          'chapterTitle': '第五章',
          'charOffset': 10,
          'excerpt': '雨聲',
        },
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    final restored = {
      for (final bookmark in await BookmarkDao(db).getAll())
        bookmark.id: bookmark,
    };
    expect(restored.keys, unorderedEquals([1758000000000, 1790000000000]));
    final legacy = restored[1758000000000]!;
    expect(legacy.chapterTitle, '第三章 松煙墨');
    expect(legacy.charOffset, 88);
    expect(legacy.excerpt, '松煙墨');
    expect(restored[1790000000000]!.excerpt, '雨聲');
  });

  // 夜讀 2026-09 以前的書籤也有 `content`，意思同 Legado（讀者寫的評論）。
  test('a bookmark with a note from an old Night Reader backup becomes a '
      'highlight with that note, ordered by when it was made', () async {
    const time = 1790000000000;
    // 這台早一秒畫的標註（編號照 `BookmarkDao.newId`：毫秒乘 1000 加隨機數）。
    await HighlightDao(db).upsertAll([
      Highlight(id: (time - 1000) * 1000 + 7, bookName: '舊書籤', quote: '早一秒'),
    ]);
    final zip = await writeZip('old-noted.zip', {
      'manifest.json': jsonEncode({'schemaVersion': 2}),
      'bookmark.json': jsonEncode([
        {
          'id': 3,
          'time': time,
          'bookName': '舊書籤',
          'bookAuthor': '某人',
          'chapterIndex': 1,
          'chapterPos': 4,
          'chapterName': '第二章',
          'bookText': '那一句',
          'content': '當時的想法',
        },
      ]),
    });

    await RestoreService().restoreFromZip(zip);

    final noted = (await HighlightDao(
      db,
    ).getAll()).firstWhere((h) => h.note == '當時的想法');
    expect(noted.id, time * 1000);
    expect(noted.quote, '那一句');
    // 清單照編號排：晚一秒建立的排在早一秒的前面。
    final all = await HighlightDao(db).watchAll().first;
    final order = [
      for (final h in all)
        if (h.bookName == '舊書籤') h.quote,
    ];
    expect(order, ['那一句', '早一秒']);
    // 資料庫各項測試共用：清掉這項加的，後面的標註還原測試才只看到自己的。
    await HighlightDao(db).deleteByIds([
      for (final h in all)
        if (h.bookName == '舊書籤') h.id,
    ]);
  });

  test(
    'what has been read is restored on top of what this phone has',
    () async {
      final dao = ChapterTraceDao(db);
      ChapterTrace trace(List<(int, int)> seen) => ChapterTrace(
        bookName: '夜航',
        bookAuthor: '某人',
        chapterUrl: 'https://a.test/1',
        textId: 't',
        chapterTitle: '第一章',
        chapterIndex: 0,
        textLength: 100,
        seen: TextRanges(seen),
      );
      await dao.save([
        trace([(0, 10)]),
      ]);
      final zip = await writeZip('trace.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'chapterTrace.json': jsonEncode([
          trace([(50, 60)]).toJson(),
        ]),
      });
      await RestoreService().restoreFromZip(zip);
      expect((await dao.getAll()).single.seen.list, [(0, 10), (50, 60)]);
    },
  );

  test('讀過的地方寫到一半失敗時整份不還原；再還原一次，重複的章合在一起', () async {
    final dao = ChapterTraceDao(db);
    ChapterTrace trace(
      String book,
      (int, int) seen, {
      String text = 't',
      String author = '甲',
      int updatedAt = 1,
    }) => ChapterTrace(
      bookName: book,
      bookAuthor: author,
      chapterUrl: 'https://a.test/1',
      textId: text,
      chapterTitle: '第一章',
      chapterIndex: 0,
      textLength: 100,
      seen: TextRanges([seen]),
      paragraphs: 'v$updatedAt',
      updatedAt: updatedAt,
    );
    Future<List<ChapterTrace>> rows() async => [
      for (final row in await dao.getAll())
        if (row.bookName.startsWith('合併')) row,
    ];
    await dao.save([trace('合併一', (0, 5)), trace('合併二', (0, 5))]);
    final zip = await writeZip('traces.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'chapterTrace.json': jsonEncode([
        trace('合併一', (10, 15), updatedAt: 5).toJson(),
        trace('合併二', (20, 25)).toJson(),
        trace('合併一', (30, 35), updatedAt: 2).toJson(),
        trace('合併一', (50, 55), text: '別份').toJson(),
        trace('合併一', (60, 65), author: '乙').toJson(),
        <String, Object>{},
        null,
      ]),
    });
    await db.customStatement(
      'CREATE TRIGGER blocked BEFORE INSERT ON chapter_traces '
      "WHEN NEW.bookName = '合併二' "
      "BEGIN SELECT RAISE(ABORT, 'blocked'); END",
    );
    final failed = await RestoreService().restoreFromZip(zip);
    expect(failed.failedFiles, contains('chapterTrace.json'));
    expect((await rows()).map((row) => row.seen.list), [
      [(0, 5)],
      [(0, 5)],
    ]);
    await db.customStatement('DROP TRIGGER blocked');

    for (var time = 0; time < 2; time++) {
      final result = await RestoreService().restoreFromZip(zip);
      expect(result.failedFiles, isEmpty);
      final all = await rows();
      expect(all, hasLength(4));
      final merged = all.singleWhere(
        (row) =>
            row.bookName == '合併一' && row.bookAuthor == '甲' && row.textId == 't',
      );
      expect(merged.seen.list, [(0, 5), (10, 15), (30, 35)]);
      expect(merged.paragraphs, 'v5');
      expect(all.singleWhere((row) => row.bookName == '合併二').seen.list, [
        (0, 5),
        (20, 25),
      ]);
    }
  });

  test('highlights are restored with their color and style', () async {
    final zip = await writeZip('highlights.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'highlight.json': jsonEncode([
        {
          'id': 1790000000000123,
          'bookName': '夜雨書館',
          'bookAuthor': '沈知秋',
          'chapterIndex': 4,
          'chapterTitle': '第五章',
          'charOffset': 10,
          'quote': '雨聲',
          'color': 'pink',
          'style': 'underline',
          'note': '窗外的雨',
        },
        // 沒有畫到字的不還原。
        {'id': 2, 'bookName': '夜雨書館', 'quote': ''},
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    final restored = (await HighlightDao(db).getAll()).single;
    expect(restored.id, 1790000000000123);
    expect(restored.quote, '雨聲');
    expect(restored.color, HighlightColor.pink);
    expect(restored.style, HighlightStyle.underline);
    expect(restored.note, '窗外的雨');
  });

  test('reading totals and daily seconds are restored together', () async {
    final dao = ReadRecordDao(db);
    final today = DateTime(2026, 10, 15, 8);
    for (final book in ['甲', '乙']) {
      await dao.recordReadActivity(
        bookName: book,
        startedAt: today,
        stoppedAt: today.add(const Duration(hours: 1)),
      );
    }
    // 每日在總計前面：還原結果不該受 ZIP 裡的檔案順序影響。
    final zip = await writeZip('reading_stats.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'readDay.json': jsonEncode([
        {'bookName': '甲', 'day': '2026-10-14', 'seconds': 600},
      ]),
      'readRecord.json': jsonEncode([
        {'bookName': '甲', 'deviceId': '', 'readTime': 600, 'lastRead': 1},
        {'bookName': '丙', 'deviceId': '', 'readTime': 300, 'lastRead': 1},
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    expect((await dao.getByBookName('甲'))!.readTime, 600);
    expect((await dao.getByBookName('丙'))!.readTime, 300);
    expect((await dao.getByBookName('乙'))!.readTime, 3600);
    final days = {
      for (final day in await dao.getAllDays())
        '${day.bookName} ${day.day}': day.seconds,
    };
    // 甲換成備份的每日；丙在備份裡沒有每日，從空的開始；乙不在備份裡，不動。
    expect(days, {'甲 2026-10-14': 600, '乙 2026-10-15': 3600});
  });

  test('reading time from a phone that used sync is remembered as restored, '
      'so sync does not count it twice', () async {
    final zip = await writeZip('synced_phone.zip', {
      'manifest.json': jsonEncode({
        'schemaVersion': db.schemaVersion,
        'syncDeviceId': 'phone-a',
      }),
      'readRecord.json': jsonEncode([
        {'bookName': '丁', 'deviceId': '', 'readTime': 900, 'lastRead': 1},
      ]),
      'readDay.json': jsonEncode([
        {'bookName': '丁', 'day': '2026-10-20', 'seconds': 900},
      ]),
    });

    await RestoreService().restoreFromZip(zip);

    final restored = RestoredStats.read(await SharedPreferences.getInstance());
    expect(restored!.devices.keys, ['phone-a']);
    expect(restored.devices['phone-a']!.books, {'丁': 900});
    expect(restored.devices['phone-a']!.days, {
      '丁': {'2026-10-20': 900},
    });
  });

  test('books off the shelf in an old backup are not restored, and chapters '
      'and downloads for them or for long-gone books are dropped', () async {
    const origin = 'https://c.example';
    await BookDao(db).upsert(
      Book(bookUrl: 'mine', origin: origin, name: '我的', isInBookshelf: true),
    );
    Map<String, Object> book(String url, {required bool onShelf}) => {
      'bookUrl': url,
      'origin': origin,
      'name': url,
      'isInBookshelf': onShelf ? 1 : 0,
    };
    Map<String, Object> content(String bookUrl) =>
        _downloaded(origin, '正文', bookUrl: bookUrl);
    final zip = await writeZip('old_backup.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      // 正文與下載任務排在書前面：結果不該受 ZIP 裡的檔案順序影響。
      'downloadTask.json': jsonEncode([
        {'bookUrl': 'theirs', 'bookName': 'theirs'},
        {'bookUrl': 'preview', 'bookName': 'preview'},
      ]),
      'readerChapterContent.json': jsonEncode([
        content('theirs'),
        content('preview'),
        content('gone'),
      ]),
      'bookshelf.json': jsonEncode([
        book('mine', onShelf: false),
        book('theirs', onShelf: true),
        book('preview', onShelf: false),
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    final restored = {
      for (final book in await BookDao(db).getAll())
        book.bookUrl: book.isInBookshelf,
    };
    expect(restored, {'mine': true, 'theirs': true});
    expect(
      (await db.select(db.readerChapterContents).get()).map(
        (row) => row.bookUrl,
      ),
      ['theirs'],
    );
    expect((await DownloadDao(db).getAll()).map((task) => task.bookUrl), [
      'theirs',
    ]);
  });

  test('cover files that are not on this phone fall back to the cover '
      'address; the ones still here are kept', () async {
    final here = File('${tempDir.path}/cover-here.jpg')
      ..writeAsBytesSync([1, 2, 3]);
    final gone = '${tempDir.path}/gone/cover.jpg';
    Map<String, Object?> book(String url, Map<String, Object?> covers) => {
      'bookUrl': url,
      'origin': 'https://cover.example',
      'name': url,
      'isInBookshelf': 1,
      'coverUrl': 'https://cover.example/$url.jpg',
      ...covers,
    };
    final zip = await writeZip('covers.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookshelf.json': jsonEncode([
        // 新手機：書本資料夾不在備份裡。
        book('stored', {'coverLocalPath': gone}),
        // 從相簿選的自訂封面：網址本身也是那台的檔。
        book('gallery', {
          'customCoverUrl': 'file://$gone',
          'customCoverLocalPath': gone,
        }),
        // 同一台手機還原：檔案還在。
        book('same-phone', {'coverLocalPath': here.path}),
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    Future<String?> cover(String url) async =>
        (await BookDao(db).getByUrl(url))!.getDisplayCover();
    expect(await cover('stored'), 'https://cover.example/stored.jpg');
    expect(await cover('gallery'), 'https://cover.example/gallery.jpg');
    expect(await cover('same-phone'), 'local://${here.path}');
  });

  test('restored text with illustrations (not in the backup) is queued for '
      'the shelf download until every illustration was tried', () async {
    AppStoragePaths.useRoots((
      documents: tempDir.path,
      support: tempDir.path,
      temporary: tempDir.path,
    ));
    const origin = 'https://i.example';
    final book = Book(
      bookUrl: 'illustrated',
      origin: origin,
      name: '有圖',
      isInBookshelf: true,
    );
    Map<String, Object> content(String chapterUrl, String text) => _downloaded(
      origin,
      text,
      bookUrl: book.bookUrl,
      chapterUrl: chapterUrl,
    );
    final zip = await writeZip('illustrated_backup.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookshelf.json': jsonEncode([book.toJson()]),
      'readerChapterContent.json': jsonEncode([
        content('c1', '前文\n<img src="https://i.example/1.png">\n後文'),
        content('c2', '沒有圖'),
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    expect(await BookIllustrationStorage.isUnfetched(book), isTrue);
    // 自己的備份：補抓插圖照舊帶書源的登入資料。
    expect(await BookIllustrationStorage.isFromSource(book), isTrue);
    expect(await chaptersWithUntriedIllustrations(book), {'c1'});

    // 抓過了（這裡當作確定抓不到）：不再排，記號刪掉。
    await File(
      BookIllustrationStorage.missingPathFor(
        await BookIllustrationStorage.dirFor(book),
        'https://i.example/1.png',
      ),
    ).create(recursive: true);
    expect(await chaptersWithUntriedIllustrations(book), isEmpty);
    expect(await BookIllustrationStorage.isUnfetched(book), isFalse);
  });

  test('a file that is not a backup is reported as invalid', () async {
    final notZip = File('${tempDir.path}/notes.zip');
    await notZip.writeAsString('這不是壓縮檔');
    expect(
      (await RestoreService().restoreFromZip(notZip)).invalidArchive,
      isTrue,
    );

    final noManifest = await writeZip('no_manifest.zip', {
      'bookSources.json': '[]',
    });
    expect(
      (await RestoreService().restoreFromZip(noManifest)).invalidArchive,
      isTrue,
    );
  });
  group('Legado 的備份 ZIP（沒有 manifest）', () {
    Future<File> legadoZip(String name) => writeZip(name, {
      // 夜讀不讀的檔：Android 的偏好設定與夜讀沒有的功能。
      'config.xml': '<?xml version="1.0"?><map></map>',
      'httpTTS.json': '[]',
      'readConfig.json': '[{"name":"x"}]',
      'bookSource.json': jsonEncode([
        {'bookSourceUrl': 'https://lg.example', 'bookSourceName': '乙'},
      ]),
      'bookshelf.json': jsonEncode([
        {
          'bookUrl': 'https://lg.example/b/1',
          'origin': 'https://lg.example',
          'name': '雪夜行舟',
          'author': '青灯说书人',
          'type': 8,
          'durChapterIndex': 12,
          'durChapterPos': 345,
          'durChapterTitle': '第十三章',
          'durChapterTime': 1700000000000,
          'canUpdate': true,
          'readConfig': {'reSegment': false},
        },
        {
          'bookUrl': 'https://lg.example/b/2',
          'origin': 'https://lg.example',
          'name': '只是看過',
          'author': '某某',
          'type': 8 | 1024,
        },
      ]),
      'bookmark.json': jsonEncode([
        {
          'time': 1700000000123,
          'bookName': '雪夜行舟',
          'bookAuthor': '青灯说书人',
          'chapterIndex': 3,
          'chapterPos': 20,
          'chapterName': '第四章',
          'bookText': '天下第二',
          'content': '這句要記住',
        },
        {
          'time': 1700000000456,
          'bookName': '雪夜行舟',
          'bookAuthor': '青灯说书人',
          'chapterIndex': 5,
          'chapterPos': 0,
          'chapterName': '第六章',
          'bookText': '開頭',
          'content': '',
        },
      ]),
      'readRecord.json': jsonEncode([
        {
          'deviceId': 'phone',
          'bookName': '雪夜行舟',
          'readTime': 3600000,
          'lastRead': 1700000000000,
        },
        {
          'deviceId': 'tablet',
          'bookName': '雪夜行舟',
          'readTime': 1800000,
          'lastRead': 1700000500000,
        },
      ]),
    });

    test('沒有 manifest、有 Legado 的檔案就照 Legado 的備份還原', () async {
      final result = await RestoreService().restoreFromZip(
        await legadoZip('legado.zip'),
      );
      expect(result.invalidArchive, isFalse);
      expect(result.failedFiles, isEmpty);
      expect(await BookSourceDao(db).getByUrl('https://lg.example'), isNotNull);
    });

    test('書架上的書照 Legado 的類型還原、閱讀進度對上', () async {
      await RestoreService().restoreFromZip(
        await legadoZip('legado-shelf.zip'),
      );
      final book = await BookDao(db).getByUrl('https://lg.example/b/1');
      expect(book, isNotNull);
      expect(book!.isInBookshelf, isTrue);
      expect(book.chapterIndex, 12);
      expect(book.charOffset, 345);
      expect(book.durChapterTitle, '第十三章');
      expect(
        (await BookDao(db).getByUrl('https://lg.example/b/2'))?.isInBookshelf ??
            false,
        isFalse,
      );
    });

    test('書籤的位置與原文照 Legado 的欄位還原；寫了附註的變成帶備忘的標註', () async {
      await RestoreService().restoreFromZip(await legadoZip('legado-mark.zip'));
      final bookmarks = (await BookmarkDao(
        db,
      ).getAll()).where((b) => b.bookName == '雪夜行舟').toList();
      expect(bookmarks.map((b) => b.excerpt), ['開頭']);
      expect(bookmarks.single.chapterTitle, '第六章');
      // Legado 書籤的附註（`content`）在夜讀是標註的備忘（ADR 0044）。
      final noted = (await HighlightDao(
        db,
      ).getAll()).where((h) => h.bookName == '雪夜行舟').single;
      expect(noted.id, 1700000000123 * 1000);
      expect(noted.bookAuthor, '青灯说书人');
      expect(noted.chapterIndex, 3);
      expect(noted.chapterTitle, '第四章');
      expect(noted.charOffset, 20);
      expect(noted.quote, '天下第二');
      expect(noted.note, '這句要記住');
    });

    test('閱讀時長從毫秒換成秒，同一本書各台的時間加起來', () async {
      await RestoreService().restoreFromZip(await legadoZip('legado-time.zip'));
      final record = await ReadRecordDao(db).getByBookName('雪夜行舟');
      expect(record?.readTime, 5400);
      expect(record?.lastRead, 1700000500000);
    });
  });

  Future<void> putOnShelf(String url, String name, {ReadConfig? config}) =>
      BookDao(db).upsert(
        Book(
          bookUrl: url,
          origin: 'https://here.example',
          name: name,
          author: '作者',
          isInBookshelf: true,
          readConfig: config,
        ),
      );

  group('目錄反轉過的書', () {
    // 舊到新的目錄；兩個「番外」同名，只能靠序號分。
    const titles = ['第1章', '番外', '第3章', '番外', '第5章'];

    List<BookChapter> tocOf(String bookUrl, {required bool reversed}) {
      final toc = [
        for (final (i, title) in titles.indexed)
          BookChapter(
            url: '$bookUrl/c/$i',
            title: title,
            bookUrl: bookUrl,
            index: i,
          ),
      ];
      return reversed ? reversedToc(toc) : toc;
    }

    Future<void> shelveReversed(String bookUrl, String name) async {
      await putOnShelf(bookUrl, name, config: ReadConfig(reverseToc: true));
      await ChapterDao(db)
          .replaceByBook(bookUrl, tocOf(bookUrl, reversed: true));
    }

    test('Legado 的書籤與標註記下 Legado 那本書的目錄方向，'
        '這台反轉過也對回同一章', () async {
      const here = 'https://here.example/b/fanwai';
      await shelveReversed(here, '番外書');
      final zip = await writeZip('legado-reversed.zip', {
        'bookshelf.json': jsonEncode([
          // Legado 用別的書源看過、沒放書架，目錄沒反轉。
          {
            'bookUrl': 'https://lg.example/b/fanwai',
            'origin': 'https://lg.example',
            'name': '番外書',
            'author': '作者',
            'type': 8 | 1024,
            'readConfig': {'reverseToc': false},
          },
        ]),
        'bookmark.json': jsonEncode([
          {
            'time': 1700000100000,
            'bookName': '番外書',
            'bookAuthor': '作者',
            'chapterIndex': 3,
            'chapterPos': 0,
            'chapterName': '番外',
            'bookText': '後面那個番外',
            'content': '附註',
          },
          {
            'time': 1700000200000,
            'bookName': '番外書',
            'bookAuthor': '作者',
            'chapterIndex': 1,
            'chapterPos': 0,
            'chapterName': '番外',
            'bookText': '前面那個番外',
            'content': '',
          },
        ]),
      });

      await RestoreService().restoreFromZip(zip);

      final stored = await ChapterDao(db).getByBook(here);
      final highlight = (await HighlightDao(
        db,
      ).getAll()).singleWhere((h) => h.bookName == '番外書');
      expect(highlight.tocReversed, isFalse);
      expect(
        stored[ReaderHighlights.chapterIndexIn(
              highlight,
              stored,
              reversed: true,
            )]
            .url,
        '$here/c/3',
      );
      final bookmark = (await BookmarkDao(
        db,
      ).getAll()).singleWhere((b) => b.bookName == '番外書');
      expect(bookmark.tocReversed, isFalse);
      expect(
        stored[ReaderBookmarks.chapterIndexIn(bookmark, stored, reversed: true)]
            .url,
        '$here/c/1',
      );
      await HighlightDao(db).deleteByIds([highlight.id]);
      await BookmarkDao(db).deleteByIds([bookmark.id]);
    });

    test('備份裡這本書沒反轉時，存著的目錄跟著翻回來，進度對上同一章', () async {
      const url = 'https://here.example/b/flip';
      await shelveReversed(url, '翻回來');
      // 這台在反轉的目錄上加的書籤，還沒記方向。
      await BookmarkDao(db).upsertAll([
        Bookmark(
          id: 1700000300000123,
          bookName: '翻回來',
          bookAuthor: '作者',
          chapterIndex: 3,
          chapterTitle: '番外',
        ),
      ]);
      final zip = await writeZip('reversed-off.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookshelf.json': jsonEncode([
          Book(
            bookUrl: url,
            origin: 'https://here.example',
            name: '翻回來',
            author: '作者',
            isInBookshelf: true,
            chapterIndex: 3,
            durChapterTitle: '番外',
            readConfig: ReadConfig(reverseToc: false),
          ).toJson(),
        ]),
      });

      await RestoreService().restoreFromZip(zip);

      final book = (await BookDao(db).getByUrl(url))!;
      expect(book.getReverseToc(), isFalse);
      final stored = await ChapterDao(db).getByBook(url);
      expect([for (final c in stored) c.title], titles);
      expect([for (final c in stored) c.index], [0, 1, 2, 3, 4]);
      expect(stored[book.chapterIndex].url, '$url/c/3');
      // 這台的書籤記下翻之前的方向，還是對回原本那一章。
      final bookmark = (await BookmarkDao(
        db,
      ).getAll()).singleWhere((b) => b.bookName == '翻回來');
      expect(bookmark.tocReversed, isTrue);
      expect(
        stored[ReaderBookmarks.chapterIndexIn(
              bookmark,
              stored,
              reversed: false,
            )]
            .url,
        '$url/c/1',
      );
      await BookmarkDao(db).deleteByIds([bookmark.id]);
    });
  });

  group('這台存著的目錄編號和備份那台不同', () {
    Future<void> shelve(String bookUrl, List<String> titles) async {
      await putOnShelf(bookUrl, bookUrl);
      await ChapterDao(db).replaceByBook(bookUrl, [
        for (final (i, title) in titles.indexed)
          BookChapter(
            url: '$bookUrl/c/$i',
            title: title,
            bookUrl: bookUrl,
            index: i,
          ),
      ]);
    }

    Future<File> backupOf(
      String name,
      String bookUrl, {
      required int chapterIndex,
      required String title,
    }) {
      final book = Book(
        bookUrl: bookUrl,
        origin: 'https://here.example',
        name: bookUrl,
        author: '作者',
        isInBookshelf: true,
        chapterIndex: chapterIndex,
        charOffset: 120,
        durChapterTitle: title,
        readerAnchorJson: jsonEncode({
          'chapterIndex': chapterIndex,
          'charOffset': 120,
        }),
      );
      return writeZip(name, {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookshelf.json': jsonEncode([book.toJson()]),
      });
    }

    Future<ReaderProgressController> openReader(String url) async {
      final book = (await db.bookDao.getByUrl(url))!;
      final held = BooksInUse.hold(url);
      addTearDown(held.release);
      final repo = ReaderChapterRepository(
        book: book,
        inUse: held,
        initialChapters: await db.chapterDao.getByBook(url),
      );
      addTearDown(repo.dispose);
      final writer = ReaderProgressController(
        book: book,
        repository: repo,
        bookDao: db.bookDao,
      );
      addTearDown(writer.dispose);
      return writer;
    }

    test('還原書籍寫入失敗，原閱讀器仍能繼續存進度', () async {
      const url = 'https://here.example/b/failed';
      await shelve(url, ['第1章', '第2章']);
      final reader = await openReader(url);
      await db.customStatement('''
        CREATE TEMP TRIGGER fail_restore BEFORE INSERT ON books
        BEGIN SELECT RAISE(ABORT, 'fail_restore'); END
      ''');
      addTearDown(() => db.customStatement('DROP TRIGGER fail_restore'));
      final result = await RestoreService().restoreFromZip(
        await backupOf('failed.zip', url, chapterIndex: 1, title: '第2章'),
      );
      expect(result.failedFiles, contains('bookshelf.json'));
      expect(await reader.repository.inUse!.replacement(db.bookDao), isNull);
      await reader.saveImmediately(
        const ReaderLocation(chapterIndex: 0, charOffset: 52),
      );
      expect((await db.bookDao.getByUrl(url))!.charOffset, 52);
    });

    test('開著書還原後，舊閱讀器收尾不會蓋掉還原的進度，重開可以繼續存', () async {
      const url = 'https://here.example/b/open';
      await shelve(url, ['第1章', '第2章', '第3章']);
      final old = await openReader(url);
      expect(await old.repository.inUse!.replacement(db.bookDao), isNull);
      await old.saveImmediately(
        const ReaderLocation(chapterIndex: 0, charOffset: 2),
      );
      await RestoreService().restoreFromZip(
        await backupOf('open.zip', url, chapterIndex: 2, title: '第3章'),
      );
      expect((await db.bookDao.getByUrl(url))!.charOffset, 120);
      final reopened = await old.repository.inUse!.replacement(db.bookDao);
      expect((reopened!.chapterIndex, reopened.charOffset), (2, 120));
      await old.saveImmediately(
        const ReaderLocation(chapterIndex: 0, charOffset: 2),
      );
      final restored = (await db.bookDao.getByUrl(url))!;
      expect((restored.chapterIndex, restored.charOffset), (2, 120));
      final fresh = await openReader(url);
      await fresh.saveImmediately(
        const ReaderLocation(chapterIndex: 2, charOffset: 128),
      );
      await old.flush();
      expect((await db.bookDao.getByUrl(url))!.charOffset, 128);
    });

    test('進度照章名對到這台目錄裡的同一章，章內位置不變', () async {
      const url = 'https://here.example/b/shifted';
      // 這台的目錄前面多一章「序章」，備份那台的第 2 章是這台的第 3 章。
      await shelve(url, ['序章', '第1章', '第2章', '第3章']);

      await RestoreService().restoreFromZip(
        await backupOf('shifted.zip', url, chapterIndex: 2, title: '第3章'),
      );

      final book = (await BookDao(db).getByUrl(url))!;
      expect(book.chapterIndex, 3);
      expect(book.durChapterTitle, '第3章');
      expect(book.charOffset, 120);
      expect(book.readerAnchorJson, isNull);
    });

    test('章名對不到時序號照備份的', () async {
      const url = 'https://here.example/b/unknown';
      await shelve(url, ['序章', '第1章', '第2章']);

      await RestoreService().restoreFromZip(
        await backupOf('unknown.zip', url, chapterIndex: 5, title: '第9章'),
      );

      final book = (await BookDao(db).getByUrl(url))!;
      expect(book.chapterIndex, 5);
      expect(book.durChapterTitle, '第9章');
      expect(book.charOffset, 120);
    });
  });

  group('設定也還原：不勾時設定保留這台的，資料照樣還原', () {
    /// 另一台手機的備份：設定與各種資料都有。[tag] 讓每個測試的資料各自
    /// 分得開（整個檔共用一個資料庫）。
    Future<File> otherPhoneZip(String name, {required String tag}) => writeZip(
      name,
      {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'config.json': jsonEncode({
          for (final task in AiTaskPreference.values)
            task.key: '備份的${task.title}',
          PreferKey.readerFontSize: 30.0,
          PreferKey.themeMode: 'dark',
          'sync.webdav.url': 'https://other.example/dav',
        }),
        'bookSource.json': jsonEncode([
          {'bookSourceUrl': 'https://$tag.example', 'bookSourceName': tag},
        ]),
        'bookshelf.json': jsonEncode([
          {
            'bookUrl': 'https://$tag.example/b/1',
            'origin': 'https://$tag.example',
            'name': '$tag的書',
            'author': '某人',
            'isInBookshelf': true,
            'chapterIndex': 7,
            'charOffset': 120,
          },
        ]),
        'replaceRule.json': jsonEncode([
          {
            'id': 1800000000000 + tag.length,
            'name': '$tag的規則',
            'pattern': '廣告',
            'replacement': '',
          },
        ]),
        'bookmark.json': jsonEncode([
          {
            'id': 1800000000000 + tag.length,
            'bookName': '$tag的書',
            'bookAuthor': '某人',
            'chapterIndex': 7,
            'chapterTitle': '第八章',
            'charOffset': 120,
            'excerpt': '$tag的書籤',
          },
        ]),
        'highlight.json': jsonEncode([
          {
            'id': 1800000000000123 + tag.length,
            'bookName': '$tag的書',
            'bookAuthor': '某人',
            'chapterIndex': 7,
            'charOffset': 120,
            'quote': '$tag的標註',
          },
        ]),
        'readRecord.json': jsonEncode([
          {'bookName': '$tag的書', 'deviceId': '', 'readTime': 42, 'lastRead': 1},
        ]),
        'cookie.json': jsonEncode([
          {'url': 'https://$tag.example', 'cookie': 'sid=$tag'},
        ]),
      },
    );

    /// 這台手機原本的設定：字級 18、深淺沒設過、自己的同步空間。
    Future<SharedPreferences> thisPhoneSettings() async {
      final prefs = await SharedPreferences.getInstance();
      for (final task in AiTaskPreference.values) {
        await task.write(prefs, '這台的${task.title}');
      }
      await prefs.setDouble(PreferKey.readerFontSize, 18.0);
      await prefs.remove(PreferKey.themeMode);
      await prefs.setString('sync.webdav.url', 'https://mine.example/dav');
      return prefs;
    }

    Future<void> expectDataRestored(String tag) async {
      expect(
        await BookSourceDao(db).getByUrl('https://$tag.example'),
        isNotNull,
      );
      final book = await BookDao(db).getByUrl('https://$tag.example/b/1');
      expect(book?.isInBookshelf, isTrue);
      expect(book?.chapterIndex, 7);
      expect(book?.charOffset, 120);
      expect(
        (await ReplaceRuleDao(db).getAll()).map((rule) => rule.name),
        contains('$tag的規則'),
      );
      expect(
        (await BookmarkDao(db).getAll()).map((mark) => mark.excerpt),
        contains('$tag的書籤'),
      );
      expect(
        (await HighlightDao(db).getAll()).map((mark) => mark.quote),
        contains('$tag的標註'),
      );
      expect((await ReadRecordDao(db).getByBookName('$tag的書'))?.readTime, 42);
      expect(
        (await CookieDao(db).getAll()).map((cookie) => cookie.cookie),
        contains('sid=$tag'),
      );
    }

    test('勾著時設定換成備份的', () async {
      final prefs = await thisPhoneSettings();

      final result = await RestoreService().restoreFromZip(
        await otherPhoneZip('with-settings.zip', tag: 'withset'),
      );

      expect(result.failedFiles, isEmpty);
      expect(prefs.getDouble(PreferKey.readerFontSize), 30.0);
      expect(prefs.getString(PreferKey.themeMode), 'dark');
      // 同步空間只屬於這台手機：舊備份帶著也不寫進來。
      expect(prefs.getString('sync.webdav.url'), 'https://mine.example/dav');
      for (final task in AiTaskPreference.values) {
        expect(await task.load(), '備份的${task.title}');
      }
      await expectDataRestored('withset');
    });

    test('舊備份裡的時間開關照備份的值', () async {
      final prefs = await thisPhoneSettings();
      final settings = await writeZip('old-clock.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'config.json': jsonEncode({PreferKey.readerUse24HourClock: false}),
      });

      await RestoreService().restoreFromZip(settings);

      expect(
        const ReaderPrefsRepository().read(prefs).clockFormat,
        ReaderClockFormat.hour12,
      );
    });

    test('備份的時間是跟隨手機：這台原本固定的也改成跟隨手機', () async {
      final prefs = await thisPhoneSettings();
      await prefs.setBool(PreferKey.readerUse24HourClock, false);

      final result = await RestoreService().restoreFromZip(
        await writeZip('phone-clock.zip', {
          'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
          'config.json': jsonEncode({PreferKey.readerUse24HourClock: null}),
        }),
      );

      expect(result.failedFiles, isEmpty);
      expect(
        const ReaderPrefsRepository().read(prefs).clockFormat,
        ReaderClockFormat.phone,
      );
    });

    test('更舊的備份沒有時間這一項：保留這台固定的', () async {
      final prefs = await thisPhoneSettings();
      await prefs.setBool(PreferKey.readerUse24HourClock, false);

      await RestoreService().restoreFromZip(
        await otherPhoneZip('no-clock.zip', tag: 'noclock'),
      );

      expect(
        const ReaderPrefsRepository().read(prefs).clockFormat,
        ReaderClockFormat.hour12,
      );
    });

    test('不勾時設定保留這台的', () async {
      final prefs = await thisPhoneSettings();

      final result = await RestoreService().restoreFromZip(
        await otherPhoneZip('without-settings.zip', tag: 'noset'),
        restoreSettings: false,
      );

      expect(result.failedFiles, isEmpty);
      expect(result.restoredAny, isTrue);
      expect(prefs.getDouble(PreferKey.readerFontSize), 18.0);
      expect(prefs.containsKey(PreferKey.themeMode), isFalse);
      expect(prefs.getString('sync.webdav.url'), 'https://mine.example/dav');
      for (final task in AiTaskPreference.values) {
        expect(await task.load(), '這台的${task.title}');
      }
      await expectDataRestored('noset');
    });

    test('不勾時只有設定的備份算沒有可還原的資料，讀不懂的設定檔也不算失敗', () async {
      final prefs = await thisPhoneSettings();
      final onlySettings = await writeZip('only-settings.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'config.json': jsonEncode({PreferKey.readerFontSize: 30.0}),
      });
      final brokenSettings = await writeZip('broken-settings.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'config.json': '{',
      });

      final only = await RestoreService().restoreFromZip(
        onlySettings,
        restoreSettings: false,
      );
      final broken = await RestoreService().restoreFromZip(
        brokenSettings,
        restoreSettings: false,
      );

      expect(only.restoredAny, isFalse);
      expect(only.failedFiles, isEmpty);
      expect(broken.failedFiles, isEmpty);
      expect(prefs.getDouble(PreferKey.readerFontSize), 18.0);
    });

    test('沒有 manifest 的備份（Legado 的路徑）不勾時也不套設定', () async {
      final prefs = await thisPhoneSettings();
      final zip = await writeZip('legado-with-config.zip', {
        'config.xml': '<?xml version="1.0"?><map></map>',
        'config.json': jsonEncode({PreferKey.readerFontSize: 30.0}),
        'bookSource.json': jsonEncode([
          {'bookSourceUrl': 'https://lgnoset.example', 'bookSourceName': '丙'},
        ]),
      });

      final result = await RestoreService().restoreFromZip(
        zip,
        restoreSettings: false,
      );

      expect(result.invalidArchive, isFalse);
      expect(prefs.getDouble(PreferKey.readerFontSize), 18.0);
      expect(
        await BookSourceDao(db).getByUrl('https://lgnoset.example'),
        isNotNull,
      );
    });
  });

  test('項目放在子資料夾裡時照它的檔名還原', () async {
    const origin = 'https://folder.example';
    final zip = await writeZip('folder.zip', {
      'backup/manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'backup/bookSource.json': jsonEncode([
        {'bookSourceUrl': origin, 'bookSourceName': '子資料夾'},
      ]),
      'backup/bookshelf.json': jsonEncode([
        {
          'bookUrl': '$origin/b',
          'origin': origin,
          'name': '資料夾書',
          'author': '某人',
          'isInBookshelf': true,
        },
      ]),
    });
    addTearDown(() async {
      await BookDao(db).deleteByUrl('$origin/b');
      await BookSourceDao(db).deleteByUrl(origin);
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, isEmpty);
    expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    expect(await BookDao(db).getByUrl('$origin/b'), isNotNull);
  });

  test('登入資料、書的檔與下載任務檔排在壓縮檔哪裡都照規則還原', () async {
    const origin = 'https://order.example';
    const bookUrl = '$origin/b';
    const bookmarkId = 1790000000999;
    final zip = await writeZip('restore-order.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      // 登入資料排最前：認出書源變數要用後面的書源（ADR 0089）。
      'cache.json': jsonEncode([
        {'key': 'v_${origin}_token', 'value': 't', 'deadline': 0},
      ]),
      // 書籤排在書的檔前面：方向要從最後的 bookshelf.json 算。
      'bookmark.json': jsonEncode([
        {
          'id': bookmarkId,
          'bookName': '順序書',
          'bookAuthor': '某人',
          'chapterIndex': 1,
          'chapterTitle': '第二章',
          'charOffset': 0,
          'excerpt': '一句',
        },
      ]),
      'bookSource.json': jsonEncode([
        {'bookSourceUrl': origin, 'bookSourceName': '順序'},
      ]),
      // 下載任務排最後。
      'downloadTask.json': jsonEncode([
        {'bookUrl': bookUrl, 'bookName': '順序書'},
      ]),
      'bookshelf.json': jsonEncode([
        {
          'bookUrl': bookUrl,
          'origin': origin,
          'name': '順序書',
          'author': '某人',
          'isInBookshelf': true,
          'readConfig': {'reverseToc': true},
        },
      ]),
    });
    addTearDown(() async {
      await BookDao(db).deleteByUrl(bookUrl);
      await BookSourceDao(db).deleteByUrl(origin);
      await BookmarkDao(db).deleteByIds([bookmarkId]);
      await DownloadDao(db).deleteByUrl(bookUrl);
      await CacheDao(db)
          .deleteKey(SourceCacheKeys.protect('v_${origin}_token'));
      DownloadService().tasks.removeWhere((task) => task.bookUrl == bookUrl);
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    expect(
      (await CacheDao(db).get(SourceCacheKeys.protect('v_${origin}_token')))
          ?.value,
      't',
    );
    final bookmark = (await BookmarkDao(
      db,
    ).getAll()).singleWhere((mark) => mark.id == bookmarkId);
    expect(bookmark.tocReversed, isTrue, reason: '方向要從最後的書的檔算');
    expect(await BookDao(db).getByUrl(bookUrl), isNotNull);
    expect(
      (await DownloadDao(db).getAll()).map((task) => task.bookUrl),
      contains(bookUrl),
    );
  });

  test('下載任務檔先讀時讀不懂，不會擋下其他資料，正式還原到它才記失敗', () async {
    const origin = 'https://broken-download.example';
    final zip = await writeZip('broken-download.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'downloadTask.json': '[{',
      'bookSource.json': jsonEncode([
        {'bookSourceUrl': origin, 'bookSourceName': '壞任務'},
      ]),
    });
    addTearDown(() => BookSourceDao(db).deleteByUrl(origin));

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, ['downloadTask.json']);
    expect(result.restoredAny, isTrue);
    expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
  });

  test('書的檔先讀時讀不懂，只有它失敗，書籤與書源照樣還原', () async {
    const origin = 'https://broken-books.example';
    const bookmarkId = 1790000000444;
    final zip = await writeZip('broken-books.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookSource.json': jsonEncode([
        {'bookSourceUrl': origin, 'bookSourceName': '壞書檔'},
      ]),
      'bookmark.json': jsonEncode([
        {
          'id': bookmarkId,
          'bookName': '沒有書的書籤',
          'chapterIndex': 0,
          'chapterTitle': '第一章',
          'excerpt': '一句',
        },
      ]),
      'bookshelf.json': '[{',
    });
    addTearDown(() async {
      await BookSourceDao(db).deleteByUrl(origin);
      await BookmarkDao(db).deleteByIds([bookmarkId]);
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, ['bookshelf.json']);
    expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    expect(
      (await BookmarkDao(db).getAll()).map((mark) => mark.id),
      contains(bookmarkId),
    );
  });

  test('逐檔解開時整包實際解壓總量照樣一起算，表頭謊報也擋得住', () async {
    const origin = 'https://sum.example';
    const ruleId = 1790000000777;
    final zip = await writeZip(
      'per-file-total.zip',
      {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': origin, 'bookSourceName': 'x' * 600},
        ]),
        'replaceRules.json': jsonEncode([
          {'id': ruleId, 'name': 'y' * 600, 'pattern': '廣告', 'replacement': ''},
        ]),
      },
      // 兩個檔各自的表頭都謊報很小：宣告的總量假裝沒超過，實際解開才擋。
      patch: (bytes) => patchZipEntry(
        patchZipEntry(bytes, 'bookSources.json', uncompressedSize: 10),
        'replaceRules.json',
        uncompressedSize: 10,
      ),
    );
    addTearDown(() async {
      await BookSourceDao(db).deleteByUrl(origin);
      await ReplaceRuleDao(db).deleteById(ruleId);
    });

    final result = await RestoreService().restoreFromZip(
      zip,
      limits: const ArchiveLimit(maxTotalBytes: 1000, maxEntryBytes: 4096),
    );

    expect(result.invalidArchive, isFalse);
    // 第一個檔放得下，第二個檔把整包加起來就超過了。
    expect(result.failedFiles, ['replaceRules.json']);
    expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    expect(
      (await ReplaceRuleDao(db).getAll()).map((rule) => rule.id),
      isNot(contains(ruleId)),
    );
  });

  test('還原途中備份檔被移走時中止，並放開先停下的下載', () async {
    const bookUrl = 'https://gone.example/b';
    final zip = await writeZip('gone.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'downloadTask.json': jsonEncode([
        {'bookUrl': bookUrl, 'bookName': '途中消失'},
      ]),
      'bookSource.json': jsonEncode([
        {'bookSourceUrl': 'https://gone.example', 'bookSourceName': '途中'},
      ]),
    });
    final service = DownloadService();
    service.beginTaskActivity(bookUrl);
    addTearDown(() {
      service.completeTaskActivity(bookUrl);
      service.tasks.removeWhere((task) => task.bookUrl == bookUrl);
    });

    final restoring = expectLater(
      RestoreService().restoreFromZip(zip),
      throwsA(isA<FileSystemException>()),
    );
    // 下載任務檔先讀、正在下載的書先停下；這時把備份檔移走。
    await waitUntil(() => service.isTaskRetiring(bookUrl));
    await zip.delete();
    service.completeTaskActivity(bookUrl);

    await restoring;
    expect(service.isTaskRetiring(bookUrl), isFalse);
    expect(await BookSourceDao(db).getByUrl('https://gone.example'), isNull);
  });

  test('還原一部分後備份檔才被移走：留著已還原的，回報中止', () async {
    const origin = 'https://half.example';
    const ruleId = 1790000000888;
    final zip = await writeZip('half.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookSources.json': jsonEncode([
        {'bookSourceUrl': origin, 'bookSourceName': '一半'},
      ]),
      'replaceRules.json': jsonEncode([
        {'id': ruleId, 'name': '後面', 'pattern': '廣告', 'replacement': ''},
      ]),
    });
    addTearDown(() => BookSourceDao(db).deleteByUrl(origin));
    afterSourceInsert.run = zip.deleteSync;

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.restoredAny, isTrue);
    expect(result.interrupted, isTrue);
    expect(await BookSourceDao(db).getByUrl(origin), isNotNull);
    expect(
      (await ReplaceRuleDao(db).getAll()).map((rule) => rule.id),
      isNot(contains(ruleId)),
    );
  });

  // 舊備份的檔不一定照書、正文、下載任務的順序排。
  test('正文先還原、書還沒寫進來時開 App 的清理才跑：正文、任務與書都留著', () async {
    final books = BookDao(db);
    final contents = ReaderChapterContentDao(db);
    final downloads = DownloadDao(db);
    Future<Map<String, Object?>> restore(
      String url, {
      required bool sweep,
    }) async {
      const origin = 'https://order.example';
      final content = _downloaded(origin, '讀得到的正文', bookUrl: url);
      final zip = await writeZip('order-$sweep.zip', {
        'manifest.json': jsonEncode({'schemaVersion': 24}),
        'downloadTask.json': jsonEncode([
          DownloadTask(
            bookUrl: url,
            bookName: '順序',
            status: DownloadTask.statusPaused,
            startChapterUrl: 'c1',
            endChapterUrl: 'c9',
          ).toJson(),
        ]),
        'readerChapterContent.json': jsonEncode([content]),
        'bookshelf.json': jsonEncode([
          {
            'bookUrl': url,
            'origin': origin,
            'name': '順序$sweep',
            'isInBookshelf': 1,
          },
        ]),
      });
      addTearDown(() async {
        await contents.deleteByBook(origin, url);
        await downloads.deleteByUrl(url);
        await books.deleteByUrl(url);
      });
      Future<void>? sweeping;
      if (sweep) {
        // 和開 App 時一樣，讀書與清理都從還原外面開始，不能沿用
        // 剛提交的交易或還原自己持有的清理鎖。
        afterContentCommit.run = Zone.current.bindCallback(() async {
          expect(await books.getByUrl(url), isNull);
          final running = BookStorageService().discardUnshelvedBooks();
          sweeping = running;
          await Future.any([
            running,
            Future<void>.delayed(const Duration(milliseconds: 500)),
          ]);
        });
      }
      final result = await RestoreService().restoreFromZip(zip);
      expect(result.failedFiles, isEmpty);
      expect(afterContentCommit.run, isNull);
      await sweeping;
      final tasks = (await downloads.getAll()).where(
        (task) => task.bookUrl == url,
      );
      return {
        'onShelf': (await books.getByUrl(url))?.isInBookshelf,
        'content': await contents.getContent(
          contentKey: content['contentKey']! as String,
        ),
        'tasks': [
          for (final task in tasks)
            (task.status, task.startChapterUrl, task.endChapterUrl),
        ],
      };
    }

    final alone = await restore('https://order.example/1', sweep: false);
    expect(alone, {
      'onShelf': true,
      'content': '讀得到的正文',
      'tasks': [(DownloadTask.statusPaused, 'c1', 'c9')],
    });
    expect(await restore('https://order.example/2', sweep: true), alone);
  });

  test('清理已經在跑時，還原等它做完才開始寫；還原失敗後清理照樣能跑', () async {
    const url = 'https://wait.example/b';
    final zip = await writeZip('wait.zip', {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookshelf.json': jsonEncode([
        {'bookUrl': url, 'origin': 's', 'name': '等', 'isInBookshelf': 1},
      ]),
    });
    addTearDown(() => BookDao(db).deleteByUrl(url));
    final cleaning = Completer<void>();
    final first = BookStorageService.withoutCleanup(() => cleaning.future);
    final restoring = RestoreService().restoreFromZip(zip);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await BookDao(db).getByUrl(url), isNull);
    cleaning.complete();
    await first;
    expect((await restoring).restoredAny, isTrue);
    expect(await BookDao(db).getByUrl(url), isNotNull);

    final second = Completer<void>();
    final hold = BookStorageService.withoutCleanup(() => second.future);
    final failing = expectLater(
      RestoreService().restoreFromZip(zip),
      throwsA(isA<FileSystemException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await zip.delete();
    second.complete();
    await hold;
    await failing;
    await BookStorageService().discardUnshelvedBooks().timeout(
      const Duration(seconds: 5),
    );
    expect(await BookDao(db).getByUrl(url), isNotNull);
  });

  test('舊備份裡讀不了的章不蓋掉這台讀得到的，這台沒有時照樣記下失敗', () async {
    const origin = 'https://unread.example';
    const url = '$origin/b';
    final contents = ReaderChapterContentDao(db);
    await BookDao(db).upsert(
      Book(bookUrl: url, origin: origin, name: '讀不了', isInBookshelf: true),
    );
    addTearDown(() async {
      await contents.deleteByBook(origin, url);
      await BookDao(db).deleteByUrl(url);
    });
    final unread = [
      ('blank', 1, ' \n'),
      ('failed-blank', 2, ' \n'),
      ('pending', 0, '半章'),
      ('failed', 2, '下載失敗'),
    ];
    for (final (chapter, _, _) in unread) {
      await contents.upsertEntry(
        ReaderChapterContentEntry.fromJson(
          _downloaded(origin, '這台的正文', chapterUrl: chapter),
        ),
      );
    }
    final zip = await writeZip('unread.zip', {
      'manifest.json': jsonEncode({'schemaVersion': 14}),
      'readerChapterContent.json': jsonEncode([
        for (final (chapter, status, text) in [
          ...unread,
          ('only-there', 2, '下載失敗'),
        ])
          {
            ..._downloaded(origin, text, chapterUrl: chapter),
            'status': status,
            'failureMessage': status == 2 ? text : null,
          },
        _downloaded(origin, '備份的正文', chapterUrl: 'good'),
      ]),
    });

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    final entries = {
      for (final entry in await contents.getEntriesByBookUrls([url]))
        entry.chapterUrl: (entry.status, entry.content),
    };
    const ready = ReaderChapterContentStatus.ready;
    expect(entries, {
      for (final (chapter, _, _) in unread) chapter: (ready, '這台的正文'),
      'only-there': (ReaderChapterContentStatus.failed, '下載失敗'),
      'good': (ready, '備份的正文'),
    });
  });
}
