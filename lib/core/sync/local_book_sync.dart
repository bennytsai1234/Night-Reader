import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:night_reader/core/comic/local_comic_library.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/local_book/local_book_fingerprint.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/temp_files.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/comic/local_comic_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:path/path.dart' as p;

import 'progress_sync.dart';
import 'sync_base_storage.dart';
import 'sync_limits.dart';
import 'sync_records.dart';
import 'sync_store.dart';

/// 「同步本地書」要對一本書做的事。
enum LocalBookAction {
  /// 這台有、雲端沒有：上傳原檔與小紀錄。
  upload,

  /// 雲端有、這台沒有：下載原檔、加進書架。
  download,

  /// 另一台移出書架了：這台也移出。
  removeHere,

  /// 這台移出書架了：刪掉雲端的原檔，小紀錄記成刪除。
  deleteRemote,
}

/// 一本本地書要做的事。
class LocalBookTask {
  const LocalBookTask({
    required this.action,
    required this.fingerprint,
    required this.name,
    required this.author,
    required this.extension,
    required this.size,
    this.path,
    this.bookUrls = const [],
    this.remoteTime = 0,
    this.chapters = const [],
    this.unrecordedOnly = false,
    this.charset,
  });

  final LocalBookAction action;
  final String fingerprint;
  final String name;
  final String author;

  /// 原檔的副檔名（不含點）：`txt`、`epub`，本地漫畫是
  /// [LocalBookSync.comicExtension]。
  final String extension;

  /// 原檔的大小（位元組）。
  final int size;

  /// 上傳：這台原檔的路徑。
  final String? path;

  /// 移出書架：這台指著這個原檔的書。
  final List<String> bookUrls;

  /// 下載：雲端那筆紀錄的時間，記進上次同步的紀錄。
  final int remoteTime;

  /// 本地漫畫的每一話（章指紋、章名）：上傳是這台的，下載與刪除是雲端的
  /// （加上這台傳上去、還沒寫進雲端紀錄的）。
  final List<ComicSyncChapter> chapters;

  /// 刪雲端：只刪這台傳上去、沒寫進雲端紀錄的那幾話（[chapters]），雲端紀錄
  /// 不動。雲端記著刪除的那本，再寫一次刪除會把之後重新加入的另一台也當成
  /// 被移出。
  final bool unrecordedOnly;

  /// TXT 的編碼：上傳是這台的，下載是雲端紀錄裡的。舊版寫的紀錄沒有這一欄
  /// 時是 null，下載照偵測。
  final String? charset;
}

/// 一本本地漫畫傳上去、還沒寫進雲端紀錄的話（章指紋），與那本的書名、作者。
typedef UnrecordedChapters = ({
  String name,
  String author,
  List<String> chapters,
});

/// 本地漫畫的一話：章指紋與章名（ADR 0052）。
typedef ComicSyncChapter = ({String fingerprint, String title});

/// 按下「同步本地書」先算好的事，給確認框顯示（[LocalBookSync.plan]）。
class LocalBookSyncPlan {
  const LocalBookSyncPlan({required this.tasks, required this.settled});

  final List<LocalBookTask> tasks;

  /// 兩邊都有、不用做事的書：上次同步的紀錄記成同步過。
  final Map<String, SyncBaseEntry> settled;

  bool get isEmpty => tasks.isEmpty;

  List<LocalBookTask> of(LocalBookAction action) => [
    for (final task in tasks)
      if (task.action == action) task,
  ];

  int bytesOf(LocalBookAction action) =>
      of(action).fold(0, (sum, task) => sum + task.size);
}

/// 同步本地書做到哪：第幾件（從 1 起算）、共幾件、正在做的那本。
typedef LocalBookSyncProgress = ({int step, int total, LocalBookTask task});

/// 一本沒做成的書與原因（給使用者看的）。
typedef LocalBookFailure = ({LocalBookTask task, String reason});

/// 同步本地書的結果。
class LocalBookSyncResult {
  const LocalBookSyncResult({
    required this.done,
    required this.failures,
    required this.cancelled,
  });

  final int done;
  final List<LocalBookFailure> failures;
  final bool cancelled;
}

/// 給使用者看的失敗原因。
class LocalBookSyncException implements Exception {
  const LocalBookSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 「同步本地書」（ADR 0039）：使用者在「備份與同步」按了才做，和全面同步
/// 分開。書架上的本地書（TXT、EPUB）照原檔指紋對上：這台有、雲端沒有的上傳
/// 原檔（TXT 先壓縮，用指紋命名，每個檔只傳一次），雲端有、這台沒有的下載
/// 後照一般匯入加進書架；同步過的書在某台移出書架，那台按的時候刪掉雲端的
/// 原檔，另一台按的時候跟著移出。誰改了、誰刪了照上次同步的紀錄判斷，同
/// 「刪除也跟著同步」。
///
/// 每本書做完就寫雲端的小紀錄與上次同步的紀錄：取消或中途失敗時，做完的
/// 留著，沒做完的下次按的時候重做。
class LocalBookSync {
  LocalBookSync({
    required this._store,
    required this._bases,
    required this._bookDao,
    required this._chapterDao,
    this._storage,
    LocalBookService? books,
    this._run = runLocalBookWorkInBackground,
    DateTime Function()? clock,
    bool Function(String key)? isOpen,
    this._syncProgress,
  }) : _books = books ?? LocalBookService(),
       _clock = clock ?? DateTime.now,
       _isOpen = isOpen ?? _never;

  /// 上次同步的紀錄的名稱，也是雲端小紀錄的檔名（`local_books.json`）。
  static const String kind = 'local_books';
  static const String fileName = '$kind.json';

  final SyncStore _store;
  final SyncBaseStorage _bases;
  final BookDao _bookDao;
  final ChapterDao _chapterDao;
  final BookStorageService? _storage;
  final LocalBookService _books;
  final LocalBookWorkRunner _run;
  final DateTime Function() _clock;
  final bool Function(String key) _isOpen;

  /// 同步一次閱讀進度（[SyncService] 給的）。上傳原檔之前先送：讀者把書更新
  /// 成新版的檔時指紋換了，另一台下載新檔、同步進度時才拿得到這台讀到的
  /// 地方（L12）。
  final Future<void> Function()? _syncProgress;

  static bool _never(String key) => false;

  /// 同一份小紀錄被別台同時寫入時，重讀再寫的次數。
  static const int _maxAttempts = 3;

  /// 本地漫畫傳上去、還沒寫進雲端紀錄的話：書的指紋 → 書名、作者與章指紋。
  /// 存在上次同步的紀錄旁邊（換同步空間時一起清掉）。上傳到一半失敗、之後
  /// 移出書架的，下次按的時候照它刪掉（[planLocalBookSync]）。
  static const String _unrecordedFile = 'local_books_unrecorded';

  Future<Map<String, UnrecordedChapters>> _unrecorded() async {
    final saved = await _bases.readJson(_unrecordedFile);
    return {
      for (final MapEntry(:key, :value) in saved.entries)
        if (isLocalBookFingerprint(key))
          if (value case {
            'name': final String name,
            'author': final String author,
            'chapters': final List chapters,
          })
            key: (
              name: name,
              author: author,
              chapters: [
                for (final print in chapters)
                  if (print is String && isLocalBookFingerprint(print)) print,
              ],
            ),
    };
  }

  Future<void> _writeUnrecorded(Map<String, UnrecordedChapters> all) =>
      _bases.writeJson(_unrecordedFile, {
        for (final MapEntry(:key, :value) in all.entries)
          key: {
            'name': value.name,
            'author': value.author,
            'chapters': value.chapters,
          },
      });

  /// 傳 [chapter] 之前記下。
  Future<void> _noteUnrecorded(LocalBookTask task, String chapter) async {
    final all = await _unrecorded();
    final chapters = {...?all[task.fingerprint]?.chapters, chapter};
    all[task.fingerprint] = (
      name: task.name,
      author: task.author,
      chapters: chapters.toList(),
    );
    await _writeUnrecorded(all);
  }

  /// 這本記下的話寫進雲端紀錄或刪掉了：[only] 給了的話只清那幾話。
  Future<void> _clearUnrecorded(String book, {Set<String>? only}) async {
    final all = await _unrecorded();
    final entry = all[book];
    if (entry == null) return;
    final left = [
      if (only != null)
        for (final chapter in entry.chapters)
          if (!only.contains(chapter)) chapter,
    ];
    if (left.isEmpty) {
      all.remove(book);
    } else {
      all[book] = (name: entry.name, author: entry.author, chapters: left);
    }
    await _writeUnrecorded(all);
  }

  /// 雲端原檔的檔名：`book_<指紋>.txt.gz`、`book_<指紋>.epub`。EPUB 本身就
  /// 是壓縮檔，不再壓。
  static String originalName(String fingerprint, String extension) =>
      'book_$fingerprint.$extension${extension == 'txt' ? '.gz' : ''}';

  /// 本地漫畫的副檔名欄位：它不是一個原檔，是一個資料夾、一話一個 CBZ
  /// （ADR 0052）。雲端每話一個 `comic_<章指紋>.cbz`，每話只傳一次；紀錄
  /// 裡記著有哪幾話。書的鍵起初是匯入時第一話的章指紋，兩台的同一本
  /// （有共同的一話）記在不同的鍵時，同步時統一成較小的那個
  /// （[adoptComicKeys]）。
  static const String comicExtension = 'comic';

  static String comicChapterName(String fingerprint) =>
      'comic_$fingerprint.cbz';

  /// 算出要做的事，還不動手。這一版以前匯入、還沒有指紋的本地書先在背景
  /// isolate 補算；解析雲端的小紀錄與比對也在背景 isolate（ADR 0046）。
  ///
  /// 兩邊都有的書這時就記成同步過（[LocalBookSyncPlan.settled]）：不用做事
  /// 也要記，之後這台移出書架才分得出是這台移出的。
  Future<LocalBookSyncPlan> plan() async {
    // 更新原檔換到一半被關掉的書先收好，原檔才不會被當成不見了。
    await LocalBookService.recoverOnce(_bookDao);
    await TempFiles.withLocalBookSync(_cleanStaleTemp);
    await fillLocalBookFingerprints(_bookDao, run: _run);
    var local = await _shelf();
    final file = await _store.read(fileName);
    final records = await _readRecordsOn(_run, file?.content);
    _logDropped(records.dropped);
    final adopted = await _adoptionsOn(_run, records.records, local);
    if (adopted.isNotEmpty) {
      for (final MapEntry(key: from, value: to) in adopted.entries) {
        for (final url in local[from]!.bookUrls) {
          await _bookDao.updateFileFingerprint(url, to);
        }
      }
      AppEventBus().fire(AppEventBus.upBookshelf);
      local = await _shelf();
    }
    final base = await _bases.read(kind);
    final plan = await _planOn(
      _run,
      records.records,
      local,
      base,
      await _unrecorded(),
    );
    if (plan.settled.isNotEmpty) {
      await _bases.write(kind, {...await _bases.read(kind), ...plan.settled});
    }
    return plan;
  }

  /// 書架上每個原檔指紋的本地書。原檔大小這時才量；原檔不見了的記下來，
  /// 雲端有就下載補回。同一個檔在書架上有好幾筆（還原了另一台的備份）時
  /// 併成一組（[LocalShelfBook.merge]）。
  Future<Map<String, LocalShelfBook>> _shelf() async {
    final groups = <String, List<LocalShelfBook>>{};
    var skipped = 0;
    for (final book in await _bookDao.getInBookshelf()) {
      final print = book.fileFingerprint;
      if (!book.isLocal || print == null) continue;
      if (!isLocalBookFingerprint(print)) {
        skipped++;
        continue;
      }
      final path = LocalBookService.filePathOf(book);
      final LocalShelfBook one;
      if (book.bookKind == BookSourceKind.comic) {
        one = await _comicShelfBook(book, path);
      } else {
        final file = File(path);
        final hasFile = await file.exists();
        one = LocalShelfBook(
          name: book.name,
          author: book.author,
          extension: localBookExtensionFromPath(path),
          size: hasFile ? await file.length() : 0,
          hasFile: hasFile,
          addedTime: book.syncTime,
          path: path,
          bookUrls: [book.bookUrl],
          charset: localBookExtensionFromPath(path) == 'txt'
              ? book.charset
              : null,
        );
      }
      (groups[print] ??= []).add(one);
    }
    if (skipped > 0) {
      AppLog.w('同步本地書略過 $skipped 本原檔指紋格式不對的書');
    }
    return {
      for (final MapEntry(:key, :value) in groups.entries)
        key: LocalShelfBook.merge(value),
    };
  }

  /// 書架上的一本本地漫畫：書的資料夾裡每話一個 CBZ。只算檔案真的在的
  /// 話：還原或補檔中斷少了幾話時，雲端有的照常下載補回，也不會把沒有的
  /// 話記成傳上去了。
  Future<LocalShelfBook> _comicShelfBook(Book book, String path) async {
    final chapters = <BookChapter>[];
    var size = 0;
    for (final chapter in await _chapterDao.getByBook(book.bookUrl)) {
      final chapterPath = LocalComicService.chapterPathOf(book, chapter);
      if (chapterPath == null) continue;
      final file = File(chapterPath);
      if (!await file.exists()) continue;
      chapters.add(chapter);
      size += await file.length();
    }
    return LocalShelfBook(
      name: book.name,
      author: book.author,
      extension: comicExtension,
      size: size,
      hasFile: await Directory(path).exists(),
      addedTime: book.syncTime,
      path: path,
      bookUrls: [book.bookUrl],
      chapters: [
        for (final chapter in chapters)
          (fingerprint: chapter.url, title: chapter.title),
      ],
    );
  }

  /// 照 [plan] 做，一次一本。[cancelled] 傳回 true 就停下：在兩本之間看，
  /// 傳原檔的途中也常看，看到就斷線、丟掉傳到一半的檔；已經做完的留著。
  /// 整個同步空間用不了（連不上、授權失效）時剩下的不再試，其他失敗記下
  /// 原因、接著做下一本。
  Future<LocalBookSyncResult> run(
    LocalBookSyncPlan plan, {
    void Function(LocalBookSyncProgress progress)? onProgress,
    bool Function()? cancelled,
  }) => TempFiles.withLocalBookSync(
    () => _runPlan(plan, onProgress: onProgress, cancelled: cancelled),
  );

  Future<LocalBookSyncResult> _runPlan(
    LocalBookSyncPlan plan, {
    void Function(LocalBookSyncProgress progress)? onProgress,
    bool Function()? cancelled,
  }) async {
    await _cleanStaleTemp();
    final base = await _bases.read(kind);
    final failures = <LocalBookFailure>[];
    var done = 0;
    var shelfChanged = false;
    var stopped = false;
    // 這一輪已經上傳、改寫過雲端紀錄的書。
    final uploaded = <String>{};
    // 這一輪有沒傳上去的書：刪雲端舊檔的留到下次（更新成新版的書，舊檔要
    // 等新檔與它的紀錄都寫上去才刪，不然另一台照刪除紀錄移出舊書、又沒有
    // 新檔可以加入）。分不出哪個刪除是哪本的舊檔，所以全部留著；上次同步的
    // 紀錄沒動，下次按的時候照樣排得出來。
    var uploadFailed = false;
    var progressSent = false;
    final stop = Completer<void>();
    final poll = cancelled == null
        ? null
        : Timer.periodic(_cancelPoll, (timer) {
            if (!cancelled()) return;
            timer.cancel();
            stop.complete();
          });
    try {
      for (final (index, task) in plan.tasks.indexed) {
        if (cancelled?.call() ?? false) {
          stopped = true;
          break;
        }
        if (task.action == LocalBookAction.deleteRemote && uploadFailed) {
          continue;
        }
        onProgress?.call((
          step: index + 1,
          total: plan.tasks.length,
          task: task,
        ));
        try {
          switch (task.action) {
            case LocalBookAction.upload:
              // 先確認原檔沒有超過上限，再記上次同步的基準：記了基準才失敗的
              // 話，之後這台移出書架，會被當成雲端有沒傳完的檔而寫刪除紀錄。
              await _ensureUploadFits(task);
              final recordedAt = await _upload(task, stop.future, () async {
                if (!progressSent) {
                  progressSent = true;
                  await _syncProgress?.call();
                }
                // 原檔傳上去、小紀錄還沒寫成時先記著：這台之後移出書架的話，
                // 下次按的時候照它刪掉雲端沒人記著的原檔。已經同步過的（本地
                // 漫畫補了幾話）留著上次的時間：傳不上去時雲端紀錄沒變，移出
                // 書架後才認得出是這台移出的，不會當成雲端有新的而下載回來。
                base.putIfAbsent(
                  task.fingerprint,
                  () => _entry(0, task.extension),
                );
                await _bases.write(kind, base);
              });
              base[task.fingerprint] = _entry(recordedAt, task.extension);
              uploaded.add(task.fingerprint);
            case LocalBookAction.download:
              await _download(task, stop.future);
              shelfChanged = true;
              // 本地漫畫兩邊互補時同一輪先上傳：雲端紀錄已經換成上傳寫的那一筆，
              // 留著它的時間。記回比對時的舊時間的話，之後在這台移出書架，下次
              // 會被當成雲端有新的而整本下載回來。
              if (!uploaded.contains(task.fingerprint)) {
                base[task.fingerprint] = _entry(
                  task.remoteTime,
                  task.extension,
                );
              }
            case LocalBookAction.removeHere:
              await _removeHere(task);
              shelfChanged = true;
              base.remove(task.fingerprint);
            case LocalBookAction.deleteRemote:
              await _deleteRemote(task);
              if (task.extension == comicExtension) {
                await _clearUnrecorded(task.fingerprint);
              }
              // 留著上次同步的紀錄：刪除紀錄被別台同時寫入蓋回去時，下次按
              // 的時候還認得出是這台移出的，再刪一次。只刪沒記著的那幾話的，
              // 雲端紀錄沒動，上次同步的紀錄也照舊。
              if (!task.unrecordedOnly) {
                base[task.fingerprint] = _entry(
                  task.remoteTime,
                  task.extension,
                );
              }
          }
          await _bases.write(kind, base);
          done++;
        } on SyncCancelled {
          stopped = true;
          break;
        } on SyncStoreException catch (error) {
          if (error.message.contains('太大')) {
            AppLog.w('同步本地書：${task.name} ${error.message}');
          }
          failures.add((task: task, reason: error.message));
          if (task.action == LocalBookAction.upload) uploadFailed = true;
          if (error.wholeSpace) break;
        } on LocalBookSyncException catch (error) {
          failures.add((task: task, reason: error.message));
          if (task.action == LocalBookAction.upload) uploadFailed = true;
        } catch (error, stackTrace) {
          AppLog.e(
            '同步本地書失敗：${task.name}',
            error: error,
            stackTrace: stackTrace,
          );
          failures.add((task: task, reason: _reasonOf(error)));
          if (task.action == LocalBookAction.upload) uploadFailed = true;
        }
      }
    } finally {
      poll?.cancel();
    }
    if (shelfChanged) AppEventBus().fire(AppEventBus.upBookshelf);
    return LocalBookSyncResult(
      done: done,
      failures: failures,
      cancelled: stopped,
    );
  }

  /// 傳原檔的途中多久看一次使用者按了取消沒有。
  static const Duration _cancelPoll = Duration(milliseconds: 200);

  static void _logDropped(int dropped) {
    if (dropped > 0) {
      AppLog.w('同步本地書略過 $dropped 筆指紋格式不對的紀錄');
    }
  }

  static String _reasonOf(Object error) => switch (error) {
    FileSystemException() => '這台手機讀寫檔案失敗',
    FormatException() => '同步空間裡的紀錄不是夜讀寫的',
    _ => '$error',
  };

  /// 上次同步的紀錄：雲端那筆的時間，與原檔的副檔名（雲端的紀錄不見了時，
  /// 靠它找到要刪的原檔）。
  static SyncBaseEntry _entry(int time, String extension) =>
      SyncBaseEntry(local: extension, remote: extension, time: time);

  /// 上傳前先看原檔大小（漫畫看每一話），超過就不記基準、不傳。原檔不見了
  /// 的不在這裡攔，交給 [_upload] 給「原檔不見了」的原因。
  Future<void> _ensureUploadFits(LocalBookTask task) async {
    final path = task.path;
    if (task.extension == comicExtension) {
      if (path == null || !await Directory(path).exists()) return;
      for (final chapter in task.chapters) {
        final chapterPath = LocalComicService.chapterPathIn(
          path,
          chapter.fingerprint,
        );
        if (chapterPath == null) continue;
        final file = File(chapterPath);
        if (!await file.exists()) continue;
        await _ensureFits(file, task);
      }
      return;
    }
    if (path == null || !await File(path).exists()) return;
    await _ensureFits(File(path), task);
  }

  /// 原檔（或漫畫的一話）超過這種格式的上限就不傳。
  static Future<void> _ensureFits(File file, LocalBookTask task) async {
    final limit = SyncLimits.originalBytesOf(task.extension);
    if (await file.length() <= limit) return;
    AppLog.w('同步本地書：原檔超過上限，沒有上傳：${task.name}');
    throw LocalBookSyncException(SyncLimits.uploadTooLargeMessage(limit));
  }

  /// 同步本地書放暫存檔的資料夾（TXT 上傳前壓縮好的檔、下載還沒加進書架的檔）。
  static Future<Directory> _tempDir() async {
    final dir = Directory(
      p.join(
        (await AppStoragePaths.temporaryDir()).path,
        TempFiles.localBookSync,
      ),
    );
    await dir.create(recursive: true);
    return dir;
  }

  /// 清掉上次同步做到一半被關掉（App 被殺、裝置重開）留下的暫存檔。
  static Future<void> _cleanStaleTemp() async {
    final temp = await AppStoragePaths.temporaryDir();
    if (await FileSystemEntity.isLink(temp.path)) {
      throw const FileSystemException('暫存資料夾不能使用捷徑');
    }
    for (final folder in const [TempFiles.localBookSync, TempFiles.comicSync]) {
      final dir = Directory(p.join(temp.path, folder));
      if (await FileSystemEntity.isLink(dir.path)) {
        throw const FileSystemException('同步資料夾不能使用捷徑');
      }
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } on FileSystemException catch (error) {
        AppLog.w('清理同步暫存資料夾失敗（$folder）：$error');
      }
    }
    // 以前直接下載到本地書資料夾，做到一半的檔留在那裡。只看最上層：漫畫
    // 資料夾裡的是匯入中的一話。
    final library = await AppStoragePaths.localBooksDir();
    try {
      if (await FileSystemEntity.isLink(library.path) ||
          !await library.exists()) {
        return;
      }
      await for (final entity in library.list(followLinks: false)) {
        final path = entity.path;
        if (entity is File &&
            (path.endsWith('.txt.part') || path.endsWith('.epub.part'))) {
          await entity.delete();
        }
      }
    } on FileSystemException catch (error) {
      AppLog.w('清理下載到一半的本地書失敗：$error');
    }
  }

  /// 上傳原檔與小紀錄，傳回小紀錄的時間。TXT 先在背景 isolate 壓縮成暫存
  /// 檔再傳，傳完（或失敗、取消）就刪；EPUB 直接傳原檔。都邊讀邊傳，不整個
  /// 讀進記憶體。
  Future<int> _upload(
    LocalBookTask task,
    Future<void> stop,
    Future<void> Function() begin,
  ) async {
    if (task.extension == comicExtension) {
      return _uploadComic(task, stop, begin);
    }
    final path = task.path;
    if (path == null || !await File(path).exists()) {
      throw const LocalBookSyncException('這台手機上的原檔不見了，重新匯入這本書再同步');
    }
    final time = _clock().millisecondsSinceEpoch;
    await _putRecord(
      task.fingerprint,
      SyncRecord(
        time: time,
        data: {
          'name': task.name,
          'author': task.author,
          'ext': task.extension,
          'size': task.size,
          'charset': ?task.charset,
        },
      ),
      beforeWrite: () async {
        await begin();
        final name = originalName(task.fingerprint, task.extension);
        if (task.extension == 'txt') {
          final packed = p.join(
            (await _tempDir()).path,
            'upload_${task.fingerprint}.txt.gz',
          );
          try {
            await _gzipOn(_run, path, packed);
            await _store.upload(name, packed, cancel: stop);
          } finally {
            await _deleteQuietly(packed);
          }
        } else {
          await _store.upload(name, path, cancel: stop);
        }
      },
    );
    return time;
  }

  /// 下載原檔、加進書架。邊收邊寫，都在同步自己的暫存資料夾：TXT 收好後在
  /// 背景 isolate 邊解壓邊寫，EPUB 直接收。核對過指紋才交給
  /// [LocalBookService.addToShelf] 選檔名、搬進本地書資料夾：下載要好幾分鐘，
  /// 途中讀者可能自己匯入同名的書。失敗時只刪暫存檔。
  Future<void> _download(LocalBookTask task, Future<void> stop) async {
    if (task.extension == comicExtension) return _downloadComic(task, stop);
    final txt = task.extension == 'txt';
    final original = p.join(
      (await _tempDir()).path,
      'download_${task.fingerprint}.${task.extension}',
    );
    final received = txt ? '$original.gz' : '$original.part';
    final limit = SyncLimits.originalBytesOf(task.extension);
    try {
      final found = await _store.download(
        originalName(task.fingerprint, task.extension),
        received,
        maxBytes: SyncLimits.downloadBytesOf(task.extension),
        tooLarge: SyncLimits.originalFileTooLargeMessage(limit),
        cancel: stop,
      );
      if (!found) {
        throw const LocalBookSyncException('雲端找不到這本的原檔，請在另一台再按一次「同步本地書」');
      }
      final unpacked = await _unpackOn(
        _run,
        received,
        task.extension,
        original,
        task.fingerprint,
        limit,
      );
      if (unpacked.tooLarge) {
        AppLog.w('同步本地書：原檔解開後超過上限，沒有下載：${task.name}');
        throw LocalBookSyncException(
          txt
              ? SyncLimits.decompressedTooLargeMessage(limit)
              : SyncLimits.originalFileTooLargeMessage(limit),
        );
      }
      if (!unpacked.ok) {
        throw const LocalBookSyncException('下載的原檔不完整，下次再試');
      }
      // 壓縮檔用不到了，先騰出空間。
      await _deleteQuietly(received);
      final book = await _books.addToShelf(
        original,
        bookDao: _bookDao,
        chapterDao: _chapterDao,
        fingerprint: task.fingerprint,
        name: task.name,
        author: task.author,
        charset: task.charset,
        libraryName: task.name,
      );
      if (book == null) {
        throw const LocalBookSyncException('這個檔讀不出書的內容');
      }
    } finally {
      await _deleteQuietly(received);
      // 書架上本來就有同一個檔（指紋相同）時沒有搬走。
      await _deleteQuietly(original);
    }
  }

  Future<void> _removeHere(LocalBookTask task) async {
    final storage = _storage ?? BookStorageService();
    for (final url in task.bookUrls) {
      final book = await _bookDao.getByUrl(url);
      if (book == null) continue;
      if (_isOpen(ProgressSync.keyOf(book)) ||
          _isOpen(ProgressSync.nameKeyOf(book))) {
        throw const LocalBookSyncException('這本書正開著，關掉後再按一次');
      }
      await storage.discardBook(book);
    }
  }

  /// 先刪原檔再把小紀錄記成刪除：小紀錄寫不進去時下次按會再刪一次（原檔
  /// 已經沒了也正常），不會留下沒人指著的原檔。
  Future<void> _deleteRemote(LocalBookTask task) async {
    Future<void> deleteOriginals() async {
      if (task.extension == comicExtension) {
        // 另一筆還記著的話不刪：同一本換過鍵時，舊鍵那筆的每一話新鍵也有。
        final file = await _store.read(fileName);
        final records = decodeLocalBookRecords(file?.content);
        _logDropped(records.dropped);
        final kept = <String>{
          for (final MapEntry(key: key, value: record)
              in records.records.entries)
            if (key != task.fingerprint && !record.deleted)
              for (final chapter in comicChaptersOf(record.data))
                chapter.fingerprint,
        };
        for (final chapter in task.chapters) {
          if (!isLocalBookFingerprint(chapter.fingerprint)) continue;
          if (kept.contains(chapter.fingerprint)) continue;
          await _store.delete(comicChapterName(chapter.fingerprint));
        }
      } else {
        await _store.delete(originalName(task.fingerprint, task.extension));
      }
    }

    if (task.unrecordedOnly) return deleteOriginals();
    await _putRecord(
      task.fingerprint,
      SyncRecord(
        time: _clock().millisecondsSinceEpoch,
        data: const {},
        deleted: true,
      ),
      beforeWrite: deleteOriginals,
    );
  }

  /// 本地漫畫：雲端還沒有的話一話一話傳上去，紀錄記成兩邊所有的話。
  Future<int> _uploadComic(
    LocalBookTask task,
    Future<void> stop,
    Future<void> Function() begin,
  ) async {
    final path = task.path;
    if (path == null || !await Directory(path).exists()) {
      throw const LocalBookSyncException('這台手機上的漫畫不見了，重新匯入再同步');
    }
    final chapters = [
      for (final chapter in task.chapters)
        if (isLocalBookFingerprint(chapter.fingerprint)) chapter,
    ];
    final file = await _store.read(fileName);
    final decoded = decodeLocalBookRecords(file?.content);
    _logDropped(decoded.dropped);
    final remote = decoded.records[task.fingerprint];
    final known = remote == null || remote.deleted
        ? const <ComicSyncChapter>[]
        : comicChaptersOf(remote.data);
    final uploaded = {for (final chapter in known) chapter.fingerprint};
    final toUpload = <String, File>{};
    var size = 0;
    for (final chapter in chapters) {
      final chapterPath = LocalComicService.chapterPathIn(
        path,
        chapter.fingerprint,
      );
      if (chapterPath == null) continue;
      final local = File(chapterPath);
      if (!await local.exists()) continue;
      size += await local.length();
      if (!uploaded.contains(chapter.fingerprint)) {
        toUpload[chapter.fingerprint] = local;
      }
    }
    final mine = {for (final chapter in chapters) chapter.fingerprint};
    final all = [
      ...chapters,
      for (final chapter in known)
        if (!mine.contains(chapter.fingerprint)) chapter,
    ];
    final time = _clock().millisecondsSinceEpoch;
    await _putRecord(
      task.fingerprint,
      SyncRecord(
        time: time,
        data: {
          'name': task.name,
          'author': task.author,
          'ext': comicExtension,
          'size': size,
          'chapters': [
            for (final chapter in all) [chapter.fingerprint, chapter.title],
          ],
        },
      ),
      initialFile: file,
      beforeWrite: () async {
        await begin();
        for (final MapEntry(key: fingerprint, value: local)
            in toUpload.entries) {
          // 先記下再傳：傳了、雲端紀錄卻沒寫成的話，還找得到這一話。
          await _noteUnrecorded(task, fingerprint);
          await _store.upload(
            comicChapterName(fingerprint),
            local.path,
            cancel: stop,
          );
        }
      },
    );
    await _clearUnrecorded(
      task.fingerprint,
      only: {for (final chapter in all) chapter.fingerprint},
    );
    return time;
  }

  /// 本地漫畫：這台還沒有的話下載下來，併進同一本（有共同的話就是同一本，
  /// 同匯入）；這台沒有這本就新加一本。
  Future<void> _downloadComic(LocalBookTask task, Future<void> stop) async {
    if (!isLocalBookFingerprint(task.fingerprint)) {
      throw const LocalBookSyncException('同步空間裡的紀錄格式不對');
    }
    // 這台檔案還在的話不再下載；還原備份帶回了目錄、沒帶回檔案的照樣抓。
    final have = <String>{};
    for (final book in await _bookDao.getInBookshelf()) {
      if (!book.isLocal || book.bookKind != BookSourceKind.comic) continue;
      for (final chapter in await _chapterDao.getByBook(book.bookUrl)) {
        final path = LocalComicService.chapterPathOf(book, chapter);
        if (path == null) continue;
        if (await File(path).exists()) have.add(chapter.url);
      }
    }
    final temp = await AppStoragePaths.temporaryDir();
    final staging = Directory(
      p.join(temp.path, TempFiles.comicSync, task.fingerprint),
    );
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    try {
      for (final (index, chapter) in task.chapters.indexed) {
        if (have.contains(chapter.fingerprint)) continue;
        // 檔名照原本的順序編號（章名可能重複），章名另外交給匯入。
        final target = File(
          p.join(staging.path, '${index.toString().padLeft(5, '0')}.cbz'),
        );
        final part = '${target.path}.part';
        final found = await _store.download(
          comicChapterName(chapter.fingerprint),
          part,
          maxBytes: SyncLimits.downloadBytesOf(comicExtension),
          tooLarge: SyncLimits.originalFileTooLargeMessage(
            SyncLimits.originalBytesOf(comicExtension),
          ),
          cancel: stop,
        );
        if (!found) {
          throw const LocalBookSyncException('雲端少了這本的幾話，請在另一台再按一次「同步本地書」');
        }
        await File(part).rename(target.path);
        if (await _comicFingerprintOn(_run, target.path) !=
            chapter.fingerprint) {
          throw const LocalBookSyncException('下載的漫畫不完整，下次再試');
        }
      }
      if (await staging.list().isEmpty) return;
      final book =
          await LocalComicService(
            bookDao: _bookDao,
            chapterDao: _chapterDao,
            run: _run,
          ).importPath(
            staging.path,
            name: task.name,
            fingerprint: task.fingerprint,
            related: {for (final chapter in task.chapters) chapter.fingerprint},
            titles: {
              for (final chapter in task.chapters)
                chapter.fingerprint: chapter.title,
            },
          );
      if (book == null) throw const LocalBookSyncException('這本漫畫讀不出圖');
    } finally {
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }

  /// 改雲端小紀錄裡的一筆：讀、改、寫回；被別台搶先就重讀再改。一直被搶先
  /// 就算這本失敗、下次再做，不比版本直接寫：那會蓋掉別台剛寫的刪除紀錄，
  /// 而刪除的那台已經不再有那本書，補不回來。
  Future<void> _putRecord(
    String fingerprint,
    SyncRecord record, {
    required Future<void> Function() beforeWrite,
    SyncFile? initialFile,
  }) async {
    // 先確認合併後的清單能讀回，才傳原檔、記下基準或刪檔。遇到版本衝突
    // 只重算清單，不重做原檔操作。沒有版本的空間，傳完再取一次最新清單。
    var file = initialFile ?? await _store.read(fileName);
    Future<String> merged() => _putRecordOn(
      _run,
      file?.content,
      fingerprint,
      record,
      _store.maxDataFileBytes,
    );
    var content = await merged();
    await beforeWrite();
    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      if (attempt > 1 || (file != null && file.version == null)) {
        file = await _store.read(fileName);
        content = await merged();
      }
      try {
        await _store.write(
          fileName,
          content,
          ifVersion: file?.version,
          ifAbsent: file == null,
        );
        return;
      } on SyncConflict {
        continue;
      }
    }
    throw const SyncStoreException.file('另一台手機同時在同步本地書，稍後再按一次');
  }

  static Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } on FileSystemException catch (error) {
      AppLog.e('刪除同步本地書的暫存檔失敗', error: error);
    }
  }
}

/// 書架上的一本本地書（同一個原檔加了兩次的話，兩本都在 [bookUrls]）。
class LocalShelfBook {
  const LocalShelfBook({
    required this.name,
    required this.author,
    required this.extension,
    required this.size,
    required this.addedTime,
    required this.path,
    required this.bookUrls,
    this.hasFile = true,
    this.othersMissingFile = false,
    this.chapters = const [],
    this.charset,
  });

  final String name;
  final String author;
  final String extension;
  final int size;

  /// TXT 的編碼（另台手動選的，或自動偵測的）。EPUB 與本地漫畫是 null。
  final String? charset;

  /// 原檔還在這台手機上（例如還原備份帶回了書，原檔沒帶回來）。
  final bool hasFile;

  /// 同一個檔的另一筆書原檔不在這台：雲端有就下載補回那一筆。
  final bool othersMissingFile;

  /// 加進書架的時間；和雲端的刪除紀錄比新舊用。
  final int addedTime;
  final String path;
  final List<String> bookUrls;

  /// 本地漫畫的每一話；其他本地書是空的。
  final List<ComicSyncChapter> chapters;

  /// 同一個檔的好幾筆書（照書架順序，最近讀的在前）併成一組：加進書架的
  /// 時間取最晚的那筆（比雲端刪除晚重新加入的不跟著移出）；原檔與大小取
  /// 原檔還在的那筆（上傳用得到的那份），其他筆缺原檔的照樣下載補回。
  /// 本地漫畫的每一話各在自己的資料夾，取書架順序第一筆。
  static LocalShelfBook merge(List<LocalShelfBook> books) {
    final file = books.first.extension == LocalBookSync.comicExtension
        ? books.first
        : books.firstWhere((book) => book.hasFile, orElse: () => books.first);
    return LocalShelfBook(
      name: file.name,
      author: file.author,
      extension: file.extension,
      size: file.size,
      addedTime: books.map((book) => book.addedTime).reduce(max),
      path: file.path,
      bookUrls: [for (final book in books) ...book.bookUrls],
      hasFile: file.hasFile,
      othersMissingFile: books.any((book) => !book.hasFile),
      chapters: file.chapters,
      charset:
          file.charset ??
          books.map((book) => book.charset).nonNulls.firstOrNull,
    );
  }
}

/// 每個原檔指紋，這台（[local]）、雲端（[remote]）與上次同步時（[base]）
/// 比出要做的事。純計算，在背景 isolate 跑。
///
/// - 兩邊都有：不用做事，記成同步過；這台的原檔不見了的話下載補回。
/// - 只有這台有：雲端從沒有過就上傳；雲端記著刪除時，刪除比這台加進書架
///   晚就跟著移出，否則這台是之後才重新加的，再上傳。
/// - 只有雲端有：上次同步之後雲端那筆沒變，是這台移出了，刪掉雲端的；
///   否則下載。
/// - 兩邊都沒有、上次同步時有：原檔傳上去了、小紀錄沒寫成，這台又移出了，
///   刪掉雲端沒人記著的原檔。
LocalBookSyncPlan planLocalBookSync({
  required Map<String, LocalShelfBook> local,
  required Map<String, SyncRecord> remote,
  required Map<String, SyncBaseEntry> base,
  Map<String, UnrecordedChapters> unrecorded = const {},
}) {
  final tasks = <LocalBookTask>[];
  final settled = <String, SyncBaseEntry>{};
  for (final print in {
    ...local.keys,
    ...remote.keys,
    ...base.keys,
    ...unrecorded.keys,
  }) {
    final mine = local[print];
    final theirs = remote[print];
    final last = base[print];
    final alive = theirs != null && !theirs.deleted;
    if (mine != null) {
      if (alive &&
          mine.hasFile &&
          mine.extension == LocalBookSync.comicExtension) {
        // 本地漫畫兩邊都有：這台多的話上傳、雲端多的話下載，一樣就算同步過。
        final remotePrints = {
          for (final c in comicChaptersOf(theirs.data)) c.fingerprint,
        };
        final localPrints = {for (final c in mine.chapters) c.fingerprint};
        final uploads = !remotePrints.containsAll(localPrints);
        final downloads = !localPrints.containsAll(remotePrints);
        if (!uploads && !downloads) {
          settled[print] = LocalBookSync._entry(theirs.time, mine.extension);
          continue;
        }
        if (uploads) tasks.add(_localTask(LocalBookAction.upload, print, mine));
        if (downloads) {
          tasks.add(_remoteTask(LocalBookAction.download, print, theirs));
        }
        continue;
      }
      if (alive && mine.hasFile && !mine.othersMissingFile) {
        // 兩台都有同一個檔：編碼不同也不動這台的目錄。兩邊都沒有「改編碼
        // 的時間」，分不出誰先改的，自動重分章會蓋掉正在讀的進度；要換成
        // 另一種編碼，在這台的閱讀器「更多 → 設定編碼」自己換。
        settled[print] = LocalBookSync._entry(theirs.time, mine.extension);
        continue;
      }
      if (alive) {
        tasks.add(_remoteTask(LocalBookAction.download, print, theirs));
        continue;
      }
      final removedThere = theirs != null && theirs.time >= mine.addedTime;
      tasks.add(
        _localTask(
          removedThere ? LocalBookAction.removeHere : LocalBookAction.upload,
          print,
          mine,
        ),
      );
      continue;
    }
    // 這台傳上去、沒寫進雲端紀錄的話（本地漫畫上傳到一半失敗）。
    final strayBook = unrecorded[print];
    final stray = [
      for (final chapter in strayBook?.chapters ?? const <String>[])
        (fingerprint: chapter, title: ''),
    ];
    if (alive) {
      final removedHere = last != null && last.time == theirs.time;
      final task = _remoteTask(
        removedHere ? LocalBookAction.deleteRemote : LocalBookAction.download,
        print,
        theirs,
      );
      tasks.add(
        removedHere && stray.isNotEmpty
            ? LocalBookTask(
                action: task.action,
                fingerprint: print,
                name: task.name,
                author: task.author,
                extension: task.extension,
                size: task.size,
                remoteTime: task.remoteTime,
                chapters: [...task.chapters, ...stray],
              )
            : task,
      );
      continue;
    }
    if (stray.isNotEmpty) {
      tasks.add(
        LocalBookTask(
          action: LocalBookAction.deleteRemote,
          fingerprint: print,
          name: strayBook!.name,
          author: strayBook.author,
          extension: LocalBookSync.comicExtension,
          size: 0,
          chapters: stray,
          unrecordedOnly: true,
        ),
      );
      continue;
    }
    // 本地漫畫不知道傳了哪幾話，沒人記著的章檔留在雲端。
    if (theirs == null &&
        last != null &&
        isSupportedLocalBookExtension(last.local)) {
      tasks.add(
        LocalBookTask(
          action: LocalBookAction.deleteRemote,
          fingerprint: print,
          name: '沒傳完的原檔',
          author: '',
          extension: last.local,
          size: 0,
        ),
      );
    }
  }
  tasks.removeWhere(
    (task) =>
        !isSupportedLocalBookExtension(task.extension) &&
        task.extension != LocalBookSync.comicExtension,
  );
  // 先做這台書架上的事（快），再傳檔；同一種裡照書名排，進度框看得出順序。
  tasks.sort((a, b) {
    final order = a.action.index.compareTo(b.action.index);
    return order != 0 ? order : a.name.compareTo(b.name);
  });
  return LocalBookSyncPlan(tasks: tasks, settled: settled);
}

/// 本地漫畫的鍵怎麼和雲端對上（ADR 0052：有共同的一話就是同一本）。書的
/// 鍵起初是匯入時第一話的章指紋，兩台從不同話開始匯入、或一台之後補了更
/// 前面的話，同一本就會記在不同的鍵；不統一的話進度對不上，這台還會把
/// 另一台那筆當成這台移出的刪掉。
///
/// 這台每一本本地漫畫，和雲端記著、沒刪掉、有共同一話的其他紀錄，統一成
/// 其中最小的鍵（這台自己那筆也在雲端時一起比）；要改鍵的傳回「舊鍵 →
/// 新鍵」。每台都照同一個規則，最後都落在同一個鍵；舊鍵那筆由記著它的
/// 那台照「這台移出了」刪掉，共用的章檔留著（[LocalBookSync._deleteRemote]）。
Map<String, String> adoptComicKeys({
  required Map<String, LocalShelfBook> local,
  required Map<String, SyncRecord> remote,
}) {
  final adopted = <String, String>{};
  for (final MapEntry(key: print, value: mine) in local.entries) {
    if (mine.extension != LocalBookSync.comicExtension) continue;
    final prints = {for (final c in mine.chapters) c.fingerprint};
    String? best = remote[print]?.deleted == false ? print : null;
    for (final MapEntry(:key, :value) in remote.entries) {
      if (key == print || value.deleted) continue;
      if (value.data['ext'] != LocalBookSync.comicExtension) continue;
      if (!comicChaptersOf(value.data)
          .any((c) => prints.contains(c.fingerprint))) {
        continue;
      }
      if (best == null || key.compareTo(best) < 0) best = key;
    }
    if (best != null && best != print && !local.containsKey(best)) {
      adopted[print] = best;
    }
  }
  return adopted;
}

/// 照這台書架上的那本（[mine]）上傳或移出。
LocalBookTask _localTask(
  LocalBookAction action,
  String fingerprint,
  LocalShelfBook mine,
) => LocalBookTask(
  action: action,
  fingerprint: fingerprint,
  name: mine.name,
  author: mine.author,
  extension: mine.extension,
  size: mine.size,
  path: mine.path,
  bookUrls: mine.bookUrls,
  chapters: mine.chapters,
  charset: mine.charset,
);

/// 雲端紀錄裡記著的本地漫畫的每一話（`chapters`：`[[章指紋, 章名], …]`）。
List<ComicSyncChapter> comicChaptersOf(Map<String, Object?> data) {
  final raw = data['chapters'];
  if (raw is! List) return const [];
  return [
    for (final entry in raw)
      if (entry is List &&
          entry.length >= 2 &&
          entry[0] is String &&
          entry[1] is String)
        (fingerprint: entry[0] as String, title: entry[1] as String),
  ];
}

/// 照雲端那筆紀錄（[record]）下載或刪掉雲端的一本。
LocalBookTask _remoteTask(
  LocalBookAction action,
  String fingerprint,
  SyncRecord record,
) {
  final data = record.data;
  String text(String field) =>
      data[field] is String ? data[field] as String : '';
  return LocalBookTask(
    action: action,
    fingerprint: fingerprint,
    name: text('name'),
    author: text('author'),
    extension: text('ext'),
    size: data['size'] is int ? data['size'] as int : 0,
    remoteTime: record.time,
    chapters: comicChaptersOf(data),
    charset: data['charset'] is String ? data['charset'] as String : null,
  );
}

// 下面幾個在背景 isolate 跑：解析與比對小紀錄、壓縮與解開原檔。閉包在頂層
// 函式裡建立，只捕捉參數。

/// 雲端小紀錄解出來的每一筆（書指紋 → 紀錄）與丟掉的筆數。
typedef LocalBookRecords = ({Map<String, SyncRecord> records, int dropped});

/// 解開雲端小紀錄（[content]，還沒有是 null）：書的指紋或任何一話的指紋不是
/// SHA-256 的小寫十六進位時整筆丟掉，不是只丟那一話。這些指紋會變成同步空間
/// 裡的檔名。解析本身不呼叫 AppLog：略過的筆數交給呼叫端記。
LocalBookRecords decodeLocalBookRecords(String? content) {
  if (content == null) return (records: const {}, dropped: 0);
  final records = <String, SyncRecord>{};
  var dropped = 0;
  for (final MapEntry(:key, :value) in SyncDocument.decode(
    content,
  ).records.entries) {
    if (!isLocalBookFingerprint(key) ||
        comicChaptersOf(value.data)
            .any((chapter) => !isLocalBookFingerprint(chapter.fingerprint))) {
      dropped++;
      continue;
    }
    records[key] = value;
  }
  return (records: records, dropped: dropped);
}

Future<LocalBookRecords> _readRecordsOn(
  LocalBookWorkRunner run,
  String? content,
) => run(() => decodeLocalBookRecords(content));

Future<LocalBookSyncPlan> _planOn(
  LocalBookWorkRunner run,
  Map<String, SyncRecord> remote,
  Map<String, LocalShelfBook> local,
  Map<String, SyncBaseEntry> base,
  Map<String, UnrecordedChapters> unrecorded,
) => run(
  () => planLocalBookSync(
    local: local,
    remote: remote,
    base: base,
    unrecorded: unrecorded,
  ),
);

Future<Map<String, String>> _adoptionsOn(
  LocalBookWorkRunner run,
  Map<String, SyncRecord> remote,
  Map<String, LocalShelfBook> local,
) => run(() => adoptComicKeys(local: local, remote: remote));

/// 雲端小紀錄（[content]，還沒有是 null）改了 [fingerprint] 那一筆之後的
/// 整份內容。
Future<String> _putRecordOn(
  LocalBookWorkRunner run,
  String? content,
  String fingerprint,
  SyncRecord record,
  int limit,
) => run(() {
  final merged = SyncDocument({
    if (content != null) ...SyncDocument.decode(content).records,
    fingerprint: record,
  }).encode();
  SyncLimits.checkDataFile(merged, limit);
  return merged;
});

/// 把原檔壓縮成要上傳的暫存檔。
Future<void> _gzipOn(LocalBookWorkRunner run, String path, String target) =>
    run(() => gzipLocalBookOriginal(path, target));

Future<({bool ok, bool tooLarge})> _unpackOn(
  LocalBookWorkRunner run,
  String source,
  String ext,
  String path,
  String fingerprint,
  int maxBytes,
) => run(
  () => unpackLocalBookOriginal(
    source,
    ext,
    path,
    fingerprint,
    maxBytes: maxBytes,
  ),
);

Future<String> _comicFingerprintOn(LocalBookWorkRunner run, String path) =>
    run(() => LocalComicLibrary.fingerprintOf(path));

/// 把 [path] 的原檔壓縮成 gzip 寫到 [target]，準備上傳；邊讀邊寫。
Future<void> gzipLocalBookOriginal(String path, String target) =>
    File(path)
        .openRead()
        .transform(gzip.encoder)
        .pipe(File(target).openWrite());

/// 把下載的原檔（[source]）寫到 [path]：TXT 邊解壓邊寫，解開後超過
/// [maxBytes] 就停；EPUB 超過 [maxBytes] 就不用。再核對指紋是
/// [fingerprint]，對不上（傳到一半斷了、檔被改過）就不寫。傳回寫成了沒有，
/// 與是不是超過上限（呼叫端要給不同的原因）。沒寫成時不留下半個檔；
/// [source] 由呼叫端刪。
Future<({bool ok, bool tooLarge})> unpackLocalBookOriginal(
  String source,
  String ext,
  String path,
  String fingerprint, {
  required int maxBytes,
}) async {
  final temp = File('$path.part');
  var renamed = false;
  try {
    if (ext == 'txt') {
      final out = await temp.open(mode: FileMode.write);
      try {
        var written = 0;
        await for (final chunk in File(
          source,
        ).openRead().transform(gzip.decoder)) {
          written += chunk.length;
          if (written > maxBytes) return (ok: false, tooLarge: true);
          await out.writeFrom(chunk);
        }
        await out.flush();
      } finally {
        await out.close();
      }
    } else {
      if (await File(source).length() > maxBytes) {
        return (ok: false, tooLarge: true);
      }
      if (source != temp.path) await File(source).rename(temp.path);
    }
    if (await fingerprintOfFile(temp.path) != fingerprint) {
      return (ok: false, tooLarge: false);
    }
    await temp.rename(path);
    renamed = true;
    return (ok: true, tooLarge: false);
  } on FormatException {
    return (ok: false, tooLarge: false);
  } finally {
    if (!renamed && await temp.exists()) await temp.delete();
  }
}
