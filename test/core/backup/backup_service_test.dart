import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/database/dao/cookie_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/read_book_print.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

/// 做一份備份，[entry] 讀出裡面的一個 JSON 檔。
Future<({File zip, dynamic Function(String name) entry})> _backUp() async {
  final zip = (await BackupService().createBackupZip())!;
  final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
  return (
    zip: zip,
    entry: (name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>)),
  );
}

void main() {
  late AppDatabase db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({'reader.fontSize': 20});
    PackageInfo.setMockInitialValues(
      appName: '夜讀',
      packageName: 'com.inkpage.reader',
      version: '0.3.3',
      buildNumber: '1',
      buildSignature: '',
    );
    final getIt = GetIt.instance;
    await getIt.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    getIt
      ..registerSingleton<AppDatabase>(db)
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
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
    await NetworkService().init(ephemeral: true);
  });

  tearDownAll(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  test('雷點清單隨設定備份與還原，清空後也能還原空清單', () async {
    const key = PreferKey.readerMineWords;
    final prefs = await SharedPreferences.getInstance();
    addTearDown(() => prefs.remove(key));
    for (final words in [
      <String>['失憶', '背叛'],
      <String>[],
    ]) {
      await prefs.setStringList(key, words);
      final backup = await _backUp();
      expect(backup.entry('config.json')[key], words);
      await prefs.setStringList(key, ['舊詞']);
      final result = await RestoreService().restoreFromZip(backup.zip);
      expect(result.failedFiles, isEmpty);
      expect(prefs.getStringList(key), words);
    }
  });

  test('大量可高度壓縮的離線正文分批備份，每章都讀得回來', () async {
    const url = 'https://backup.example/long';
    const origin = 'https://backup.example';
    final dao = db.readerChapterContentDao;
    addTearDown(() async {
      await dao.deleteByBook(origin, url);
      await db.bookDao.deleteByUrl(url);
    });
    await db.bookDao.upsert(
      Book(bookUrl: url, origin: origin, name: '長書', isInBookshelf: true),
    );
    const chapters = 80;
    final text = '文' * 24000;
    for (var i = 0; i < chapters; i++) {
      await dao.saveContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: origin,
          bookUrl: url,
          chapterUrl: '$url/$i',
        ),
        origin: origin,
        bookUrl: url,
        chapterUrl: '$url/$i',
        chapterIndex: i,
        content: '$i$text',
        updatedAt: i + 1,
      );
    }
    final zip = (await BackupService().createBackupZip())!;
    await dao.deleteByBook(origin, url);
    await db.bookDao.deleteByUrl(url);
    final result = await RestoreService().restoreFromZip(zip);
    expect(result.invalidArchive, isFalse);
    expect(result.failedFiles, isEmpty);
    final stored = await dao.getStoredChapterUrls(origin: origin, bookUrl: url);
    expect(stored, hasLength(chapters));
    final entries = ZipDecoder().decodeBytes(await zip.readAsBytes());
    final parts = entries.files.where(
      (file) => p.basename(file.name) == 'readerChapterContent.json',
    );
    expect(parts.length, greaterThan(1));
    for (final i in [0, chapters - 1]) {
      expect(
        await dao.getContent(
          contentKey: ReaderChapterContentDao.contentKey(
            origin: origin,
            bookUrl: url,
            chapterUrl: '$url/$i',
          ),
        ),
        '$i$text',
      );
    }
  });

  test('沒有書源的書備份再還原，書與已下載的正文都還在', () async {
    const url = 'https://backup.example/no-source';
    final dao = db.readerChapterContentDao;
    final key = ReaderChapterContentDao.contentKey(
      origin: '',
      bookUrl: url,
      chapterUrl: '$url/0',
    );
    Future<void> clear() async {
      await dao.deleteByBook('', url);
      await db.bookDao.deleteByUrl(url);
    }

    addTearDown(clear);
    await db.bookDao.upsert(
      Book(bookUrl: url, origin: '', name: '無書源', isInBookshelf: true),
    );
    await dao.saveContent(
      contentKey: key,
      origin: '',
      bookUrl: url,
      chapterUrl: '$url/0',
      chapterIndex: 0,
      content: '還讀得到的正文',
      updatedAt: 1,
    );
    final zip = (await BackupService().createBackupZip())!;
    await clear();

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    expect((await db.bookDao.getByUrl(url))?.isInBookshelf, isTrue);
    expect(await dao.getContent(contentKey: key), '還讀得到的正文');
  });

  test('備份裡只有空白的章節不蓋掉這台已下載的正文', () async {
    const url = 'https://backup.example/blank';
    const origin = 'https://backup.example';
    final dao = db.readerChapterContentDao;
    final key = ReaderChapterContentDao.contentKey(
      origin: origin,
      bookUrl: url,
      chapterUrl: '$url/0',
    );
    Future<void> save(String content) => dao.saveContent(
      contentKey: key,
      origin: origin,
      bookUrl: url,
      chapterUrl: '$url/0',
      chapterIndex: 0,
      content: content,
      updatedAt: 1,
    );
    addTearDown(() async {
      await dao.deleteByBook(origin, url);
      await db.bookDao.deleteByUrl(url);
    });
    await db.bookDao.upsert(
      Book(bookUrl: url, origin: origin, name: '空白章', isInBookshelf: true),
    );
    await save(' \u3000\n');
    final zip = (await BackupService().createBackupZip())!;
    await save('這台的正文');

    final result = await RestoreService().restoreFromZip(zip);

    expect(result.failedFiles, isEmpty);
    expect(await dao.getContent(contentKey: key), '這台的正文');
  });

  test('備份總量或其中一項放不下，不替換上一份能還原的備份', () async {
    final zip = (await BackupService().createBackupZip())!;
    final previous = await zip.readAsBytes();
    for (final limit in const [
      ArchiveLimit(maxTotalBytes: 1 << 20, maxEntryBytes: 32),
      ArchiveLimit(maxTotalBytes: 96, maxEntryBytes: 1 << 20),
      ArchiveLimit(
        maxTotalBytes: 1 << 20,
        maxEntryBytes: 1 << 20,
        maxEntries: 2,
      ),
    ]) {
      await expectLater(
        BackupService().createBackupZip(limits: limit),
        throwsA(isA<ArchiveLimitException>()),
      );
      expect(await zip.readAsBytes(), previous);
      expect(File('${zip.path}.tmp').existsSync(), isFalse);
    }
  });

  test('the backup zip is complete once createBackupZip returns', () async {
    await BookSourceDao(db).upsert(
      BookSource(bookSourceUrl: 'https://a.example', bookSourceName: '甲'),
    );

    // 這台手機自己的設定不進備份（ADR 0083、0039）：離開時與同步空間的
    // 種類、帳密都不帶。
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(PreferKey.appLockMode, 'onLeave');
    await prefs.setBool(PreferKey.appCoverOnLeave, true);
    await prefs.setString(PreferKey.webViewUserAgent, 'ThisPhone/1');
    await prefs.setStringList(PreferKey.webViewUserAgentSites, ['a.example']);
    await prefs.setString('sync.space', 'webdav');
    await prefs.setString('sync.webdav.url', 'https://dav.example/dav');
    await prefs.setString('sync.webdav.user', 'me');
    await prefs.setString('sync.webdav.password', 'secret');
    await prefs.setString('sync.google.account', 'me@example.com');
    for (final task in AiTaskPreference.values) {
      await task.write(prefs, task.title);
    }

    final zip = await BackupService().createBackupZip();

    expect(zip, isNotNull);
    expect(await zip!.exists(), isTrue);
    expect(
      await zip.parent.list().map((e) => e.path).toList(),
      isNot(contains(endsWith('.tmp'))),
    );

    final archive = ZipDecoder().decodeBytes(await zip.readAsBytes());
    String entry(String name) =>
        utf8.decode(archive.findFile(name)!.content as List<int>);

    expect(
      archive.files.map((f) => f.name),
      containsAll([
        'manifest.json',
        'bookshelf.json',
        'bookSource.json',
        'replaceRule.json',
        'bookGroup.json',
        'chapterTrace.json',
        'downloadTask.json',
        'readerChapterContent.json',
        'readRecord.json',
        'cache.json',
        'cookie.json',
        'cookieJar.json',
        'config.json',
      ]),
    );
    expect(jsonDecode(entry('manifest.json'))['appVersion'], '0.3.3');
    expect(
      jsonDecode(entry('bookSource.json')).single['bookSourceUrl'],
      'https://a.example',
    );
    final config = jsonDecode(entry('config.json')) as Map<String, dynamic>;
    expect(config['reader.fontSize'], 20);
    for (final task in AiTaskPreference.values) {
      expect(config[task.key], task.title);
    }
    // 沒有值是「跟隨手機」，要明寫出來，還原到固定了的手機才會改回來。
    expect(config, containsPair(PreferKey.readerUse24HourClock, null));
    expect(config.keys, isNot(contains(PreferKey.appLockMode)));
    expect(config.keys, isNot(contains(PreferKey.appCoverOnLeave)));
    expect(config.keys, isNot(contains(PreferKey.webViewUserAgent)));
    expect(config.keys, isNot(contains(PreferKey.webViewUserAgentSites)));
    for (final key in SyncSettings.spaceKeys) {
      expect(config.keys, isNot(contains(key)), reason: key);
    }
  });

  test('the backup carries only shelf books, their downloads and the chapters '
      'downloaded for them', () async {
    const origin = 'https://a.example';
    for (final (url, onShelf) in [('shelf', true), ('preview', false)]) {
      await BookDao(db).upsert(
        Book(bookUrl: url, origin: origin, name: url, isInBookshelf: onShelf),
      );
      await DownloadDao(db).upsert(DownloadTask(bookUrl: url, bookName: url));
    }
    Future<void> save(String bookUrl, String chapter, {String o = origin}) =>
        ReaderChapterContentDao(db).saveContent(
          contentKey: ReaderChapterContentDao.contentKey(
            origin: o,
            bookUrl: bookUrl,
            chapterUrl: chapter,
          ),
          origin: o,
          bookUrl: bookUrl,
          chapterUrl: chapter,
          chapterIndex: 0,
          content: '正文',
          updatedAt: 1,
        );
    await save('shelf', 'c1');
    await save('shelf', 'c2', o: 'https://old.example');
    await save('preview', 'c1');
    await ReaderChapterContentDao(db).saveFailure(
      contentKey: ReaderChapterContentDao.contentKey(
        origin: origin,
        bookUrl: 'shelf',
        chapterUrl: 'c3',
      ),
      origin: origin,
      bookUrl: 'shelf',
      chapterUrl: 'c3',
      chapterIndex: 2,
      message: '找不到書源',
      updatedAt: 1,
    );

    final (:zip, :entry) = await _backUp();

    expect(entry('bookshelf.json').map((book) => book['bookUrl']), ['shelf']);
    expect(entry('downloadTask.json').map((task) => task['bookUrl']), [
      'shelf',
    ]);
    expect(
      entry('readerChapterContent.json')
          .map((content) => '${content['bookUrl']} ${content['chapterUrl']}'),
      ['shelf c1'],
    );
  });

  test('書架、書源與替換規則照 Legado 讀得懂的型別寫（開關是 true／false）', () async {
    await BookDao(db).upsert(
      Book(
        bookUrl: 'legado-shelf',
        origin: 'https://a.example',
        name: '書',
        isInBookshelf: true,
        chapterIndex: 5,
        charOffset: 9,
        readConfig: ReadConfig(reSegment: true),
      ),
    );
    await BookSourceDao(db).upsert(
      BookSource(bookSourceUrl: 'https://b.example', bookSourceName: '乙'),
    );
    await ReplaceRuleDao(db)
        .upsert(ReplaceRule(id: 7, name: '規則', pattern: 'a', scopeTitle: true));

    final (:zip, :entry) = await _backUp();

    final book = entry('bookshelf.json')
        .firstWhere((b) => b['bookUrl'] == 'legado-shelf');
    expect(book['canUpdate'], isTrue);
    expect(book['isInBookshelf'], isTrue);
    expect(book['readConfig'], isA<Map<String, dynamic>>());
    expect(book['readConfig']['reSegment'], isTrue);
    expect(book['durChapterIndex'], 5);
    expect(book['durChapterPos'], 9);
    final source = entry('bookSource.json')
        .firstWhere((s) => s['bookSourceUrl'] == 'https://b.example');
    expect(source['enabled'], isTrue);
    expect(source['enabledExplore'], isA<bool>());
    expect(source['enabledCookieJar'], isA<bool>());
    final rule = entry('replaceRule.json').firstWhere((r) => r['id'] == 7);
    expect(
      [
        rule['scopeTitle'],
        rule['scopeContent'],
        rule['isEnabled'],
        rule['isRegex'],
      ],
      [true, true, true, true],
    );
  });

  test('備份裡的書源與替換規則：照 toJson 的欄位與順序，只有開關換成 true／false', () async {
    final source = BookSource(
      bookSourceUrl: 'https://exact.example',
      bookSourceName: '丙',
      enabled: false,
      enabledExplore: true,
      enabledCookieJar: false,
    );
    final rule = ReplaceRule(
      id: 9,
      name: '規則丙',
      pattern: 'c',
      scopeTitle: true,
      scopeContent: false,
      isEnabled: false,
    );
    await BookSourceDao(db).upsert(source);
    await ReplaceRuleDao(db).upsert(rule);

    final (:zip, :entry) = await _backUp();

    final storedSource = (await BookSourceDao(db)
        .getByUrl(source.bookSourceUrl))!;
    final storedRule = (await ReplaceRuleDao(
      db,
    ).getAll()).firstWhere((r) => r.id == 9);
    expect(
      jsonEncode(
        entry('bookSource.json')
            .firstWhere((s) => s['bookSourceUrl'] == source.bookSourceUrl),
      ),
      jsonEncode({
        ...storedSource.toJson(),
        'enabled': false,
        'enabledExplore': true,
        'enabledCookieJar': false,
      }),
    );
    expect(
      jsonEncode(entry('replaceRule.json').firstWhere((r) => r['id'] == 9)),
      jsonEncode({
        ...storedRule.toJson(),
        'scopeTitle': true,
        'scopeContent': false,
        'isEnabled': false,
        'isRegex': true,
      }),
    );
  });

  test('閱讀時長照 Legado 寫成毫秒、書籤多寫 Legado 的欄位，夜讀還原回來不變', () async {
    await ReadRecordDao(db).restoreByBookName(
      ReadRecord(deviceId: 'd', bookName: '時長書', readTime: 7200, lastRead: 5),
    );
    await BookmarkDao(db).upsertAll([
      Bookmark(
        id: 1700000000123456,
        bookName: '時長書',
        chapterIndex: 2,
        chapterTitle: '第三章',
        charOffset: 40,
        excerpt: '這一句',
      ),
    ]);

    final (:zip, :entry) = await _backUp();

    expect(entry('manifest.json')['readTimeInMillis'], isTrue);
    final record = (entry('readRecord.json') as List).firstWhere(
      (r) => r['bookName'] == '時長書',
    );
    expect(record['readTime'], 7200000);
    final mark = (entry('bookmark.json') as List).firstWhere(
      (b) => b['bookName'] == '時長書',
    );
    expect(mark['time'], 1700000000123);
    expect(mark['chapterName'], '第三章');
    expect(mark['chapterPos'], 40);
    expect(mark['bookText'], '這一句');

    // 夜讀還原自己的備份：時長換回秒、書籤照 id。
    await ReadRecordDao(db).clearAll();
    final marks = BookmarkDao(db);
    await marks.deleteByIds((await marks.getAll()).map((b) => b.id));
    await RestoreService().restoreFromZip(zip);
    expect((await ReadRecordDao(db).getByBookName('時長書'))?.readTime, 7200);
    final restored = (await marks.getAll()).firstWhere(
      (b) => b.bookName == '時長書',
    );
    expect(restored.id, 1700000000123456);
    expect(restored.charOffset, 40);
  });

  test('打包完刪掉攤開的資料，成功時清掉同資料夾的舊備份、留下新的', () async {
    final dir = await AppStoragePaths.backupTempDir(ensureExists: true);
    final stale = File(p.join(dir.path, 'backup-2020-01-01.zip'))
      ..writeAsStringSync('old');

    final zip = await BackupService().createBackupZip();

    expect(zip, isNotNull);
    expect(await zip!.exists(), isTrue);
    expect(
      await Directory(p.join(dir.path, 'legado_backup')).exists(),
      isFalse,
    );
    expect(await stale.exists(), isFalse);
    expect(await dir.list().map((e) => p.basename(e.path)).toList(), [
      p.basename(zip.path),
    ]);
  });

  test('打包失敗也刪掉攤開的資料與沒改名成功的暫存檔', () async {
    final dir = await AppStoragePaths.backupTempDir(ensureExists: true);
    final zipPath = p.join(
      dir.path,
      'backup-${DateFormat('yyyy-MM-dd').format(DateTime.now())}.zip',
    );
    // 目標位置放著資料夾，重新命名一定失敗。
    final existing = File(zipPath);
    if (await existing.exists()) await existing.delete();
    final blocker = await Directory(zipPath).create();
    addTearDown(() => blocker.delete(recursive: true));

    final zip = await BackupService().createBackupZip();

    expect(zip, isNull);
    expect(
      await Directory(p.join(dir.path, 'legado_backup')).exists(),
      isFalse,
    );
    expect(await File('$zipPath.tmp').exists(), isFalse);
  });

  test('分組的識別碼匯出再還原原樣回來，Legado 固定分組不帶', () async {
    final dao = BookGroupDao(db);
    await dao.upsert(
      BookGroup(groupId: 8, groupName: '武俠', order: 1, syncId: 'group-8'),
    );
    await dao.upsert(
      BookGroup(groupId: 16, groupName: '科幻', order: 0, syncId: 'group-16'),
    );
    await dao.upsert(BookGroup(groupId: BookGroup.idLocal, groupName: '本地'));

    final (:zip, :entry) = await _backUp();
    final exported = entry('bookGroup.json');
    expect(
      {for (final group in exported) group['groupId']: group['syncId']},
      {8: 'group-8', 16: 'group-16', BookGroup.idLocal: null},
      reason: '讀者分組照 toJson 帶識別碼，固定分組沒有',
    );

    // 還原到空的分組表：照備份的識別碼回來，不被本機影響。
    await db.customStatement('DELETE FROM book_groups');
    final result = await RestoreService().restoreFromZip(zip);
    expect(result.failedFiles, isEmpty);
    final restored = {
      for (final group in await dao.getAll()) group.groupId: group,
    };
    expect(restored[8]!.syncId, 'group-8');
    expect(restored[16]!.syncId, 'group-16');
    expect(restored[BookGroup.idLocal]!.syncId, isNull);
  });

  test('讀過的書的指紋跟著備份走，還原時和這台的合成一筆', () async {
    final dao = db.readBookPrintDao;
    ReadBookPrint entry(String name, int bytes, int readAt) => ReadBookPrint(
      bookName: name,
      bookAuthor: '佚名',
      print: Uint8List.fromList(List.filled(bytes, 7)),
      readAt: readAt,
    );
    await dao.merge(entry('備份裡的', 8, 100));
    await dao.merge(entry('兩台都有', 8, 100));
    final (:zip, entry: _) = await _backUp();

    await db.customStatement('DELETE FROM read_book_prints');
    await dao.merge(entry('兩台都有', 12, 300));
    await dao.acknowledge('兩台都有', '佚名');
    await dao.merge(entry('只在這台', 8, 200));
    final result = await RestoreService().restoreFromZip(zip);
    expect(result.failedFiles, isEmpty);

    final restored = {
      for (final entry in await dao.getAll()) entry.bookName: entry,
    };
    expect(restored.keys, {'備份裡的', '兩台都有', '只在這台'});
    expect(restored['備份裡的']!.print, List.filled(8, 7));
    expect(restored['備份裡的']!.readAt, 100);
    final merged = restored['兩台都有']!;
    expect(merged.print, hasLength(12));
    expect(merged.readAt, 100);
    expect(merged.acknowledged, isTrue);
  });

  test('備份裡損壞或超長的指紋不能蓋過本機正常紀錄', () async {
    for (final length in [13, 2004]) {
      final restored = ReadBookPrint.fromJson({
        'bookName': '同一本',
        'print': base64Encode(Uint8List(length)),
      });
      final local = ReadBookPrint(bookName: '同一本', print: Uint8List(12));
      expect(local.mergedWith(restored).print, hasLength(12));
    }
  });
}
