import 'dart:async';
import 'dart:convert';

import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';

import 'progress_write_queue.dart';
import 'reader_location.dart';
import 'refiled_skeleton_page.dart';

class ReaderProgressController {
  ReaderProgressController({
    required this.book,
    required this.repository,
    required this.bookDao,
  }) : _bookUrl = book.bookUrl {
    _moves = MovedChapters.recorded
        .where((bookUrl) => bookUrl == book.bookUrl)
        .listen((_) => _rewriteLast());
    if (book.isLocal) {
      _refiles = AppEventBus().onName(AppEventBus.bookSwitched).listen((event) {
        final switched = event.data as BookSwitchedEvent;
        if (switched.fromBookUrl == _bookUrl) {
          unawaited(_followRefile(switched.toBookUrl));
        }
      });
      // 頁面登記之後、排版前換的檔：通知早就送過了。
      final current = repository.inUse?.bookUrl ?? _bookUrl;
      if (current != _bookUrl) unawaited(_followRefile(current));
    }
  }

  final Book book;
  final ReaderChapterRepository repository;
  final BookDao bookDao;

  late final _queue = ProgressWriteQueue<ReaderLocation>(write: _write);
  bool _disposed = false;
  bool _retired = false;
  ReaderLocation? _lastWritten;

  /// 捲動中記下位置、或馬上存一筆時呼叫（讀書途中上傳看畫面停住了沒）。
  void Function()? onActivity;

  /// 存好的這一筆位置真的移動了（[BookDao.updateProgress] 傳回時間）時呼叫。
  void Function()? onMoved;
  late final StreamSubscription<String> _moves;
  StreamSubscription<AppEvent>? _refiles;
  final _skeletonPage = RefiledSkeletonPage();

  /// 閱讀器手上的書與目錄現在記的網址。書可能和詳情頁、書架共用，不能看
  /// [book] 的網址判斷這裡換過了沒。
  String _bookUrl;

  /// 本地書換到新檔案，還是同一本：手上的書、目錄與封面改記新位置，之後讀
  /// 章、同步與從閱讀器開的詳情都照新的。原檔內容相同，閱讀位置不動。已經
  /// 在寫的那一筆自己照資料庫找現在的位置（[_write]），不靠這個通知。
  Future<void> _followRefile(String bookUrl) async {
    if (_disposed) return;
    _skeletonPage.moved(_bookUrl, bookUrl);
    _bookUrl = bookUrl;
    book.bookUrl = _bookUrl;
    for (final chapter in repository.chapters) {
      chapter
        ..url = _chapterUrlIn(_bookUrl, chapter)
        ..bookUrl = _bookUrl;
    }
    try {
      final stored = await bookDao.getByUrl(bookUrl);
      if (_disposed || stored == null || _bookUrl != stored.bookUrl) return;
      book
        ..coverLocalPath = stored.coverLocalPath
        ..customCoverLocalPath = stored.customCoverLocalPath;
    } catch (error, stackTrace) {
      AppLog.e('換檔後讀封面位置失敗', error: error, stackTrace: stackTrace);
    }
    // 畫面上的插圖是照舊的書本資料夾排的，照新的重排。
    if (!_disposed) repository.onOriginMoved?.call();
  }

  /// [chapter] 在書的網址是 [bookUrl] 時的網址。
  String _chapterUrlIn(String bookUrl, BookChapter chapter) =>
      !book.isLocal || chapter.bookUrl == bookUrl
      ? chapter.url
      : LocalBookService.movedChapterUrl(chapter, chapter.bookUrl, bookUrl);

  void retire() {
    _retired = true;
    _queue.discardPending();
  }

  void resume() {
    _retired = false;
  }

  void schedule(ReaderLocation location) {
    if (_disposed || _retired) return;
    onActivity?.call();
    _queue.schedule(location.normalized());
  }

  Future<void> saveImmediately(ReaderLocation location) async {
    if (_disposed || _retired) return;
    onActivity?.call();
    await _queue.saveImmediately(location.normalized());
  }

  /// 離開前、退到背景時呼叫：等存好再帶骨架，正文區這時已經記下這一頁。
  Future<void> flush() async {
    if (_retired) return;
    await _queue.flush();
    _skeletonPage.carry(_bookUrl);
  }

  /// 檢查更新換了這本書的目錄、傳回換了網址的章時：上一筆進度可能是在
  /// 資料庫換好目錄、對應還沒傳回來的那一下存的，照舊序號寫了，重存一次。
  void _rewriteLast() {
    final last = _lastWritten;
    if (_disposed || _retired || last == null || _queue.hasPending) {
      return;
    }
    unawaited(
      saveImmediately(last).catchError((Object error, StackTrace stack) {
        // 寫入佇列已保留剛才的位置，離開時會再試。
        AppLog.e('更新目錄後存進度失敗', error: error, stackTrace: stack);
      }),
    );
  }

  Future<void> _write(ReaderLocation location) async {
    _lastWritten = location;
    final normalized = location.normalized(
      chapterCount: repository.chapterCount,
    );
    final content = repository.cachedContent(normalized.chapterIndex);
    // A progress write describes content that is already on screen. Do not
    // turn persistence into a network/content load; enrich it only from the
    // exact materialized chapter already present in the repository cache.
    final persisted = normalized.hasContentIdentity || content == null
        ? normalized
        : normalized.withContentIdentity(
            contentHash: content.contentHash,
            displayText: content.displayText,
          );
    final title = repository.titleFor(normalized.chapterIndex);
    final anchorJson = jsonEncode(persisted.toJson());
    // 閱讀器開著時，檢查更新可能已換上新目錄、章節重新編號（書源在中間
    // 插入或刪除章節）；閱讀器手上仍是開書時的目錄。寫進資料庫的序號依
    // 章節網址換成目前目錄的（書源換了網址的章照換目錄時記下的新網址，換了
    // 網址又換了序號、只認得章名的照章名，[MovedChapters]），下次開書才落在
    // 同一章。目錄裡已經沒有這一章時照閱讀器的序號寫。查序號與寫進度在同
    // 一個交易裡，中間不會被換目錄。
    final chapter = repository.chapterAt(normalized.chapterIndex);
    final chapterDao = repository.chapterDao;
    int? movedAt;
    final saved = await chapterDao.transaction(() async {
      // 開著時本地書可能換到新檔案，照它現在的位置寫；移出書架或換成別本的
      // 不寫。
      final inUse = repository.inUse;
      final bookUrl = inUse == null
          ? book.bookUrl
          : await inUse.currentUrl(bookDao);
      if (bookUrl == null) return false;
      final storedIndex = chapter == null
          ? null
          : await MovedChapters.indexOf(
              chapterDao,
              bookUrl,
              _chapterUrlIn(bookUrl, chapter),
              title: chapter.title,
              oldIndex: normalized.chapterIndex,
              oldTotalCount: repository.chapterCount,
            );
      final persistedIndex = storedIndex ?? normalized.chapterIndex;
      movedAt = await bookDao.updateProgress(
        bookUrl,
        persistedIndex,
        title,
        persisted.charOffset,
        visualOffsetPx: persisted.visualOffsetPx,
        readerAnchorJson: persistedIndex == normalized.chapterIndex
            ? anchorJson
            : jsonEncode(
                persisted.copyWith(chapterIndex: persistedIndex).toJson(),
              ),
      );
      return true;
    });
    if (!saved) return;
    // The DAO write is the commit point for "started reading". Keep the
    // in-memory model behind that boundary so a failed persistence cannot
    // create a second, contradictory truth.
    book.chapterIndex = normalized.chapterIndex;
    book.charOffset = persisted.charOffset;
    book.visualOffsetPx = persisted.visualOffsetPx;
    book.durChapterTitle = title;
    book.readerAnchorJson = anchorJson;
    book.durChapterTime = DateTime.now().millisecondsSinceEpoch;
    // 記憶體裡的書之後可能整筆寫回資料庫，位置移動的時間要跟著。
    if (movedAt case final time?) {
      book.progressTime = time;
      onMoved?.call();
    }
  }

  void dispose() {
    _disposed = true;
    _skeletonPage.carry(_bookUrl);
    unawaited(_moves.cancel());
    unawaited(_refiles?.cancel());
    // 閱讀器關閉時把最後一筆位置寫完。
    if (!_retired) _queue.flushInBackground();
  }
}
