import 'dart:io';

import 'package:dio/dio.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/download/download_failure.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

/// 一次匯出寫出多少章正文、缺多少章。[exportedChapters] 是 0 時沒有建立
/// 檔案。
class BookExportResult {
  const BookExportResult({
    required this.exportedChapters,
    required this.missingChapters,
  });

  /// 寫出正文的章（含有卷首字的分卷）；只寫了章名的不算。
  final int exportedChapters;

  /// 該有正文、沒快取也補抓不到而略過的章；付費還沒買的不算。
  final int missingChapters;

  bool get created => exportedChapters > 0;
}

class ExportBookService {
  ExportBookService({
    BookSourceService? sourceService,
    BookmarkDao? bookmarkDao,
    HighlightDao? highlightDao,
  }) : _sourceService = sourceService ?? BookSourceService(),
       _bookmarkDao =
           bookmarkDao ??
           (getIt.isRegistered<BookmarkDao>() ? getIt<BookmarkDao>() : null),
       _highlightDao =
           highlightDao ??
           (getIt.isRegistered<HighlightDao>() ? getIt<HighlightDao>() : null);

  final ChapterDao _chapterDao = getIt<ChapterDao>();
  final ReaderChapterContentDao _chapterContentDao =
      getIt<ReaderChapterContentDao>();
  BookSourceDao get _sourceDao => getIt<BookSourceDao>();
  BookDao get _bookDao => getIt<BookDao>();
  final BookSourceService _sourceService;

  /// 本地 TXT 匯出前重新分章時，書籤與標註跟著換到新目錄。
  final BookmarkDao? _bookmarkDao;
  final HighlightDao? _highlightDao;

  /// 匯出全書為 TXT 檔案。漫畫是圖、沒有文字，丟出 [StateError]（書籍詳情
  /// 不給漫畫這個選項，ADR 0052）。
  ///
  /// 每一章交給 [present] 整理成要寫進檔案的章名與正文：照 Legado 套這本書
  /// 的替換規則、拿掉正文開頭重複的章名（閱讀器那一套，由呼叫端給）。
  ///
  /// 邊整理邊寫進暫存檔，寫完才改成正式檔名：大書不用把整本的字都留在
  /// 記憶體裡（TXT 原檔上限 800 MiB，ADR 0094）。
  ///
  /// [fetchMissingRemote] 時沒快取的章向書源補抓；書源刪了、停用或這一章
  /// 抓不到就略過，算進 [BookExportResult.missingChapters]，其他章照樣匯出。
  /// 連不上網站（離線、連線失敗、逾時），或連續 [_maxFailuresInARow] 次
  /// 補抓失敗（認不出原因的錯誤也算，例如背景瀏覽器載入逾時）時，後面沒快
  /// 取的章不再補抓、直接算缺：不逐章等逾時。一章都沒寫進去時不建檔案、不
  /// 分享。
  Future<BookExportResult> exportToTxt(
    Book book, {
    required Future<({String title, String text})> Function(
      BookChapter chapter,
      String rawContent,
    )
    present,
    Function(double progress)? onProgress,
    bool fetchMissingRemote = false,
  }) async {
    if (book.bookKind == BookSourceKind.comic) {
      throw StateError('漫畫沒有文字可以匯出');
    }
    var stored = await _chapterDao.getByBook(book.bookUrl);
    final localExtension = book.isLocal
        ? localBookExtensionFromPath(LocalBookService.filePathOf(book))
        : null;
    if (localExtension == 'txt') {
      // 本地 TXT 是舊版分章規則切的：先照現在的規則重新分章，和閱讀器開書
      // 一樣。
      final synced = await LocalBookService().ensureTxtChapters(
        book,
        bookDao: _bookDao,
        chapterDao: _chapterDao,
        bookmarkDao: _bookmarkDao,
        highlightDao: _highlightDao,
        contentDao: _chapterContentDao,
      );
      if (synced.chapters.isNotEmpty) stored = synced.chapters;
    }
    if (localExtension == 'epub') {
      // 本地 EPUB 轉好的文字不見或轉法改過：先重轉、對好目錄再讀，不拿舊
      // 範圍讀新檔。
      stored = (await LocalBookService().syncEpubChapters(
        book,
        stored,
        bookDao: _bookDao,
        chapterDao: _chapterDao,
        contentDao: _chapterContentDao,
      )).chapters;
    }
    // 付費章節沒有正文，不匯出（ADR 0057）。補抓時的下一章照完整目錄找
    // （含付費章）：分頁停在付費章前，不把付費頁接進前一章。
    final allNextUrls = _nextChapterUrls(stored);
    final chapters = <BookChapter>[];
    final nextUrls = <String?>[];
    for (var i = 0; i < stored.length; i++) {
      if (stored[i].isLocked) continue;
      chapters.add(stored[i]);
      nextUrls.add(allNextUrls[i]);
    }
    if (chapters.isEmpty) {
      return const BookExportResult(exportedChapters: 0, missingChapters: 0);
    }
    var source = fetchMissingRemote && !book.isLocal
        ? await _readableSource(book)
        : null;
    var exported = 0;
    var missing = 0;
    var failuresInARow = 0;

    final fileName =
        '${book.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}.txt';
    final file = await AppStoragePaths.shareExportFile(fileName);
    // 暫存檔名不含書名：書名加上時間可能超過檔名長度上限。同時匯出兩本
    // 時靠序號分開，各寫各的。
    final part = File(
      p.join(
        file.parent.path,
        '.export-${DateTime.now().microsecondsSinceEpoch}-${_partSerial++}.part',
      ),
    );
    RandomAccessFile? out;
    var closed = false;
    var renamed = false;
    try {
      out = await part.open(mode: FileMode.write);
      await out.writeString('${book.name}\n');
      await out.writeString('作者：${book.author}\n');
      await out.writeString('---\n');

      for (var i = 0; i < chapters.length; i++) {
        final key = ReaderChapterContentDao.contentKey(
          origin: book.origin,
          bookUrl: book.bookUrl,
          chapterUrl: chapters[i].url,
        );
        // 網路卷首只匯出已存的正文，不為卷名發出補抓請求。
        if (chapters[i].isVolume) {
          final chapter = chapters[i];
          var text = '';
          if (book.isLocal) {
            text = await LocalBookService().getContent(book, chapter);
          } else if (!isTitleOnlyVolume(chapter)) {
            text = await _storedText(key) ?? '';
          }
          final volume = await present(chapter, text);
          await out.writeString('\n${volume.title}\n\n');
          if (volume.text.trim().isNotEmpty) {
            await out.writeString('${volume.text}\n');
            exported++;
          }
          onProgress?.call((i + 1) / chapters.length);
          continue;
        }
        final entry = await _chapterContentDao.getEntry(contentKey: key);
        var content = entry?.isReady == true ? entry?.content : null;
        if ((content == null || content.isEmpty) && book.isLocal) {
          content = await LocalBookService().getContent(book, chapters[i]);
        }
        if (!book.isLocal &&
            !_hasText(content) &&
            source != null &&
            chapterHasContent(chapters[i])) {
          final (:fetched, :unreachable) = await _fetchContent(
            source,
            book,
            chapters[i],
            nextUrls[i],
          );
          if (fetched != null && _hasText(fetched)) {
            failuresInARow = 0;
            if (fetched.contains('<img')) {
              await _fetchIllustrations(source, book, fetched);
            }
            content = fetched;
            // 補抓的期間使用者借來或重新取得的不蓋掉，匯出存著的那一份
            // （ADR 0080）。
            final filled = await _chapterContentDao.fillContent(
              contentKey: key,
              origin: book.origin,
              bookUrl: book.bookUrl,
              chapterUrl: chapters[i].url,
              chapterIndex: chapters[i].index,
              content: fetched,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            );
            if (!filled) content = await _storedText(key) ?? fetched;
          } else {
            // 連不上網站，或連續幾次都抓不到：後面的章多半也抓不到，不再
            // 補抓。
            failuresInARow++;
            if (unreachable || failuresInARow >= _maxFailuresInARow) {
              source = null;
            }
            // 抓不到的期間書架自動下載或借源可能已經存好這一章。
            content = await _storedText(key) ?? content;
          }
        }
        // 拿不到原文的網路章（沒快取也抓不到）算缺。有原文的照樣寫章名；
        // 整理完沒字的（只有插圖、只有重複的章名）不算缺，也不算寫出正文。
        final text = content;
        if (text != null && (book.isLocal || _hasText(text))) {
          final chapter = await present(chapters[i], text);
          await out.writeString('\n${chapter.title}\n\n');
          await out.writeString('${chapter.text}\n');
          if (book.isLocal || _hasText(chapter.text)) exported++;
        } else if (chapterHasContent(chapters[i])) {
          missing++;
        }
        if (onProgress != null) {
          onProgress((i + 1) / chapters.length);
        }
      }

      await out.close();
      closed = true;
      // 一章都沒有：不建檔案，同名的舊檔留著。
      if (exported > 0) {
        await part.rename(file.path);
        renamed = true;
      }
    } finally {
      if (!closed) {
        try {
          await out?.close();
        } on FileSystemException {
          // 關不起來也要把暫存檔刪掉，原本的例外往上丟。
        }
      }
      if (!renamed) {
        try {
          await part.delete();
        } on FileSystemException {
          // 刪不掉就留給 TempFiles.sweep：exports/ 隔天會清。
        }
      }
    }

    final result = BookExportResult(
      exportedChapters: exported,
      missingChapters: missing,
    );
    if (!result.created) return result;
    await SharePlus.instance.share(
      ShareParams(files: [XFile(file.path)], subject: '匯出書籍: ${book.name}'),
    );
    return result;
  }

  /// 補抓連續失敗幾次就停。單章偶發的錯誤（中間有抓到的）不會累積到這裡。
  static const _maxFailuresInARow = 3;

  /// 同一個 isolate 裡同時匯出兩本時，暫存檔名不互相蓋掉。
  static int _partSerial = 0;

  /// 書源刪了或校驗結果不給讀時是 null：缺的章不補抓，略過。
  Future<BookSource?> _readableSource(Book book) async {
    final source = await _sourceDao.getByUrl(book.origin);
    if (source == null || !source.isReadingEnabledByRuntime) return null;
    return source;
  }

  /// 補抓 [chapter]；抓不到的 [fetched] 是 null，這章略過。連不上網站（離
  /// 線、連線失敗、逾時）時 [unreachable]，照下載判斷錯誤的那一套分。
  Future<({String? fetched, bool unreachable})> _fetchContent(
    BookSource source,
    Book book,
    BookChapter chapter,
    String? nextChapterUrl,
  ) async {
    try {
      final fetched = await _sourceService.getContent(
        source,
        book,
        chapter,
        nextChapterUrl: nextChapterUrl,
      );
      return (fetched: fetched, unreachable: false);
    } catch (error) {
      AppLog.w('匯出時補抓《${book.name}》${chapter.title}失敗：$error');
      return (fetched: null, unreachable: _cannotReachSite(error));
    }
  }

  /// 連不上網站或網站回應太慢。網路錯誤包著別的錯誤時看包在裡面的：認不出
  /// 原因的（例如這一章的網址缺主機）只是這一章的問題，不算連不上。
  static bool _cannotReachSite(Object error) {
    if (error case DioException(
      type: DioExceptionType.unknown,
      error: final Object inner,
    )) {
      return _cannotReachSite(inner);
    }
    final failure = DownloadFailure.of(error, part: DownloadPart.content);
    return identical(failure, DownloadFailure.unreachable) ||
        identical(failure, DownloadFailure.slow);
  }

  /// 暫時連不上的圖留記號，書架自動下載之後再補（同閱讀器抓正文）；抓圖
  /// 整個失敗也一樣，正文照樣匯出。
  Future<void> _fetchIllustrations(
    BookSource source,
    Book book,
    String content,
  ) async {
    int pending;
    try {
      pending = await _sourceService.fetchIllustrations(
        source,
        book,
        content,
        dir: await BookIllustrationStorage.dirFor(book),
      );
    } catch (error) {
      AppLog.w('匯出時抓《${book.name}》的插圖失敗：$error');
      pending = 1;
    }
    if (pending == 0) return;
    // 記號寫不進去也不擋正文：閱讀器打開那一章時還是會補抓。
    try {
      await BookIllustrationStorage.markUnfetched(book);
    } on FileSystemException catch (error) {
      AppLog.w('插圖待抓記號寫入失敗 ${book.bookUrl}: $error');
    }
  }

  /// 存好、有字的正文；沒有是 null。
  Future<String?> _storedText(String key) async {
    final entry = await _chapterContentDao.getEntry(contentKey: key);
    final content = entry?.isReady == true ? entry?.content : null;
    return _hasText(content) ? content : null;
  }

  static bool _hasText(String? text) => text != null && text.trim().isNotEmpty;

  /// 目錄每一章的下一個有正文的章網址（含付費章）；最後一章是 null。
  static List<String?> _nextChapterUrls(List<BookChapter> chapters) {
    final next = List<String?>.filled(chapters.length, null);
    String? following;
    for (var i = chapters.length - 1; i >= 0; i--) {
      next[i] = following;
      if (chapterHasContent(chapters[i])) following = chapters[i].url;
    }
    return next;
  }
}
