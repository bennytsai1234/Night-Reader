import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;
import 'package:intl/intl.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source_serialization.dart';
import 'package:night_reader/core/app_update/app_version.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/content_quality_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/backup/backup_format.dart';
import 'package:night_reader/core/backup/login_data_backup.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/database/dao/recommendation_dao.dart';
import 'package:night_reader/core/recommendation/recommendation_settings.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:night_reader/core/sync/sync_settings.dart';

typedef _BackupAssetFile = ({File file, String entryName});

class BackupService {
  /// 只屬於這台手機的設定：不寫進備份，還原時也不套用（舊的備份可能帶著）。
  /// 這台在同步裡的名字與從別台還原進來的閱讀時間、下載佇列的「暫停全部」、
  /// 找過沒有書源的書、「離開時」（另一台不一定有指紋，ADR 0083），與同步
  /// 空間的種類、帳密（別人分享的備份一還原就送到對方的伺服器）。
  static final Set<String> deviceOnlyKeys = {
    SyncSettings.deviceIdKey,
    RestoredStats.prefKey,
    SyncSettings.lastSyncKey,
    SyncSettings.lastSyncSpaceKey,
    ...SyncSettings.spaceKeys,
    PreferKey.downloadsPausedAll,
    PreferKey.orphanedBooksSwitched,
    PreferKey.appCoverOnLeave,
    PreferKey.appLockMode,
    // AI 重排要各台重新按「同意並開啟」。
    RecommendationSettings.aiRerankEnabledKey,
    RecommendationSettings.aiRerankConsentKey,
  };

  RecommendationDao get _recommendationDao =>
      getIt.isRegistered<RecommendationDao>()
      ? getIt<RecommendationDao>()
      : RecommendationDao(getIt<AppDatabase>());

  static final BackupService _instance = BackupService._internal();
  factory BackupService() => _instance;
  BackupService._internal();

  /// 偏好設定裡含密碼、通行證或 API 金鑰的鍵。備份預設會帶，選「不包含
  /// 登入資料與 AI 金鑰」時略過。
  static const Set<String> secretPreferenceKeys = {AiRepairSettings.serviceKey};

  /// 備份檔案的 Schema 版本，應與 [AppDatabase.schemaVersion] 保持一致。
  int get currentSchemaVersion => getIt<AppDatabase>().schemaVersion;

  /// 執行全量備份並返回 ZIP 檔案路徑
  Future<File?> createBackupZip({
    BackupOptions options = const BackupOptions(),
  }) async {
    final backupTempDir = await AppStoragePaths.backupTempDir(
      ensureExists: true,
    );
    final backupFolder = Directory(p.join(backupTempDir.path, 'legado_backup'));
    if (await backupFolder.exists()) await backupFolder.delete(recursive: true);
    await backupFolder.create();

    final dateStr = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final zipPath = p.join(backupTempDir.path, 'backup-$dateStr.zip');
    final tmpZipPath = '$zipPath.tmp';

    try {
      // 0. 寫入備份 manifest（版本資訊，供還原時驗證）
      final version = await AppVersion.current();
      final prefs = await SharedPreferences.getInstance();
      final assets = await _collectBackupAssets();
      final manifest = {
        backupFormatKey: backupFormatVersion,
        'appVersion': version.versionName,
        'schemaVersion': currentSchemaVersion,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        includesSecretsKey: options.includeSecrets,
        extraFilesKey: {
          for (final kind in BackupAssetKind.values)
            BackupFormat.manifestCategoryOf(kind): assets[kind]?.length ?? 0,
        },
        // 這台在同步裡的名字：還原到另一台時，閱讀統計認得出哪些時間已經
        // 在雲端這台的那筆裡（`RestoredStats`）。
        'syncDeviceId': ?prefs.getString(SyncSettings.deviceIdKey),
        // readRecord.json 的閱讀時長照 Legado 寫成毫秒（[_legadoReadable]）。
        readTimeInMillisKey: true,
      };
      await File(p.join(backupFolder.path, 'manifest.json'))
          .writeAsString(jsonEncode(manifest));

      // 1. 導出資料庫表為 JSON (對標 Android Backup.kt)。書只帶書架上的，
      // 下載任務與已下載的正文也只帶它們的：書架以外的書是打開詳情或閱讀器
      // 時的暫存。抓失敗的章不帶，還原的那台自己重抓。
      final shelf = await getIt<BookDao>().getInBookshelf();
      final shelfOrigins = {
        for (final book in shelf) book.bookUrl: book.origin,
      };
      await _writeJson(backupFolder, 'bookshelf.json', shelf);
      await _writeJson(
        backupFolder,
        'bookSource.json',
        await getIt<BookSourceDao>().getAllFull(),
      );
      await _writeJson(
        backupFolder,
        'replaceRule.json',
        await getIt<ReplaceRuleDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'bookmark.json',
        await getIt<BookmarkDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'highlight.json',
        await getIt<HighlightDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'aiFind.json',
        await getIt<AiFindDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'bookGroup.json',
        await getIt<BookGroupDao>().getAll(),
      );
      if (getIt.isRegistered<BookClassificationDao>()) {
        await _writeJson(
          backupFolder,
          'bookClassification.json',
          await getIt<BookClassificationDao>().getAll(),
        );
      }
      await _writeJson(backupFolder, 'downloadTask.json', [
        for (final task in await getIt<DownloadDao>().getAll())
          if (shelfOrigins.containsKey(task.bookUrl)) task,
      ]);
      await _writeJson(backupFolder, 'readerChapterContent.json', [
        for (final entry
            in await getIt<ReaderChapterContentDao>().getEntriesByBookUrls(
              shelfOrigins.keys,
            ))
          if (entry.isReady && shelfOrigins[entry.bookUrl] == entry.origin)
            entry,
      ]);
      if (getIt.isRegistered<ContentQualityDao>()) {
        await _writeJson(backupFolder, 'chapterQuality.json', [
          for (final record
              in await getIt<ContentQualityDao>().getAllQualityRecords())
            if (shelfOrigins[record.bookUrl] == record.origin) record.toJson(),
        ]);
      }
      await _writeJson(
        backupFolder,
        'readRecord.json',
        await getIt<ReadRecordDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'readDay.json',
        await getIt<ReadRecordDao>().getAllDays(),
      );
      // 閱讀狀態與推薦回饋跟著書走；推薦快取與偏好結果可在本機重算，不進備份。
      await _writeJson(
        backupFolder,
        'readingStatus.json',
        await _recommendationDao.getAllStatuses(),
      );
      await _writeJson(
        backupFolder,
        'recommendationFeedback.json',
        await _recommendationDao.getAllFeedback(),
      );

      // 登入資料（ADR 0039）
      if (options.includeSecrets) {
        await _writeMaps(
          backupFolder,
          LoginDataBackup.cacheFile,
          await LoginDataBackup.exportCache(),
        );
        await _writeMaps(
          backupFolder,
          LoginDataBackup.cookieFile,
          await LoginDataBackup.exportCookies(),
        );
        await _writeMaps(
          backupFolder,
          LoginDataBackup.cookieJarFile,
          await LoginDataBackup.exportCookieJar(),
        );
      }

      // 2. 導出偏好設定 (對標 config.xml)
      final Map<String, dynamic> config = {};
      for (var key in prefs.getKeys()) {
        if (deviceOnlyKeys.contains(key)) continue;
        if (!options.includeSecrets && secretPreferenceKeys.contains(key)) {
          continue;
        }
        config[key] = prefs.get(key);
      }
      await File(p.join(backupFolder.path, 'config.json'))
          .writeAsString(jsonEncode(config));

      // 3. 打包為 ZIP（先寫暫存檔，再原子重新命名）
      final encoder = ZipFileEncoder();

      encoder.create(tmpZipPath);
      await for (var entity in backupFolder.list(recursive: true)) {
        if (entity is File) {
          await encoder.addFile(entity);
        }
      }
      for (final kind in BackupAssetKind.values) {
        for (final asset in assets[kind] ?? const <_BackupAssetFile>[]) {
          await encoder.addFile(asset.file, asset.entryName);
        }
      }
      await encoder.close();

      // 原子重新命名：確保不會寫到一半產生殘缺 ZIP
      final tmpFile = File(tmpZipPath);
      await tmpFile.rename(zipPath);

      // 新的寫好、改名成功後才刪其他備份：這次失敗時至少留著前一次的。
      await _deleteEarlierBackups(backupTempDir, keep: zipPath);

      return File(zipPath);
    } catch (e, stack) {
      AppLog.e('建立備份 ZIP 失敗: $e', error: e, stackTrace: stack);
      return null;
    } finally {
      // 攤開的資料與沒改名成功的暫存檔都不必留；打包失敗時也一樣。
      await _deleteQuietly(backupFolder);
      await _deleteQuietly(File(tmpZipPath));
    }
  }

  /// 收集不進 JSON 的檔案：本地書原檔、字型與 AI 對話。檔案直接串流進 ZIP，
  /// 不先複製一份到暫存資料夾。暫存檔、隱藏檔與非 `.json` 的對話檔不帶。
  Future<Map<BackupAssetKind, List<_BackupAssetFile>>>
  _collectBackupAssets() async {
    final result = <BackupAssetKind, List<_BackupAssetFile>>{};

    Future<void> collect(
      BackupAssetKind kind,
      Directory dir, {
      required bool recursive,
      required bool Function(String name) accept,
    }) async {
      final files = <_BackupAssetFile>[];
      try {
        if (await dir.exists()) {
          await for (final entity in dir.list(
            recursive: recursive,
            followLinks: false,
          )) {
            if (entity is! File) continue;
            final name = p.basename(entity.path);
            if (name.startsWith('.') ||
                name.endsWith('.part') ||
                name.endsWith('.tmp')) {
              continue;
            }
            if (!accept(name)) continue;
            final relative = BackupFormat.posixRelativePath(
              dir.path,
              entity.path,
            );
            if (!BackupFormat.isSafeRelativePath(relative)) continue;
            files.add((
              file: entity,
              entryName: BackupFormat.entryNameOf(kind, relative),
            ));
          }
        }
      } on FileSystemException catch (e) {
        AppLog.w('Backup: 讀取 ${p.basename(dir.path)} 失敗，略過：$e');
      }
      files.sort((a, b) => a.entryName.compareTo(b.entryName));
      result[kind] = files;
    }

    await collect(
      BackupAssetKind.localBooks,
      await AppStoragePaths.localBooksDir(),
      recursive: true,
      accept: (_) => true,
    );
    await collect(
      BackupAssetKind.fonts,
      await AppStoragePaths.fontsDir(),
      recursive: false,
      accept: (_) => true,
    );
    await collect(
      BackupAssetKind.aiConversations,
      await AppStoragePaths.aiConversationsDir(),
      recursive: false,
      accept: (name) => name.endsWith('.json'),
    );
    return result;
  }

  /// 刪掉用不到的暫存檔；刪不掉就留給系統或下次開 App 的清理，不讓備份
  /// 因此失敗。
  static Future<void> _deleteQuietly(FileSystemEntity entity) async {
    try {
      if (!await entity.exists()) return;
      if (entity is Directory) {
        await entity.delete(recursive: true);
      } else {
        await entity.delete();
      }
    } on FileSystemException catch (e) {
      AppLog.w('備份暫存刪不掉：${entity.path}（$e）');
    }
  }

  /// 留下這次寫好的 [keep]，同資料夾裡其他 `backup-*.zip` 都是舊的備份。
  static Future<void> _deleteEarlierBackups(
    Directory dir, {
    required String keep,
  }) async {
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File || entity.path == keep) continue;
        final name = p.basename(entity.path);
        if (!name.startsWith('backup-') || !name.endsWith('.zip')) continue;
        await _deleteQuietly(entity);
      }
    } on FileSystemException catch (e) {
      AppLog.w('刪除舊的備份檔失敗：$e');
    }
  }

  Future<void> _writeMaps(
    Directory folder,
    String name,
    List<Map<String, dynamic>> data,
  ) => File(p.join(folder.path, name)).writeAsString(jsonEncode(data));

  Future<void> _writeJson(
    Directory folder,
    String name,
    List<dynamic> data,
  ) async {
    final file = File(p.join(folder.path, name));
    final jsonList = data.map((e) {
      try {
        final json = (e as dynamic).toJson();
        return json is Map<String, dynamic>
            ? _legadoReadable(name, json)
            : json;
      } catch (err) {
        AppLog.w('Backup: toJson failed for item in $name: $err');
        return e;
      }
    }).toList();
    await file.writeAsString(jsonEncode(jsonList));
  }

  /// 同一份備份 Legado 也還原得了：Legado 用 Gson 整份讀，開關讀到 `1`／`0`、
  /// 閱讀設定讀到字串時整份放棄（書源還會改用舊格式讀成沒有規則的空殼，
  /// 蓋掉同網址的書源）。這裡只改備份檔：同步的紀錄照 `toJson` 算指紋，
  /// 改了會讓兩台認不出同一條規則。夜讀自己讀兩種寫法都認得。
  /// manifest 裡的這個鍵是 true：readRecord.json 的閱讀時長是毫秒。之前的
  /// 備份是秒。
  static const String readTimeInMillisKey = 'readTimeInMillis';

  static const Map<String, List<String>> _legadoSwitches = {
    'bookshelf.json': ['canUpdate', 'isInBookshelf'],
  };

  static Map<String, dynamic> _legadoReadable(
    String name,
    Map<String, dynamic> json,
  ) {
    switch (name) {
      // 書源與替換規則和匯出、分享共用同一份轉換。
      case 'bookSource.json':
        return BookSourceSerialization.legadoJsonOf(json);
      case 'replaceRule.json':
        return ReplaceRule.legadoJsonOf(json);
      // Legado 的閱讀時長以毫秒記（`ReadBook.upReadTime`）。
      case 'readRecord.json':
        return {...json, 'readTime': (json['readTime'] as int? ?? 0) * 1000};
      // Legado 的書籤照建立時間（`time`）認，位置與原文的欄位名不同。
      case 'bookmark.json':
        return {
          ...json,
          'time': (json['id'] as int? ?? 0) ~/ 1000,
          'chapterName': json['chapterTitle'],
          'chapterPos': json['charOffset'],
          'bookText': json['excerpt'],
        };
    }
    final switches = _legadoSwitches[name];
    if (switches == null) return json;
    final out = {
      ...json,
      for (final key in switches)
        if (json[key] is int) key: json[key] == 1,
    };
    if (name == 'bookshelf.json') {
      // Legado 的閱讀設定是物件；「模擬追讀」的起始日 Legado 存成日期物件，
      // 夜讀沒有這個功能，不帶。
      final config = json['readConfig'];
      if (config is String) {
        out['readConfig'] = (jsonDecode(config) as Map<String, dynamic>)
          ..remove('startDate');
      }
      // Legado 的閱讀進度欄位。
      out['durChapterIndex'] = json['chapterIndex'];
      out['durChapterPos'] = json['charOffset'];
    }
    return out;
  }
}
