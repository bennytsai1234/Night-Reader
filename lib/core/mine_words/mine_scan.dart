import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/services.dart' show rootBundle;
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/epub_parser.dart';
import 'package:night_reader/core/local_book/local_book_fingerprint.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/utils/illustration_markers.dart';
import 'package:path/path.dart' as p;

import 'mine_words.dart';

/// 章號照當前目錄，分卷不算一章。只把顯示需要的數字交回畫面。
typedef MineResult = ({int scanned, int total, String chapters});

/// 讀過的章（鍵是章節網址）：讀的是哪一份（本地書是原檔裡的起點，存著的正文
/// 是 null，[size] 是位元組數）、有沒有命中；沒有字可比對的 [hit] 是 null。
/// [version] 是本頁最後核對好的本地文字版本。所有直接讀檔的章共用同一份。
typedef MineSeen =
    Map<String, ({int? start, int size, String? version, bool? hit})>;

/// 一次掃雷。整本目錄、分批取正文、讀本地書、轉字與快取都在同一個背景
/// isolate；主 isolate 只提供平台路徑、字典原文及取消訊號。
class MineScan {
  MineScan(
    this.db, {
    this.seen = const {},
    this.settled = const Duration(seconds: 2),
  });

  final AppDatabase db;

  /// 本地書的檔案多久沒動過，才相信它的時間分得出下一次改動（[_LocalText]）。
  final Duration settled;

  /// 上一輪讀過的章，掃完換成這一輪的。帶著它再掃只讀新增、換過的章，下載中
  /// 不必每次重讀整本；空的就照正文逐章核對。
  MineSeen seen;
  bool _cancelled = false;
  SendPort? _stop;

  Stream<void> get changes => db
      .tableUpdates(
        TableUpdateQuery.onAllTables([db.chapters, db.readerChapterContents]),
      )
      .map((_) {});

  void cancel() {
    _cancelled = true;
    _stop?.send(null);
  }

  Future<MineResult?> run(Book book, List<String> words) async {
    if (_cancelled || words.isEmpty || book.bookKind != BookSourceKind.novel) {
      return null;
    }
    final snapshot = book.copyWith();
    final roots = await AppStoragePaths.roots();
    final dictionaries = await Future.wait(
      ChineseUtils.dictionaryAssetPaths.map(rootBundle.loadString),
    );
    if (_cancelled) return null;
    final control = ReceivePort()
      ..listen((port) {
        _stop = port as SendPort;
        if (_cancelled) cancel();
      });
    try {
      final result = await _run(
        db,
        snapshot,
        words,
        seen,
        settled,
        roots,
        dictionaries,
        control.sendPort,
      );
      if (_cancelled || result == null) return null;
      seen = result.seen;
      return result.result;
    } finally {
      control.close();
      _stop = null;
    }
  }

  static Future<({MineResult result, MineSeen seen})?> _run(
    AppDatabase db,
    Book book,
    List<String> words,
    MineSeen seen,
    Duration settled,
    StorageRoots roots,
    List<String> dictionaries,
    SendPort control,
  ) => db.computeWithDatabase(
    connect: AppDatabase.connected,
    computation: (database) async {
      final worker = _Worker(database, book, words, settled, roots.temporary);
      final stop = ReceivePort()..listen((_) => worker.cancelled = true);
      control.send(stop.sendPort);
      try {
        AppStoragePaths.useRoots(roots);
        // 沒有要讀的章就用不到，不先解析字典。
        Set<String> terms() {
          ChineseUtils.initializeFromDictionaryData(dictionaries);
          return words.map((w) => MineWords.normalize(w.trim())).toSet();
        }

        return await worker.scan(terms, seen);
      } finally {
        stop.close();
      }
    },
  );
}

/// 本地書現在讀的是哪一份文字。[version] 相同時，同一段範圍的字一定一樣，
/// 證據不夠時是 null，照正文逐章核對；[state] 只用來發現掃到一半換了檔。
typedef _LocalText = ({String state, String? version});

/// 掃到一半本地書換了檔，新舊兩份的章拼不起來。
class _BookFileChanged implements Exception {
  const _BookFileChanged();
}

class _Worker {
  _Worker(this.db, this.book, this.words, this.settled, this.temporary);
  final AppDatabase db;
  final Book book;
  final List<String> words;
  final Duration settled;
  final String temporary;
  bool cancelled = false;

  /// 沒有可讀的文字時是 null；缺少 EPUB 的文字副本時不在掃描途中重新轉檔。
  Future<_LocalText?> _localText() async {
    if (!book.isLocal) return null;
    final path = LocalBookService.filePathOf(book);
    if (!await File(path).exists()) return null;
    final isEpub = localBookExtensionFromPath(path) == 'epub';
    final text = isEpub ? await LocalBookService.epubTextPath(book) : path;
    final now = DateTime.now();
    final stat = await File(text).stat();
    if (stat.type != FileSystemEntityType.file) return null;
    final state = jsonEncode([
      stat.size,
      stat.modified.microsecondsSinceEpoch,
      stat.changed.microsecondsSinceEpoch,
    ]);
    final fingerprint = book.fileFingerprint;
    // 大小和修改時間都能還原成舊的，狀態變更時間不行，只有系統會寫。剛動過的
    // 檔可能在同一個時間刻度裡再改一次，先不信；Windows 的這一欄是建立時間。
    final trusted =
        !Platform.isWindows &&
        fingerprint != null &&
        isLocalBookFingerprint(fingerprint) &&
        stat.changed.isBefore(now.subtract(settled)) &&
        // 轉法換過、還沒重轉的 EPUB，章節範圍不一定對得上這份文字。
        (!isEpub || EpubParser.readChapters(text) != null);
    return (
      state: state,
      version: trusted
          ? jsonEncode([
              fingerprint,
              book.charset,
              if (isEpub) EpubParser.textVersion,
              state,
            ])
          : null,
    );
  }

  /// 掃到一半換了檔就放棄那一輪，從頭照新的檔再掃；一直在換時當成掃描失敗。
  Future<({MineResult result, MineSeen seen})?> scan(
    Set<String> Function() readTerms,
    MineSeen previous,
  ) async {
    // [readTerms] 才載入字典，要在轉正文的寫法之前。
    late final matcher = MineWords.matcher(readTerms());
    bool matches(String body) {
      final found = matcher;
      return found(MineWords.normalize(body));
    }

    for (var round = 0; ; round++) {
      try {
        return await _scan(matches, round == 0 ? previous : const {});
      } on _BookFileChanged {
        if (round == 2) rethrow;
      } finally {
        // 這一輪的讀取檔只屬於這個背景工作。下輪同一路徑可能已指向新檔。
        if (book.isLocal) await LocalBookService().closeOpenFile();
      }
    }
  }

  Future<({MineResult result, MineSeen seen})?> _scan(
    bool Function(String body) matches,
    MineSeen previous,
  ) async {
    if (cancelled) return null;
    // 先認檔案再讀目錄，掃完再認一次。
    final localText = await _localText();
    final toc = await db.chapterDao.getByBook(book.bookUrl);
    final chapters = toc.where((c) => !c.isVolume).toList();
    final contents = db.readerChapterContentDao;
    // 只讀現有的正文。下載失敗的錯誤文字、其他書源及目錄已移除的章均不算。
    final stored = await contents.getStoredContentBytes(
      origin: book.origin,
      bookUrl: book.bookUrl,
    );
    // 每一章現在讀得到的是哪一份：存著的正文優先，本地書沒存的照原檔的範圍。
    final pending = <String, (BookChapter, {int? start, int size})>{};
    final MineSeen seen = {};
    // 剛匯入時版本可能還不可信。穩定後第一次補掃才拿得到的版本也要
    // 留在這一頁，否則別本書每次寫入都會再讀這本書的整份檔案。
    final version = localText?.version == null
        ? null
        : _Cache._digest(jsonEncode([localText!.version, words]));
    for (final chapter in chapters.where(chapterIsDownloadable)) {
      final (int? start, int size) = switch ((
        stored[chapter.url],
        chapter.start,
        chapter.end,
      )) {
        (final size?, _, _) => (null, size),
        (_, final start?, final end?) when localText != null => (
          start,
          end - start,
        ),
        _ => (null, -1),
      };
      if (size < 0) continue;
      final old = previous[chapter.url];
      // 另存的正文仍照同頁長度補讀。直接讀檔須另外核對版本與章節起點。
      if (old != null &&
          old.start == start &&
          old.size == size &&
          (start == null || (version != null && old.version == version))) {
        seen[chapter.url] = old;
      } else {
        pending[chapter.url] = (chapter, start: start, size: size);
      }
    }

    late final cache = _Cache(temporary, book, words, localText?.version);
    // 本地書的文字沒換過，上次掃過的範圍照用，不重讀整本。
    if (localText?.version != null) {
      pending.removeWhere((url, chapter) {
        final (_, :start, :size) = chapter;
        if (start == null) return false;
        final known = cache.placed(start, size);
        if (known == null) return false;
        seen[url] = (
          start: start,
          size: size,
          version: version,
          hit: known.hit,
        );
        return true;
      });
    }
    void check(String url, String raw) {
      final (_, :start, :size) = pending[url]!;
      final body = IllustrationMarkers.strip(raw).trim();
      bool found() => matches(body);
      final bool? hit;
      if (start != null && localText?.version != null) {
        hit = body.isEmpty ? null : found();
        cache.place(start, size, hit);
      } else {
        hit = body.isEmpty ? null : cache.match(body, found);
      }
      seen[url] = (
        start: start,
        size: size,
        version: start == null ? null : version,
        hit: hit,
      );
    }

    if (previous.isEmpty) {
      await for (final batch in contents.readyBatches({
        book.bookUrl: book.origin,
      }, batchBytes: 1024 * 1024)) {
        for (final (i, entry) in batch.indexed) {
          if (i % 16 == 0) await Future<void>.delayed(Duration.zero);
          if (cancelled) return null;
          if (pending.containsKey(entry.chapterUrl)) {
            check(entry.chapterUrl, entry.content ?? '');
          }
        }
      }
    } else {
      for (final (chapter, :start, size: _) in pending.values) {
        if (cancelled) return null;
        if (start != null) continue;
        final entry = await contents.getEntry(
          contentKey: ReaderChapterContentStore.contentKeyFor(
            book: book,
            chapter: chapter,
          ),
        );
        if (entry != null && entry.isReady) {
          check(chapter.url, entry.content ?? '');
        }
      }
    }
    // TXT、EPUB 匯入時只存每章的起訖位置，沒開過的章也可直接從原檔讀。
    for (final (chapter, :start, size: _) in pending.values) {
      if (cancelled) return null;
      if (start == null) continue;
      try {
        check(chapter.url, await LocalBookService().getContent(book, chapter));
      } on LocalBookContentException {
        // 匯入的檔案可能已經不在，保留其他確實讀到的章。
      } on FileSystemException {
        // 讀取途中檔案移走。
      }
    }
    if (cancelled) return null;
    final current = await _localText();
    if (current?.state != localText?.state ||
        (localText?.version != null &&
            current?.version != localText?.version)) {
      throw const _BookFileChanged();
    }
    // 補讀的只記在這一頁，下次開詳情核對整本時再寫。
    if (previous.isEmpty && seen.isNotEmpty) cache.save();
    final hits = [
      for (final (i, chapter) in chapters.indexed)
        if (seen[chapter.url]?.hit ?? false) i + 1,
    ];
    final ranges = <String>[];
    for (var i = 0; i < hits.length; i++) {
      final first = hits[i];
      while (i + 1 < hits.length && hits[i + 1] == hits[i] + 1) {
        i++;
      }
      ranges.add(first == hits[i] ? '$first' : '$first–${hits[i]}');
    }
    return (
      result: (
        scanned: seen.values.where((c) => c.hit != null).length,
        total: chapters.length,
        chapters: ranges.join('、'),
      ),
      seen: seen,
    );
  }
}

/// 每本書一份可丟棄的快取，只存指紋與命中與否。存著的正文用內容核對，連同
/// 一毫秒重抓、長度一樣的修訂都能辨別；本地書有可信的版本（[_LocalText]）時
/// 用版本與範圍核對，沒換過就不必讀。章號永遠由這次的目錄決定。
class _Cache {
  _Cache(String root, Book book, List<String> words, String? localVersion)
    : file = File(
        p.join(
          root,
          'mine_words',
          _digest(jsonEncode([book.origin, book.bookUrl])),
        ),
      ),
      signature = _digest(
        jsonEncode([
          MineWords.version,
          {for (final word in words) word.trim()}.toList()..sort(),
        ]),
      ),
      _local = localVersion == null ? null : _digest(localVersion) {
    try {
      final stored = jsonDecode(file.readAsStringSync());
      if (stored is Map &&
          stored['words'] == signature &&
          stored['results'] is Map<Object?, Object?>) {
        _previous = stored['results'] as Map<Object?, Object?>;
      }
    } on FileSystemException {
      // 第一次或系統已清掉暫存。
    } on FormatException {
      // 中斷的寫入，由這一次重算。
    }
  }

  final File file;

  /// 雷點清單，加上比對時的字典與寫法版本。
  final String signature;

  /// 本地書這一份文字的指紋。
  final String? _local;
  Map<Object?, Object?> _previous = const {};
  final _current = <String, bool?>{};
  bool _changed = false;

  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  String _keyOf(int start, int size) => '$_local:$start+$size';

  /// 本地書這一段上次的結果；[hit] 是 null 表示沒有字可比對。沒掃過、存的
  /// 東西不對時傳回 null。
  ({bool? hit})? placed(int start, int size) {
    final key = _keyOf(start, size);
    final value = _previous[key];
    if (value is! bool && (value != null || !_previous.containsKey(key))) {
      return null;
    }
    return (hit: _current[key] = value as bool?);
  }

  void place(int start, int size, bool? hit) {
    _changed = true;
    _current[_keyOf(start, size)] = hit;
  }

  bool match(String body, bool Function() found) {
    final key = _digest(body);
    final cached = _previous[key] ?? _current[key];
    if (cached is bool) return _current[key] = cached;
    _changed = true;
    return _current[key] = found();
  }

  void save() {
    if (!_changed && _current.length == _previous.length) return;
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({'words': signature, 'results': _current}),
      );
    } on FileSystemException {
      // 暫存寫不下仍可顯示本次的結果。
    }
  }
}
