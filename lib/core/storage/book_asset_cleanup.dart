import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../database/dao/book_dao.dart';
import '../diagnostics/app_log_service.dart';
import '../local_book/local_book_service.dart';
import '../models/book/book.dart';
import 'app_storage_paths.dart';
import 'book_asset_references.dart';
import 'book_chapter_files.dart';
import 'book_storage_key.dart';
import 'book_illustration_storage.dart';
import 'books_in_use.dart';
import 'temp_files.dart';

/// 移除舊版遺留的附件與書架上已經不用的自訂封面。沒辦法判明歸屬的檔案
/// 留著，尤其不猜測本地書原檔屬於哪本書。
class BookAssetCleanup {
  BookAssetCleanup(this._books);

  final BookDao _books;
  static final _key = RegExp(r'^[a-f0-9]{40}$');
  static const _coverName =
      r'(custom-)?cover-(embedded-|picked-)?[a-f0-9]{40}\.(png|jpe?g|gif|webp)';
  static final _cover = RegExp('^$_coverName\$');
  static final _writingCover = RegExp(
    '^$_coverName'
    r'\.[0-9]+\.[0-9]+\.tmp$',
  );

  // 轉檔與索引先寫在成品旁，直到整份完成才改名。關閉程序後這些唯一檔名
  // 不會再次打開；不能把成品、換檔交易的原檔或其他 .tmp 一起清掉。
  static final _conversion = RegExp(
    r'^(?:epub-text\.txt|epub-chapters\.json)\.[0-9]+\.[0-9]+\.tmp(?:\.(?:prefix|blank)\.tmp)?$',
  );

  static bool _custom(String name) =>
      name.startsWith('custom-cover-') && _cover.hasMatch(name);

  /// 確認是這本書資料夾裡的自訂副本。不能把相簿原圖、連結或外部路徑
  /// 當成程式管理的檔案。
  static Future<File?> ownedCustomCover(Book book) async {
    final saved = book.customCoverLocalPath;
    if (saved == null || !_custom(p.basename(saved)) || !_plainPath(saved)) {
      return null;
    }
    final dir = await AppStoragePaths.bookAssetDir(bookStorageKey(book));
    if (p.dirname(saved) != dir.path ||
        !await _managed(dir) ||
        await FileSystemEntity.type(saved, followLinks: false) !=
            FileSystemEntityType.file) {
      return null;
    }
    return File(saved);
  }

  /// 只接收相簿選圖器本次交回的那個路徑。Android 交回私有快取目錄下
  /// 的獨立子目錄，iOS 交回系統暫存目錄下的單檔。絕不依副檔名掃整個相簿。
  static Future<void> releasePickerCopy(String path, Book book) async {
    if (!_plainPath(path) ||
        !{
          Uri.file(path).toString(),
          'file://$path',
        }.contains(book.customCoverUrl)) {
      return;
    }
    try {
      if (await ownedCustomCover(book) == null ||
          await FileSystemEntity.type(path, followLinks: false) !=
              FileSystemEntityType.file) {
        return;
      }
      final file = File(path);
      final folder = file.parent;
      if (!await _directory(folder)) return;
      switch (defaultTargetPlatform) {
        case TargetPlatform.android:
          final temp = await AppStoragePaths.temporaryDir();
          if (!await _directory(temp) ||
              !p.equals(folder.parent.path, temp.path) ||
              !RegExp(
                r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
              ).hasMatch(p.basename(folder.path))) {
            return;
          }
          await file.delete();
          if (await folder.list(followLinks: false).isEmpty) {
            await folder.delete();
          }
        case TargetPlatform.iOS:
          if (!p.basename(path).startsWith('image_picker_') ||
              !await FileSystemEntity.identical(
                folder.path,
                Directory.systemTemp.path,
              )) {
            return;
          }
          await file.delete();
        default:
          return;
      }
    } on FileSystemException catch (error, stack) {
      AppLog.e('回收選圖暫存失敗', error: error, stackTrace: stack);
    }
  }

  /// 封面修改寫進資料庫之後才呼叫。新圖還沒存好、相簿原圖、別本或分組
  /// 共用的圖、搬家失敗仍在用的舊圖都保留。
  Future<void> replacedCover(Book previous, Book current) async {
    final custom = previous.customCoverLocalPath;
    if (custom != null &&
        custom != current.customCoverLocalPath &&
        _custom(p.basename(custom))) {
      await _removeUnusedCover(
        previous,
        custom,
        current.customCoverLocalPath,
        restored: (current.customCoverUrl ?? '').isEmpty,
      );
    }
    // 同網址換圖也會換檔名。只回收這次確實換下的書源圖，不掃預設封面。
    final path = previous.coverLocalPath;
    if (path != null && path != current.coverLocalPath) {
      final name = p.basename(path);
      if (name.startsWith('cover-') &&
          !name.startsWith('cover-embedded-') &&
          _cover.hasMatch(name)) {
        await _removeUnusedCover(previous, path, current.coverLocalPath);
      }
    }
  }

  Future<void> _removeUnusedCover(
    Book previous,
    String path,
    String? next, {
    bool restored = false,
  }) async {
    try {
      if (!restored && (next == null || !await File(next).exists())) {
        return;
      }
      final directory = await AppStoragePaths.bookAssetDir(
        bookStorageKey(previous),
      );
      if (p.dirname(path) != directory.path ||
          !_plainPath(path) ||
          !await _managed(directory)) {
        return;
      }
      await _books.transaction(() async {
        final references = await BookAssetReferences.read(_books);
        if (references.paths.contains(p.canonicalize(path))) return;
        if (await FileSystemEntity.type(path, followLinks: false) ==
            FileSystemEntityType.file) {
          await File(path).delete();
        }
      });
    } catch (error, stack) {
      AppLog.e('回收換下的封面失敗', error: error, stackTrace: stack);
    }
  }

  static bool _plainPath(String path) => p.normalize(path) == path;
  static Future<bool> _directory(Directory dir) async =>
      await FileSystemEntity.type(dir.path, followLinks: false) ==
      FileSystemEntityType.directory;
  static Future<bool> _managed(Directory dir) async =>
      _key.hasMatch(p.basename(dir.path)) &&
      await _directory(dir.parent) &&
      await _directory(dir);

  bool get _busy =>
      BooksInUse.bookUrls.isNotEmpty || LocalBookService.placingBooks;

  Future<void> sweep({DateTime? now}) async {
    if (_busy) return;
    final root = await AppStoragePaths.bookAssetsDir();
    if (!await _directory(root)) return;
    final cutoff = (now ?? DateTime.now()).subtract(TempFiles.maxAge);
    final live = await BookAssetReferences.read(_books);
    await for (final dir in root.list(followLinks: false)) {
      if (_busy) return;
      if (dir is! Directory || !_key.hasMatch(p.basename(dir.path))) continue;
      try {
        await _discardInterruptedWrites(dir, cutoff);
        if (live.uses(dir)) {
          await _oldCovers(dir, live, cutoff);
        } else if (await _abandoned(dir, cutoff)) {
          await discardUnused(dir, ready: () => !_busy, olderThan: cutoff);
        }
      } on FileSystemException catch (error, stack) {
        AppLog.e('回收過期書籍附件失敗', error: error, stackTrace: stack);
      }
    }
  }

  /// 刪掉沒有書、封面或分組在用的 [dir]。查的時候同一本可能正好加回書架，
  /// 所以在同一筆交易裡重新查完就把整份改名搬走，之後只刪搬走的那份：之後
  /// 才加回來的書寫的是新的資料夾。整份刪除放在交易之外，避免大量漫畫檔案
  /// 擋住書架與進度寫入；刪到一半被關掉的由 [TempFiles] 收。
  ///
  /// 準備暫存位置、查書與封面時仍可能有人開書。最後同步問 [ready]，
  /// 中間不再等其他工作就送出搬移。過期清理也要重看 [olderThan]。
  Future<void> discardUnused(
    Directory dir, {
    required bool Function() ready,
    DateTime? olderThan,
  }) async {
    if (!await _managed(dir)) return;
    final base = Directory(
      p.join(
        (await AppStoragePaths.temporaryDir()).path,
        TempFiles.retiredAssets,
      ),
    );
    if (await FileSystemEntity.isLink(base.path)) return;
    await base.create(recursive: true);
    final retired = await base.createTemp();
    await _books.transaction(() async {
      if ((await BookAssetReferences.read(_books)).uses(dir) ||
          !await _managed(dir) ||
          (olderThan != null &&
              !(await dir.stat()).modified.isBefore(olderThan)) ||
          !ready()) {
        return;
      }
      await dir.rename(p.join(retired.path, p.basename(dir.path)));
    });
    await retired.delete(recursive: true);
  }

  Future<void> _discardInterruptedWrites(Directory dir, DateTime cutoff) async {
    for (final folder in [dir, Directory(p.join(dir.path, '.update'))]) {
      if (!await _directory(folder)) continue;
      await for (final file in folder.list(followLinks: false)) {
        if (_busy) return;
        if (file is! File) continue;
        final name = p.basename(file.path);
        if (!_conversion.hasMatch(name) &&
            (folder != dir || !_writingCover.hasMatch(name))) {
          continue;
        }
        if ((await file.stat()).modified.isBefore(cutoff) && !_busy) {
          await file.delete();
        }
      }
    }
  }

  Future<void> _oldCovers(
    Directory dir,
    BookAssetReferences live,
    DateTime cutoff,
  ) async {
    await for (final entry in dir.list(followLinks: false)) {
      if (_busy) return;
      if (entry is! File ||
          !_custom(p.basename(entry.path)) ||
          live.paths.contains(p.canonicalize(entry.path)) ||
          !(await entry.stat()).modified.isBefore(cutoff)) {
        continue;
      }
      await _books.transaction(() async {
        if ((await BookAssetReferences.read(_books)).paths
                .contains(p.canonicalize(entry.path)) ||
            !await _managed(dir) ||
            !(await entry.stat()).modified.isBefore(cutoff) ||
            _busy) {
          return;
        }
        await entry.delete();
      });
    }
  }

  /// 只有夜讀的封面、章節檔與插圖，整份至少一天沒有新寫入。更新本地書、
  /// 搬家或其他版本留下的不明項目不動。
  static Future<bool> _abandoned(Directory dir, DateTime cutoff) async {
    if (!(await dir.stat()).modified.isBefore(cutoff)) return false;
    await for (final entry in dir.list(followLinks: false, recursive: true)) {
      if (entry is Link || !(await entry.stat()).modified.isBefore(cutoff)) {
        return false;
      }
      final parts = p.split(p.relative(entry.path, from: dir.path));
      if (parts.first == BookChapterFiles.folderName ||
          parts.first == BookIllustrationStorage.folderName) {
        if (parts.length == 1 && entry is! Directory) return false;
        continue;
      }
      if (parts.length != 1 ||
          entry is! File ||
          !_cover.hasMatch(parts.first)) {
        return false;
      }
    }
    return true;
  }
}
