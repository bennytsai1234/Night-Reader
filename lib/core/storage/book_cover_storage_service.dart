import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:night_reader/core/engine/web_book/cover_fetcher.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart' show CoverRef;
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/resource_service.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;

import 'book_storage_key.dart' as assets;

class BookCoverStorageService {
  static final BookCoverStorageService _instance =
      BookCoverStorageService._internal();
  factory BookCoverStorageService() => _instance;
  BookCoverStorageService._internal();

  /// 每本書（[bookStorageKey]）的資料夾這次執行期間收掉過幾次。
  static final Map<String, int> _retired = {};

  /// [book] 的資料夾要收掉了（移出書架、換網址、換書源）：還在下載的封面
  /// 之後不再寫進去，不然會把沒有書指著的資料夾又建回來。刪之前呼叫。
  static void retireAssets(Book book) =>
      _retired.update(bookStorageKey(book), (n) => n + 1, ifAbsent: () => 1);

  /// 從別處收進來的書（還原備份、匯入書架檔）：封面的本機檔是存的那台
  /// 手機的，這台沒有時拿掉，顯示改回封面網址。同一台手機還原時檔案還在，
  /// 照留。從相簿選的自訂封面（`file://`）網址照留，顯示時只用存好的那份
  /// （`Book.getDisplayCover`）。
  static Future<void> dropMissingCoverFiles(Book book) async {
    if (await _missing(book.coverLocalPath)) book.coverLocalPath = null;
    if (await _missing(book.customCoverLocalPath)) {
      book.customCoverLocalPath = null;
    }
  }

  static Future<bool> _missing(String? path) async =>
      path != null && path.isNotEmpty && !await File(path).exists();

  /// 別的書源給的封面存成這本書自己的（[storePickedCover]）。書上只記一個
  /// 書源，沒地方記圖是誰給的，所以認檔名。
  static const pickedPrefix = 'cover-picked-';

  static bool isPicked(String? path) =>
      path != null && p.basename(path).startsWith(pickedPrefix);

  /// 優先用已顯示的原圖。讀不到或圖片無法顯示時不存。
  /// 由呼叫端核對過還是這本書才記上路徑。
  Future<String?> storePickedCover(
    Book book,
    CoverRef cover, {
    Uint8List? displayed,
  }) => _storeCover(book, cover, pickedPrefix, displayed: displayed);

  /// 手動選別的書源的封面，和從相簿選的一樣，網址記的是存好的那個檔。
  /// 本書自己的圖仍記原網址。
  Future<bool> storeCustomCover(
    Book book,
    CoverRef cover, {
    Uint8List? displayed,
  }) async {
    final path = await _storeCover(
      book,
      cover,
      'custom-cover-',
      displayed: displayed,
    );
    if (path == null) return false;
    book
      ..customCoverUrl = cover.origin == book.origin
          ? cover.url
          : Uri.file(path).toString()
      ..customCoverLocalPath = path;
    return true;
  }

  Future<void> ensureBookCoverStored(Book book) async {
    if (isPicked(book.coverLocalPath)) {
      if (!await _missing(book.coverLocalPath)) return;
      // 存好的檔沒了，沒有紀錄可以再抓一次：改用這本書自己的封面。
      book.coverLocalPath = null;
    }
    final source = book.coverUrl?.trim();
    if (source == null || source.isEmpty) return;
    final path = await _storeCover(book, (
      url: source,
      origin: book.origin,
    ), 'cover-');
    if (path != null && path.isNotEmpty && book.coverUrl?.trim() == source) {
      book.coverLocalPath = path;
    }
  }

  static const embeddedPrefix = 'cover-embedded-';

  /// 書檔裡自帶的封面（EPUB）。存不下時照樣匯入，書架畫預設封面。檔名照
  /// 內容取：更新原檔換了封面時路徑跟著變，畫面才不會沿用舊圖。
  Future<void> storeEmbeddedCover(
    Book book,
    Uint8List bytes, {
    required String extension,
  }) async {
    try {
      book.coverLocalPath = await _writeCover(
        book,
        '$embeddedPrefix${sha1.convert(bytes)}$extension',
        bytes,
      );
    } catch (e, stack) {
      AppLog.e('保存本地封面失敗: $e', error: e, stackTrace: stack);
    }
  }

  Future<void> ensureCustomCoverStored(Book book) async {
    final source = book.customCoverUrl?.trim();
    if (source == null || source.isEmpty) {
      book.customCoverLocalPath = null;
      return;
    }
    // 自訂網路圖有副本就沿用，換源也不再重抓。讀者明確重選時會先清掉
    // 新選擇上的路徑。相簿原檔可能換了內容，來源指向副本自己時才免讀。
    final network = CoverFetcher.isNetworkCover(source);
    if (book.customCoverLocalPath case final stored?
        when stored.isNotEmpty &&
            (network || source == Uri.file(stored).toString()) &&
            !await _missing(stored)) {
      return;
    }
    if (network && book.customCoverLink != source) return;
    // 手填的網址和沒有提供者紀錄的網路圖一律走一般圖片連線。
    final path = await _storeCover(book, (
      url: source,
      origin: network ? '' : book.origin,
    ), 'custom-cover-');
    // 下載期間讀者可能已在同一本書上換了封面或恢復預設。
    if (path != null &&
        path.isNotEmpty &&
        book.customCoverUrl?.trim() == source) {
      book.customCoverLocalPath = path;
    }
  }

  Future<void> ensureDisplayCoverStored(Book book) async {
    if ((book.customCoverUrl ?? '').trim().isNotEmpty) {
      await ensureCustomCoverStored(book);
      return;
    }
    await ensureBookCoverStored(book);
  }

  Future<void> handoffSourceSwitchAssets(
    Book oldBook,
    Book migratedBook,
  ) async {
    if (bookStorageKey(oldBook) == bookStorageKey(migratedBook)) return;

    final oldDir = await AppStoragePaths.bookAssetDir(bookStorageKey(oldBook));
    var keepOldAssets = false;
    final oldCustomPath = oldBook.customCoverLocalPath?.trim();
    if ((migratedBook.customCoverUrl ?? '').trim().isNotEmpty &&
        oldCustomPath != null &&
        oldCustomPath.isNotEmpty) {
      final oldCustomFile = File(oldCustomPath);
      if (await oldCustomFile.exists()) {
        try {
          final newDir = await AppStoragePaths.bookAssetDir(
            bookStorageKey(migratedBook),
            ensureExists: true,
          );
          final source = migratedBook.customCoverUrl!.trim();
          final sourceHash = sha1.convert(utf8.encode(source)).toString();
          final extension = _imageExtension(oldCustomFile.path);
          final newCustomFile = File(
            p.join(newDir.path, 'custom-cover-$sourceHash$extension'),
          );
          await oldCustomFile.copy(newCustomFile.path);
          migratedBook.customCoverLocalPath = newCustomFile.path;
        } catch (error, stack) {
          // A user-selected custom cover is logical-book data. If migration
          // fails, keep the old cached file referenced rather than deleting it.
          migratedBook.customCoverLocalPath = oldCustomPath;
          keepOldAssets = true;
          AppLog.e('遷移自訂封面快取失敗，保留舊檔: $error', error: error, stackTrace: stack);
        }
      }
    }

    if (!keepOldAssets) retireAssets(oldBook);
    if (!keepOldAssets && await oldDir.exists()) {
      try {
        await oldDir.delete(recursive: true);
      } catch (error, stack) {
        // Old source cover cache is derived data. Cleanup failure must not
        // prevent the migrated custom-cover path from becoming authoritative.
        AppLog.e('清理舊來源封面快取失敗: $error', error: error, stackTrace: stack);
      }
    }
  }

  /// 書的書源網址換成 [toOrigin]（書源改網址、重複書源合併）：書本資料夾
  /// 的名字照書源網址算（[bookStorageKey]），下載好的漫畫、有聲書、插圖與
  /// 存好的封面整個搬到新的位置，封面路徑改指過去。新位置已經有資料夾時
  /// 把缺的檔併進去。傳回封面路徑改過的書（已換成新的書源網址），由呼叫端
  /// 寫回資料庫。搬不動的那本留在原處、記下錯誤，不擋其他本。
  Future<List<Book>> moveBookAssets(List<Book> books, String toOrigin) async {
    final repointed = <Book>[];
    for (final book in books) {
      final moved = book.copyWith(origin: toOrigin);
      final from = await AppStoragePaths.bookAssetDir(bookStorageKey(book));
      final to = await AppStoragePaths.bookAssetDir(bookStorageKey(moved));
      if (from.path == to.path) continue;
      retireAssets(book);
      if (!await from.exists()) continue;
      try {
        if (await to.exists()) {
          await _mergeDirectory(from, to);
        } else {
          await to.parent.create(recursive: true);
          await from.rename(to.path);
        }
      } catch (error, stack) {
        AppLog.e('書源換網址時搬書本資料夾失敗: $error', error: error, stackTrace: stack);
        continue;
      }
      String? repoint(String? path) =>
          path != null && p.isWithin(from.path, path)
          ? p.join(to.path, p.relative(path, from: from.path))
          : path;
      final cover = repoint(book.coverLocalPath);
      final custom = repoint(book.customCoverLocalPath);
      if (cover == book.coverLocalPath && custom == book.customCoverLocalPath) {
        continue;
      }
      repointed.add(
        moved
          ..coverLocalPath = cover
          ..customCoverLocalPath = custom,
      );
    }
    return repointed;
  }

  /// [from] 裡 [to] 還沒有的檔搬進 [to]，[from] 刪掉。
  static Future<void> _mergeDirectory(Directory from, Directory to) async {
    await for (final entity in from.list(followLinks: false)) {
      final target = p.join(to.path, p.basename(entity.path));
      if (entity is Directory) {
        await Directory(target).create(recursive: true);
        await _mergeDirectory(entity, Directory(target));
      } else if (await FileSystemEntity.type(target) ==
          FileSystemEntityType.notFound) {
        await entity.rename(target);
      }
    }
    await from.delete(recursive: true);
  }

  Future<void> deleteBookAssets(Book book) async {
    retireAssets(book);
    final dir = await AppStoragePaths.bookAssetDir(bookStorageKey(book));
    if (await FileSystemEntity.type(dir.parent.path, followLinks: false) ==
            FileSystemEntityType.directory &&
        await FileSystemEntity.type(dir.path, followLinks: false) ==
            FileSystemEntityType.directory) {
      await dir.delete(recursive: true);
    }
    book.coverLocalPath = null;
    book.customCoverLocalPath = null;
  }

  static String bookStorageKey(Book book) => assets.bookStorageKey(book);

  /// 登入頁、殘缺的圖片也可能有正確的副檔名或檔頭，解出第一幀才存。
  /// 用一個像素驗證，存檔仍用原始內容。別的書源只拿到它自己的圖片網址。
  Future<String?> _storeCover(
    Book book,
    CoverRef cover,
    String prefix, {
    Uint8List? displayed,
  }) async {
    final key = bookStorageKey(book);
    final retired = _retired[key];
    SourceCoverRequest? request;
    Uint8List? bytes = displayed;
    try {
      if (bytes == null) {
        if (CoverFetcher.isNetworkCover(cover.url)) {
          request = SourceCoverRequest(
            cover.url,
            cover.origin,
            book: cover.origin == book.origin ? book : null,
          );
          bytes = await (await request.file).readAsBytes();
        } else if (cover.origin == book.origin) {
          bytes = await _readLocalCover(cover.url);
        }
      }
      if (bytes == null || bytes.isEmpty || _retired[key] != retired) {
        return null;
      }
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1,
        targetHeight: 1,
      );
      try {
        (await codec.getNextFrame()).image.dispose();
      } finally {
        codec.dispose();
      }
    } catch (error, stack) {
      if (request != null && bytes != null) {
        await request.discardBroken(bytes, error);
      }
      AppLog.e('封面無法讀取或顯示（${error.runtimeType}）', stackTrace: stack);
      return null;
    }
    if (_retired[key] != retired || bookStorageKey(book) != key) return null;
    // 同網址可能換圖。書庫還沒接受新選擇前，不碰仍在使用的舊圖。
    final id = sha1.convert(
      utf8.encode(
        '${cover.origin}\u0000${cover.url}\u0000${sha1.convert(bytes)}',
      ),
    );
    return _writeCover(
      book,
      '$prefix$id${_extensionForSource(cover.url)}',
      bytes,
    );
  }

  Future<String> _writeCover(
    Book book,
    String fileName,
    Uint8List bytes,
  ) async {
    final dir = await AppStoragePaths.bookAssetDir(
      bookStorageKey(book),
      ensureExists: true,
    );
    final file = File(p.join(dir.path, fileName));
    if (await file.exists() &&
        await file.length() == bytes.length &&
        listEquals(await file.readAsBytes(), bytes)) {
      return file.path;
    }
    final temp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.'
      '${identityHashCode(bytes)}.tmp',
    );
    await temp.create(exclusive: true);
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(file.path);
      return file.path;
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
  }

  Future<Uint8List?> _readLocalCover(String source) async {
    if (source.startsWith('memory://')) {
      return ResourceService().getMemoryResource(source);
    }
    if (source.startsWith('local://')) {
      final file = File(source.replaceFirst('local://', ''));
      if (!await file.exists()) return null;
      return file.readAsBytes();
    }
    if (source.startsWith('file://')) {
      final file = File(Uri.parse(source).toFilePath());
      if (!await file.exists()) return null;
      return file.readAsBytes();
    }
    final file = File(source);
    if (await file.exists()) {
      return file.readAsBytes();
    }
    return null;
  }

  String _extensionForSource(String source) {
    final uri = Uri.tryParse(source);
    final rawPath = uri?.path.isNotEmpty == true ? uri!.path : source;
    return _imageExtension(rawPath);
  }

  /// 存封面用的副檔名；認不得的當成 `.jpg`。
  static String _imageExtension(String path) {
    final extension = p.extension(path).toLowerCase();
    const known = {'.jpg', '.jpeg', '.png', '.webp', '.gif'};
    return known.contains(extension) ? extension : '.jpg';
  }
}
