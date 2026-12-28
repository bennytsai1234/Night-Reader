import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../database/dao/reader_chapter_content_dao.dart';
import '../models/book/reader_chapter_content.dart';
import '../storage/bounded_zip_archive.dart';

/// 離線正文用原本的 JSON 清單，第二份起各放一個子資料夾。舊版也是看檔名
/// 還原。新備份在 manifest 記每份的章數，少了其中一份不能當成還原成功。
abstract final class ChapterBackup {
  static const fileName = 'readerChapterContent.json';
  static const names = {fileName, 'readerChapterContents.json'};
  static const manifestKey = 'offlineChapters';
  static const partBytes = 4 * 1024 * 1024;

  static String partName(int part) =>
      part == 0 ? fileName : 'chapters/$part/$fileName';

  static Future<List<int>> write(
    Directory folder,
    ReaderChapterContentDao dao,
    Map<String, String> shelfOrigins,
    ArchiveLimit limits,
  ) async {
    Stream<List<int>> encoded() async* {
      await for (final rows in dao.readyBatches(
        shelfOrigins,
        batchBytes: min(partBytes, limits.maxEntryBytes),
        checkEntrySize: (bytes) => _checkChapter(bytes, limits.maxEntryBytes),
      )) {
        final parts = await _encodeBatch(rows, limits.maxEntryBytes);
        for (final chapter in parts) {
          yield chapter;
        }
      }
    }

    return _writeRows(folder, encoded(), limits);
  }

  static Future<List<List<int>>> _encodeBatch(
    List<ReaderChapterContentEntry> rows,
    int limit,
  ) => Isolate.run(() {
    final encoder = JsonUtf8Encoder(null, null, 4096);
    return [
      for (final row in rows)
        _ChapterBytes(limit).encode(encoder, row.toJson()),
    ];
  });

  static void _checkChapter(int bytes, int limit) {
    if (bytes + 2 > limit) {
      throw const ArchiveLimitException('有一章離線正文太大，無法備份');
    }
  }

  static Future<List<int>> _writeRows(
    Directory folder,
    Stream<List<int>> chapters,
    ArchiveLimit limits,
  ) async {
    final counts = <int>[];
    final target = min(partBytes, limits.maxEntryBytes);
    var buffer = BytesBuilder(copy: false)..addByte(0x5b); // [
    var count = 0;
    var written = 0;

    Future<void> finishPart({List<int>? longChapter}) async {
      buffer.addByte(0x5d); // ]
      written += buffer.length + (longChapter?.length ?? 0);
      if (written > limits.maxTotalBytes ||
          counts.length >= limits.maxEntries) {
        throw const ArchiveLimitException('離線正文太多，無法放入同一份備份');
      }
      final file = File(p.join(folder.path, partName(counts.length)));
      await file.parent.create(recursive: true);
      if (longChapter == null) {
        await file.writeAsBytes(buffer.takeBytes());
        counts.add(count);
      } else {
        // 單章已經大過一批，直接寫在括號中間，避免再複製一整章。
        final output = await file.open(mode: FileMode.write);
        try {
          await output.writeByte(0x5b);
          await output.writeFrom(longChapter);
          await output.writeByte(0x5d);
        } finally {
          await output.close();
        }
        counts.add(1);
      }
      buffer = BytesBuilder(copy: false)..addByte(0x5b);
      count = 0;
    }

    await for (final chapter in chapters) {
      // 加上逗號及結尾。特別長的單章獨立放，仍受還原的單項上限保護。
      _checkChapter(chapter.length, limits.maxEntryBytes);
      if (count >= 2048 ||
          (count != 0 && buffer.length + chapter.length + 2 > target)) {
        await finishPart();
      }
      if (chapter.length + 2 > target) {
        await finishPart(longChapter: chapter);
        continue;
      }
      if (count > 0) buffer.addByte(0x2c); // ,
      buffer.add(chapter);
      count++;
    }
    if (count > 0 || counts.isEmpty) await finishPart();
    return counts;
  }

  /// 舊版的單一大清單先在背景切開。只複製原始資料，不用備份帶來的路徑。
  static Future<List<int>> split(
    BoundedZipEntry entry,
    Directory folder,
    ArchiveLimit limits,
  ) => _writeRows(folder, _records(entry, limits.maxEntryBytes), limits);

  /// 只辨識最外層陣列的分隔符。字串中的引號、反斜線及括號和巢狀資料
  /// 都不能切開。整筆仍交給 JSON 解碼器解析，不接受缺結尾或多餘的資料。
  static Stream<Uint8List> _records(BoundedZipEntry entry, int limit) async* {
    final row = BytesBuilder(copy: false);
    var opened = false;
    var ended = false;
    var escaped = false;
    var quoted = false;
    var depth = 0;
    void add(Uint8List chunk, int start, int end) {
      if (row.length + end - start + 2 > limit) {
        throw const ArchiveLimitException('單章離線正文超過還原上限');
      }
      if (end > start) row.add(Uint8List.sublistView(chunk, start, end));
    }

    const invalid = FormatException('離線正文清單格式有誤');
    await for (final chunk in entry.verifiedChunks()) {
      var start = 0;
      for (var i = 0; i < chunk.length; i++) {
        final byte = chunk[i];
        if (!opened || ended) {
          start = i + 1;
          if (byte == 32 || byte == 9 || byte == 10 || byte == 13) continue;
          if (opened || byte != 0x5b) throw invalid;
          opened = true;
        } else if (quoted) {
          if (escaped) {
            escaped = false;
          } else if (byte == 0x5c) {
            escaped = true;
          } else if (byte == 0x22) {
            quoted = false;
          }
        } else if (byte == 0x22) {
          quoted = true;
        } else if (byte == 0x7b || byte == 0x5b) {
          depth++;
        } else if (depth == 0 && (byte == 0x2c || byte == 0x5d)) {
          add(chunk, start, i);
          if (row.isEmpty) throw invalid;
          yield row.takeBytes();
          start = i + 1;
          ended = byte == 0x5d;
        } else if (byte == 0x7d || byte == 0x5d) {
          if (--depth < 0) throw invalid;
        }
      }
      add(chunk, start, chunk.length);
    }
    if (!ended) throw invalid;
  }

  /// 驗證清單與實際項目一一對應，避免缺件或重複項目被當成完整的備份。
  static Map<String, int> parts(Object? counts, Iterable<String> names) {
    final found = names.toSet();
    if (counts is! List ||
        counts.isEmpty ||
        found.length != counts.length ||
        names.length != found.length) {
      throw const FormatException('備份的離線正文不完整');
    }
    final result = <String, int>{};
    for (final (i, count) in counts.indexed) {
      final path = partName(i);
      if (!found.contains(path) ||
          count is! int ||
          count < 0 ||
          (count == 0 && counts.length > 1)) {
        throw const FormatException('備份的離線正文清單不符');
      }
      result[path] = count;
    }
    return result;
  }

  static List<dynamic> checked(Object? decoded, int expected) {
    if (decoded is! List || decoded.length != expected) {
      throw const FormatException('離線正文的章數不符');
    }
    for (final item in decoded) {
      if (item is! Map<String, dynamic> ||
          !ReaderChapterContentEntry.fromJson(item).isReady) {
        throw const FormatException('離線正文有誤');
      }
    }
    return decoded;
  }
}

/// 跳脫字元可能讓單章放大數倍。普通章節一次編完，超過一批時只數剩餘
/// 位元組，確定放得下才照實際長度配置一次，避免在拒絕前就耗盡記憶體。
final class _ChapterBytes implements Sink<List<int>> {
  _ChapterBytes(this.limit);
  final int limit;
  final _short = BytesBuilder(copy: false);
  int _length = 0;
  Uint8List? _output;

  Uint8List encode(JsonUtf8Encoder encoder, Map<String, dynamic> row) {
    void write() => encoder.startChunkedConversion(this)
      ..add(row)
      ..close();
    write();
    if (_length <= ChapterBackup.partBytes) return _short.takeBytes();
    _short.clear();
    final result = _output = Uint8List(_length);
    _length = 0;
    write();
    return result;
  }

  @override
  void add(List<int> chunk) {
    final end = _length + chunk.length;
    ChapterBackup._checkChapter(end, limit);
    if (_output case final bytes?) {
      bytes.setRange(_length, end, chunk);
    } else if (end <= ChapterBackup.partBytes) {
      _short.add(chunk);
    }
    _length = end;
  }

  @override
  void close() {}
}
