import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../diagnostics/app_log_service.dart';
import 'app_storage_paths.dart';

/// AppCache - 磁碟快取工具 (原 Android utils/ACache.kt)
/// 存文字，照大小與數量上限淘汰最舊的。
class AppCache {
  static const int maxSize = 1000 * 1000 * 50; // 50 MB
  static const int maxCount = 1000000;

  static final Map<String, AppCache> _instances = {};

  final Directory cacheDir;
  final int limitSize;
  final int limitCount;
  bool _isTrimming = false;
  Completer<void>? _trimCompleted;

  AppCache._(this.cacheDir, this.limitSize, this.limitCount);

  static Future<AppCache> get({
    String cacheName = 'AppCache',
    int maxSize = maxSize,
    int maxCount = maxCount,
  }) async {
    final root = await AppStoragePaths.temporaryDir();
    final dir = Directory(p.join(root.path, cacheName));
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }

    final path = dir.path;
    if (!_instances.containsKey(path)) {
      _instances[path] = AppCache._(dir, maxSize, maxCount);
    }
    return _instances[path]!;
  }

  // =======================================
  // ============ String 資料 讀寫 ============
  // =======================================

  Future<void> put(String key, String value) async {
    await _getFile(key).writeAsString(value);
    await _trimCache();
  }

  Future<String?> getAsString(String key) async {
    final file = _getFile(key);
    if (!file.existsSync()) return null;

    try {
      return await file.readAsString();
    } catch (e, s) {
      AppLog.put('Unexpected Error', error: e, stackTrace: s);
      return null;
    }
  }

  Future<void> remove(String key) async {
    final file = _getFile(key);
    if (await file.exists()) {
      await file.delete();
    }
  }

  // =======================================
  // ============ 內部輔助方法 ============
  // =======================================

  File _getFile(String key) {
    final fileName = sha256.convert(utf8.encode(key)).toString();
    return File(p.join(cacheDir.path, fileName));
  }

  Future<void> _trimCache() async {
    while (_isTrimming) {
      await _trimCompleted!.future;
    }

    _isTrimming = true;
    final completed = Completer<void>();
    _trimCompleted = completed;
    try {
      final files = <_CacheFile>[];
      var totalSize = 0;
      for (final file in cacheDir.listSync().whereType<File>()) {
        final stat = await file.stat();
        files.add(
          _CacheFile(file: file, size: stat.size, modified: stat.modified),
        );
        totalSize += stat.size;
      }

      files.sort((a, b) {
        final byModified = a.modified.compareTo(b.modified);
        return byModified != 0
            ? byModified
            : a.file.path.compareTo(b.file.path);
      });

      final effectiveLimitCount = limitCount < 0 ? 0 : limitCount;
      final effectiveLimitSize = limitSize < 0 ? 0 : limitSize;
      while (files.length > effectiveLimitCount ||
          totalSize > effectiveLimitSize) {
        final oldest = files.removeAt(0);
        await oldest.file.delete();
        totalSize -= oldest.size;
      }
    } finally {
      _isTrimming = false;
      _trimCompleted = null;
      completed.complete();
    }
  }

  Future<void> clear() async {
    if (cacheDir.existsSync()) {
      await cacheDir.delete(recursive: true);
      await cacheDir.create(recursive: true);
    }
  }
}

class _CacheFile {
  const _CacheFile({
    required this.file,
    required this.size,
    required this.modified,
  });

  final File file;
  final int size;
  final DateTime modified;
}
