import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/comic/local_comic_library.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/local_book_fingerprint.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/engine/book/book_help.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;
import 'package:pool/pool.dart';

import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/local_book/epub_parser.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/core/utils/encoding_detect.dart';

/// 本地書籍匯入結果
class LocalBookImportResult {
  final Book book;
  final List<BookChapter> chapters;

  /// EPUB 的封面圖與副檔名（含點）；TXT 沒有。
  final Uint8List? cover;
  final String? coverExtension;

  const LocalBookImportResult({
    required this.book,
    required this.chapters,
    this.cover,
    this.coverExtension,
  });
}

/// LocalBookService - 本地書籍內容獲取服務
///
/// 章節記檔案裡的位元組區段（`start`／`end`）。TXT 直接讀原檔；EPUB 匯入時
/// 先轉成 UTF-8 純文字存在這本書的資料夾（[epubTextPath]），之後和 TXT 一樣
/// 讀。
class LocalBookService {
  static final LocalBookService _instance = LocalBookService._internal();
  factory LocalBookService() => _instance;
  LocalBookService._internal();

  RandomAccessFile? _txtAccessFile;
  String? _txtAccessFilePath;
  Future<void> _txtReadChain = Future<void>.value();

  /// 本地書原檔在這台手機上的路徑。
  static String filePathOf(Book book) =>
      book.bookUrl.replaceFirst('local://', '');

  /// 整份讀進記憶體的本地書原檔的上限：EPUB 轉檔時整份讀，同步本地書的
  /// EPUB 原檔與漫畫一話也照它。量測樣本：200 章加 20 張 1 MiB 圖的 EPUB 是
  /// 20.1 MiB；一話 200 頁的 CBZ 是 58.6 MiB。超過 128 MiB 的檔在手機上解開
  /// 會先佔掉數百 MB，讀之前就擋下來。TXT 一塊一塊讀，上限另外照
  /// [TxtParser.maxFileBytes]。
  static const int defaultMaxWholeFileBytes = 128 * 1024 * 1024;

  /// 測試換成小數字；沒設時照 [defaultMaxWholeFileBytes]。
  @visibleForTesting
  static int? debugMaxWholeFileBytes;

  static int get maxWholeFileBytes =>
      debugMaxWholeFileBytes ?? defaultMaxWholeFileBytes;

  /// [path] 這種本地書原檔的上限：TXT 照 [TxtParser.maxFileBytes]，EPUB 照
  /// [maxWholeFileBytes]。
  static int maxOriginalBytesOf(String path) =>
      localBookExtensionFromPath(path) == 'txt'
      ? TxtParser.maxFileBytes
      : maxWholeFileBytes;

  /// 讀原檔之前先看大小：超過這種原檔的上限（[maxOriginalBytesOf]）的檔
  /// 不讀，只讓這一本失敗。[message] 照上限給原因，沒給時說沒有匯入。
  static Future<void> _ensureFits(
    String path, {
    String Function(int limit)? message,
  }) async {
    final limit = maxOriginalBytesOf(path);
    if (await File(path).length() > limit) {
      AppLog.w('本地書原檔超過上限：$path');
      throw ResourceLimitException(
        message?.call(limit) ?? TxtParser.tooLargeMessageFor(limit),
      );
    }
  }

  /// 把 [path] 的本地書加進書架，傳回書架上的那本；解析不了傳回 null。
  ///
  /// 先算原檔指紋（[fingerprint] 給了就不再算）：書架上已經有同一個檔
  /// （指紋相同，檔名不同也算）就傳回那本，不再加一次。否則複製進本地書
  /// 資料夾、解析、連同章節寫進資料庫。[name]、[author] 給了就用它們（同步
  /// 本地書從雲端下載的照另一台的書名）。
  ///
  /// 給了 [askUpdate]：書架上已經有同名、同格式、內容不同的本地書（多半是
  /// 連載下載的新版）時先問它；傳回 true 就更新那本（[_updateOriginal]），
  /// 不另加一本。夜讀照原檔指紋認書，分不出新檔是不是舊檔的新版，只能照
  /// 書名猜，所以由讀者決定。
  ///
  /// 要換檔的那本在複製、分章的途中被移出書架時，不把它寫回去，清掉這次
  /// 產生的檔案，丟出 [LocalBookRemovedException]。
  ///
  /// 給了 [libraryName]：[path] 是呼叫端自己的暫存檔（同步本地書下載的），
  /// 直接搬進本地書資料夾、照它取檔名，不另外複製一份。沒用到時留在原處，
  /// 由呼叫端刪。
  Future<Book?> addToShelf(
    String path, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    ReaderChapterContentDao? contentDao,
    String? fingerprint,
    String? name,
    String? author,
    String? charset,
    String? libraryName,
    Future<bool> Function(Book existing)? askUpdate,
  }) async {
    await recoverOnce(bookDao);
    await _ensureFits(path);
    final print = fingerprint ?? await localBookFingerprint(path);
    // 這一版以前匯入的書先補上指紋，才認得出是不是同一本。
    await fillLocalBookFingerprints(bookDao);
    // 要等前一個檔加完才輪到，輪到時書架可能已經變了，一律重看一次。
    Future<Book?> add({Book? updating, BookRevision? revision}) =>
        _inShelfTurn(() async {
          final kept = await _keepSameOriginal(
            print,
            path,
            bookDao: bookDao,
            chapterDao: chapterDao,
            isTemporary: libraryName != null,
          );
          if (kept != null) return kept;
          if (updating == null || revision == null) {
            return _addNew(
              path,
              print,
              bookDao: bookDao,
              chapterDao: chapterDao,
              name: name,
              author: author,
              charset: charset,
              libraryName: libraryName,
            );
          }
          _ensureNotOpen(updating);
          final placed = await _ensurePlace(
            (book: updating, revision: revision),
            bookDao: bookDao,
            chapterDao: chapterDao,
          );
          if (placed == null) return null;
          return _updateOriginal(
            placed.book,
            path,
            print,
            revision: placed.revision,
            bookDao: bookDao,
            chapterDao: chapterDao,
            contentDao: contentDao,
          );
        });

    if (askUpdate == null ||
        (await bookDao.getInBookshelfByFingerprint(print)).isNotEmpty) {
      return add();
    }
    final existing = await _sameNamedShelfBook(path, bookDao);
    if (existing == null) return add();
    _ensureNotOpen(existing);
    // 問讀者的這段時間也可能被移出書架，版本在問之前就記下。
    final revision = await bookDao.revisionOf(existing.bookUrl);
    return await askUpdate(existing)
        ? add(updating: existing, revision: revision)
        : add();
  }

  /// 一次只加一個檔：檔名有沒有人用、書架上有沒有同一本，都是先看再寫，
  /// 兩個檔同時加（匯入的途中又從別的 App 分享進來）會挑到同一個檔名，把
  /// 對方的原檔蓋掉。問讀者要不要更新時不佔著。同步本地書也一樣：下載到自己
  /// 的暫存檔，輪到時才選檔名（[_moveIntoLibrary]）。
  static final _shelfTurn = Pool(1);

  static Future<T> _inShelfTurn<T>(Future<T> Function() work) =>
      _shelfTurn.withResource(() async {
        try {
          return await work();
        } finally {
          releasePlaces(_shelfTurn);
        }
      });

  /// 開著的書不換檔：閱讀器還拿著舊的章節範圍，關掉時也會把舊位置寫回去。
  static void _ensureNotOpen(Book book) {
    if (BooksInUse.bookUrls.contains(book.bookUrl)) {
      throw LocalBookContentException('《${book.name}》正開著，關掉後再加入一次');
    }
  }

  /// 書架上已經有指紋是 [print] 的書：原檔不見了的補回去，傳回那本。沒有時
  /// 傳回 null。
  Future<Book?> _keepSameOriginal(
    String print,
    String path, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    required bool isTemporary,
  }) async {
    Future<List<_ShelfBook>> find() => bookDao.transaction(
      () async => [
        for (final book in await bookDao.getInBookshelfByFingerprint(print))
          (book: book, revision: await bookDao.revisionOf(book.bookUrl)),
      ],
    );
    var same = await find();
    // 正在移出的那本等它移完再看一次：先說已經在書架上，書接著就不見了。
    while (same.any((entry) => isDiscarding(filePathOf(entry.book)))) {
      for (final entry in same) {
        await discardingDone(filePathOf(entry.book));
      }
      same = await find();
    }
    if (same.isEmpty) return null;
    await _restoreMissingOriginal(
      [for (final entry in same) entry.book],
      path,
      bookDao: bookDao,
    );
    final missing = <_ShelfBook>[];
    for (final entry in same) {
      if (!await File(filePathOf(entry.book)).exists()) missing.add(entry);
    }
    if (missing.isNotEmpty) {
      final moved = await _moveMissingBooks(
        missing,
        path,
        bookDao: bookDao,
        chapterDao: chapterDao,
        isTemporary: isTemporary,
      );
      if (moved != null) return moved;
    }
    // 放回原檔的這段時間書可能被移出書架，照現在的書架回答。
    final kept = await bookDao.getInBookshelfByFingerprint(print);
    return kept.firstOrNull ?? (throw LocalBookRemovedException());
  }

  /// 更新原檔前，書的位置要寫得進去：還原備份帶回來的書，原檔的資料夾可能
  /// 還沒建，或在別台裝置才有的位置，後者先把書換到這台的本地書資料夾。只換
  /// 位置、不放檔案：新檔要和新目錄一起換上（[_updateOriginal]），中途停下時
  /// 仍是「原檔不見」，不會照舊目錄讀到新檔。書在途中換成別本時傳回 null；
  /// 移出書架時丟出 [LocalBookRemovedException]。
  Future<_ShelfBook?> _ensurePlace(
    _ShelfBook entry, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
  }) async {
    final target = File(filePathOf(entry.book));
    if (await target.exists()) return entry;
    try {
      await target.parent.create(recursive: true);
      return entry;
    } on FileSystemException {
      final moved = await _moveMissingBooks(
        [entry],
        null,
        bookDao: bookDao,
        chapterDao: chapterDao,
        isTemporary: false,
      );
      if (moved != null) {
        return (book: moved, revision: await bookDao.revisionOf(moved.bookUrl));
      }
      if (await bookDao.getByUrl(entry.book.bookUrl) != null) return null;
      throw LocalBookRemovedException();
    }
  }

  /// 放進本地書資料夾、解析、連同章節寫進資料庫；解析不了傳回 null。
  Future<Book?> _addNew(
    String path,
    String print, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    String? name,
    String? author,
    String? charset,
    String? libraryName,
  }) async {
    final (path: storedPath, :created) = libraryName == null
        ? await storeInLibrary(path, bookDao: bookDao)
        : (
            path: await _moveIntoLibrary(path, libraryName, bookDao: bookDao),
            created: true,
          );
    final existing = await bookDao.getByUrl('local://$storedPath');
    if (existing != null && existing.isInBookshelf) return existing;
    try {
      final result = await importBook(
        storedPath,
        pickedName: libraryName ?? p.basenameWithoutExtension(path),
        charset: charset,
      );
      if (result == null) {
        await _discardFailedImport(storedPath, created, bookDao);
        return null;
      }
      final book = result.book
        ..fileFingerprint = print
        ..name = name ?? result.book.name
        ..author = author ?? result.book.author;
      if (book.syncTime == 0) {
        book.syncTime = DateTime.now().millisecondsSinceEpoch;
      }
      book.fillChapterTitle(result.chapters);
      final cover = result.cover;
      if (cover != null) {
        await BookCoverStorageService().storeEmbeddedCover(
          book,
          cover,
          extension: result.coverExtension ?? '',
        );
      }
      // 書與章節一起寫：章節寫不進去時書也不留，下面才能放心刪掉複本。
      await bookDao.transaction(() async {
        await bookDao.upsert(book);
        await chapterDao.insertChapters(result.chapters);
      });
      return book;
    } catch (e) {
      AppLog.e('匯入本地書籍失敗: $e', error: e);
      await _discardFailedImport(storedPath, created, bookDao);
      rethrow;
    }
  }

  /// 書架上和 [path] 同名、同格式的本地書：書名照匯入時的取法（TXT 從檔名
  /// 拆，EPUB 是書裡寫的書名）。不只一本時分不出是哪一本，當成沒有（照舊
  /// 另加一本）。
  Future<Book?> _sameNamedShelfBook(String path, BookDao bookDao) async {
    final extension = localBookExtensionFromPath(path);
    final fileName = p.basenameWithoutExtension(path);
    final name = extension == 'epub'
        ? await EpubParser.readTitle(path) ?? fileName
        : nameAndAuthorFromFileName(fileName).name;
    final same = [
      for (final book in await bookDao.getInBookshelf())
        if (book.isLocal &&
            book.name == name &&
            localBookExtensionFromPath(book.bookUrl) == extension)
          book,
    ];
    return same.length == 1 ? same.single : null;
  }

  /// 測試用：更新原檔做到 [step]（`prepared` 新檔與轉好的資料都準備好、
  /// `swapped` 檔案換好、`committed` 資料庫寫好）時呼叫，丟出
  /// [LocalBookUpdateInterrupted] 模擬 App 在那一步被關掉。
  @visibleForTesting
  static Future<void> Function(String step)? debugUpdateStep;

  /// 測試用：開書時 TXT 在背景重新分章算好、還沒寫回之前呼叫，模擬這段
  /// 時間裡使用者把書移出書架或換了原檔（[ensureTxtChapters]）。
  @visibleForTesting
  static Future<void> Function()? debugTxtResplitDone;

  /// 換原檔時跟著換的、EPUB 轉好的資料（在這本書的資料夾裡）。
  static const _epubAssets = [
    'epub-text.txt',
    'epub-chapters.json',
    BookIllustrationStorage.folderName,
  ];

  /// 讀者選了更新 [existing]：原檔換成 [path]，照新檔重新分章（同 Legado
  /// 再匯入同一個檔），書名、作者、分組與讀者改過的資訊不動。閱讀進度照
  /// 章名對到新目錄的同一章（序號會因為前面多了章而變），對不到時照比例
  /// 估、從章首讀；書籤與標註本來就照章名對。舊檔讀過的正文清掉。指紋換成
  /// 新檔的：「同步本地書」照它傳新檔、刪雲端的舊檔。
  ///
  /// 新檔（`原檔.new`）與 EPUB 轉好的資料（書的資料夾裡的 `.update/`）先在
  /// 旁邊準備齊全，記下這次換檔（`原檔.update.json`），再一次換上、寫資料庫。
  /// 中途失敗就退回舊檔；App 在中途被關掉的，下次照資料庫裡的指紋收尾或
  /// 退回（[recoverInterruptedUpdates]）。
  ///
  /// [revision] 是動手前的這本書：換檔要等複製與分章，途中書被換掉了（還原
  /// 備份）就退回舊檔、傳回 null；被移出書架的新檔與舊檔都不留，丟出
  /// [LocalBookRemovedException]。
  Future<Book?> _updateOriginal(
    Book existing,
    String path,
    String fingerprint, {
    required BookRevision revision,
    required BookDao bookDao,
    required ChapterDao chapterDao,
    ReaderChapterContentDao? contentDao,
  }) async {
    await _ensureFits(path);
    final target = filePathOf(existing);
    final isEpub = localBookExtensionFromPath(target) == 'epub';
    final assets = isEpub ? p.dirname(await epubTextPath(existing)) : null;
    final journal = File(_journalPathOf(target));
    var swapping = false;
    var committed = false;
    // 舊檔沒有、新檔才有的資料（例如新版才加了插圖），退回時直接拿掉。
    final added = <String>[];
    // 換好的 TXT 目錄：資料庫寫好、舊檔收掉之後才記下分章版本。
    List<BookChapter>? txtChapters;
    final ({List<BookChapter> chapters, String charset}) parsed;
    // 新檔自帶的封面存好的路徑，和換掉的舊路徑；新檔沒有封面時照舊。
    String? newCover;
    String? oldCover;
    // 上一次沒收乾淨的先收完，不然這次退回時會放回更早的舊檔。
    if (await journal.exists()) await _recoverUpdate(journal, bookDao);
    if (!await journal.exists()) await _finish(target, assets);
    if (await _existsAnything('$target.old')) {
      throw FileSystemException('上次更新留下的檔收不掉', '$target.old');
    }
    try {
      // 先留紀錄再準備新檔：準備到一半被關掉，下次才找得到要清的檔。還沒有
      // 指紋，退回時不會動 [target]。
      await _writeJournal(journal, {
        'bookUrl': existing.bookUrl,
        'assets': ?assets,
      });
      await File(path).copy('$target.new');
      await debugUpdateStep?.call('copied');
      if (isEpub) {
        final info = await EpubParser.convert(
          '$target.new',
          p.join(assets!, _stagingName, 'epub-text.txt'),
        );
        parsed = (
          chapters: _chapters(existing, info.chapters),
          charset: 'utf-8',
        );
        if (info.cover case final bytes?) {
          final covered = existing.copyWith();
          await BookCoverStorageService().storeEmbeddedCover(
            covered,
            bytes,
            extension: info.coverExtension ?? '',
          );
          newCover = covered.coverLocalPath;
        }
      } else {
        final split = await _splitTxt(
          File('$target.new'),
          charset: await _keptCharset(existing, target),
        );
        parsed = (
          chapters: _chapters(existing, _txtRanges(split.chapters)),
          charset: split.charset,
        );
        for (final (i, chapter) in split.chapters.indexed) {
          parsed.chapters[i].isVolume = chapter['isVolume'] == true;
        }
      }
      if (parsed.chapters.isEmpty) throw LocalBookContentException('分不出章節');
      if (assets != null) {
        for (final name in _epubAssets) {
          if (!await _existsAnything(p.join(assets, name))) added.add(name);
        }
      }
      await _writeJournal(journal, {
        'bookUrl': existing.bookUrl,
        'fingerprint': fingerprint,
        'assets': ?assets,
        'added': added,
      });
      await debugUpdateStep?.call('prepared');
      // 讀章時開著的舊檔要先關掉，Windows 上才換得掉。
      await closeOpenFile();
      swapping = true;
      await _swapIn(target, assets);
      await debugUpdateStep?.call('swapped');

      final chapters = parsed.chapters;
      // 指紋和目錄在同一個交易裡寫：中途被關掉時，下次照資料庫裡的指紋
      // 判斷這次換檔算不算數（[recoverInterruptedUpdates]）。進度也在這裡面
      // 讀，準備新檔的期間讀了幾頁照最新的位置對。
      final written = await bookDao.writeIfCurrent(revision, () async {
        final current = await bookDao.getByUrl(existing.bookUrl);
        if (current == null || !current.isInBookshelf) return null;
        final oldChapters = await chapterDao.getByBook(existing.bookUrl);
        final oldTitle =
            current.durChapterTitle ??
            oldChapters
                .where((c) => c.index == current.chapterIndex)
                .firstOrNull
                ?.title;
        final found = alignChapter(
          oldIndex: current.chapterIndex,
          oldTitle: oldTitle,
          oldTotalCount: oldChapters.length,
          newChapters: chapters,
        );
        final index = found.index.clamp(0, chapters.length - 1);
        await bookDao.writeFields(
          current,
          BooksCompanion(
            fileFingerprint: Value(fingerprint),
            charset: Value(parsed.charset),
            chapterIndex: Value(index),
            durChapterTitle: Value(chapters[index].title),
            charOffset: Value(found.matched ? current.charOffset : 0),
            visualOffsetPx: const Value(0.0),
            // 錨點綁的是舊檔的正文與章節序號，換了檔不再適用。
            readerAnchorJson: const Value(null),
            totalChapterNum: Value(chapters.length),
            coverLocalPath: Value.absentIfNull(newCover),
          ),
        );
        oldCover = current.coverLocalPath;
        await chapterDao.replaceByBook(existing.bookUrl, chapters);
        await contentDao?.deleteByBook(existing.origin, existing.bookUrl);
        return true;
      });
      if (written == null) throw _BookReplaced();
      committed = true;
      if (!isEpub) txtChapters = chapters;
      await debugUpdateStep?.call('committed');
    } on LocalBookUpdateInterrupted {
      rethrow;
    } catch (error) {
      if (!committed) {
        await closeOpenFile();
        await _rollBack(target, assets, swapping ? fingerprint : null, added);
        final stored = await bookDao.getByUrl(existing.bookUrl);
        if (stored == null) {
          await _discardRemoved(existing, target, bookDao);
        } else {
          await _removeReplacedCover(assets, newCover, stored.coverLocalPath);
        }
        await _removeQuietly(journal.path);
        // 移出書架時檔案先被刪掉，換檔可能卡在讀寫檔案，原因還是書移出了。
        if (stored == null || !stored.isInBookshelf) {
          throw LocalBookRemovedException();
        }
        if (error is _BookReplaced) return null;
        rethrow;
      }
    }
    await _finish(target, assets);
    await _removeQuietly(journal.path);
    if (txtChapters != null) await _recordTxtChapters(existing, txtChapters);
    if (newCover != null) {
      await _removeReplacedCover(assets, oldCover, newCover);
    }
    final updated = await bookDao.getByUrl(existing.bookUrl);
    if (updated != null) return updated;
    // 寫好之後、收尾的途中才移出書架：上面剛寫的附件不留。
    await _discardRemoved(existing, target, bookDao);
    throw LocalBookRemovedException();
  }

  /// 書改用 [kept] 當封面之後，書的資料夾 [assets] 裡沒用到的 [unused] 刪掉。
  static Future<void> _removeReplacedCover(
    String? assets,
    String? unused,
    String? kept,
  ) async {
    if (assets == null || unused == null || unused == kept) return;
    if (p.isWithin(assets, unused)) await _removeQuietly(unused);
  }

  /// [book] 換檔的途中被移出書架：移出時刪過一次檔案，之後才放回、寫好的
  /// 原檔 [target] 與附件再刪一次。
  static Future<void> _discardRemoved(
    Book book,
    String target,
    BookDao bookDao,
  ) async {
    await deleteUnusedOriginal(target, bookDao);
    await _removeDirectoryQuietly(
      await AppStoragePaths.bookAssetDir(
        BookCoverStorageService.bookStorageKey(book),
      ),
    );
  }

  /// 路徑只能是本機書庫的直接子項，不經過捷徑。資料夾只認本機漫畫
  /// 匯入時產生的章節檔，檔名以外的資料沒有刪除依據。
  static Future<FileSystemEntityType?> _originalType(String path) async {
    final root = (await AppStoragePaths.localBooksDir()).path;
    if (p.dirname(path) != root ||
        p.normalize(path) != path ||
        await FileSystemEntity.type(root, followLinks: false) !=
            FileSystemEntityType.directory) {
      return null;
    }
    return FileSystemEntity.type(path, followLinks: false);
  }

  static Future<String?> _fileStamp(String path) async {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final stat = await FileStat.stat(path);
    if (stat.type != FileSystemEntityType.file) return null;
    return '${stat.type}:${stat.size}:${stat.modified.microsecondsSinceEpoch}:${stat.changed.microsecondsSinceEpoch}';
  }

  static bool _comicFile(String name) {
    final path = name.endsWith('.part') ? p.withoutExtension(name) : name;
    return p.extension(path) == LocalComicLibrary.chapterExtension &&
        isLocalBookFingerprint(p.basenameWithoutExtension(path));
  }

  /// 只看資料夾本身察覺不到同名檔案被原地改寫。逐話記下檔案狀態，
  /// 不必再讀一次所有圖片。舊清單如果沒有逐話紀錄就保留原檔。
  static Future<String?> originalStamp(String path) async {
    final type = await _originalType(path);
    if (type == FileSystemEntityType.file) return _fileStamp(path);
    if (type != FileSystemEntityType.directory) return null;
    final files = <String, String>{};
    await for (final entry in Directory(path).list(followLinks: false)) {
      final name = p.basename(entry.path);
      if (entry is! File || !_comicFile(name)) continue;
      final stamp = await _fileStamp(entry.path);
      if (stamp != null) files[name] = stamp;
    }
    return jsonEncode(files);
  }

  static Future<void> _deleteComicFiles(String path, String stamp) async {
    if (!stamp.startsWith('{')) return;
    final files = jsonDecode(stamp) as Map<String, dynamic>;
    final dir = Directory(path);
    FileSystemException? failed;
    // 依現在看到的一層檔案比對，不使用待刪清單裡的名字組合路徑。
    await for (final entry in dir.list(followLinks: false)) {
      if (entry is! File) continue;
      final name = p.basename(entry.path);
      final expected = files[name];
      if (expected is! String || !_comicFile(name)) continue;
      try {
        if (await _fileStamp(entry.path) == expected) {
          await File(entry.path).delete();
        }
      } on FileSystemException catch (error) {
        failed ??= error;
      }
    }
    if (failed != null) throw failed;
    // 新增或改過的內容一律留下。最後一刻才出現的檔案也不能被遞迴刪除。
    if (await dir.list(followLinks: false).isEmpty) await dir.delete();
  }

  /// 舊版書可能共用路徑，還有書指著它就留著。補刪時必須仍是移出時的
  /// 檔案，刪不掉時由待刪清單下次再處理。
  static Future<void> deleteUnusedOriginal(
    String path,
    BookDao bookDao, {
    String? expectedStamp,
  }) async {
    try {
      for (final other in await bookDao.getAll()) {
        if (!other.isLocal) continue;
        final file = filePathOf(other);
        if (p.equals(file, path) || p.isWithin(path, file)) return;
      }
      final type = await _originalType(path);
      if (type == FileSystemEntityType.file) {
        final stamp = await _fileStamp(path);
        if (stamp != null &&
            (expectedStamp == null || stamp == expectedStamp)) {
          await File(path).delete();
        }
      } else if (type == FileSystemEntityType.directory) {
        final stamp = expectedStamp ?? await originalStamp(path);
        if (stamp != null) await _deleteComicFiles(path, stamp);
      }
    } on FileSystemException catch (error) {
      if (expectedStamp != null) rethrow;
      AppLog.e('刪除本地書原檔失敗', error: error);
    }
  }

  /// 更新 TXT 時用的編碼：讀者手動改過（書上記的和舊檔自動偵測的不同）就
  /// 照讀者改的讀新檔；沒改過時照新檔自動偵測，新版換了編碼也讀得對。
  Future<String?> _keptCharset(Book book, String original) async {
    final stored = book.charset;
    if (stored == null || !await File(original).exists()) return null;
    final detected = await compute(_detectEncodingHead, original);
    return detected.toLowerCase() == stored.toLowerCase() ? null : stored;
  }

  /// EPUB 轉好的新資料在書的資料夾裡的暫存處。
  static const _stagingName = '.update';

  static String _journalPathOf(String target) => '$target.update.json';

  /// 一行一筆往後加，以最後一筆完整的為準：寫到一半被關掉時，前一筆還在。
  static Future<void> _writeJournal(File journal, Map<String, Object> entry) =>
      journal.writeAsString(
        '${jsonEncode(entry)}\n',
        mode: FileMode.append,
        flush: true,
      );

  static Map<String, dynamic> _lastEntry(String journal) {
    for (final line in LineSplitter.split(journal).toList().reversed) {
      try {
        if (jsonDecode(line) case final Map<String, dynamic> entry) {
          return entry;
        }
      } on FormatException {
        // 這一筆沒寫完。
      }
    }
    return const {};
  }

  /// 換上準備好的新檔與轉好的資料，舊的改名成 `.old` 留著。
  static Future<void> _swapIn(String target, String? assets) async {
    if (await _existsAnything(target)) await _renameAny(target, '$target.old');
    await File('$target.new').rename(target);
    if (assets == null) return;
    for (final name in _epubAssets) {
      final live = p.join(assets, name);
      final staged = p.join(assets, _stagingName, name);
      if (await _existsAnything(live)) await _renameAny(live, '$live.old');
      if (await _existsAnything(staged)) await _renameAny(staged, live);
    }
  }

  /// 這次換檔不算數：放回 `.old` 留著的舊檔與舊資料，丟掉準備好的新的。
  /// 換檔前原檔就不見了的沒有舊檔可放回，換上去的新檔（指紋是 [fingerprint]）
  /// 也要拿掉，不然會照舊目錄讀到新檔。`.new` 還在或 [fingerprint] 是 null 時
  /// 還沒換上去，[target] 是讀者原本的檔，不動。[added] 是換檔前沒有的資料。
  static Future<void> _rollBack(
    String target,
    String? assets,
    String? fingerprint,
    List<String> added,
  ) async {
    if (await _existsAnything('$target.old')) {
      await _removeQuietly(target);
      await _renameAny('$target.old', target);
    } else if (!await _existsAnything('$target.new') &&
        await _isFileOf(target, fingerprint)) {
      await _removeQuietly(target);
    }
    await _removeQuietly('$target.new');
    if (assets == null) return;
    for (final name in _epubAssets) {
      final live = p.join(assets, name);
      if (await _existsAnything('$live.old')) {
        await _removeQuietly(live);
        await _renameAny('$live.old', live);
      } else if (added.contains(name)) {
        await _removeQuietly(live);
      }
    }
    await _removeQuietly(p.join(assets, _stagingName));
  }

  /// [path] 是一個指紋為 [fingerprint] 的檔。讀不出來時當成不是，不刪。
  static Future<bool> _isFileOf(String path, String? fingerprint) async {
    if (fingerprint == null || !await File(path).exists()) return false;
    try {
      return await localBookFingerprint(path) == fingerprint;
    } on FileSystemException {
      return false;
    }
  }

  /// 這次換檔算數：刪掉留著的舊檔、舊資料與暫存處。
  static Future<void> _finish(String target, String? assets) async {
    await _removeQuietly('$target.old');
    await _removeQuietly('$target.new');
    if (assets == null) return;
    for (final name in _epubAssets) {
      await _removeQuietly(p.join(assets, '$name.old'));
    }
    await _removeQuietly(p.join(assets, _stagingName));
  }

  static Future<void> _renameAny(String from, String to) async {
    if (await FileSystemEntity.isDirectory(from)) {
      await Directory(from).rename(to);
    } else {
      await File(from).rename(to);
    }
  }

  static Future<void> _removeQuietly(String path) async {
    try {
      if (await FileSystemEntity.isDirectory(path)) {
        await Directory(path).delete(recursive: true);
      } else if (await File(path).exists()) {
        await File(path).delete();
      }
    } on FileSystemException catch (error) {
      AppLog.w('刪除更新原檔留下的檔案失敗：$error');
    }
  }

  static Future<void>? _recovery;
  static bool _recovered = false;

  /// 這次開 App 第一次讀本地書之前跑一次 [recoverInterruptedUpdates]；還在
  /// 跑時再呼叫都等同一次，跑完之後直接回來。
  static Future<void> recoverOnce(BookDao bookDao) async {
    if (_recovered) return;
    await (_recovery ??= recoverInterruptedUpdates(bookDao));
    _recovered = true;
  }

  /// 測試用：當成這次已經收過（每項測試的資料夾都是新的，沒有沒做完的
  /// 更新）。收尾要讀真的檔案系統，元件測試（`testWidgets`）裡等不到它，
  /// 讀本地書、同步本地書就卡住；前一項測試留下的那一次也不能沿用。
  /// 只記一個旗標、不先做好一個 Future：元件測試在自己的假時鐘裡跑，等
  /// 測試開始前做好的 Future，後續會排到沒人推進的假時鐘，一樣卡住。
  @visibleForTesting
  static void markRecoveredForTesting() => _recovered = true;

  /// 更新原檔（[_updateOriginal]）做到一半 App 被關掉時留下的：照資料庫裡
  /// 這本書的指紋決定，已經是新檔的就收尾（刪掉舊檔），還不是就退回舊檔；
  /// 書已經移出書架的，新檔與舊檔都刪掉。
  static Future<void> recoverInterruptedUpdates(BookDao bookDao) async {
    final dir = await AppStoragePaths.localBooksDir();
    if (!await dir.exists()) return;
    final journals = [
      await for (final entity in dir.list())
        if (entity is File && entity.path.endsWith('.update.json')) entity,
    ];
    for (final journal in journals) {
      await _recoverUpdate(journal, bookDao);
    }
  }

  static Future<void> _recoverUpdate(File journal, BookDao bookDao) async {
    final target = journal.path.substring(
      0,
      journal.path.length - '.update.json'.length,
    );
    try {
      final entry = _lastEntry(
        utf8.decode(await journal.readAsBytes(), allowMalformed: true),
      );
      final bookUrl = entry['bookUrl'] as String?;
      final fingerprint = entry['fingerprint'] as String?;
      final assets = entry['assets'] as String?;
      final added = [...?(entry['added'] as List?)?.whereType<String>()];
      final book = bookUrl == null ? null : await bookDao.getByUrl(bookUrl);
      if (fingerprint != null && book?.fileFingerprint == fingerprint) {
        await _finish(target, assets);
      } else {
        await _rollBack(target, assets, fingerprint, added);
      }
      if (book != null) {
        await _removeUnusedCovers(assets, book.coverLocalPath);
      } else if (bookUrl != null) {
        await _discardRemoved(
          Book(bookUrl: bookUrl, origin: BookType.localOrigin),
          target,
          bookDao,
        );
      }
      await _removeQuietly(journal.path);
    } catch (error, stackTrace) {
      AppLog.e('復原沒做完的本地書更新失敗', error: error, stackTrace: stackTrace);
    }
  }

  /// 更新到一半留下的內嵌封面，書沒有在用的都拿掉。
  static Future<void> _removeUnusedCovers(String? assets, String? used) async {
    if (assets == null || !await Directory(assets).exists()) return;
    await for (final file in Directory(assets).list()) {
      final name = p.basename(file.path);
      if (name.startsWith(BookCoverStorageService.embeddedPrefix) &&
          (used == null || name != p.basename(used))) {
        await _removeQuietly(file.path);
      }
    }
  }

  /// 書架上已有同一個檔的書，但原檔不見了（例如還原備份帶回了書、沒帶回
  /// 原檔）：把這次給的檔放回它原本的位置，書、進度、目錄都不動。複製的途中
  /// 書被移出書架，放回去的那份就刪掉。
  static Future<void> _restoreMissingOriginal(
    List<Book> books,
    String path, {
    required BookDao bookDao,
  }) async {
    for (final book in books) {
      final target = File(filePathOf(book));
      if (await target.exists()) continue;
      try {
        await target.parent.create(recursive: true);
        await File(path).copy(target.path);
        await deleteUnusedOriginal(target.path, bookDao);
      } on FileSystemException catch (error) {
        // 原本的位置在別的手機或別的 App 資料夾，寫不進去。
        AppLog.e('放回本地書原檔失敗: $error', error: error);
      }
    }
  }

  /// 原檔放不回原本的位置（例如還原另一台手機的備份，App 資料夾的路徑
  /// 變了）：把這次拿到的原檔留在本地書資料夾，書改指新路徑。同一個指紋
  /// 有好幾本書時，各留一份原檔、各指自己的路徑，不互相蓋掉。章節、封面與
  /// EPUB 轉好的文字跟著搬；閱讀進度在書這一列，書籤與標註認書名與作者，
  /// 都不用改。
  ///
  /// 檔案與附件都先準備好，再用同一個交易改所有書列；任何一步失敗就清掉
  /// 這次準備的檔案，原本的書與附件不動。準備的途中讀了幾頁、改了資料的，
  /// 照資料庫裡最新的換；被移出書架或換掉的那本不寫，清掉替它準備的檔案。
  /// 傳回換好的第一本，一本都沒換是 null。
  ///
  /// [isTemporary]：[path] 是呼叫端的暫存檔，不能直接當成書的原檔，每一本都
  /// 從它複製一份。[path] 是 null 時只換位置，原檔由呼叫端接著放。
  Future<Book?> _moveMissingBooks(
    List<_ShelfBook> books,
    String? path, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    required bool isTemporary,
  }) async {
    // 只刪這次複製出來的：同名同內容的檔已經在本地書資料夾時直接用那份，
    // 它可能是書架上另一本書的原檔。
    final (path: source, created: sourceCreated) = path == null || isTemporary
        ? (path: path, created: false)
        : await storeInLibrary(path, bookDao: bookDao);
    if (source != null && !await File(source).exists()) {
      throw FileSystemException('原檔不見了，無法放回書架', path);
    }
    final prepared = <_PreparedMove>[];
    final createdFiles = [if (sourceCreated) source!];
    final createdDirs = <({String bookUrl, Directory dir})>[];
    var sourceTaken = false;
    final sourceUsable =
        source != null &&
        !isTemporary &&
        books.isNotEmpty &&
        await _destinationFree(source, books.first.book, bookDao, chapterDao);
    final moved = <({Book from, Book to, Directory oldAssets})>[];
    try {
      for (final (book: oldBook, :revision) in books) {
        final useSource = sourceUsable && !sourceTaken;
        final String target;
        if (useSource) {
          target = source;
          sourceTaken = true;
        } else {
          target = await _freeMovePath(oldBook, bookDao, chapterDao);
          if (source != null) {
            createdFiles.add(target);
            await File(source).copy(target);
          }
        }
        final newUrl = 'local://$target';
        final oldAssets = await AppStoragePaths.bookAssetDir(
          BookCoverStorageService.bookStorageKey(oldBook),
        );
        final newAssets = await AppStoragePaths.bookAssetDir(
          BookCoverStorageService.bookStorageKey(
            oldBook.copyWith(bookUrl: newUrl),
          ),
        );
        if (await oldAssets.exists()) {
          createdDirs.add((bookUrl: newUrl, dir: newAssets));
          await _copyDirectory(oldAssets, newAssets);
        }
        prepared.add((
          revision: revision,
          newUrl: newUrl,
          assets: (from: oldAssets, to: newAssets),
        ));
      }

      await bookDao.transaction(() async {
        for (final (:revision, :newUrl, :assets) in prepared) {
          await bookDao.writeIfCurrent(revision, () async {
            final stored = await bookDao.getByUrl(revision.url);
            if (stored == null || !stored.isInBookshelf) return;
            final chapters = await chapterDao.getByBook(revision.url);
            final book = _repointAssets(
              stored,
              stored.copyWith(bookUrl: newUrl),
              assets.from,
              assets.to,
            );
            // 書的身分是網址：先刪舊的一列再寫新的一列，不能只 upsert，不然會
            // 留下原本那一列指著不存在的原檔。
            await bookDao.deleteByUrl(revision.url);
            await bookDao.upsert(book);
            await bookDao.recordMove(revision, newUrl);
            await chapterDao.deleteByBook(revision.url);
            await chapterDao.deleteByBook(newUrl);
            if (chapters.isNotEmpty) {
              await chapterDao.insertChapters([
                for (final chapter in chapters)
                  chapter.copyWith(
                    bookUrl: newUrl,
                    url: movedChapterUrl(chapter, revision.url, newUrl),
                  ),
              ]);
            }
            moved.add((from: stored, to: book, oldAssets: assets.from));
          });
        }
      });
      // 開著的詳情頁、正要確認移出的書架還拿著舊網址，寫好就馬上通知，不等
      // 下面清檔。
      for (final (:from, :to, oldAssets: _) in moved) {
        AppEventBus().fire(
          AppEventBus.bookSwitched,
          data: BookSwitchedEvent(
            fromBookUrl: from.bookUrl,
            toBookUrl: to.bookUrl,
          ),
        );
      }
      // 書架馬上改拿新位置的書：同步會接著處理別本，等到最後才重讀的話，
      // 這段時間從書架點開的還是舊位置。
      if (moved.isNotEmpty) AppEventBus().fire(AppEventBus.upBookshelf);
    } on FileSystemException {
      // 書在複製途中被移出，附件跟著刪掉：說書移出了，不是檔案壞了。
      for (final (:book, revision: _) in books) {
        if (await bookDao.getByUrl(book.bookUrl) != null) rethrow;
      }
      throw LocalBookRemovedException();
    } finally {
      // 沒有書指著的都是這次準備了卻沒用到的：失敗、書移出了、或每一本都
      // 另外複製了一份。
      for (final (:bookUrl, :dir) in createdDirs) {
        if (await bookDao.getByUrl(bookUrl) == null) {
          await _removeDirectoryQuietly(dir);
        }
      }
      for (final file in createdFiles) {
        await deleteUnusedOriginal(file, bookDao);
      }
    }

    for (final (:from, :to, :oldAssets) in moved) {
      // 原本沒有資料夾的也要收：封面可能還在下載，下載完會把它建出來。
      final coverMoved = await _copyLateCover(
        from.coverLocalPath,
        to.coverLocalPath,
      );
      final customMoved = await _copyLateCover(
        from.customCoverLocalPath,
        to.customCoverLocalPath,
      );
      if (!coverMoved || !customMoved) {
        // 補不過去（例如空間不足）：書指回舊檔，舊的資料夾留著。
        if (!coverMoved) to.coverLocalPath = from.coverLocalPath;
        if (!customMoved) to.customCoverLocalPath = from.customCoverLocalPath;
        await bookDao.saveStoredCover(to);
        continue;
      }
      BookCoverStorageService.retireAssets(from);
      await _removeDirectoryQuietly(oldAssets);
    }
    return moved.firstOrNull?.to;
  }

  /// 書從 [from] 換到 [to] 之後 [chapter] 的網址。開著的閱讀器照同一條規則
  /// 換手上的目錄，才對得上資料庫裡的。
  static String movedChapterUrl(BookChapter chapter, String from, String to) =>
      chapter.url.startsWith(from)
      ? '$to${chapter.url.substring(from.length)}'
      : '$to#${chapter.index}';

  /// 附件複製完之後才存的封面還在舊的資料夾，補到書現在指著的位置。補不過去
  /// 時傳回 false。
  static Future<bool> _copyLateCover(String? from, String? to) async {
    if (from == null || to == null || from == to) return true;
    try {
      if (await File(to).exists() || !await File(from).exists()) return true;
      await File(to).parent.create(recursive: true);
      await File(from).copy(to);
      return true;
    } on FileSystemException catch (error) {
      AppLog.e('搬移本地書封面失敗: $error', error: error);
      return false;
    }
  }

  /// [path] 可以當一本書的新家：沒有書列、沒有章節、附件資料夾也沒有人用。
  static Future<bool> _destinationFree(
    String path,
    Book book,
    BookDao bookDao,
    ChapterDao chapterDao,
  ) async {
    final url = 'local://$path';
    if (await bookDao.getByUrl(url) != null) return false;
    if ((await chapterDao.getByBook(url)).isNotEmpty) return false;
    final assets = await AppStoragePaths.bookAssetDir(
      BookCoverStorageService.bookStorageKey(book.copyWith(bookUrl: url)),
    );
    return !await _existsAnything(assets.path);
  }

  /// 同一個指紋的其他書要各自一份原檔：在本地書資料夾找一個沒有書、章節
  /// 與附件佔用的名字。
  static Future<String> _freeMovePath(
    Book book,
    BookDao bookDao,
    ChapterDao chapterDao,
  ) async {
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    final extension = p.extension(filePathOf(book));
    final safe = book.name
        .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
        .trim();
    final base = safe.isEmpty ? '本地書' : safe;
    for (var copy = 1; ; copy++) {
      final target = p.join(dir.path, _copyName(base, extension, copy));
      await claimPlace(target, _shelfTurn);
      if (await _existsAnything(target)) continue;
      if (await _destinationFree(target, book, bookDao, chapterDao)) {
        return target;
      }
    }
  }

  /// 書換了網址時，把封面與 EPUB 轉好的文字複製到新網址的資料夾；原本的
  /// 資料夾等交易成功後才清掉，失敗時回復原狀。
  static Book _repointAssets(
    Book oldBook,
    Book newBook,
    Directory oldDir,
    Directory newDir,
  ) {
    String? moved(String? path) => path != null && p.isWithin(oldDir.path, path)
        ? p.join(newDir.path, p.relative(path, from: oldDir.path))
        : path;
    return newBook.copyWith(
      coverLocalPath: moved(oldBook.coverLocalPath),
      customCoverLocalPath: moved(oldBook.customCoverLocalPath),
    );
  }

  static Future<void> _copyDirectory(Directory source, Directory target) async {
    await target.create(recursive: true);
    await for (final entity in source.list(
      recursive: true,
      followLinks: false,
    )) {
      final relative = p.relative(entity.path, from: source.path);
      final destination = p.join(target.path, relative);
      if (entity is Directory) {
        await Directory(destination).create(recursive: true);
      } else if (entity is File) {
        await entity.copy(destination);
      }
    }
  }

  static Future<bool> _existsAnything(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.notFound;

  static Future<void> _removeDirectoryQuietly(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException catch (error) {
      AppLog.e('清除本地書搬移準備的資料夾失敗: $error', error: error);
    }
  }

  /// 匯入失敗時，沒有任何書指著的那份複本刪掉，不留在本地書資料夾；轉到
  /// 一半的文字、插圖、封面與分章版本記在書的資料夾裡，也一起刪掉。
  static Future<void> _discardFailedImport(
    String path,
    bool created,
    BookDao bookDao,
  ) async {
    final url = 'local://$path';
    if (await bookDao.getByUrl(url) == null) {
      await _removeDirectoryQuietly(
        await AppStoragePaths.bookAssetDir(
          BookCoverStorageService.bookStorageKey(
            Book(bookUrl: url, origin: BookType.localOrigin),
          ),
        ),
      );
    }
    if (!created) return;
    try {
      await File(path).delete();
    } on FileSystemException catch (e) {
      AppLog.e('刪除匯入失敗的本地書複本失敗: $e', error: e);
    }
  }

  /// 把 [path] 複製進 App 自己的本地書資料夾，回傳複製後的路徑，以及是不是
  /// 這次才複製出來的（[created]；失敗時只能刪這種）。
  ///
  /// 選檔器與分享給的檔案在暫存區，系統清暫存後書就打不開。同名同內容的
  /// 檔案視為同一本、不再複製；同名不同內容的另取「書名 (2)」。
  Future<({String path, bool created})> storeInLibrary(
    String path, {
    required BookDao bookDao,
  }) async {
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    if (p.equals(p.dirname(path), dir.path)) {
      await claimPlace(path, _shelfTurn);
      return (path: path, created: false);
    }

    final source = File(path);
    final name = p.basenameWithoutExtension(path);
    final extension = p.extension(path);
    for (var copy = 1; ; copy++) {
      final target = File(p.join(dir.path, _copyName(name, extension, copy)));
      await claimPlace(target.path, _shelfTurn);
      if (!await target.exists()) {
        if (await _shelfBookAt(target.path, bookDao)) continue;
        await source.copy(target.path);
        return (path: target.path, created: true);
      }
      if (await _sameContent(source, target)) {
        return (path: target.path, created: false);
      }
    }
  }

  /// 把暫存檔 [path] 搬進本地書資料夾，檔名是還沒被用掉的「[name].txt」，有了
  /// 就「[name] (2).txt」；傳回新路徑。選名與搬檔要在 [_shelfTurn] 裡一起做。
  /// 暫存區和本地書資料夾都在 App 自己的儲存空間，搬檔只是改名，不會留下
  /// 半個檔。
  static Future<String> _moveIntoLibrary(
    String path,
    String name, {
    required BookDao bookDao,
  }) async {
    final extension = p.extension(path);
    final dir = await AppStoragePaths.localBooksDir(ensureExists: true);
    final safe = name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
    final base = safe.isEmpty ? '本地書' : safe;
    for (var copy = 1; ; copy++) {
      final target = p.join(dir.path, _copyName(base, extension, copy));
      await claimPlace(target, _shelfTurn);
      if (await _existsAnything(target)) continue;
      if (await _shelfBookAt(target, bookDao)) continue;
      await File(path).rename(target);
      return target;
    }
  }

  /// 正在移出的本地書：原檔（漫畫是資料夾）的位置，與每一次刪完的時候。
  static final _discarding = <String, Set<Future<void>>>{};

  /// 正在匯入的書選定的位置，與是哪幾條匯入佔的（本地書與漫畫各自排隊）。
  static final _claimed = <String, Set<Object>>{};

  /// 選定新檔案到匯入結束前，附件可能尚未登記在書架。
  static bool get placingBooks => _claimed.isNotEmpty || _discarding.isNotEmpty;

  static String _placeKey(String path) => p.canonicalize(path);

  /// 移出 [books] 時，從刪資料庫之前登記到檔案刪完，做完呼叫傳回的函式。書
  /// 一從資料庫刪掉，同一個檔就能再加入；檔案還沒刪完時，匯入會沿用那個馬上
  /// 要被刪掉的檔，書在書架上卻打不開，所以 [claimPlace] 會等它。移出自己不
  /// 等任何人，可以在交易裡登記。
  static void Function() markDiscarding(Iterable<Book> books) {
    final done = Completer<void>();
    final keys = [
      for (final book in books)
        if (book.isLocal) _placeKey(filePathOf(book)),
    ];
    for (final key in keys) {
      (_discarding[key] ??= {}).add(done.future);
    }
    return () {
      for (final key in keys) {
        final left = _discarding[key]!;
        left.remove(done.future);
        if (left.isEmpty) _discarding.remove(key);
      }
      done.complete();
    };
  }

  /// 匯入要把書放在 [path]：等原本那本刪完再佔住，之後才看有沒有檔案、有沒有
  /// 書。[owner] 這次匯入結束時用 [releasePlaces] 放開。佔住的期間，移出一本
  /// 早就不在的書（按了兩次）不會把剛放進來的檔刪掉（[isPlaceClaimed]）。
  static Future<void> claimPlace(String path, Object owner) async {
    await discardingDone(path);
    (_claimed[_placeKey(path)] ??= {}).add(owner);
  }

  static void releasePlaces(Object owner) => _claimed.removeWhere((_, owners) {
    owners.remove(owner);
    return owners.isEmpty;
  });

  /// 等 [path] 原本那本書移出、檔案刪完；沒有在移出就馬上好。
  static Future<void> discardingDone(String path) async {
    final key = _placeKey(path);
    while (_discarding.containsKey(key)) {
      await Future.wait(_discarding[key]!.toList());
    }
  }

  /// [path] 的書正在移出。
  static bool isDiscarding(String path) =>
      _discarding.containsKey(_placeKey(path));

  /// 有別的匯入正要把書放在 [book] 的位置。
  static bool isPlaceClaimed(Book book) =>
      book.isLocal && _claimed.containsKey(_placeKey(filePathOf(book)));

  /// 書架上有書指著 [path]：原檔不見了（例如還原備份沒帶回原檔）也還是
  /// 那本書的位置，別的檔不能放進來，不然那本書會讀到另一本的內容。
  static Future<bool> _shelfBookAt(String path, BookDao bookDao) async =>
      (await bookDao.getByUrl('local://$path'))?.isInBookshelf ?? false;

  static String _copyName(String name, String extension, int copy) =>
      copy == 1 ? '$name$extension' : '$name ($copy)$extension';

  static Future<bool> _sameContent(File a, File b) async {
    if (await a.length() != await b.length()) return false;
    final left = await a.open();
    final right = await b.open();
    try {
      const chunk = 1 << 16;
      while (true) {
        final x = await left.read(chunk);
        final y = await right.read(chunk);
        if (!listEquals(x, y)) return false;
        if (x.isEmpty) return true;
      }
    } finally {
      await left.close();
      await right.close();
    }
  }

  /// EPUB 轉好的純文字放在這本書的資料夾，移出書架時跟著封面一起刪掉。
  static Future<String> epubTextPath(Book book) async {
    final dir = await AppStoragePaths.bookAssetDir(
      BookCoverStorageService.bookStorageKey(book),
    );
    return p.join(dir.path, 'epub-text.txt');
  }

  /// [book]（EPUB）現在轉好的文字的章節範圍。轉法改過（[EpubParser.textVersion]
  /// 不同）或轉好的文字不見了就先重轉；不是 EPUB、原檔不在或重轉失敗時
  /// 回傳 null。拿它對資料庫裡的章節（[syncEpubChapters]，ADR 0050）。
  Future<List<LocalChapterRange>?> currentEpubChapters(Book book) async {
    await _recoverBeforeReading();
    final path = filePathOf(book);
    if (localBookExtensionFromPath(path) != 'epub') return null;
    final textPath = await epubTextPath(book);
    if (await File(textPath).exists()) {
      if (await File(textPath).length() > TxtParser.maxFileBytes) {
        AppLog.w('EPUB 轉好的文字超過上限，這次不重新分章：$textPath');
        return null;
      }
      // 讀檔與解析整份範圍在背景做，開書時不佔主執行緒。
      final ranges = await Isolate.run(() => EpubParser.readChapters(textPath));
      if (ranges != null) return ranges;
    }
    if (!await File(path).exists()) return null;
    try {
      // 原檔超過上限（這一版以前匯入的）：不讀進記憶體重轉，照原本的目錄開。
      if (await File(path).length() > maxWholeFileBytes) {
        AppLog.w('EPUB 原檔超過上限，這次不重新轉檔：$path');
        return null;
      }
      // 讀章時開著的舊文字檔要先關掉，Windows 上才換得掉。
      await closeOpenFile();
      return (await EpubParser.convert(path, textPath)).chapters;
    } on EpubFormatException {
      return null;
    }
  }

  /// [book] 的章節（資料庫裡的）對上 [ranges]：章名、位元組範圍與是不是分卷
  /// 都一樣。
  static bool chaptersMatch(
    List<BookChapter> chapters,
    List<LocalChapterRange> ranges,
  ) {
    if (chapters.length != ranges.length) return false;
    for (var i = 0; i < ranges.length; i += 1) {
      if (chapters[i].title != ranges[i].title ||
          chapters[i].start != ranges[i].start ||
          chapters[i].end != ranges[i].end ||
          chapters[i].isVolume != ranges[i].isVolume) {
        return false;
      }
    }
    return true;
  }

  /// [ranges] 換成存進資料庫的章節。
  List<BookChapter> chaptersOf(Book book, List<LocalChapterRange> ranges) =>
      _chapters(book, ranges);

  /// 本地 EPUB 轉法改過（例如開始留插圖，ADR 0050；標出分卷）或轉好的文字
  /// 不見了時重轉（[currentEpubChapters]），資料庫裡的目錄 [chapters] 對不上
  /// 新的章節範圍就換掉，存著的舊正文清掉。每章的字不變；章數變了（多了
  /// 只有卷名的分卷）時閱讀進度照章名對到新目錄的同一章，和目錄一起寫回
  /// 去。閱讀器開書與匯出全書前都先跑這一次。
  ///
  /// 回傳現在的目錄；換過時 `replaced` 是換掉的舊目錄（閱讀器拿來把開書的
  /// 位置對過去），沒換時是 null。不是 EPUB 時照原樣回傳；讀不到檔案時丟出
  /// [FileSystemException]。
  Future<({List<BookChapter> chapters, List<BookChapter>? replaced})>
  syncEpubChapters(
    Book book,
    List<BookChapter> chapters, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    ReaderChapterContentDao? contentDao,
  }) async {
    final ranges = await currentEpubChapters(book);
    if (ranges == null || chaptersMatch(chapters, ranges)) {
      return (chapters: chapters, replaced: null);
    }
    final refreshed = _chapters(book, ranges);
    if (refreshed.isEmpty) return (chapters: chapters, replaced: null);
    final int index;
    if (chapters.isEmpty) {
      index = book.chapterIndex.clamp(0, refreshed.length - 1);
    } else {
      final old = book.chapterIndex.clamp(0, chapters.length - 1);
      index = alignChapterIndex(
        oldIndex: old,
        oldTitle: chapters[old].title,
        oldTotalCount: chapters.length,
        newChapters: refreshed,
      );
    }
    final moved =
        index != book.chapterIndex || refreshed.length != chapters.length;
    // 重轉在背景跑的這段時間，這本書可能被移出書架（別台同步刪除）：要寫回
    // 書的位置時書已不在，就不寫（不把它加回書架），照原樣回傳。
    final written = await bookDao.transaction(() async {
      if (moved && await bookDao.getByUrl(book.bookUrl) == null) return false;
      await chapterDao.replaceByBook(book.bookUrl, refreshed);
      if (moved) {
        await bookDao.writeFields(
          book,
          BooksCompanion(
            chapterIndex: Value(index),
            durChapterTitle: Value(refreshed[index].title),
            totalChapterNum: Value(refreshed.length),
          ),
        );
      }
      return true;
    });
    if (!written) return (chapters: chapters, replaced: null);
    book
      ..chapterIndex = index
      ..durChapterTitle = refreshed[index].title
      ..totalChapterNum = refreshed.length;
    await contentDao?.deleteByBook(book.origin, book.bookUrl);
    return (chapters: refreshed, replaced: chapters);
  }

  /// 解析本地書籍並回傳 Book + chapters（不做持久化）。書名與作者從
  /// [pickedName]（使用者選的檔名，不含副檔名；沒給時用 [path] 的）拆，見
  /// [_localBook]。[charset] 是另一台同步來的編碼（只有 TXT 用得到），沒給時
  /// 照偵測。TXT 分不出章（空檔、只有空白）時丟 [LocalBookContentException]。
  Future<LocalBookImportResult?> importBook(
    String path, {
    String? pickedName,
    String? charset,
  }) async {
    final file = File(path);
    if (!await file.exists()) return null;
    await _ensureFits(path);

    final ext = localBookExtensionFromPath(path);
    if (!isSupportedLocalBookExtension(ext)) {
      throw UnsupportedError('不支援的本地格式: $ext');
    }
    return ext == 'epub'
        ? _importEpub(path, pickedName)
        : _importTxt(file, pickedName, charset);
  }

  Future<LocalBookImportResult> _importTxt(
    File file,
    String? pickedName,
    String? charset,
  ) async {
    final result = await _splitTxt(file, charset: charset);
    // 空檔、只有 BOM 或空白的檔分不出章：不加一本開不了的書（開書時找不到
    // 目錄，再匯入又照指紋認成同一本），同更新原檔與換編碼。
    if (result.chapters.isEmpty) throw LocalBookContentException('分不出章節');
    final book = _localBook(file.path, pickedName)
      ..charset = result.charset
      ..intro = result.intro
      ..totalChapterNum = result.chapters.length;
    final chapters = _chapters(book, _txtRanges(result.chapters));
    await _recordTxtChapters(book, chapters);
    return LocalBookImportResult(book: book, chapters: chapters);
  }

  static List<LocalChapterRange> _txtRanges(
    List<Map<String, dynamic>> chapters,
  ) => [
    for (final (i, chapter) in chapters.indexed)
      (
        title: chapter['title'] as String? ?? '第 $i 章',
        start: chapter['start'] as int,
        end: chapter['end'] as int,
        isVolume: chapter['isVolume'] == true,
      ),
  ];

  /// 在背景 isolate 解碼 [file] 並分章；[charset] 是讀者手動指定、或另一台
  /// 同步來的編碼，沒給時照偵測。給了就照它解，只寫 UTF-16 時先照檔案 BOM
  /// 換成大端或小端（章節切片沒有 BOM）。
  Future<TxtSplitResult> _splitTxt(File file, {String? charset}) => compute(
    _splitTxtFile,
    (path: file.path, charset: charset, maxBytes: TxtParser.maxFileBytes),
  );

  /// 讀者在「更多」手動把這本 TXT 的編碼換成 [charset]：照新編碼重新解碼、
  /// 重新分章，目錄整份換掉（[_replaceTxtChapters]）。閱讀進度、書籤與標註
  /// 照原本在檔案裡的位元組位置對到新的目錄與章內位置，留在同一章；正文
  /// 換了，錨點（閱讀位置綁定的舊原文）不再適用，一起清掉。
  ///
  /// 原檔不存在、不是 TXT、書不在資料庫裡（包含重新分章的途中才移出書架、
  /// 換到別的位置）或分不出章時回傳 null，資料庫與原檔都不動。解不開時往外
  /// 丟錯，呼叫端提示。
  Future<Book?> changeCharset(
    Book book,
    String charset, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    BookmarkDao? bookmarkDao,
    HighlightDao? highlightDao,
    ReaderChapterContentDao? contentDao,
  }) async {
    final path = filePathOf(book);
    if (localBookExtensionFromPath(path) != 'txt') return null;
    final file = File(path);
    if (!await file.exists()) return null;
    await _ensureFits(
      path,
      message: (limit) => '檔案太大（超過 ${limit ~/ (1024 * 1024)} MiB），沒有更換編碼',
    );
    final revision = await bookDao.revisionOf(book.bookUrl);
    final current = await bookDao.getByUrl(book.bookUrl);
    if (current == null) return null;

    final charsetName = await compute(_resolveCharsetOf, (
      path: path,
      charset: charset,
    ));
    final parsed = await _splitTxt(file, charset: charsetName);
    if (parsed.chapters.isEmpty) return null;

    final chapters = _chapters(current, _txtRanges(parsed.chapters));

    final oldChapters = await chapterDao.getByBook(current.bookUrl);
    final oldCharset =
        current.charset ??
        await compute<String, String>(_detectEncodingHead, path);
    final oldSpans = _spansOf(oldChapters);
    final newSpans = _spansOf(chapters);
    // 新舊各章解出來有幾個字：只算用得到的那幾章，在背景一塊一塊讀原檔。
    final oldLengths = <int, Future<int>>{};
    final newLengths = <int, Future<int>>{};
    Future<int> lengthOf(
      Map<int, Future<int>> cache,
      ({int? start, int? end}) span,
      int index,
      String charset,
    ) => cache.putIfAbsent(
      index,
      () => compute(_rangeCharLength, (
        path: path,
        start: span.start,
        end: span.end,
        charset: charset,
      )),
    );

    Future<({int index, int charOffset})> mapPosition(
      int oldIndex,
      int oldOffset,
    ) async {
      if (oldChapters.isEmpty) {
        return (index: oldIndex.clamp(0, chapters.length - 1), charOffset: 0);
      }
      final safeOld = oldIndex.clamp(0, oldChapters.length - 1);
      final oldLength = await lengthOf(
        oldLengths,
        oldSpans[safeOld],
        safeOld,
        oldCharset,
      );
      final located = _locateByBytes(
        oldSpans: oldSpans,
        newSpans: newSpans,
        oldIndex: oldIndex,
        oldOffset: oldOffset,
        oldLength: oldLength,
      );
      final byte = located.byte;
      if (byte == null) return (index: located.index, charOffset: 0);
      final newLength = await lengthOf(
        newLengths,
        newSpans[located.index],
        located.index,
        charsetName,
      );
      return (
        index: located.index,
        charOffset: _charOffsetAt(newSpans[located.index], byte, newLength),
      );
    }

    final replaced = await _replaceTxtChapters(
      current,
      oldChapters: oldChapters,
      chapters: chapters,
      charset: charsetName,
      intro: parsed.intro,
      mapPosition: mapPosition,
      readNow: true,
      unchanged: () async =>
          await bookDao.revisionOf(current.bookUrl) == revision,
      bookDao: bookDao,
      chapterDao: chapterDao,
      bookmarkDao: bookmarkDao,
      highlightDao: highlightDao,
      contentDao: contentDao,
    );
    if (!replaced) return null;
    await _recordTxtChapters(current, chapters);
    final updated = await bookDao.getByUrl(current.bookUrl);
    // 寫好之後才移出書架：上面剛記下的分章版本不留。
    if (updated == null) await _discardRemoved(current, path, bookDao);
    return updated;
  }

  /// 這本 TXT 的目錄換成 [chapters]（同一個原檔重新分章：改編碼、分章規則
  /// 改了）。閱讀進度、書籤與標註照 [mapPosition] 從舊目錄 [oldChapters] 對到
  /// 新目錄，錨點清掉；編碼、章名與範圍都沒變的那幾章裡的照舊不動。編碼與
  /// 「前言」當成的簡介跟著換，存著的正文清掉，都在同一個交易裡。[readNow] 是讀者自己要換的（改編碼），位置移動的時間記成
  /// 現在、書排到書架前面；不是的（分章規則改了）不動時間，不當成讀者讀了、
  /// 也不當成比另一台新的進度。
  ///
  /// 給了 [unchanged] 時在交易裡先問它：這本書在算新目錄的這段時間被移出
  /// 書架、換了原檔或編碼、目錄被別處換過，就什麼都不寫，回傳 false。
  Future<bool> _replaceTxtChapters(
    Book current, {
    required List<BookChapter> oldChapters,
    required List<BookChapter> chapters,
    required String charset,
    required String? intro,
    required Future<({int index, int charOffset})> Function(
      int index,
      int charOffset,
    )
    mapPosition,
    required bool readNow,
    required BookDao bookDao,
    required ChapterDao chapterDao,
    BookmarkDao? bookmarkDao,
    HighlightDao? highlightDao,
    ReaderChapterContentDao? contentDao,
    Future<bool> Function()? unchanged,
  }) async {
    final oldBookmarks =
        await bookmarkDao?.watchByBook(current.name, current.author).first ??
        const <Bookmark>[];
    final oldHighlights =
        await highlightDao?.watchByBook(current.name, current.author).first ??
        const <Highlight>[];

    // 第幾章在新目錄裡一模一樣，裡面的位置不必換算。
    bool same(int index) {
      if (charset != current.charset ||
          index < 0 ||
          index >= oldChapters.length ||
          index >= chapters.length) {
        return false;
      }
      final (old, now) = (oldChapters[index], chapters[index]);
      return old.title == now.title &&
          old.start == now.start &&
          old.end == now.end &&
          old.isVolume == now.isVolume;
    }

    final stays = same(current.chapterIndex);
    final progress = stays
        ? (index: current.chapterIndex, charOffset: current.charOffset)
        : await mapPosition(current.chapterIndex, current.charOffset);
    // 書籤與標註記的是顯示的章名（可能套過繁簡轉換與標題規則），用照章名
    // 找章的同一套對回舊目錄；對不到的（別的書留下的）不動。
    // 一次對完再換算位置：同一份舊目錄的索引共用，不跨過等待。
    final oldToc = ChapterMatcher(oldChapters);
    final bookmarkChapters = [
      for (final item in oldBookmarks)
        oldToc.align(
          oldIndex: item.chapterIndex,
          oldTitle: item.chapterTitle,
          oldTotalCount: 0,
        ),
    ];
    final highlightChapters = [
      for (final item in oldHighlights)
        oldToc.align(
          oldIndex: item.chapterIndex,
          oldTitle: item.chapterTitle,
          oldTotalCount: 0,
        ),
    ];
    final movedBookmarks = <Bookmark>[];
    for (final (i, item) in oldBookmarks.indexed) {
      final found = bookmarkChapters[i];
      if (!found.matched || same(found.index)) continue;
      final mapped = await mapPosition(found.index, item.charOffset);
      movedBookmarks.add(
        Bookmark(
          id: item.id,
          bookName: item.bookName,
          bookAuthor: item.bookAuthor,
          chapterIndex: mapped.index,
          chapterTitle: chapters[mapped.index].title,
          charOffset: mapped.charOffset,
          excerpt: item.excerpt,
        ),
      );
    }
    final movedHighlights = <Highlight>[];
    for (final (i, item) in oldHighlights.indexed) {
      final found = highlightChapters[i];
      if (!found.matched || same(found.index)) continue;
      final mapped = await mapPosition(found.index, item.charOffset);
      movedHighlights.add(
        Highlight(
          id: item.id,
          bookName: item.bookName,
          bookAuthor: item.bookAuthor,
          chapterIndex: mapped.index,
          chapterTitle: chapters[mapped.index].title,
          charOffset: mapped.charOffset,
          quote: item.quote,
          color: item.color,
          style: item.style,
          note: item.note,
        ),
      );
    }

    return bookDao.transaction(() async {
      if (unchanged != null && !await unchanged()) return false;
      await bookDao.writeFields(
        current,
        BooksCompanion(
          charset: Value(charset),
          // 「前言」當成的簡介是照舊目錄（舊編碼）解的，跟著換。
          intro: Value(intro),
          chapterIndex: Value(progress.index),
          durChapterTitle: Value(chapters[progress.index].title),
          charOffset: Value(progress.charOffset),
          visualOffsetPx: stays ? const Value.absent() : const Value(0.0),
          readerAnchorJson: stays ? const Value.absent() : const Value(null),
          durChapterTime: readNow
              ? Value(DateTime.now().millisecondsSinceEpoch)
              : const Value.absent(),
          totalChapterNum: Value(chapters.length),
        ),
      );
      await chapterDao.replaceByBook(current.bookUrl, chapters);
      // 章節網址是「書網址#序號」，換目錄後還是同一組鍵：照舊目錄（舊編碼）
      // 讀過的正文要一起清掉，不然閱讀器、匯出與備份都會拿到舊的那份。
      await contentDao?.deleteByBook(current.origin, current.bookUrl);
      if (movedBookmarks.isNotEmpty) {
        await bookmarkDao!.upsertAll(movedBookmarks);
      }
      if (movedHighlights.isNotEmpty) {
        await highlightDao!.upsertAll(movedHighlights);
      }
      return true;
    });
  }

  /// 這次 App 執行期間對過分章版本的 TXT（[ensureTxtChapters]）：還在對的
  /// 與對好的都在這裡，同一本書同時只對一次。
  final Map<String, Future<_TxtCheck>> _txtChecks = {};

  /// [_txtChecks] 裡已經對好的書。
  final Set<String> _txtChecked = {};

  /// 測試用：忘掉這次對過的分章版本。每項測試的書與資料庫都是新的，前一項
  /// 留下的結果不能沿用；元件測試裡等前一項做好的 Future 也等不到。
  @visibleForTesting
  void forgetTxtChapterChecks() {
    for (final pending in _txtChecks.values) {
      pending.ignore();
    }
    _txtChecks.clear();
    _txtChecked.clear();
  }

  /// 這次 App 執行期間 [book]（TXT）的目錄已經照現在的分章規則對過了
  /// （[ensureTxtChapters] 做完）。之後拿到的位置都是現在目錄的座標。
  bool txtChaptersChecked(Book book) => _txtChecked.contains(book.bookUrl);

  /// TXT 記分章版本（[TxtParser.tocVersion]）與章節範圍的檔，在這本書的
  /// 資料夾裡，移出書架時跟著封面一起刪掉。
  static Future<String> txtChaptersPath(Book book) async {
    final dir = await AppStoragePaths.bookAssetDir(
      BookCoverStorageService.bookStorageKey(book),
    );
    return p.join(dir.path, 'txt-chapters.json');
  }

  /// [book]（TXT）的目錄寫進資料庫時呼叫：記下這份目錄是照現在的分章規則
  /// 切的，這次對過的結果作廢。分不出章（[chapters] 是空的）時不記。
  Future<void> _recordTxtChapters(Book book, List<BookChapter> chapters) async {
    _txtChecks.remove(book.bookUrl)?.ignore();
    _txtChecked.remove(book.bookUrl);
    await _writeTxtChapterRanges(book, chapters);
  }

  /// 把 [chapters] 的範圍記進 [txtChaptersPath]；寫不成只記日誌，下次開書再
  /// 對一次。
  static Future<void> _writeTxtChapterRanges(
    Book book,
    List<BookChapter> chapters,
  ) async {
    if (chapters.isEmpty) return;
    try {
      final path = await txtChaptersPath(book);
      final ranges = _rangesOf(chapters);
      await Isolate.run(
        () => writeChapterRanges(path, TxtParser.tocVersion, ranges),
      );
    } catch (error) {
      AppLog.w('記下 TXT 分章版本失敗：$error');
    }
  }

  static List<LocalChapterRange> _rangesOf(List<BookChapter> chapters) => [
    for (final chapter in chapters)
      (
        title: chapter.title,
        start: chapter.start ?? 0,
        end: chapter.end ?? 0,
        isVolume: chapter.isVolume,
      ),
  ];

  /// 資料庫裡 [book]（TXT）的目錄 [chapters] 是不是照現在的分章規則切的：
  /// 只讀記下的檔比對，不重新分章（那留給開書時的 [ensureTxtChapters]）。
  /// 不是 TXT、原檔不在或沒有目錄時沒有東西可以重新分章，當成是。
  Future<bool> txtChaptersCurrent(Book book, List<BookChapter> chapters) async {
    final path = filePathOf(book);
    if (localBookExtensionFromPath(path) != 'txt') return true;
    if (chapters.isEmpty || txtChaptersChecked(book)) return true;
    if (!await File(path).exists()) return true;
    final ranges = await _readTxtChapterRanges(await txtChaptersPath(book));
    return ranges != null && chaptersMatch(chapters, ranges);
  }

  static Future<List<LocalChapterRange>?> _readTxtChapterRanges(String path) =>
      Isolate.run(() => readChapterRanges(path, TxtParser.tocVersion));

  /// 開書與匯出全書前呼叫：[book]（本地 TXT）是舊版分章規則切的（記下的
  /// 版本不對、沒記，或記下的範圍和資料庫的目錄不一樣），就照現在的規則
  /// 與同一個編碼重新分章；切出來和資料庫一樣只記下版本，不一樣就換掉目錄
  /// （[_replaceTxtChapters]）：閱讀進度、書籤與標註照原本在檔案裡的位元組
  /// 位置對到新目錄的同一個地方，存著的正文清掉。不是讀者讀了，位置移動的
  /// 時間不動。換了目錄時記憶體裡的 [book] 跟著換成新的進度、編碼與章數。
  ///
  /// 同一本書同時只對一次，對好的結果這次 App 執行期間留著，再呼叫直接拿
  /// 結果；對好之後才來的不再改 [book]（拿到的已經是新的）。回傳現在的
  /// 目錄；換過時 `remap` 把舊目錄的位置換成新目錄的（閱讀器拿它換算開書前
  /// 拿到的位置）。不是 TXT、原檔不在或資料庫沒有這本書的目錄時照原樣回傳，
  /// 不丟錯。沒給的書籤、標註與正文的資料表照已註冊的用。
  Future<({List<BookChapter> chapters, TxtChapterRemap? remap})>
  ensureTxtChapters(
    Book book, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    BookmarkDao? bookmarkDao,
    HighlightDao? highlightDao,
    ReaderChapterContentDao? contentDao,
  }) async {
    final key = book.bookUrl;
    final late = _txtChecked.contains(key);
    final check = _txtChecks[key] ??= _startTxtCheck(
      book,
      bookDao: bookDao,
      chapterDao: chapterDao,
      bookmarkDao:
          bookmarkDao ??
          (getIt.isRegistered<BookmarkDao>() ? getIt<BookmarkDao>() : null),
      highlightDao:
          highlightDao ??
          (getIt.isRegistered<HighlightDao>() ? getIt<HighlightDao>() : null),
      contentDao:
          contentDao ??
          (getIt.isRegistered<ReaderChapterContentDao>()
              ? getIt<ReaderChapterContentDao>()
              : null),
    );
    final result = await check;
    if (!late) result.updateBook(book);
    return (chapters: result.chapters, remap: result.remap);
  }

  Future<_TxtCheck> _startTxtCheck(
    Book book, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    BookmarkDao? bookmarkDao,
    HighlightDao? highlightDao,
    ReaderChapterContentDao? contentDao,
  }) {
    final key = book.bookUrl;
    late final Future<_TxtCheck> check;
    check =
        _checkTxtChapters(
          book,
          bookDao: bookDao,
          chapterDao: chapterDao,
          bookmarkDao: bookmarkDao,
          highlightDao: highlightDao,
          contentDao: contentDao,
        ).then(
          (result) {
            if (!identical(_txtChecks[key], check)) return result;
            // 沒對成（原檔不在、還沒有目錄）的下次再對。
            if (result.checked) {
              _txtChecked.add(key);
            } else {
              _txtChecks.remove(key)?.ignore();
            }
            return result;
          },
          onError: (Object error, StackTrace stackTrace) {
            if (identical(_txtChecks[key], check)) {
              _txtChecks.remove(key)?.ignore();
            }
            Error.throwWithStackTrace(error, stackTrace);
          },
        );
    return check;
  }

  Future<_TxtCheck> _checkTxtChapters(
    Book book, {
    required BookDao bookDao,
    required ChapterDao chapterDao,
    BookmarkDao? bookmarkDao,
    HighlightDao? highlightDao,
    ReaderChapterContentDao? contentDao,
  }) async {
    await _recoverBeforeReading();
    final path = filePathOf(book);
    final oldChapters = await chapterDao.getByBook(book.bookUrl);
    if (localBookExtensionFromPath(path) != 'txt' ||
        oldChapters.isEmpty ||
        !await File(path).exists()) {
      return _TxtCheck(oldChapters, checked: false);
    }
    final recorded = await _readTxtChapterRanges(await txtChaptersPath(book));
    if (recorded != null && chaptersMatch(oldChapters, recorded)) {
      return _TxtCheck(oldChapters);
    }
    final current = await bookDao.getByUrl(book.bookUrl);
    if (current == null) return _TxtCheck(oldChapters, checked: false);
    // 原檔超過上限（這一版以前匯入的）：不讀進記憶體重新分章，照舊目錄開，
    // 這個 App 執行期間不再試。
    if (await File(path).length() > TxtParser.maxFileBytes) {
      AppLog.w('TXT 原檔超過上限，這次不重新分章：$path');
      return _TxtCheck(oldChapters);
    }

    final split = await _resplitTxt(
      path,
      charset: current.charset,
      old: _rangesOf(oldChapters),
      maxBytes: TxtParser.maxFileBytes,
    );
    await debugTxtResplitDone?.call();
    final chapters = _chapters(current, split.ranges);
    // 照現在的規則分不出章：留著舊目錄，不記版本，下次開書再對。
    if (chapters.isEmpty) return _TxtCheck(oldChapters, checked: false);
    // 分章在背景跑的這段時間，這本書可能被移出書架、更新了原檔或改了編碼：
    // 那時這次算的目錄已經不是這本書的，不寫，下次開書再對。
    Future<bool> unchanged() async {
      final row = await bookDao.getByUrl(book.bookUrl);
      if (row == null ||
          row.charset != current.charset ||
          row.fileFingerprint != current.fileFingerprint) {
        return false;
      }
      return chaptersMatch(
        await chapterDao.getByBook(book.bookUrl),
        _rangesOf(oldChapters),
      );
    }

    if (chaptersMatch(oldChapters, split.ranges)) {
      if (!await unchanged()) return _TxtCheck(oldChapters, checked: false);
      await _writeTxtChapterRanges(current, chapters);
      return _TxtCheck(oldChapters);
    }
    final remap = TxtChapterRemap(
      oldRanges: _rangesOf(oldChapters),
      oldLengths: split.oldLengths,
      newRanges: split.ranges,
      newLengths: split.newLengths,
    );
    final replaced = await _replaceTxtChapters(
      current,
      oldChapters: oldChapters,
      chapters: chapters,
      charset: current.charset ?? split.charset,
      intro: split.intro,
      mapPosition: (index, charOffset) async => remap.map(index, charOffset),
      readNow: false,
      unchanged: unchanged,
      bookDao: bookDao,
      chapterDao: chapterDao,
      bookmarkDao: bookmarkDao,
      highlightDao: highlightDao,
      contentDao: contentDao,
    );
    if (!replaced) return _TxtCheck(oldChapters, checked: false);
    await _writeTxtChapterRanges(current, chapters);
    return _TxtCheck(
      chapters,
      remap: remap,
      stored: await bookDao.getByUrl(book.bookUrl),
    );
  }

  /// 在背景 isolate 讀一次原檔，照 [charset]（null 時偵測，同 [_splitTxt]）
  /// 重新分章。切出來和 [old] 不一樣時，一起算好新舊每一章解出來的字數，
  /// 換算位置用（主 isolate 不拿原檔）。原檔一塊一塊讀，超過 [maxBytes] 不讀。
  static Future<_TxtResplit> _resplitTxt(
    String path, {
    required String? charset,
    required List<LocalChapterRange> old,
    required int maxBytes,
  }) => Isolate.run(() async {
    final split = await TxtParser(File(path), maxBytes: maxBytes).splitChapters(
      charset: charset == null
          ? null
          : _resolveCharsetOf((path: path, charset: charset)),
    );
    final ranges = _txtRanges(split.chapters);
    var same = ranges.length == old.length;
    for (var i = 0; same && i < ranges.length; i += 1) {
      same = ranges[i] == old[i];
    }
    if (same) {
      return (
        ranges: ranges,
        charset: split.charset,
        intro: split.intro,
        oldLengths: const <int>[],
        newLengths: const <int>[],
      );
    }
    final handle = File(path).openSync();
    try {
      final length = handle.lengthSync();
      int charsOf(LocalChapterRange range) =>
          range.start < 0 || range.end > length || range.end <= range.start
          ? 0
          : TxtParser.decodedLength(
              handle,
              range.start,
              range.end,
              split.charset,
            );
      return (
        ranges: ranges,
        charset: split.charset,
        intro: split.intro,
        oldLengths: [for (final r in old) charsOf(r)],
        newLengths: [for (final r in ranges) charsOf(r)],
      );
    } finally {
      handle.closeSync();
    }
  });

  static List<({int? start, int? end})> _spansOf(List<BookChapter> chapters) =>
      [for (final c in chapters) (start: c.start, end: c.end)];

  /// 舊目錄第 [oldIndex] 章第 [oldOffset] 個字，在新目錄的哪一章、第幾個字。
  /// [oldLength]、[newLength] 是舊、新目錄第幾章解出來有幾個字。
  ///
  /// 兩個目錄的章節範圍都是同一個原檔的位元組位移，不隨編碼與分章規則改變：
  /// 先照舊章的長度算出這個字在章內的比例，換成檔案裡的位元組位置，找新
  /// 目錄裡蓋住這個位置的那一章（[_locateByBytes]）；再照這個位元組位置在
  /// **新章**裡的比例換成新章的章內字數（[_charOffsetAt]，新舊章的起訖不
  /// 一樣，舊章的比例不能直接套）。編碼錯了時新舊章名不一定一樣，所以不照
  /// 章名對。
  static ({int index, int charOffset}) _positionByBytes({
    required List<({int? start, int? end})> oldSpans,
    required List<({int? start, int? end})> newSpans,
    required int oldIndex,
    required int oldOffset,
    required int Function(int index) oldLength,
    required int Function(int index) newLength,
  }) {
    final located = _locateByBytes(
      oldSpans: oldSpans,
      newSpans: newSpans,
      oldIndex: oldIndex,
      oldOffset: oldOffset,
      oldLength: oldSpans.isEmpty
          ? 0
          : oldLength(oldIndex.clamp(0, oldSpans.length - 1)),
    );
    final byte = located.byte;
    if (byte == null) return (index: located.index, charOffset: 0);
    return (
      index: located.index,
      charOffset: _charOffsetAt(
        newSpans[located.index],
        byte,
        newLength(located.index),
      ),
    );
  }

  /// [_positionByBytes] 的前半：舊目錄第 [oldIndex] 章（共 [oldLength] 字）
  /// 第 [oldOffset] 個字在原檔的位元組位置，與新目錄裡蓋住它的那一章。範圍
  /// 不完整、沒有舊目錄時沒有位元組位置，照章序對到新目錄。
  static ({int index, int? byte}) _locateByBytes({
    required List<({int? start, int? end})> oldSpans,
    required List<({int? start, int? end})> newSpans,
    required int oldIndex,
    required int oldOffset,
    required int oldLength,
  }) {
    if (newSpans.isEmpty) return (index: 0, byte: null);
    if (oldSpans.isEmpty) {
      return (index: oldIndex.clamp(0, newSpans.length - 1), byte: null);
    }
    final (start: oldStart, end: oldEnd) =
        oldSpans[oldIndex.clamp(0, oldSpans.length - 1)];
    if (oldStart == null || oldEnd == null || oldEnd <= oldStart) {
      return (index: oldIndex.clamp(0, newSpans.length - 1), byte: null);
    }
    final fraction = oldLength <= 0
        ? 0.0
        : (oldOffset / oldLength).clamp(0.0, 1.0);
    final byte = oldStart + (fraction * (oldEnd - oldStart)).floor();

    var newIndex = 0;
    for (var i = 0; i < newSpans.length; i += 1) {
      final start = newSpans[i].start;
      if (start == null || start > byte) break;
      newIndex = i;
    }
    return (index: newIndex, byte: byte);
  }

  /// [_positionByBytes] 的後半：原檔第 [byte] 個位元組在 [span] 這章（共
  /// [chars] 字）裡是第幾個字。
  static int _charOffsetAt(({int? start, int? end}) span, int byte, int chars) {
    final (start: start, end: end) = span;
    final fraction = start == null || end == null || end <= start
        ? 0.0
        : ((byte - start) / (end - start)).clamp(0.0, 1.0);
    return chars <= 0 ? 0 : (fraction * chars).round().clamp(0, chars - 1);
  }

  Future<LocalBookImportResult> _importEpub(
    String path,
    String? pickedName,
  ) async {
    final book = _localBook(path, pickedName)..charset = 'utf-8';
    final info = await EpubParser.convert(path, await epubTextPath(book));
    // 書名照 Legado：書裡沒寫時用檔名，不拆。
    book
      ..name = info.title ?? p.basenameWithoutExtension(path)
      ..author = info.author ?? book.author
      ..intro = info.intro;
    return LocalBookImportResult(
      book: book,
      chapters: _chapters(book, info.chapters),
      cover: info.cover,
      coverExtension: info.coverExtension,
    );
  }

  /// 書名與作者照 [nameAndAuthorFromFileName] 從使用者選的檔名
  /// [pickedName] 拆。存進本地書資料夾時同名的檔另取了「名字 (2)」
  /// （[storeInLibrary]）：拆的是原本的檔名，「 (2)」接在書名後面，同名的
  /// 兩本書才分得開（書籤與標註照書名加作者認書）。
  Book _localBook(String path, String? pickedName) {
    final stored = p.basenameWithoutExtension(path);
    final picked = pickedName ?? stored;
    final copySuffix = stored != picked && stored.startsWith(picked)
        ? stored.substring(picked.length)
        : '';
    final (:name, :author) = nameAndAuthorFromFileName(picked);
    return Book(
      bookUrl: 'local://$path',
      name: '$name$copySuffix',
      author: author.isEmpty ? '本地' : author,
      origin: BookType.localOrigin,
      originName: '本地',
      isInBookshelf: true,
      type: 0,
    );
  }

  static final _nameAuthorPatterns = [
    RegExp(r'(.*?)《([^《》]+)》.*?作者：(.*)'),
    RegExp(r'(.*?)《([^《》]+)》(.*)'),
    RegExp(r'(^)(.+) 作者：(.+)$'),
    RegExp(r'(^)(.+) by (.+)$'),
  ];

  /// 從檔名（不含副檔名）拆出書名與作者，照 Legado
  /// `LocalBook.analyzeNameAuthor`：「《書名》作者：某某」「書名 作者：某某」
  /// 「書名 by 某某」；都不合時書名去掉「作者…」這類字樣。拆不出作者時
  /// 作者是空字串。
  static ({String name, String author}) nameAndAuthorFromFileName(
    String fileName,
  ) {
    for (final pattern in _nameAuthorPatterns) {
      final match = pattern.firstMatch(fileName);
      if (match == null) continue;
      return (
        name: match.group(2)!,
        author: BookHelp.formatBookAuthor(
          '${match.group(1) ?? ''}${match.group(3) ?? ''}',
        ),
      );
    }
    final name = BookHelp.formatBookName(fileName);
    final author = BookHelp.formatBookAuthor(fileName.replaceAll(name, ''));
    return (name: name, author: author.length == fileName.length ? '' : author);
  }

  List<BookChapter> _chapters(Book book, List<LocalChapterRange> ranges) {
    return [
      for (final (i, range) in ranges.indexed)
        BookChapter(
          url: '${book.bookUrl}#$i',
          title: range.title,
          bookUrl: book.bookUrl,
          index: i,
          start: range.start,
          end: range.end,
          isVolume: range.isVolume,
        ),
    ];
  }

  /// 讀本地書之前，先把上次 App 被關掉時沒做完的原檔更新收掉
  /// （[recoverOnce]）。
  static Future<void> _recoverBeforeReading() async {
    if (getIt.isRegistered<BookDao>()) await recoverOnce(getIt<BookDao>());
  }

  /// 獲取本地書籍章節內容
  Future<String> getContent(Book book, BookChapter chapter) async {
    await _recoverBeforeReading();
    final path = filePathOf(book);
    if (!await File(path).exists()) {
      throw LocalBookContentException('檔案不存在: $path');
    }

    final ext = localBookExtensionFromPath(path);
    if (!isSupportedLocalBookExtension(ext)) {
      throw LocalBookContentException('不支援的本地格式: $ext，請使用 TXT 或 EPUB 檔案');
    }
    final textPath = ext == 'epub' ? await epubTextPath(book) : path;
    final file = File(textPath);
    if (ext == 'epub' && !await file.exists()) {
      if (await File(path).length() > maxWholeFileBytes) {
        throw LocalBookContentException('檔案太大，讀不出這一章');
      }
      final List<LocalChapterRange> ranges;
      try {
        // 讀章時開著的舊文字檔要先關掉，Windows 上才換得掉。
        await closeOpenFile();
        ranges = (await EpubParser.convert(path, textPath)).chapters;
      } on EpubFormatException catch (error) {
        throw LocalBookContentException('讀取本地書籍失敗: ${error.message}');
      }
      // 這次照現在的轉法轉，章節範圍可能和資料庫裡舊轉法的不同（例如多了
      // 分卷）：照章名找新範圍裡的同一章，不拿舊範圍讀新檔。
      final aligned = alignChapter(
        oldIndex: chapter.index,
        oldTitle: chapter.title,
        oldTotalCount: 0,
        newChapters: _chapters(book, ranges),
      );
      final range = ranges[aligned.index.clamp(0, ranges.length - 1)];
      chapter = chapter.copyWith(start: range.start, end: range.end);
    }
    // 根據章節索引 (start, end) 指標讀取部分內容 (對標 Android ReadLocalBook.kt)
    if (chapter.start != null && chapter.end != null) {
      final start = chapter.start!;
      final end = chapter.end!;
      final fileLength = await file.length();
      if (start < 0 ||
          end <= start ||
          start >= fileLength ||
          end > fileLength) {
        throw LocalBookContentException('本地書索引無效，請重新匯入');
      }
      return _queueTxtRead(() async {
        final accessFile = await _getTxtAccessFile(file, textPath);
        AppLog.d(
          'LocalBookService: Reading bytes from $start to $end (length: ${end - start})',
        );
        await accessFile.setPosition(start);
        final bytes = await accessFile.read(end - start);
        return EncodingDetect.decodeWithCharset(bytes, book.charset ?? 'utf-8');
      });
    }
    AppLog.d('LocalBookService: Missing offsets for chapter ${chapter.title}');
    throw LocalBookContentException('本地書索引缺失，請重新匯入');
  }

  /// 關掉讀章時留著的檔案；Windows 上開著的檔案刪不掉。
  @visibleForTesting
  Future<void> closeOpenFile() => _queueTxtRead(() async {
    await _txtAccessFile?.close();
    _txtAccessFile = null;
    _txtAccessFilePath = null;
  });

  Future<T> _queueTxtRead<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _txtReadChain = _txtReadChain.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<RandomAccessFile> _getTxtAccessFile(File file, String path) async {
    if (_txtAccessFile != null && _txtAccessFilePath == path) {
      return _txtAccessFile!;
    }
    if (_txtAccessFile != null) {
      await _txtAccessFile!.close();
      _txtAccessFile = null;
      _txtAccessFilePath = null;
    }
    _txtAccessFile = await file.open(mode: FileMode.read);
    _txtAccessFilePath = path;
    return _txtAccessFile!;
  }
}

/// 測試用：模擬更新原檔途中 App 被關掉（[LocalBookService.debugUpdateStep]），
/// 丟出時什麼都不收拾。
@visibleForTesting
class LocalBookUpdateInterrupted implements Exception {}

/// 換檔途中書被移出書架或換掉了（[BookWrites.writeIfCurrent] 不寫）。
class _BookReplaced implements Exception {}

/// 加入同一個檔的途中，要換檔的那本書被移出書架了：沒有把它加回來。
class LocalBookRemovedException extends AppException {
  LocalBookRemovedException() : super('書已移出書架');
}

/// 書架上的一本書，與開始換檔時記下的版本。
typedef _ShelfBook = ({Book book, BookRevision revision});

/// 搬一本本地書到新路徑時先準備好的內容；交易還沒提交前都還不算數。
typedef _PreparedMove = ({
  BookRevision revision,
  String newUrl,
  ({Directory from, Directory to}) assets,
});

/// [LocalBookService._resplitTxt] 的結果。
typedef _TxtResplit = ({
  List<LocalChapterRange> ranges,
  String charset,
  String? intro,
  List<int> oldLengths,
  List<int> newLengths,
});

/// 一次分章版本的核對（[LocalBookService.ensureTxtChapters]）。
class _TxtCheck {
  _TxtCheck(this.chapters, {this.remap, this.stored, this.checked = true});

  /// 核對完的目錄。
  final List<BookChapter> chapters;

  /// 換了目錄時，舊目錄的位置換到新目錄的對照。
  final TxtChapterRemap? remap;

  /// 換了目錄時，資料庫裡換好的這本書。
  final Book? stored;

  /// 對成了：之後這次 App 執行期間不用再對。
  final bool checked;

  /// 換了目錄時，記憶體裡的 [book] 換成資料庫裡新的進度、編碼與章數。
  void updateBook(Book book) {
    final row = stored;
    if (row == null) return;
    book
      ..charset = row.charset
      ..intro = row.intro
      ..chapterIndex = row.chapterIndex
      ..durChapterTitle = row.durChapterTitle
      ..charOffset = row.charOffset
      ..visualOffsetPx = row.visualOffsetPx
      ..readerAnchorJson = row.readerAnchorJson
      ..totalChapterNum = row.totalChapterNum;
  }
}

/// TXT 重新分章前後的對照（[LocalBookService.ensureTxtChapters]）：只放
/// 新舊目錄每一章在原檔裡的位元組範圍與解出來的字數，不拿原檔。
class TxtChapterRemap {
  const TxtChapterRemap({
    required this.oldRanges,
    required this.oldLengths,
    required this.newRanges,
    required this.newLengths,
  });

  final List<LocalChapterRange> oldRanges;
  final List<int> oldLengths;
  final List<LocalChapterRange> newRanges;
  final List<int> newLengths;

  /// 舊目錄第 [index] 章第 [charOffset] 個字在新目錄的哪一章、第幾個字。
  /// 新目錄裡有一章的範圍與章名和舊的那章一模一樣時，章內字數照舊、只換
  /// 序號；其他照位元組位置換算（同改編碼）。
  ({int index, int charOffset}) map(int index, int charOffset) {
    if (oldRanges.isNotEmpty && newRanges.isNotEmpty) {
      final old = oldRanges[index.clamp(0, oldRanges.length - 1)];
      for (final (i, range) in newRanges.indexed) {
        if (range.start == old.start &&
            range.end == old.end &&
            range.title == old.title) {
          return (index: i, charOffset: charOffset);
        }
      }
    }
    int lengthAt(List<int> lengths, int i) =>
        i < lengths.length ? lengths[i] : 0;
    return LocalBookService._positionByBytes(
      oldSpans: [for (final r in oldRanges) (start: r.start, end: r.end)],
      newSpans: [for (final r in newRanges) (start: r.start, end: r.end)],
      oldIndex: index,
      oldOffset: charOffset,
      oldLength: (i) => lengthAt(oldLengths, i),
      newLength: (i) => lengthAt(newLengths, i),
    );
  }
}

/// [LocalBookService._keptCharset] 在背景 isolate 讀原檔開頭偵測編碼：只讀
/// 前 512 KB（同目錄規則試前多少位元組），不為了一個判斷把整本讀進來。
String _detectEncodingHead(String path) {
  final handle = File(path).openSync();
  try {
    final length = handle.lengthSync();
    return EncodingDetect.getEncode(
      handle.readSync(length < 512000 ? length : 512000),
    );
  } finally {
    handle.closeSync();
  }
}

/// 讀者選的編碼 [charset] 換成實際解碼用的名字（[EncodingDetect.resolveCharset]）：
/// 只看原檔開頭的 BOM，不讀整本。
String _resolveCharsetOf(({String path, String charset}) args) {
  final handle = File(args.path).openSync();
  try {
    return EncodingDetect.resolveCharset(handle.readSync(2), args.charset);
  } finally {
    handle.closeSync();
  }
}

/// 在背景 isolate 分章（[LocalBookService._splitTxt]）：[charset] 給了就照它，
/// 只寫 UTF-16 時先照原檔開頭的 BOM 換成大端或小端（章節切片沒有 BOM）。
/// [maxBytes] 由主 isolate 傳進來。
Future<TxtSplitResult> _splitTxtFile(
  ({String path, String? charset, int maxBytes}) args,
) {
  final charset = args.charset;
  return TxtParser(File(args.path), maxBytes: args.maxBytes).splitChapters(
    charset: charset == null
        ? null
        : _resolveCharsetOf((path: args.path, charset: charset)),
  );
}

/// 原檔 [path] 的 `[start, end)` 照 [charset] 解出來有幾個字；範圍不完整時
/// 是 0（[LocalBookService.changeCharset] 換算位置用，在背景 isolate 一塊一塊
/// 讀）。
int _rangeCharLength(
  ({String path, int? start, int? end, String charset}) args,
) {
  final (:path, :start, :end, :charset) = args;
  if (start == null || end == null || start < 0 || end <= start) return 0;
  final handle = File(path).openSync();
  try {
    if (end > handle.lengthSync()) return 0;
    return TxtParser.decodedLength(handle, start, end, charset);
  } finally {
    handle.closeSync();
  }
}
