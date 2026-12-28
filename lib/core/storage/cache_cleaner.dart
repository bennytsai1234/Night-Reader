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
import 'temp_files.dart';

/// 一次清除快取預計會清掉多少、包含哪些類別。
class CacheUsage {
  const CacheUsage({required this.bytes, required this.categories});

  /// 現在清得掉的位元組數（大約）。
  final int bytes;

  /// 這次會清掉的類別，只有真的有內容的。
  final List<String> categories;
}

/// 清除快取的結果。
class CacheClearResult {
  const CacheClearResult({
    required this.freedBytes,
    required this.failures,
    this.firstError,
  });

  /// 這次真的清掉的位元組數。
  final int freedBytes;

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

/// 暫存檔剛寫過的先留著：匯出、分享、匯入與同步會先把檔寫進暫存再接著用，
/// 這段時間內動過的項目可能還在用。
const Duration recentTemporaryGrace = Duration(minutes: 10);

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

  /// 現在清得掉的內容；正在使用的類別不算。
  Future<CacheUsage> measure() async {
    final temp = await _temporaryDir();
    var bytes = 0;
    final categories = <String>{};
    for (final target in _targets(temp, await _supportDir())) {
      if (await target.skip()) continue;
      final size = await StorageMetrics.directorySize(target.dir);
      if (size <= 0 || target.inUse()) continue;
      bytes += size;
      categories.add(target.label);
    }
    final files = await _temporaryFiles(temp, remove: false);
    if (files.bytes > 0) {
      bytes += files.bytes;
      categories.add('暫存檔');
    }
    return CacheUsage(bytes: bytes, categories: categories.toList());
  }

  /// 清掉可以清的；正在使用的類別留著。
  Future<CacheClearResult> clear() async {
    final temp = await _temporaryDir();
    var freed = 0;
    final failures = <String>{};
    Object? firstError;
    void failed(String label, Object error, StackTrace stackTrace) {
      AppLog.e('清除快取失敗（$label）', error: error, stackTrace: stackTrace);
      failures.add(label);
      firstError ??= error;
    }

    for (final target in _targets(temp, await _supportDir())) {
      if (await target.skip()) continue;
      final before = await StorageMetrics.directorySize(target.dir);
      try {
        if (await FileSystemEntity.isLink(target.dir.path) || target.inUse()) {
          continue;
        }
        await target.clear();
      } catch (error, stackTrace) {
        failed(target.label, error, stackTrace);
      }
      final after = await StorageMetrics.directorySize(target.dir);
      if (before > after) freed += before - after;
    }
    final files = await _temporaryFiles(temp, remove: true);
    if (files.failure case (final error, final stackTrace)) {
      failed('暫存檔', error, stackTrace);
    }
    return CacheClearResult(
      freedBytes: freed + files.bytes,
      failures: failures.toList(),
      firstError: firstError,
    );
  }

  Future<TempFileScan> _temporaryFiles(
    Directory root, {
    required bool remove,
  }) => TempFiles.scanCache(
    root: root,
    cutoff: _now().subtract(recentTemporaryGrace),
    remove: remove,
    hasRunningTransfer: _hasRunningTransfer,
  );

  List<_CacheTarget> _targets(Directory temp, Directory support) => [
    _CacheTarget(
      label: '封面與圖片快取',
      dir: Directory(p.join(temp.path, coverCacheDirectoryName)),
      clearCache: (dir) async {
        await _clearCoverCache();
        // 管理員清掉登記的檔案後，沒登記的殘檔一起收掉。
        await _clearDirectory(dir);
      },
    ),
    _CacheTarget(
      label: '發現頁快取',
      dir: Directory(p.join(temp.path, exploreCacheName)),
      inUse: _hasRunningTransfer,
      clearCache: (dir) async {
        final cache = await AppCache.get(cacheName: exploreCacheName);
        if (_hasRunningTransfer()) return;
        if (p.equals(cache.cacheDir.path, dir.path)) {
          await cache.clear();
        } else {
          await _clearDirectory(dir, inUse: _hasRunningTransfer);
        }
      },
    ),
    for (final name in layoutCacheDirectoryNames)
      _CacheTarget(
        label: '閱讀排版快取',
        dir: Directory(p.join(support.path, name)),
        inUse: _hasOpenBook,
      ),
  ];

  static Future<void> _emptyCoverCache() =>
      CachedNetworkImageProvider.defaultCacheManager.emptyCache();

  static bool _transferInProgress() {
    final downloads = DownloadService();
    return BackgroundWork.instance.isBusy ||
        downloads.isDownloading ||
        downloads.isScheduling ||
        downloads.activeTaskUrls.isNotEmpty;
  }
}

class _CacheTarget {
  _CacheTarget({
    required this.label,
    required this.dir,
    this.inUse = _never,
    this.clearCache,
  });

  final String label;
  final Directory dir;
  final bool Function() inUse;
  final Future<void> Function(Directory)? clearCache;

  static bool _never() => false;

  Future<bool> skip() async =>
      inUse() || await FileSystemEntity.isLink(dir.parent.path);

  Future<void> clear() =>
      clearCache?.call(dir) ?? _clearDirectory(dir, inUse: inUse);
}

/// 每個項目刪除前重看一次，避免量完大小之後才開書或開始下載。
Future<void> _clearDirectory(Directory dir, {bool Function()? inUse}) async {
  if (await FileSystemEntity.type(dir.path, followLinks: false) !=
      FileSystemEntityType.directory) {
    return;
  }
  (FileSystemException, StackTrace)? failure;
  await for (final child in dir.list(followLinks: false)) {
    if (inUse?.call() ?? false) break;
    if (child is Link) continue;
    try {
      await child.delete(recursive: child is Directory);
    } on PathNotFoundException {
      // 其他工作已經移除了。
    } on FileSystemException catch (error, stackTrace) {
      AppLog.e('清除快取時刪不掉 ${child.path}', error: error, stackTrace: stackTrace);
      failure ??= (error, stackTrace);
    }
  }
  if (failure case (final error, final stackTrace)) {
    Error.throwWithStackTrace(error, stackTrace);
  }
}
