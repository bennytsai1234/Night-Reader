import 'dart:io';
import 'dart:isolate';

import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;
import 'package:synchronized/synchronized.dart';

/// 估算時只計可清的項目，清除時只計真的移除的項目。
typedef TempFileScan = ({
  int bytes,
  int removed,
  (FileSystemException, StackTrace)? failure,
});

/// 暫存資料夾裡用完就該丟的檔案：開 App 進場播完後，刪掉放超過一天的。
///
/// 暫存根目錄的其他東西各有用途或由別人管：`libCachedImageData` 是封面
/// 快取、`updates` 是下載好的安裝檔、`explore`、`now_playing_art` 與
/// WebView 的資料夾由各自的功能在用；`source_files` 裡的零散檔案是書源
/// 規則 `java.downloadFile` 寫的，其他套件自己的資料夾交給套件。
class TempFiles {
  TempFiles._();

  static const maxAge = Duration(hours: 24);
  static const localBookSync = 'local_book_sync';
  static const comicSync = 'comic_sync';
  static const retiredAssets = 'retired_book_assets';

  /// 本地書同步獨立於一般下載；上傳、解壓或搬入書架時，即使檔案很舊也不能清。
  static final _syncFiles = Lock();

  static Future<T> withLocalBookSync<T>(Future<T> Function() work) =>
      _syncFiles.synchronized(work);

  /// 同步已經開始就直接跳過那兩個資料夾。反過來，正在刪除時，新的同步
  /// 要等刪完再開始，才不會把同名的檔案建在清除到一半的資料夾裡。
  static Future<TempFileScan> _guardSyncFiles(
    Future<TempFileScan> Function(bool skipSync) clean,
  ) => _syncFiles.locked ? clean(true) : withLocalBookSync(() => clean(false));

  /// 每個資料夾裡放的都是一次性、隔天就用不到的資料：
  /// - `file_picker`：選檔器把使用者選到的檔案複製進來的暫存副本。
  /// - `share_plus`：分享出去前先複製進來的一份。
  /// - `exports`：App 匯出要分享的檔案（[AppStoragePaths.shareExportDir]）。
  /// - `legado_backup_zip`：備份打包的資料與成品（[AppStoragePaths.backupTempDir]）。
  /// - `repair-export`：AI 修復紀錄匯出的壓縮檔。
  /// - `comic_import`：匯入本地漫畫時先複製進來的原檔。
  /// - `local_book_sync`：本地書同步中的壓縮檔與尚未匯入的副本。
  /// - `retired_book_assets`：已確認不再使用的附件，刪到一半時被關掉。
  /// - `comic_sync`：同步本地漫畫時下載下來、等著併進書裡的檔案。
  /// - `source_files/ArchiveTemp`：書源規則 `java.unzipFile` 解開的資料。
  /// - `source_file_drafts`：AI 試跑書源時規則寫的檔案
  ///   （[AppStoragePaths.sourceFileDraftsDirName]），試跑做到一半 App 被
  ///   關掉時留下的。
  /// - `mine_words`：掃雷結果的指紋，開詳情時重算（ADR 0104）。
  static const List<String> directories = [
    'file_picker',
    'share_plus',
    'exports',
    'legado_backup_zip',
    'repair-export',
    'comic_import',
    localBookSync,
    comicSync,
    retiredAssets,
    'source_files/ArchiveTemp',
    AppStoragePaths.sourceFileDraftsDirName,
    'mine_words',
  ];

  /// 啟動補掃也收掉本地書同步中斷留下的 TXT、EPUB 暫存。
  static Future<void> sweep({
    Directory? root,
    DateTime? now,
    Duration maxAge = TempFiles.maxAge,
  }) async {
    final rootPath = (root ?? await AppStoragePaths.temporaryDir()).path;
    final cutoff = (now ?? DateTime.now()).subtract(maxAge);
    final result = await _guardSyncFiles((skipSync) {
      final names = [
        for (final name in directories)
          if (!skipSync || (name != comicSync && name != localBookSync)) name,
      ];
      return Isolate.run(() => _scan(rootPath, names, cutoff, remove: true));
    });
    if (result.removed > 0) {
      AppLog.i('暫存清理：刪除 ${result.removed} 項，約 ${result.bytes} 位元組');
    }
  }

  /// 手動清除與估算共用同一個範圍。書源試跑、解壓及本地書同步在使用中先保留。
  static Future<TempFileScan> scanCache({
    required Directory root,
    required DateTime cutoff,
    required bool remove,
    required bool Function() hasRunningTransfer,
  }) {
    Future<TempFileScan> scan(bool skipSync) => _scan(
      root.path,
      directories,
      cutoff,
      remove: remove,
      inUse: (name) => switch (name) {
        localBookSync || comicSync =>
          (remove ? skipSync : _syncFiles.locked) || hasRunningTransfer(),
        'source_files/ArchiveTemp' ||
        AppStoragePaths.sourceFileDraftsDirName => hasRunningTransfer(),
        _ => false,
      },
    );
    return remove ? _guardSyncFiles(scan) : scan(false);
  }

  /// 每個直接子項是一整份工作。有一個新檔就保留整份，一項失敗仍繼續掃其他項目。
  static Future<TempFileScan> _scan(
    String rootPath,
    List<String> names,
    DateTime cutoff, {
    required bool remove,
    bool Function(String name)? inUse,
  }) async {
    if (await FileSystemEntity.isLink(rootPath)) {
      return (removed: 0, bytes: 0, failure: null);
    }
    var removed = 0;
    var bytes = 0;
    (FileSystemException, StackTrace)? failure;
    for (final name in names) {
      if (inUse?.call(name) ?? false) continue;
      try {
        final dir = await _directory(rootPath, name);
        if (dir == null) continue;
        await for (final child in dir.list(followLinks: false)) {
          try {
            final size = await _sizeBefore(child, cutoff);
            if (size == null) continue;
            if (inUse?.call(name) ?? false) break;
            if (remove) {
              await child.delete(recursive: child is Directory);
              removed++;
            }
            bytes += size;
          } on PathNotFoundException {
            // 另一個清理或原本的工作已經移除了。
          } on FileSystemException catch (error, stackTrace) {
            failure ??= (error, stackTrace);
          }
        }
      } on PathNotFoundException {
        // 列出內容之前，資料夾就被原本的工作收掉了。
      } on FileSystemException catch (error, stackTrace) {
        failure ??= (error, stackTrace);
      }
    }
    return (removed: removed, bytes: bytes, failure: failure);
  }

  /// list(followLinks: false) 只管裡面的項目，資料夾本身與中間每一層要另外確認。
  static Future<Directory?> _directory(String root, String name) async {
    var path = root;
    for (final part in name.split('/')) {
      path = p.join(path, part);
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return null;
      }
    }
    return Directory(path);
  }

  /// 不讀捷徑的目標。時間或檔案類型無法確認時保留，不算進可清的大小。
  static Future<int?> _sizeBefore(
    FileSystemEntity item,
    DateTime cutoff,
  ) async {
    if (item is Link) return null;
    final stat = await item.stat();
    if (!stat.modified.isBefore(cutoff)) return null;
    if (stat.type == FileSystemEntityType.file) return stat.size;
    if (item is! Directory || stat.type != FileSystemEntityType.directory) {
      return null;
    }
    var bytes = 0;
    await for (final child in item.list(recursive: true, followLinks: false)) {
      if (child is Link) continue;
      final entry = await child.stat();
      if (entry.type == FileSystemEntityType.notFound ||
          !entry.modified.isBefore(cutoff)) {
        return null;
      }
      if (entry.type == FileSystemEntityType.file) bytes += entry.size;
    }
    return bytes;
  }
}
