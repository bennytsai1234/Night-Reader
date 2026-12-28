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
typedef MineSeen = Map<String, ({int? start, int size, bool? hit})>;

/// 一次掃雷。整本目錄、分批取正文、讀本地書、轉字與快取都在同一個背景
/// isolate；主 isolate 只提供平台路徑、字典原文及取消訊號。
class MineScan {
  MineScan(this.db, {this.seen = const {}});

  final AppDatabase db;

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
    StorageRoots roots,
    List<String> dictionaries,
    SendPort control,
  ) => db.computeWithDatabase(
    connect: AppDatabase.connected,
    computation: (database) async {
      final worker = _Worker(database, book);
      final stop = ReceivePort()..listen((_) => worker.cancelled = true);
      control.send(stop.sendPort);
      try {
        AppStoragePaths.useRoots(roots);
        // 沒有要讀的章就用不到，不先解析字典。
        Set<String> terms() {
          ChineseUtils.initializeFromDictionaryData(dictionaries);
          return words.map((w) => MineWords.normalize(w.trim())).toSet();
        }

        return await worker.scan(terms, seen, roots.temporary);
      } finally {
        stop.close();
      }
    },
  );
}

class _Worker {
  _Worker(this.db, this.book);
  final AppDatabase db;
  final Book book;
  bool cancelled = false;

  // 缺少 EPUB 的文字副本時不在掃描途中重新轉檔。
  Future<bool> _hasLocalText() async {
    final path = LocalBookService.filePathOf(book);
    if (!await File(path).exists()) return false;
    if (localBookExtensionFromPath(path) != 'epub') return true;
    return File(await LocalBookService.epubTextPath(book)).exists();
  }

  Future<({MineResult result, MineSeen seen})?> scan(
    Set<String> Function() readTerms,
    MineSeen previous,
    String temporary,
  ) async {
    if (cancelled) return null;
    final toc = await db.chapterDao.getByBook(book.bookUrl);
    final chapters = toc.where((c) => !c.isVolume).toList();
    final contents = db.readerChapterContentDao;
    // 只讀現有的正文。下載失敗的錯誤文字、其他書源及目錄已移除的章均不算。
    final stored = await contents.getStoredContentBytes(
      origin: book.origin,
      bookUrl: book.bookUrl,
    );
    final localText = book.isLocal && await _hasLocalText();
    // 每一章現在讀得到的是哪一份：存著的正文優先，本地書沒存的照原檔的範圍。
    final pending = <String, (BookChapter, {int? start, int size})>{};
    final seen = <String, ({int? start, int size, bool? hit})>{};
    for (final chapter in chapters.where(chapterIsDownloadable)) {
      final (int? start, int size) = switch ((
        stored[chapter.url],
        chapter.start,
        chapter.end,
      )) {
        (final size?, _, _) => (null, size),
        (_, final start?, final end?) when localText => (start, end - start),
        _ => (null, -1),
      };
      if (size < 0) continue;
      final old = previous[chapter.url];
      if (old != null && old.start == start && old.size == size) {
        seen[chapter.url] = old;
      } else {
        pending[chapter.url] = (chapter, start: start, size: size);
      }
    }

    late final terms = readTerms();
    late final cache = _Cache(temporary, book, terms);
    void check(String url, String raw) {
      final (_, :start, :size) = pending[url]!;
      final body = IllustrationMarkers.strip(raw).trim();
      seen[url] = (
        start: start,
        size: size,
        hit: body.isEmpty ? null : cache.match(body, terms),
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

/// 每本書一份可丟棄的快取，只存指紋與命中與否。用正文內容核對，連同一毫秒
/// 重抓、長度一樣的修訂都能辨別。章號永遠由這次的目錄決定。
class _Cache {
  _Cache(String root, Book book, Set<String> words)
    : file = File(
        p.join(
          root,
          'mine_words',
          _digest(jsonEncode([book.origin, book.bookUrl])),
        ),
      ),
      signature = _digest(jsonEncode(words.toList()..sort())) {
    try {
      final stored = jsonDecode(file.readAsStringSync());
      if (stored is Map &&
          stored['words'] == signature &&
          stored['results'] is Map<Object?, Object?>) {
        previous = stored['results'] as Map<Object?, Object?>;
      }
    } on FileSystemException {
      // 第一次或系統已清掉暫存。
    } on FormatException {
      // 中斷的寫入，由這一次重算。
    }
  }

  final File file;
  final String signature;
  Map<Object?, Object?> previous = const {};
  final current = <String, bool>{};

  static String _digest(String text) =>
      sha256.convert(utf8.encode(text)).toString();

  bool match(String body, Set<String> terms) {
    final key = _digest(body);
    final cached = previous[key] ?? current[key];
    return current[key] = cached is bool
        ? cached
        : terms.any(MineWords.normalize(body).contains);
  }

  void save() {
    try {
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(
        jsonEncode({'words': signature, 'results': current}),
      );
    } on FileSystemException {
      // 暫存寫不下仍可顯示本次的結果。
    }
  }
}
