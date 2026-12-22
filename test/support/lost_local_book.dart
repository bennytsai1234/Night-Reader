import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(root, 'docs');

  @override
  Future<String?> getApplicationSupportPath() async => p.join(root, 'support');

  @override
  Future<String?> getTemporaryPath() async => p.join(root, 'temp');
}

/// 寫目錄時丟錯：換檔的交易最後才寫目錄，整筆退回。
class _ChaptersFailing extends ChapterDao {
  _ChaptersFailing(super.db);

  @override
  Future<void> insertChapters(List<BookChapter> chapterList) async =>
      throw StateError('寫不進去');
}

/// 書架上一本原檔不在這台的本地書（還原另一台的備份）。再選一次同一個檔
/// （[refile]）就換到新位置：書的網址、章節網址與附件資料夾都跟著換。
///
/// 檔案都放在自己的暫存資料夾；`AppDatabase` 註冊在 GetIt，開著的書
/// （`BooksInUse.hold`）照它記版本。
class LostLocalBook {
  LostLocalBook._(this.root, this.db);

  static const text =
      '第一章 夜航\n船在夜裡出港。\n第二章 霧\n霧從海上慢慢地飄過來。\n'
      '第三章 燈塔\n燈還亮著。\n';

  final Directory root;
  final AppDatabase db;
  late final String url;

  static Future<LostLocalBook> create() async {
    final root = await Directory.systemTemp.createTemp('nr_lost_book');
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    GetIt.instance.registerSingleton<AppDatabase>(db);
    addTearDown(() async {
      await LocalBookService().closeOpenFile();
      PathProviderPlatform.instance = previous;
      await GetIt.instance.unregister<AppDatabase>();
      await db.close();
      await root.delete(recursive: true);
    });
    final lost = LostLocalBook._(root, db);
    await lost._lose();
    return lost;
  }

  Future<void> _lose() async {
    final book = await refile();
    // 上層是檔案、不是資料夾，原檔放不回去。
    final blocked = File(p.join(root.path, 'blocked'));
    await blocked.writeAsString('不是資料夾');
    url = 'local://${p.join(blocked.path, '夜航.txt')}';
    final toc = await db.chapterDao.getByBook(book.bookUrl);
    final lost = book.copyWith(bookUrl: url);
    final assets = await assetsOf(lost);
    await assets.create(recursive: true);
    final cover = File(p.join(assets.path, 'custom.png'));
    await cover.writeAsBytes([1, 2, 3]);
    lost
      ..customCoverUrl = 'https://covers.example.com/1.png'
      ..customCoverLocalPath = cover.path;
    await db.transaction(() async {
      await db.bookDao.deleteByUrl(book.bookUrl);
      await db.bookDao.upsert(lost);
      await db.chapterDao.deleteByBook(book.bookUrl);
      await db.chapterDao.insertChapters([
        for (final chapter in toc)
          chapter.copyWith(bookUrl: url, url: '$url#${chapter.index}'),
      ]);
    });
    await File(LocalBookService.filePathOf(book)).delete();
  }

  /// 再選一次同一個檔。[fails]：寫資料庫的途中失敗，整筆退回。
  Future<Book> refile({bool fails = false}) async {
    final picked = File(p.join(root.path, 'picked', '夜航.txt'));
    await picked.parent.create(recursive: true);
    await picked.writeAsString(text);
    return (await LocalBookService().addToShelf(
      picked.path,
      bookDao: db.bookDao,
      chapterDao: fails ? _ChaptersFailing(db) : db.chapterDao,
    ))!;
  }

  /// [book] 的原檔又不見了，換到放不回去的另一個位置（照換檔的做法記下）。
  Future<void> loseAgain(Book book) async {
    await File(LocalBookService.filePathOf(book)).delete();
    await Directory(LocalBookService.filePathOf(book)).create();
  }

  /// 頁面手上的那一份：換檔不會動到它。
  Future<Book> held() async => (await db.bookDao.getByUrl(url))!;

  /// 書架上只有這一本；換檔後舊位置那一列不可以再出現。
  Future<Book> onlyBook() async => (await db.bookDao.getAll()).single;

  Future<void> remove(Book book) => BookStorageService(
    bookDao: db.bookDao,
    chapterDao: db.chapterDao,
  ).discardBook(book);

  Future<Directory> assetsOf(Book book) => assetsDirOf(book);

  static Future<Directory> assetsDirOf(Book book) =>
      AppStoragePaths.bookAssetDir(
        BookCoverStorageService.bookStorageKey(book),
      );
}
