import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:intl/intl.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/database/dao/cookie_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/content_quality_dao.dart';
import 'package:night_reader/core/content_quality/content_quality.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/database/dao/recommendation_dao.dart';
import 'package:night_reader/core/models/recommendation/reading_status.dart';
import 'package:night_reader/core/models/recommendation/recommendation_models.dart';
import 'package:night_reader/core/recommendation/recommendation_settings.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/restore_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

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
      ..registerSingleton<BookClassificationDao>(BookClassificationDao(db))
      ..registerSingleton<DownloadDao>(DownloadDao(db))
      ..registerSingleton<ReadRecordDao>(ReadRecordDao(db))
      ..registerSingleton<BookmarkDao>(BookmarkDao(db))
      ..registerSingleton<HighlightDao>(HighlightDao(db))
      ..registerSingleton<AiFindDao>(AiFindDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db))
      ..registerSingleton<ContentQualityDao>(ContentQualityDao(db))
      ..registerSingleton<CacheDao>(CacheDao(db))
      ..registerSingleton<CookieDao>(CookieDao(db));
    await NetworkService().init(ephemeral: true);
  });

  tearDownAll(() async {
    await db.close();
    await GetIt.instance.reset();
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
    await prefs.setString('sync.space', 'webdav');
    await prefs.setString('sync.webdav.url', 'https://dav.example/dav');
    await prefs.setString('sync.webdav.user', 'me');
    await prefs.setString('sync.webdav.password', 'secret');
    await prefs.setString('sync.google.account', 'me@example.com');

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
    expect(config.keys, isNot(contains(PreferKey.appLockMode)));
    expect(config.keys, isNot(contains(PreferKey.appCoverOnLeave)));
    for (final key in SyncSettings.spaceKeys) {
      expect(config.keys, isNot(contains(key)), reason: key);
    }
  });

  test('backup includes shelf metadata and classifications', () async {
    const url = 'https://meta.example/1';
    await BookDao(db).upsert(
      Book(
        bookUrl: url,
        origin: 'https://meta.example',
        name: '元資料書',
        isInBookshelf: true,
        wordCountInt: 54321,
        shelfStatus: 'completed',
        shelfStatusLocked: true,
      ),
    );
    await BookClassificationDao(db).upsert(
      BookClassification(
        bookKey: url,
        categoryId: 'xuanhuan.dongfang',
        tags: const ['tag.xitong'],
        source: ClassificationSource.user,
        locked: true,
        taxonomyVersion: 1,
        updatedAt: 77,
      ),
    );
    addTearDown(() async {
      await BookDao(db).deleteByUrl(url);
      await BookClassificationDao(db).deleteByKey(url);
    });
    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    List<dynamic> entry(String name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>));

    final book = entry('bookshelf.json').firstWhere((b) => b['bookUrl'] == url);
    expect(book['wordCountInt'], 54321);
    expect(book['shelfStatus'], 'completed');
    expect(book['shelfStatusLocked'], 1);
    final classification = entry('bookClassification.json')
        .where((c) => c['bookKey'] == url)
        .single;
    expect(classification['categoryId'], 'xuanhuan.dongfang');
    expect(classification['tags'], ['tag.xitong']);
    expect(classification['source'], 'user');
    expect(classification['locked'], isTrue);
    expect(classification['taxonomyVersion'], 1);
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

    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    List<dynamic> entry(String name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>));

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

  test('backup includes quality records only for shelf books', () async {
    await BookDao(db).upsert(
      Book(
        bookUrl: 'quality-shelf',
        origin: 'https://q.example',
        name: '有異常',
        isInBookshelf: true,
      ),
    );
    final dao = ContentQualityDao(db);
    for (final url in ['quality-shelf', 'quality-preview']) {
      await dao.upsertQualityRecord(
        ChapterQualityRecord(
          origin: 'https://q.example',
          bookUrl: url,
          chapterIndex: 1,
          chapterUrl: '$url/c1',
          contentHash: 'h',
          kind: ContentQualityKind.wrongBook,
          confidence: ContentQualityConfidence.high,
          reasons: const ['疑似串書'],
          detectedAt: 1,
          updatedAt: 1,
        ),
      );
    }
    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    final quality = jsonDecode(
      utf8.decode(
        archive.findFile('chapterQuality.json')!.content as List<int>,
      ),
    ) as List;
    expect(quality.map((item) => item['bookUrl']), contains('quality-shelf'));
    expect(
      quality.map((item) => item['bookUrl']),
      isNot(contains('quality-preview')),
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

    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    List<dynamic> entry(String name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>));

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

    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    List<dynamic> entry(String name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>));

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

    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    dynamic entry(String name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>));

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

    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    List<dynamic> entry(String name) =>
        jsonDecode(utf8.decode(archive.findFile(name)!.content as List<int>));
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

  test('閱讀狀態與推薦回饋進備份，還原回來；AI 重排同意不進備份', () async {
    final dao = RecommendationDao(db);
    await dao.applyStatus(
      const ReadingStatusRecord(
        recordName: '書A',
        bookUrl: 'https://a.example/1',
        status: BookReadingStatus.finished,
        updatedAt: 500,
        lastChapterPromptedAt: 450,
      ),
    );
    await dao.applyFeedback(
      const RecommendationFeedbackRecord(
        recordName: '書A',
        bookUrl: 'https://a.example/1',
        bookName: '書A',
        author: '作者',
        kind: '玄幻',
        action: RecommendationFeedbackAction.like,
        createdAt: 600,
      ),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(RecommendationSettings.aiRerankEnabledKey, true);
    await prefs.setBool(RecommendationSettings.aiRerankConsentKey, true);
    addTearDown(() async {
      await prefs.remove(RecommendationSettings.aiRerankEnabledKey);
      await prefs.remove(RecommendationSettings.aiRerankConsentKey);
    });

    final zip = await BackupService().createBackupZip();
    final archive = ZipDecoder().decodeBytes(await zip!.readAsBytes());
    Object? entry(String name) {
      final file = archive.findFile(name);
      return file == null
          ? null
          : jsonDecode(utf8.decode(file.content as List<int>));
    }

    expect(entry('readingStatus.json'), [
      {
        'recordName': '書A',
        'bookUrl': 'https://a.example/1',
        'status': 'finished',
        'updatedAt': 500,
        'lastChapterPromptedAt': 450,
      },
    ]);
    expect((entry('recommendationFeedback.json') as List).single, {
      'recordName': '書A',
      'bookUrl': 'https://a.example/1',
      'bookName': '書A',
      'author': '作者',
      'kind': '玄幻',
      'action': 'like',
      'createdAt': 600,
    });
    final config = entry('config.json') as Map<String, dynamic>;
    expect(config, isNot(contains(RecommendationSettings.aiRerankEnabledKey)));
    expect(config, isNot(contains(RecommendationSettings.aiRerankConsentKey)));

    await dao.removeStatus('書A');
    await dao.removeFeedback('書A', RecommendationFeedbackAction.like);
    final result = await RestoreService().restoreFromZip(zip);
    expect(result.failedFiles, isEmpty);
    final status = await dao.getStatus('書A');
    expect(status?.status, BookReadingStatus.finished);
    expect(status?.updatedAt, 500);
    expect(status?.lastChapterPromptedAt, 450);
    final feedback = await dao.getFeedback(
      '書A',
      RecommendationFeedbackAction.like,
    );
    expect(feedback?.createdAt, 600);
    expect(feedback?.bookName, '書A');
  });
}
