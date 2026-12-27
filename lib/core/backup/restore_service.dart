import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:night_reader/core/backup/backup_service.dart';
import 'package:night_reader/core/backup/backup_format.dart';
import 'package:night_reader/core/backup/login_data_backup.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/recommendation_dao.dart';
import 'package:night_reader/core/models/recommendation/recommendation_models.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/json_read.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:uuid/uuid.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/reading/read_record.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';
import 'package:night_reader/core/content_quality/content_quality.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/content_quality_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/sync/read_stats_sync.dart';
import 'package:path/path.dart' as p;

/// ZIP 裡的一個檔案：項目在壓縮檔裡的完整名字（可能在子資料夾裡）與只看
/// 檔名的 [fileName]。
typedef _BackupFile = ({String entryName, String fileName});
typedef _DecodedFile = ({String fileName, Object? decoded, Object? error});

/// 第一階段讀到的東西：目錄、manifest、附帶的原檔，以及讀 manifest 用掉的
/// 位元組。
typedef _BackupOutline = ({
  Map<String, dynamic>? manifest,
  Object? manifestError,
  Object? archiveError,
  List<_BackupFile> files,
  List<BackupAsset> assets,
  int bytesRead,
});

/// 背景 isolate 解一個檔案後交回的內容，連同整次還原現在解開了多少。
typedef _FileRead = ({
  _DecodedFile file,
  int bytesRead,
  Set<Object> countedEntries,
});

typedef _AssetRead = ({
  Object? error,
  int bytesRead,
  Set<Object> countedEntries,
});

/// 一次還原的結果。單一檔案失敗時仍繼續還原其他檔案，失敗的檔名記在
/// [failedFiles]；[invalidArchive] 表示不是可用的備份檔，什麼都沒寫入。
class RestoreResult {
  const RestoreResult({
    this.restoredAny = false,
    this.failedFiles = const [],
    this.invalidArchive = false,
  });

  const RestoreResult.invalid() : this(invalidArchive: true);

  final bool restoredAny;
  final List<String> failedFiles;
  final bool invalidArchive;
}

/// RestoreService - 統一恢復調度器
/// (原 Android help/storage/Restore.kt)
class RestoreService {
  static final RestoreService _instance = RestoreService._internal();
  factory RestoreService() => _instance;
  RestoreService._internal();

  final BookDao _bookDao = getIt<BookDao>();
  RecommendationDao get _recommendationDao =>
      getIt.isRegistered<RecommendationDao>()
      ? getIt<RecommendationDao>()
      : RecommendationDao(getIt<AppDatabase>());
  final BookSourceDao _sourceDao = getIt<BookSourceDao>();
  final ReplaceRuleDao _ruleDao = getIt<ReplaceRuleDao>();
  final BookGroupDao _groupDao = getIt<BookGroupDao>();
  final BookmarkDao _bookmarkDao = getIt<BookmarkDao>();
  final HighlightDao _highlightDao = getIt<HighlightDao>();
  final AiFindDao _aiFindDao = getIt<AiFindDao>();
  final ReadRecordDao _readRecordDao = getIt<ReadRecordDao>();
  final ReaderChapterContentDao _chapterContentDao =
      getIt<ReaderChapterContentDao>();
  ContentQualityDao? get _qualityDao => getIt.isRegistered<ContentQualityDao>()
      ? getIt<ContentQualityDao>()
      : null;
  BookClassificationDao? get _classificationDao =>
      getIt.isRegistered<BookClassificationDao>()
      ? getIt<BookClassificationDao>()
      : null;

  /// 從備份包 (ZIP) 恢復所有數據
  ///
  /// [restoreSettings] 是 false 時設定（`config.json`）不動、保留這台的，
  /// 其他資料照樣還原；登入資料不算設定（ADR 0039）。
  ///
  /// 讀不到檔案時丟出例外，交給呼叫端顯示原因。
  Future<RestoreResult> restoreFromZip(
    File zipFile, {
    bool restoreSettings = true,
    ArchiveLimit limits = ArchiveLimits.backup,
  }) async {
    final path = zipFile.path;
    // 第一階段在背景 isolate 只讀目錄與 manifest；內容等要還原那個檔案時
    // 才逐檔解開，還原完就放掉。備份含已下載的正文時有幾十 MB，整包解完
    // 才開始還原會讓記憶體峰值是所有檔案解開後加起來。
    final outline = await Isolate.run(() => _readOutline(path, limits));
    if (outline == null) {
      AppLog.w('Restore aborted: not a zip archive or empty');
      return const RestoreResult.invalid();
    }
    if (outline.archiveError != null) {
      AppLog.e(
        'Restore aborted: unreadable archive: ${outline.archiveError}',
        error: outline.archiveError,
      );
      return const RestoreResult.invalid();
    }
    if (outline.manifestError != null) {
      AppLog.e(
        'Restore aborted: unreadable manifest',
        error: outline.manifestError,
      );
    }
    // Legado 的備份沒有 manifest（`Backup.kt`），照裡面的檔名認。
    final fromLegado =
        outline.manifest == null &&
        outline.files.any((file) => _legadoFiles.contains(file.fileName));
    if (!fromLegado && !_isManifestCompatible(outline.manifest)) {
      AppLog.w('Restore aborted: missing or incompatible manifest');
      return const RestoreResult.invalid();
    }

    // 每一檔重開一次壓縮檔只解那一檔；整次還原解開的位元組由這裡跨檔
    // 累計，整包上限才不會因為重開壓縮檔而失效。
    final reader = _BackupReader(path, limits, outline.bytesRead);
    // 備份裡有下載任務的書：正在下載的先停下、等它收尾，整份還原完才照
    // 還原的資料接著（[DownloadService.holdForRestore]）。下載任務檔先讀
    // 一次只為了找出書，讀不懂不擋還原：正式還原到那個檔時仍照樣記成
    // 失敗。
    final downloadBooks = <String>{};
    for (final file in outline.files) {
      if (!_downloadTaskFiles.contains(file.fileName)) continue;
      final decoded = (await reader.read(file)).decoded;
      if (decoded is! List<dynamic>) continue;
      for (final item in decoded.whereType<Map<String, dynamic>>()) {
        if (item['bookUrl'] case final String bookUrl) {
          downloadBooks.add(bookUrl);
        }
      }
    }
    final releaseDownloads = downloadBooks.isEmpty
        ? () async {}
        : await DownloadService().holdForRestore(downloadBooks);
    try {
      return await _restore(
        outline,
        reader: reader,
        fromLegado: fromLegado,
        restoreSettings: restoreSettings,
      );
    } finally {
      await releaseDownloads();
    }
  }

  /// 更新前備份用：只讀目錄與 manifest，確認這份備份檔完整、版本認得、
  /// 必要資料都在，而且 manifest 記的附帶原檔數量對得上。不動任何資料。
  Future<({bool ok, String? reason})> verifyBackupZip(
    File zipFile, {
    ArchiveLimit limits = ArchiveLimits.backup,
  }) async {
    final path = zipFile.path;
    final _BackupOutline? outline;
    try {
      outline = await Isolate.run(() => _readOutline(path, limits));
    } on FileSystemException {
      return (ok: false, reason: '讀不到備份檔');
    } catch (error) {
      AppLog.e('Verify backup failed: $error', error: error);
      return (ok: false, reason: '備份檔讀不完');
    }
    if (outline == null) {
      return (ok: false, reason: '備份檔是空的');
    }
    if (outline.archiveError != null) {
      return (ok: false, reason: '備份檔無法解開');
    }
    if (outline.manifestError != null) {
      return (ok: false, reason: '備份檔的 manifest 損壞');
    }
    final manifest = outline.manifest;
    if (manifest == null) {
      return (ok: false, reason: '備份檔缺少 manifest');
    }
    if (!_isManifestCompatible(manifest)) {
      return (ok: false, reason: '備份格式或資料庫版本不相容');
    }
    final names = {for (final file in outline.files) file.fileName};
    const required = {'bookshelf.json', 'bookSource.json', 'config.json'};
    if (!required.every(names.contains)) {
      return (ok: false, reason: '備份檔缺少必要資料');
    }
    final format = manifest[backupFormatKey];
    if (format is int && format >= 2) {
      final expected = manifest[extraFilesKey];
      if (expected is! Map || expected.isEmpty) {
        return (ok: false, reason: '備份檔缺少附帶原檔的清單');
      }
      for (final kind in BackupAssetKind.values) {
        final category = BackupFormat.manifestCategoryOf(kind);
        final declared = expected[category];
        final actual = outline.assets
            .where((asset) => asset.kind == kind)
            .length;
        if (declared != actual) {
          return (ok: false, reason: '備份檔的附帶原檔不完整');
        }
      }
    }
    return (ok: true, reason: null);
  }

  static const Set<String> _downloadTaskFiles = {
    'downloadTask.json',
    'downloadTasks.json',
  };

  Future<RestoreResult> _restore(
    _BackupOutline backup, {
    required _BackupReader reader,
    required bool fromLegado,
    required bool restoreSettings,
  }) async {
    var restoredAny = false;
    final failedFiles = <String>[];
    // 本地書原檔、字型與 AI 對話先還原，匯入書架時才能把本地書的網址換到
    // 這台的位置。
    final localBookPaths = <String, String>{};
    if (!fromLegado && backup.assets.isNotEmpty) {
      final assets = await _restoreAssets(backup.assets, reader, failedFiles);
      restoredAny = restoredAny || assets.restoredAny;
      localBookPaths.addAll(assets.localBookPaths);
    }
    // 書的檔先讀一次算目錄方向：書籤與標註可能排在書的前面。真正還原到
    // 那個檔時再讀一次，書的內容不一直留在記憶體裡。
    final tocDirections = <(String, String), bool>{};
    for (final file in backup.files) {
      if (!_bookFiles.contains(file.fileName)) continue;
      _mergeTocDirections(
        tocDirections,
        await reader.read(file),
        fromLegado: fromLegado,
      );
    }
    // 閱讀紀錄的累計與每日秒數要一起還原，不受 ZIP 裡的檔案順序影響；
    // 先收起來，其他檔案還原完再讀、再一起寫。
    final readStatsFiles = <_BackupFile>[];
    // 登入資料最後還原：認出書源變數要用這份備份裡的書源（ADR 0089），不受
    // ZIP 裡的檔案順序影響。
    final ordered = [
      for (final file in backup.files)
        if (!LoginDataBackup.files.contains(file.fileName)) file,
      for (final file in backup.files)
        if (LoginDataBackup.files.contains(file.fileName)) file,
    ];
    for (final file in ordered) {
      final fileName = file.fileName;
      if (_readStatsFiles.contains(fileName)) {
        readStatsFiles.add(file);
        continue;
      }
      // 夜讀不還原的檔（Legado 的 `config.xml`、夜讀沒有的功能）讀不懂也
      // 不算失敗。
      if (!_restorableFiles.contains(fileName) &&
          !LoginDataBackup.files.contains(fileName)) {
        continue;
      }
      // 不還原設定時連讀都不讀，設定檔壞了也不算失敗。
      if (!restoreSettings && fileName == _settingsFile) continue;
      try {
        final decodedFile = await reader.read(file);
        if (decodedFile.error != null) throw decodedFile.error!;
        final decoded = decodedFile.decoded;
        if (LoginDataBackup.files.contains(fileName)) {
          if (decoded is! List<dynamic>) throw FormatException(fileName);
          final restored = await LoginDataBackup.restore(fileName, decoded);
          restoredAny = restoredAny || restored;
        } else if (decoded is List<dynamic>) {
          final restored = await _importListData(
            fileName,
            decoded,
            fromLegado: fromLegado,
            tocDirections: tocDirections,
            localBookPaths: localBookPaths,
          );
          restoredAny = restoredAny || restored;
        } else if (fileName == _settingsFile &&
            decoded is Map<String, dynamic>) {
          final restored = await _restorePreferences(
            TabBarLook.migrateBackup(decoded),
          );
          restoredAny = restoredAny || restored;
        }
      } on FileSystemException {
        // 備份檔在還原途中被移走：直接中止，不讓剩下的檔案各失敗一次。
        rethrow;
      } catch (e) {
        // 單一檔案失敗不中斷，其他檔案照樣還原，最後一起回報。
        AppLog.e('Restore failed for $fileName: $e', error: e);
        failedFiles.add(fileName);
      }
    }
    // 書與書源照 ZIP 裡的順序分開寫進來：都寫完再讓書跟著書源的類型
    // （ADR 0053）。
    try {
      await _sourceDao.followAllKinds();
    } catch (e) {
      AppLog.e('Restore: books following source kinds failed: $e', error: e);
    }
    // 舊備份的書、書籤與標註可能還帶著「作者：」這類字樣：照升級時的
    // 同一套拿掉，書名加作者才和這台、別台對得上。
    try {
      await getIt<AppDatabase>().cleanBookAuthors();
    } catch (e) {
      AppLog.e('Restore: cleaning book authors failed: $e', error: e);
    }
    // 舊備份帶的正文與目錄可能屬於沒還原的書架以外的書，或早就刪掉的書。
    try {
      await BookStorageService().discardUnshelvedBooks();
    } catch (e) {
      AppLog.e('Restore: discard unshelved books failed: $e', error: e);
    }
    if (readStatsFiles.isNotEmpty) {
      try {
        restoredAny =
            await _restoreReadingStats(
              readStatsFiles,
              reader,
              fromDevice: backup.manifest?['syncDeviceId'] as String?,
              inMillis:
                  fromLegado ||
                  backup.manifest?[BackupService.readTimeInMillisKey] == true,
            ) ||
            restoredAny;
      } on FileSystemException {
        rethrow;
      } catch (e) {
        AppLog.e('Restore failed for reading stats: $e', error: e);
        failedFiles.addAll(readStatsFiles.map((file) => file.fileName));
      }
    }
    return RestoreResult(restoredAny: restoredAny, failedFiles: failedFiles);
  }

  /// 還原備份裡的本地書原檔、字型與 AI 對話。路徑都先在目錄裡組出來、確認
  /// 沒有跳出去；單一檔案壞掉只記那個檔失敗。
  Future<({bool restoredAny, Map<String, String> localBookPaths})>
  _restoreAssets(
    List<BackupAsset> assets,
    _BackupReader reader,
    List<String> failedFiles,
  ) async {
    final roots = {
      BackupAssetKind.localBooks: await AppStoragePaths.localBooksDir(
        ensureExists: true,
      ),
      BackupAssetKind.fonts: await AppStoragePaths.fontsDir(ensureExists: true),
      BackupAssetKind.aiConversations: await AppStoragePaths.aiConversationsDir(
        ensureExists: true,
      ),
    };
    var restoredAny = false;
    final localBookPaths = <String, String>{};
    for (final asset in assets) {
      final root = roots[asset.kind]!;
      final targetPath = p.joinAll([
        root.path,
        ...asset.relativePath.split('/'),
      ]);
      if (!p.isWithin(root.path, targetPath)) {
        AppLog.w('Restore: skip unsafe asset path ${asset.entryName}');
        failedFiles.add(asset.entryName);
        continue;
      }
      try {
        final error = await reader.extract(asset, targetPath);
        if (error != null) throw error;
        restoredAny = true;
        if (asset.kind == BackupAssetKind.localBooks) {
          localBookPaths[p.basename(asset.relativePath)] = targetPath;
        }
      } catch (e) {
        AppLog.e('Restore failed for ${asset.entryName}: $e', error: e);
        failedFiles.add(asset.entryName);
      }
    }
    return (restoredAny: restoredAny, localBookPaths: localBookPaths);
  }

  /// Legado 備份 ZIP 裡的檔（`Backup.kt` 的 `backupFileNames`，夜讀讀得懂的
  /// 那幾個）。
  static const Set<String> _legadoFiles = {
    'bookshelf.json',
    'bookmark.json',
    'bookGroup.json',
    'bookSource.json',
    'replaceRule.json',
    'readRecord.json',
    'config.xml',
  };

  static const Set<String> _readStatsFiles = {
    'readRecord.json',
    'readRecords.json',
    'readDay.json',
  };

  /// 一筆一筆寫進資料庫的清單檔（含舊備份的檔名）。
  static const Set<String> _listFiles = {
    'books.json',
    'bookshelf.json',
    'bookSources.json',
    'bookSource.json',
    'replaceRules.json',
    'replaceRule.json',
    'bookGroups.json',
    'bookGroup.json',
    'bookmark.json',
    'bookmarks.json',
    'highlight.json',
    'aiFind.json',
    'downloadTask.json',
    'downloadTasks.json',
    'readerChapterContent.json',
    'readerChapterContents.json',
    'chapterQuality.json',
    'bookClassification.json',
    'readingStatus.json',
    'readingStatuses.json',
    'recommendationFeedback.json',
  };

  /// 設定：備份那台偏好設定裡的每一項（[BackupService.deviceOnlyKeys] 以外），
  /// 含外觀、閱讀、朗讀、書架顯示與 AI 服務。同步空間的種類與帳密只屬於那台
  /// 手機，備份不帶、這裡也不寫。
  static const String _settingsFile = 'config.json';

  /// 夜讀會還原的檔；登入資料另見 [LoginDataBackup.files]，閱讀統計另外
  /// 收（[_readStatsFiles]）。
  static const Set<String> _restorableFiles = {..._listFiles, _settingsFile};

  /// 任一檔讀不出來就整組不還原，免得累計與每日只換了一半。備份那台用過
  /// 同步（[fromDevice]）時記下還原了哪些，同步時不再算一次（ADR 0039）。
  /// 一檔一檔讀，轉成紀錄後就放掉解開的 JSON，不讓幾個大檔同時留著。
  Future<bool> _restoreReadingStats(
    List<_BackupFile> files,
    _BackupReader reader, {
    required String? fromDevice,
    required bool inMillis,
  }) async {
    var records = <ReadRecord>[];
    final days = <ReadDay>[];
    for (final file in files) {
      final (:fileName, :decoded, :error) = await reader.read(file);
      if (error != null) throw error;
      if (decoded is! List<dynamic>) throw FormatException(fileName);
      for (final item in decoded.whereType<Map<String, dynamic>>()) {
        if (fileName == 'readDay.json') {
          days.add(ReadDay.fromJson(item));
        } else {
          records.add(ReadRecord.fromJson(item));
        }
      }
    }
    if (inMillis) records = _fromMillisRecords(records);
    await _readRecordDao.restoreReadingStats(records: records, days: days);
    await RestoredStats.remember(
      await SharedPreferences.getInstance(),
      from: fromDevice,
      records: records,
      days: days,
    );
    return records.isNotEmpty || days.isNotEmpty;
  }

  /// 第一階段：在背景 isolate 開壓縮檔、檢查整包上限，只解 manifest、列出
  /// 目錄；內容留著要還原那個檔時才逐檔解。不是 zip 或沒有檔案時回傳 null；
  /// 整個壓縮檔讀不懂或超過整包上限時記在 `archiveError`。背景 isolate 沒有
  /// App 的服務，這裡不寫紀錄，交給呼叫端。
  static Future<_BackupOutline?> _readOutline(
    String path,
    ArchiveLimit limits,
  ) async {
    final budget = ArchiveReadBudget(limits);
    final BoundedZipArchive archive;
    try {
      archive = BoundedZipArchive.open(path, limits: limits, budget: budget);
    } on FileSystemException {
      rethrow;
    } catch (error) {
      return (
        manifest: null,
        manifestError: null,
        archiveError: error,
        files: const <_BackupFile>[],
        assets: const <BackupAsset>[],
        bytesRead: 0,
      );
    }
    try {
      archive
        ..checkDeclaredTotal()
        ..checkExpansion();
    } on ArchiveLimitException catch (error) {
      archive.close();
      return (
        manifest: null,
        manifestError: null,
        archiveError: error,
        files: const <_BackupFile>[],
        assets: const <BackupAsset>[],
        bytesRead: 0,
      );
    }
    try {
      final files = archive.files;
      if (files.isEmpty) return null;

      Map<String, dynamic>? manifest;
      Object? manifestError;
      final backupFiles = <_BackupFile>[];
      final assets = <BackupAsset>[];
      var manifestSeen = false;
      for (final file in files) {
        if (BackupFormat.isAssetEntry(file.name)) {
          final asset = BackupFormat.parseAsset(file.name);
          if (asset != null) assets.add(asset);
          continue;
        }
        final fileName = p.basename(file.name);
        if (fileName == 'manifest.json') {
          // 只看第一個 manifest。
          if (manifestSeen) continue;
          manifestSeen = true;
          try {
            final decoded = jsonDecode(
              utf8.decode(file.read(), allowMalformed: true),
            );
            if (decoded is Map<String, dynamic>) manifest = decoded;
          } catch (e) {
            manifestError = e;
          }
          continue;
        }
        backupFiles.add((entryName: file.name, fileName: fileName));
      }
      return (
        manifest: manifest,
        manifestError: manifestError,
        archiveError: null,
        files: backupFiles,
        assets: assets,
        bytesRead: budget.bytes,
      );
    } finally {
      archive.close();
    }
  }

  /// 在背景 isolate 把一個附帶原檔（本地書、字型、AI 對話）解到 [targetPath]：
  /// 先寫 `.restore.tmp` 再換過去，解了一半不會蓋掉舊檔。
  static Future<_AssetRead> _extractAsset(
    String path,
    String entryName,
    String targetPath,
    ArchiveLimit limits,
    int usedBytes,
    Set<Object> countedEntries,
  ) async {
    final budget = ArchiveReadBudget(
      limits,
      usedBytes: usedBytes,
      countedEntries: countedEntries,
    );
    final BoundedZipArchive archive;
    try {
      archive = BoundedZipArchive.open(path, limits: limits, budget: budget);
    } on FileSystemException {
      rethrow;
    } catch (error) {
      return (
        error: error,
        bytesRead: budget.bytes,
        countedEntries: budget.countedEntries,
      );
    }
    try {
      Object? error;
      try {
        final entry = archive.entry(entryName);
        if (entry == null) {
          throw FormatException('ZIP 裡沒有這個項目', entryName);
        }
        final bytes = entry.read();
        final target = File(targetPath);
        await target.parent.create(recursive: true);
        final temp = File('$targetPath.restore.tmp');
        await temp.writeAsBytes(bytes, flush: true);
        if (await target.exists()) await target.delete();
        await temp.rename(targetPath);
      } catch (e) {
        error = e;
      }
      return (
        error: error,
        bytesRead: budget.bytes,
        countedEntries: budget.countedEntries,
      );
    } finally {
      archive.close();
    }
  }

  /// 第二階段：在背景 isolate 重開壓縮檔，只解 [file] 這一個。整次還原已經
  /// 解開的位元組與算過的項目從呼叫端帶進來，接著算同一次工作的總量；解完
  /// 交回新的總量，主 isolate 還原完就把內容放掉。
  static Future<_FileRead> _decodeBackupFile(
    String path,
    _BackupFile file,
    ArchiveLimit limits,
    int usedBytes,
    Set<Object> countedEntries,
  ) async {
    final budget = ArchiveReadBudget(
      limits,
      usedBytes: usedBytes,
      countedEntries: countedEntries,
    );
    final BoundedZipArchive archive;
    try {
      archive = BoundedZipArchive.open(path, limits: limits, budget: budget);
    } on FileSystemException {
      rethrow;
    } catch (error) {
      return (
        file: (fileName: file.fileName, decoded: null, error: error),
        bytesRead: budget.bytes,
        countedEntries: budget.countedEntries,
      );
    }
    try {
      Object? decoded;
      Object? error;
      try {
        final entry = archive.entry(file.entryName);
        if (entry == null) {
          throw FormatException('ZIP 裡沒有這個項目', file.entryName);
        }
        decoded = jsonDecode(utf8.decode(entry.read(), allowMalformed: true));
      } on FileSystemException {
        rethrow;
      } catch (e) {
        error = e;
      }
      return (
        file: (fileName: file.fileName, decoded: decoded, error: error),
        bytesRead: budget.bytes,
        countedEntries: budget.countedEntries,
      );
    } finally {
      archive.close();
    }
  }

  /// 閱讀時長以毫秒記的備份（Legado 的，與照 Legado 寫的夜讀備份，
  /// [BackupService.readTimeInMillisKey]）：Legado 一台一筆，夜讀以秒記、一本
  /// 書一筆：換成秒，同一本書各台的加起來（Legado 顯示的也是加總，
  /// `ReadRecordDao.getReadTime`），最後閱讀時間取最晚的。
  static List<ReadRecord> _fromMillisRecords(List<ReadRecord> records) {
    final byBook = <String, ReadRecord>{};
    for (final record in records) {
      final seconds = record.readTime ~/ 1000;
      final existing = byBook[record.bookName];
      if (existing == null) {
        byBook[record.bookName] = ReadRecord(
          deviceId: record.deviceId,
          bookName: record.bookName,
          readTime: seconds,
          lastRead: record.lastRead,
        );
        continue;
      }
      existing
        ..readTime += seconds
        ..lastRead = existing.lastRead > record.lastRead
            ? existing.lastRead
            : record.lastRead;
    }
    return byBook.values.toList();
  }

  /// 把 [file] 裡每本書（書名加作者）的目錄方向併進 [directions]，含不在
  /// 書架上的。書籤與標註沒記方向時（Legado 的都沒記，夜讀沒記的是和那本書
  /// 當時一樣），照備份裡那本書的記下，還原到目錄方向不同的書也對回同一章
  /// （ADR 0085）。同名同作者有好幾本時，書架上的優先。
  static void _mergeTocDirections(
    Map<(String, String), bool> directions,
    _DecodedFile file, {
    required bool fromLegado,
  }) {
    if (!_bookFiles.contains(file.fileName)) return;
    final decoded = file.decoded;
    if (decoded is! List<dynamic>) return;
    for (final item in decoded.whereType<Map<String, dynamic>>()) {
      final Book book;
      try {
        book = Book.fromJson(fromLegado ? _fromLegadoBook(item) : item);
      } catch (_) {
        continue;
      }
      final reversed = book.getReverseToc();
      // 書籤記的書名是 `recordName`（Legado 的是書名）。
      for (final name in {book.name, book.recordName}) {
        final key = (name, book.author);
        if (book.isInBookshelf) {
          directions[key] = reversed;
        } else {
          directions.putIfAbsent(key, () => reversed);
        }
      }
    }
  }

  static const Set<String> _bookFiles = {'books.json', 'bookshelf.json'};

  /// Legado 的書：沒有「在不在書架上」這欄，記在類型的位元裡
  /// （`BookType.notShelf`）；閱讀進度叫 `durChapterIndex`、`durChapterPos`。
  static Map<String, dynamic> _fromLegadoBook(Map<String, dynamic> item) => {
    ...item,
    'isInBookshelf': BookType.isOnShelf(readJsonInt(item['type'], fallback: 0)),
    'chapterIndex': ?item['durChapterIndex'],
    'charOffset': ?item['durChapterPos'],
  };

  Future<bool> _importListData(
    String fileName,
    List<dynamic> list, {
    required bool fromLegado,
    required Map<(String, String), bool> tocDirections,
    required Map<String, String> localBookPaths,
  }) async {
    if (!_listFiles.contains(fileName)) return false;

    // 一個檔案在一個交易裡寫完：書架、書源這些清單只在交易結束時重新查詢
    // 一次，不會每寫一筆就讓發現、書源管理整份重算（上百個書源時還原會
    // 卡住數秒）。檔案中途失敗時整個檔案不寫入，由呼叫端記為失敗。
    var importedAny = false;
    await getIt<AppDatabase>().transaction(() async {
      importedAny = await _importItems(
        fileName,
        list,
        fromLegado: fromLegado,
        tocDirections: tocDirections,
        localBookPaths: localBookPaths,
      );
    });
    return list.isEmpty || importedAny;
  }

  Future<bool> _importItems(
    String fileName,
    List<dynamic> list, {
    required bool fromLegado,
    required Map<(String, String), bool> tocDirections,
    required Map<String, String> localBookPaths,
  }) async {
    bool? tocReversedOf(String bookName, String bookAuthor) =>
        tocDirections[(bookName, bookAuthor)];
    var importedAny = false;
    // 這次還原已經用掉的識別碼（`bookGroup.json` 用）：同一個備份裡重複的
    // 識別碼，後面那一列要換一個新的。
    final restoredGroupSyncIds = <String, int>{};
    for (var item in list) {
      if (item is Map<String, dynamic>) {
        importedAny = true;
        switch (fileName) {
          case 'books.json':
          case 'bookshelf.json':
            // 舊備份也帶著書架以外的書（打開詳情或閱讀器時的暫存）：不還原，
            // 也不拿它把這台書架上的同一本蓋成不在書架上。
            final book = Book.fromJson(
              fromLegado ? _fromLegadoBook(item) : item,
            );
            // 本地書的網址記的是絕對路徑；換一台或重裝後資料夾路徑可能不同，
            // 照這份備份還原出來的原檔換成這台的路徑。
            if (book.bookUrl.startsWith('local://')) {
              final oldPath = book.bookUrl.substring('local://'.length);
              final restoredPath = localBookPaths[p.basename(oldPath)];
              if (restoredPath != null && restoredPath != oldPath) {
                book.bookUrl = 'local://$restoredPath';
              }
            }
            if (book.isInBookshelf) {
              // 書本資料夾不在備份裡（`BookChapterFiles`）：新手機上沒有
              // 存好的封面檔，改用網址。
              await BookCoverStorageService.dropMissingCoverFiles(book);
              // 這台存著的目錄照這台的反轉開關排：和備份的不同時先照備份的
              // 翻過來（這台沒記方向的書籤與標註記下翻之前的），開書時上一章、
              // 下一章才不會反了。進度照備份的寫進來。
              final existing = await _bookDao.getByUrl(book.bookUrl);
              if (existing != null &&
                  existing.getReverseToc() != book.getReverseToc()) {
                await BookTocReverser().setReversed(
                  existing,
                  book.getReverseToc(),
                );
              }
              await _bookDao.upsert(book);
            }
            break;
          case 'bookClassification.json':
            final classification = BookClassification.fromJson(item);
            if (classification.bookKey.isNotEmpty &&
                _classificationDao != null) {
              await _classificationDao!.upsert(classification);
            }
            break;
          case 'bookSources.json':
          case 'bookSource.json':
            await _sourceDao.upsert(
              BookSource.fromJson(item)..prepareIncoming(),
            );
            break;
          case 'replaceRules.json':
          case 'replaceRule.json':
            await _ruleDao.upsert(ReplaceRule.fromJson(item));
            break;
          case 'bookGroups.json':
          case 'bookGroup.json':
            await _restoreBookGroup(
              BookGroup.fromJson(item),
              restoredGroupSyncIds,
            );
            break;
          case 'bookmark.json':
          case 'bookmarks.json':
            // Legado 書籤的附註（`content`）在夜讀是標註的備忘（ADR 0044）：
            // 有附註的轉成一筆帶備忘的標註，畫在書籤記的原文上。夜讀 2026-09
            // 以前的備份書籤欄位同 Legado，`content` 一樣是讀者自己寫的話，
            // 也照這樣轉。
            final noted = Highlight.fromLegadoBookmark(item);
            if (noted != null) {
              await _highlightDao.upsertAll([
                noted.copyWith(
                  tocReversed: tocReversedOf(noted.bookName, noted.bookAuthor),
                ),
              ]);
              break;
            }
            // 2026-09 以前的備份也有書籤，欄位不同，`Bookmark.fromJson` 都讀得懂。
            final bookmark = Bookmark.fromJson(item);
            if (bookmark.id > 0 && bookmark.bookName.isNotEmpty) {
              await _bookmarkDao.upsertAll([
                bookmark.copyWith(
                  tocReversed:
                      bookmark.tocReversed ??
                      tocReversedOf(bookmark.bookName, bookmark.bookAuthor),
                ),
              ]);
            }
            break;
          case 'highlight.json':
            final highlight = Highlight.fromJson(item);
            if (highlight.id > 0 &&
                highlight.bookName.isNotEmpty &&
                highlight.quote.isNotEmpty) {
              await _highlightDao.upsertAll([
                highlight.copyWith(
                  tocReversed:
                      highlight.tocReversed ??
                      tocReversedOf(highlight.bookName, highlight.bookAuthor),
                ),
              ]);
            }
            break;
          case 'aiFind.json':
            final find = AiFindRecord.fromJson(item);
            if (find.id.isNotEmpty) await _aiFindDao.upsert(find);
            break;
          case 'readingStatus.json':
          case 'readingStatuses.json':
            final status = ReadingStatusRecord.fromJson(
              Map<String, dynamic>.from(item as Map),
            );
            if (status.recordName.isNotEmpty) {
              await _recommendationDao.mergeStatusRecord(status);
            }
            break;
          case 'recommendationFeedback.json':
            final feedback = RecommendationFeedbackRecord.fromJson(
              Map<String, dynamic>.from(item as Map),
            );
            if (feedback.recordName.isNotEmpty) {
              await _recommendationDao.mergeFeedbackRecord(feedback);
            }
            break;
          case 'downloadTask.json':
          case 'downloadTasks.json':
            await getIt<DownloadDao>().upsert(DownloadTask.fromJson(item));
            break;
          case 'readerChapterContent.json':
          case 'readerChapterContents.json':
            final entry = ReaderChapterContentEntry.fromJson(item);
            await _chapterContentDao.upsertEntry(entry);
            await BookIllustrationStorage.markUnfetchedIfIllustrated(entry);
            break;
          case 'chapterQuality.json':
            final qualityDao = _qualityDao;
            if (qualityDao != null) {
              await qualityDao.upsertQualityRecord(
                ChapterQualityRecord.fromJson(item),
              );
            }
            break;
        }
      }
    }
    return importedAny;
  }

  /// 還原一個分組並決定它的識別碼（ADR 0039 的多台同步用）：
  /// - Legado 的固定分組不是讀者的分組，識別碼一律清掉。
  /// - 備份有合法的識別碼就照用。
  /// - 沒有的（舊版夜讀、Legado）本機同一組已經有時沿用，否則發一個新的。
  /// - 識別碼已被本機另一組佔著，或同一個備份裡前面那列已經用掉時，這一列
  ///   換一個新的：還原後讀者分組的識別碼不重複。
  Future<void> _restoreBookGroup(
    BookGroup group,
    Map<String, int> claimed,
  ) async {
    if (!BookGroup.isUserGroupId(group.groupId)) {
      group.syncId = null;
      await _groupDao.upsert(group);
      return;
    }
    final existing = await _groupDao.getById(group.groupId);
    var syncId = group.syncId;
    if (syncId == null || syncId.isEmpty) syncId = existing?.syncId;
    if (syncId != null && syncId.isEmpty) syncId = null;
    if (syncId != null &&
        await _groupSyncIdTaken(syncId, group.groupId, claimed)) {
      syncId = null;
    }
    if (syncId == null) {
      do {
        syncId = const Uuid().v4();
      } while (await _groupSyncIdTaken(syncId, group.groupId, claimed));
    }
    claimed[syncId] = group.groupId;
    group.syncId = syncId;
    await _groupDao.upsert(group);
  }

  /// 這個識別碼是不是已經被另一個分組佔著（同一個 [groupId] 自己的不算）。
  Future<bool> _groupSyncIdTaken(
    String syncId,
    int groupId,
    Map<String, int> claimed,
  ) async {
    final owner = claimed[syncId];
    if (owner != null) return owner != groupId;
    return _groupDao.syncIdUsedByOther(syncId, groupId);
  }

  Future<bool> _restorePreferences(Map<String, dynamic> values) async {
    if (values.isEmpty) return true;
    final prefs = await SharedPreferences.getInstance();
    var restoredAny = false;
    for (final entry in values.entries) {
      if (BackupService.deviceOnlyKeys.contains(entry.key)) continue;
      final val = entry.value;
      if (val is String) {
        restoredAny = await prefs.setString(entry.key, val) || restoredAny;
      } else if (val is int) {
        restoredAny = await prefs.setInt(entry.key, val) || restoredAny;
      } else if (val is bool) {
        restoredAny = await prefs.setBool(entry.key, val) || restoredAny;
      } else if (val is double) {
        restoredAny = await prefs.setDouble(entry.key, val) || restoredAny;
      } else if (val is List) {
        final strings = val.whereType<String>().toList();
        if (strings.length == val.length) {
          restoredAny =
              await prefs.setStringList(entry.key, strings) || restoredAny;
        }
      }
    }
    return restoredAny;
  }

  bool _isManifestCompatible(Map<String, dynamic>? manifest) {
    if (manifest == null) return false;
    final schemaVersion = manifest['schemaVersion'];
    if (schemaVersion is! int) return false;
    final format = manifest[backupFormatKey];
    if (format != null &&
        (format is! int ||
            format < backupFormatLegacy ||
            format > backupFormatVersion)) {
      return false;
    }
    return schemaVersion <= getIt<AppDatabase>().schemaVersion;
  }
}

/// 逐檔讀備份：每個檔案重開一次壓縮檔，只解那一個。整次還原解開的位元組
/// 與算過的項目由這裡跨檔累計，帶進背景 isolate 接著算；同一個檔案讀第二
/// 次（下載任務、書的檔）不會讓整包總量多算一次。
final class _BackupReader {
  _BackupReader(this._path, this._limits, this._usedBytes);

  final String _path;
  final ArchiveLimit _limits;
  int _usedBytes;
  Set<Object> _countedEntries = const {};

  Future<_DecodedFile> read(_BackupFile file) async {
    // 只帶資料進 isolate：`this` 和 App 的服務都送不過去。
    final path = _path;
    final limits = _limits;
    final usedBytes = _usedBytes;
    final countedEntries = _countedEntries;
    final result = await Isolate.run(
      () => RestoreService._decodeBackupFile(
        path,
        file,
        limits,
        usedBytes,
        countedEntries,
      ),
    );
    _usedBytes = result.bytesRead;
    _countedEntries = result.countedEntries;
    return result.file;
  }

  Future<Object?> extract(BackupAsset asset, String targetPath) async {
    final path = _path;
    final limits = _limits;
    final usedBytes = _usedBytes;
    final countedEntries = _countedEntries;
    final result = await Isolate.run(
      () => RestoreService._extractAsset(
        path,
        asset.entryName,
        targetPath,
        limits,
        usedBytes,
        countedEntries,
      ),
    );
    _usedBytes = result.bytesRead;
    _countedEntries = result.countedEntries;
    return result.error;
  }
}
