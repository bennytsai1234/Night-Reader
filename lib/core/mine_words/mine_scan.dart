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
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/reader_chapter_content_store.dart';
import 'package:night_reader/core/utils/illustration_markers.dart';
import 'package:path/path.dart' as p;

import 'mine_words.dart';

/// 章號照當前目錄，分卷不算一章。只把顯示需要的數字交回畫面。
typedef MineResult = ({int scanned, int total, String chapters});

/// 一次掃雷。整本目錄、分批取正文、讀本地書、轉字與快取都在同一個背景
/// isolate；主 isolate 只提供平台路徑、字典原文及取消訊號。
class MineScan {
  MineScan(this.db);

  final AppDatabase db;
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
        roots,
        dictionaries,
        control.sendPort,
      );
      return _cancelled ? null : result;
    } finally {
      control.close();
      _stop = null;
    }
  }

  static Future<MineResult?> _run(
    AppDatabase db,
    Book book,
    List<String> words,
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
        ChineseUtils.initializeFromDictionaryData(dictionaries);
        return await worker.scan(words, roots.temporary);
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

  Future<MineResult?> scan(List<String> words, String temporary) async {
    final terms = words
        .map((w) => MineWords.normalize(w.trim()))
        .where((w) => w.isNotEmpty)
        .toSet();
    if (terms.isEmpty || cancelled) return null;
    final toc = await db.chapterDao.getByBook(book.bookUrl);
    final chapters = toc.where((c) => !c.isVolume).toList();
    final numbers = {
      for (final (i, c) in chapters.indexed)
        if (chapterIsDownloadable(c)) c.url: i + 1,
    };
    final results = <int, bool>{};
    final cache = _Cache(temporary, book, terms);
    void check(int number, String raw) {
      final body = IllustrationMarkers.strip(raw).trim();
      if (body.isEmpty) return;
      results[number] = cache.match(body, terms);
    }

    // 只讀現有的正文。下載失敗的錯誤文字、其他書源及目錄已移除的章均不算。
    await for (final batch in db.readerChapterContentDao.readyBatches({
      book.bookUrl: book.origin,
    }, batchBytes: 1024 * 1024)) {
      for (final (i, entry) in batch.indexed) {
        if (i % 16 == 0) await Future<void>.delayed(Duration.zero);
        if (cancelled) return null;
        final number = numbers[entry.chapterUrl];
        if (number != null && entry.hasDisplayContent) {
          check(number, entry.content!);
        }
      }
    }
    // TXT、EPUB 匯入時只存每章的起訖位置，沒開過的章也可直接從原檔讀。
    if (book.isLocal &&
        results.length < numbers.length &&
        await _hasLocalText()) {
      for (final (i, chapter) in chapters.indexed) {
        if (cancelled) return null;
        if (results.containsKey(i + 1) || !chapterIsDownloadable(chapter)) {
          continue;
        }
        try {
          check(i + 1, await LocalBookService().getContent(book, chapter));
        } on LocalBookContentException {
          // 匯入的檔案可能已經不在，保留其他確實讀到的章。
        } on FileSystemException {
          // 讀取途中檔案移走。
        }
      }
    }
    if (cancelled) return null;
    cache.save();
    final hits = [
      for (final (i, _) in chapters.indexed)
        if (results[i + 1] == true) i + 1,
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
      scanned: results.length,
      total: chapters.length,
      chapters: ranges.join('、'),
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
