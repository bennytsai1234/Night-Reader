import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:synchronized/synchronized.dart';
import 'package:night_reader/core/backup/chapter_backup.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:path/path.dart' as p;
import 'package:intl/intl.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/source/book_source_serialization.dart';
import 'package:night_reader/core/app_update/app_version.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/backup/login_data_backup.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:night_reader/core/sync/sync_settings.dart';

class BackupService {
  /// 只屬於這台手機的設定：不寫進備份，還原時也不套用（舊的備份可能帶著）。
  /// 這台在同步裡的名字與從別台還原進來的閱讀時間、下載佇列的「暫停全部」、
  /// 找過沒有書源的書、「離開時」（另一台不一定有指紋，ADR 0083）、聽有聲書的
  /// 代號、捲動時維持處理器速度在這台有沒有用、手機內建瀏覽器的標識（每台不同）
  /// 與用它通過檢查的網站（這台通過的，另一台不算），與同步空間的種類、帳密
  /// （別人分享的備份一還原就送到對方的伺服器）。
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
    PreferKey.audiobookListener,
    PreferKey.scrollBoost,
    PreferKey.webViewUserAgent,
    PreferKey.webViewUserAgentSites,
  };

  /// 「沒有值」本身就是一個選擇的設定：備份明寫 null，還原時照著清掉這台
  /// 的值。更舊的備份沒有這一項，還原時不動這台的；舊版 App 讀到 null 略過。
  static const Set<String> unsetIsChoiceKeys = {
    // 沒有值是「跟隨手機」。
    PreferKey.readerUse24HourClock,
  };

  static final BackupService _instance = BackupService._internal();
  factory BackupService() => _instance;
  BackupService._internal();

  /// 備份檔案的最低可讀版本。正文仍是舊版認得的同名 JSON 清單；
  /// 只改這台手機內部的表格時，不連帶要求其他裝置升級。
  static const int currentSchemaVersion = 24;

  final _writing = Lock();

  /// 開機補記等備份寫完再讀下一本書。
  bool get isWriting => _writing.locked;

  /// 每次共用同一個分享暫存位置，前一次讀回驗證完成才輪到下一次。
  Future<File?> createBackupZip({ArchiveLimit limits = ArchiveLimits.backup}) =>
      _writing.synchronized(() => _createBackupZip(limits));

  Future<File?> _createBackupZip(ArchiveLimit limits) async {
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
      final manifest = {
        'appVersion': version.versionName,
        'schemaVersion': currentSchemaVersion,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        // 這台在同步裡的名字：還原到另一台時，閱讀統計認得出哪些時間已經
        // 在雲端這台的那筆裡（`RestoredStats`）。
        'syncDeviceId': ?prefs.getString(SyncSettings.deviceIdKey),
        // readRecord.json 的閱讀時長照 Legado 寫成毫秒（[_legadoReadable]）。
        readTimeInMillisKey: true,
      };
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
        await getIt<BookSourceDao>().getAll(),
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
        'chapterTrace.json',
        await getIt<ChapterTraceDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'aiFind.json',
        await getIt<AiFindDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'readBookPrint.json',
        await getIt<ReadBookPrintDao>().getAll(),
      );
      await _writeJson(
        backupFolder,
        'bookGroup.json',
        await getIt<BookGroupDao>().getAll(),
      );
      await _writeJson(backupFolder, 'downloadTask.json', [
        for (final task in await getIt<DownloadDao>().getAll())
          if (shelfOrigins.containsKey(task.bookUrl)) task,
      ]);
      final counts = await ChapterBackup.write(
        backupFolder,
        getIt<ReaderChapterContentDao>(),
        shelfOrigins,
        limits,
      );
      await File(p.join(backupFolder.path, 'manifest.json')).writeAsString(
        jsonEncode({...manifest, ChapterBackup.manifestKey: counts}),
      );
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

      // 登入資料（ADR 0039）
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

      // 2. 導出偏好設定 (對標 config.xml)
      final Map<String, dynamic> config = {
        for (final key in unsetIsChoiceKeys) key: null,
      };
      for (var key in prefs.getKeys()) {
        if (deviceOnlyKeys.contains(key)) continue;
        config[key] = prefs.get(key);
      }
      await File(p.join(backupFolder.path, 'config.json'))
          .writeAsString(jsonEncode(config));

      // 3. 打包為 ZIP（先寫暫存檔，再原子重新命名）
      await Isolate.run(() => _packVerified(backupFolder, tmpZipPath, limits));

      // 原子重新命名：確保不會寫到一半產生殘缺 ZIP
      final tmpFile = File(tmpZipPath);
      await tmpFile.rename(zipPath);

      // 新的寫好、改名成功後才刪其他備份：這次失敗時至少留著前一次的。
      await _deleteEarlierBackups(backupTempDir, keep: zipPath);

      return File(zipPath);
    } on ArchiveLimitException catch (e, stack) {
      AppLog.e('備份超過還原上限', error: e, stackTrace: stack);
      rethrow;
    } catch (e, stack) {
      AppLog.e('建立備份 ZIP 失敗: $e', error: e, stackTrace: stack);
      return null;
    } finally {
      // 攤開的資料與沒改名成功的暫存檔都不必留；打包失敗時也一樣。
      await _deleteQuietly(backupFolder);
      await _deleteQuietly(File(tmpZipPath));
    }
  }

  /// 在背景打包，照還原相同的上限逐檔讀回。正文重複性高時，正常壓縮也
  /// 可能超過還原允許的倍數，改用不壓縮的方式重寫，還原端不用開例外。
  static void _packVerified(
    Directory folder,
    String path,
    ArchiveLimit limits,
  ) {
    final files = folder
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .toList();
    var total = 0;
    for (final file in files) {
      final bytes = file.lengthSync();
      if (bytes > limits.maxEntryBytes) {
        throw ArchiveLimitException(
          '單項備份資料超過 ${archiveSizeLabel(limits.maxEntryBytes)}，無法備份',
        );
      }
      total += bytes;
    }
    if (total > limits.maxTotalBytes || files.length > limits.maxEntries) {
      throw ArchiveLimitException(
        '資料超過備份上限（解開後最多 ${archiveSizeLabel(limits.maxTotalBytes)}）',
      );
    }
    void pack({bool compress = true}) {
      final zip = ZipFileEncoder()..create(path);
      try {
        for (final file in files) {
          final relative = p.relative(file.path, from: folder.path);
          final name = p.posix.fromUri(p.toUri(relative));
          final input = InputFileStream(file.path);
          try {
            final entry = ArchiveFile.stream(name, input);
            if (!compress) entry.compression = CompressionType.none;
            zip.addArchiveFile(entry);
          } finally {
            input.closeSync();
          }
        }
      } finally {
        zip.closeSync();
      }
    }

    pack();
    if (total > File(path).lengthSync() * limits.maxExpansionRatio) {
      pack(compress: false);
    }
    final archive = BoundedZipArchive.open(path, limits: limits);
    try {
      archive
        ..checkDeclaredSize()
        ..checkExpansion();
      if (archive.files.length != files.length) {
        throw const FormatException('備份項目不完整');
      }
      Object? decode(BoundedZipEntry entry) =>
          jsonDecode(utf8.decode(entry.read(verify: true)));
      final manifest = decode(archive.entry('manifest.json')!) as Map;
      final expected = ChapterBackup.parts(
        manifest[ChapterBackup.manifestKey],
        archive.files
            .map((e) => e.name)
            .where((name) => p.basename(name) == ChapterBackup.fileName),
      );
      for (final entry in archive.files) {
        if (entry.name == 'manifest.json') continue;
        final data = decode(entry);
        if (expected[entry.name] case final count?) {
          ChapterBackup.checked(data, count);
        } else if (entry.name == 'config.json' ? data is! Map : data is! List) {
          throw const FormatException('備份格式有誤');
        }
      }
    } finally {
      archive.close();
    }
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
        AppLog.w(
          'Backup: toJson failed for item in $name: ${loggableError(err)}',
        );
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
