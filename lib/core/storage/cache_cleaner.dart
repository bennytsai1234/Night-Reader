import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:path/path.dart' as p;

import '../background_work/background_work.dart';
import '../diagnostics/app_log_service.dart';
import '../download/download_service.dart';
import 'app_cache.dart';
import 'app_storage_paths.dart';
import 'books_in_use.dart';
import 'storage_metrics.dart';

/// 一次清除快取預計會清掉多少、包含哪些類別。
class CacheUsage {
  const CacheUsage({
    required this.bytes,
    required this.categories,
    required this.skipped,
  });

  /// 現在清得掉的位元組數（大約）。
  final int bytes;

  /// 這次會清掉的類別，只有真的有內容的。
  final List<String> categories;

  /// 因為正在使用而這次不動的類別。
  final List<String> skipped;
}

/// 清除快取的結果。
class CacheClearResult {
  const CacheClearResult({
    required this.freedBytes,
    required this.cleared,
    required this.skipped,
    required this.failures,
    this.firstError,
  });

  /// 這次真的清掉的位元組數。
  final int freedBytes;
  final List<String> cleared;
  final List<String> skipped;

  /// 清不掉的類別；有值時 [firstError] 是第一個錯誤。
  final List<String> failures;
  final Object? firstError;
}

/// 封面與網路圖片快取（`cached_network_image` 的預設快取資料夾）。
const String coverCacheDirectoryName = 'libCachedImageData';

/// 發現頁 JS 解析出的分類快取（`ExploreUrlParser`）。
const String exploreCacheName = 'explore';

/// 閱讀器排版與換行快取（`ReaderLayoutCache`）。
const List<String> layoutCacheDirectoryNames = [
  'hybrid_metrics',
  'hybrid_plans',
];

/// 一次性的暫存資料夾，和 `TempFiles` 同一份清單；這裡不等滿一天。
const List<String> temporaryDirectoryNames = [
  'file_picker',
  'share_plus',
  'exports',
  'legado_backup_zip',
  'repair-export',
  'comic_import',
  'comic_sync',
  'source_files/ArchiveTemp',
  AppStoragePaths.sourceFileDraftsDirName,
];

/// 暫存檔剛寫過的先留著：匯出、分享、匯入與同步會先把檔寫進暫存再接著用，
/// 這段時間內動過的項目可能還在用。
const Duration recentTemporaryGrace = Duration(minutes: 10);

/// 背景工作與下載正在用的暫存（書源試跑、解壓）：那時不清。
const Set<String> _busyTemporaryDirectoryNames = {
  'source_files/ArchiveTemp',
  AppStoragePaths.sourceFileDraftsDirName,
};

/// 清掉可以重新產生、不影響閱讀資料的暫存與快取。
///
/// 只碰下面這幾類，其他東西（書架、進度、已下載的內容、本地書原檔、書源、
/// 設定、登入與同步資料、日誌）一律不動。判斷與理由見 ADR 0090。
class CacheCleaner {
  CacheCleaner({
    Future<Directory> Function()? temporaryDir,
    Future<Directory> Function()? supportDir,
    Future<void> Function()? clearCoverCache,
    bool Function()? hasOpenBook,
    bool Function()? hasRunningTransfer,
    DateTime Function()? now,
  }) : _temporaryDir = temporaryDir ?? AppStoragePaths.temporaryDir,
       _supportDir = supportDir ?? AppStoragePaths.supportDir,
       _clearCoverCache = clearCoverCache ?? _emptyCoverCache,
       _hasOpenBook = hasOpenBook ?? (() => BooksInUse.bookUrls.isNotEmpty),
       _hasRunningTransfer = hasRunningTransfer ?? _transferInProgress,
       _now = now ?? DateTime.now;

  final Future<Directory> Function() _temporaryDir;
  final Future<Directory> Function() _supportDir;
  final Future<void> Function() _clearCoverCache;
  final bool Function() _hasOpenBook;
  final bool Function() _hasRunningTransfer;
  final DateTime Function() _now;

  /// 現在清得掉的內容；正在使用的類別列在 [CacheUsage.skipped]。
  Future<CacheUsage> measure() async {
    final targets = await _targets();
    var bytes = 0;
    final categories = <String>[];
    final skipped = <String>[];
    for (final target in targets) {
      if (target.skipReason != null) {
        skipped.add(target.label);
        continue;
      }
      final size = await _sizeOf(target.paths);
      if (size <= 0) continue;
      bytes += size;
      categories.add(target.label);
    }
    return CacheUsage(bytes: bytes, categories: categories, skipped: skipped);
  }

  /// 清掉可以清的；正在使用的類別留著。
  Future<CacheClearResult> clear() async {
    final targets = await _targets();
    var freed = 0;
    final cleared = <String>[];
    final skipped = <String>[];
    final failures = <String>[];
    Object? firstError;
    for (final target in targets) {
      if (target.skipReason != null) {
        skipped.add(target.label);
        continue;
      }
      final before = await _sizeOf(target.paths);
      try {
        await target.clear();
      } catch (error, stackTrace) {
        AppLog.e(
          '清除快取失敗（${target.label}）',
          error: error,
          stackTrace: stackTrace,
        );
        failures.add(target.label);
        firstError ??= error;
        continue;
      }
      final after = await _sizeOf(target.paths);
      final delta = before - after;
      if (delta > 0) {
        freed += delta;
        cleared.add(target.label);
      }
    }
    return CacheClearResult(
      freedBytes: freed,
      cleared: cleared,
      skipped: skipped,
      failures: failures,
      firstError: firstError,
    );
  }

  /// 現在可以清的項目；正在使用的給 [skipReason]。
  Future<List<_CacheTarget>> _targets() async {
    final temp = await _temporaryDir();
    final support = await _supportDir();
    final running = _hasRunningTransfer();
    final temporaryPaths = [
      for (final name in temporaryDirectoryNames)
        if (!running || !_busyTemporaryDirectoryNames.contains(name))
          p.joinAll([temp.path, ...name.split('/')]),
    ];
    return [
      _CacheTarget(
        label: '封面與圖片快取',
        paths: [p.join(temp.path, coverCacheDirectoryName)],
        clear: () => _clearImages(temp),
      ),
      _CacheTarget(
        label: '發現頁快取',
        paths: [p.join(temp.path, exploreCacheName)],
        skipReason: running ? '有背景工作在跑' : null,
        clear: () async {
          final cache = await AppCache.get(cacheName: exploreCacheName);
          await cache.clear();
        },
      ),
      _CacheTarget(
        label: '閱讀排版快取',
        paths: [
          for (final name in layoutCacheDirectoryNames)
            p.join(support.path, name),
        ],
        // 有書開著時閱讀器可能正在寫這兩份快取，留著下一次再清。
        skipReason: _hasOpenBook() ? '有書開著' : null,
      ),
      _CacheTarget(
        label: '暫存檔',
        paths: temporaryPaths,
        clear: () async {
          final keepAfter = _now().subtract(recentTemporaryGrace);
          for (final path in temporaryPaths) {
            await _clearDirectory(Directory(path), keepAfter: keepAfter);
          }
        },
      ),
    ];
  }

  Future<void> _clearImages(Directory temp) async {
    await _clearCoverCache();
    // 快取管理員只刪它記得的檔案；資料夾裡沒登記的殘檔一起收掉。
    await _clearDirectory(
      Directory(p.join(temp.path, coverCacheDirectoryName)),
    );
  }

  static Future<void> _emptyCoverCache() =>
      CachedNetworkImageProvider.defaultCacheManager.emptyCache();

  static bool _transferInProgress() {
    final downloads = DownloadService();
    return BackgroundWork.instance.isBusy ||
        downloads.isDownloading ||
        downloads.isScheduling ||
        downloads.activeTaskUrls.isNotEmpty;
  }

  Future<int> _sizeOf(List<String> paths) async {
    var total = 0;
    for (final path in paths) {
      total += await StorageMetrics.directorySize(Directory(path));
    }
    return total;
  }
}

class _CacheTarget {
  _CacheTarget({
    required this.label,
    required this.paths,
    this.skipReason,
    Future<void> Function()? clear,
  }) : clear =
           clear ??
           (() async {
             for (final path in paths) {
               await _clearDirectory(Directory(path));
             }
           });

  final String label;
  final List<String> paths;

  /// 現在不清的原因；不是 null 時這次跳過。
  final String? skipReason;

  final Future<void> Function() clear;
}

/// 刪掉 [dir] 裡的項目，資料夾本身留著：各功能需要時照原本的建立流程重建。
///
/// 給了 [keepAfter] 時，這個時間之後還動過的項目留著。一項刪不掉不影響其他
/// 項目，全部試過後丟出第一個錯誤，讓呼叫端回報這一類沒清乾淨。
Future<void> _clearDirectory(Directory dir, {DateTime? keepAfter}) async {
  if (!await dir.exists()) return;
  Object? firstError;
  StackTrace? firstStack;
  await for (final child in dir.list(followLinks: false)) {
    try {
      if (keepAfter != null && await _touchedAfter(child, keepAfter)) continue;
      await child.delete(recursive: true);
    } on FileSystemException catch (error, stackTrace) {
      AppLog.e('清除快取時刪不掉 ${child.path}', error: error, stackTrace: stackTrace);
      firstError ??= error;
      firstStack ??= stackTrace;
    }
  }
  if (firstError != null) Error.throwWithStackTrace(firstError, firstStack!);
}

/// [entity]（資料夾時連同裡面的檔）在 [time] 之後有沒有動過。
Future<bool> _touchedAfter(FileSystemEntity entity, DateTime time) async {
  if ((await entity.stat()).modified.isAfter(time)) return true;
  if (entity is! Directory) return false;
  await for (final child in entity.list(recursive: true, followLinks: false)) {
    if ((await child.stat()).modified.isAfter(time)) return true;
  }
  return false;
}
