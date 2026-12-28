import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import 'search_run.dart';

/// 一件背景搜尋的結果檔（ADR 0070）。第一行記條件與書源，之後一個書源一行，
/// 零本與失敗也記。最後的 {"end":true} 表示不再續搜。
class SearchResultsFile {
  SearchResultsFile(this._file, {this._failed = false});

  final Future<File> Function() _file;
  File? _opened;
  Future<void> _queue = Future<void>.value();
  bool _deleted = false;
  bool _failed;
  bool get failed => _failed;

  /// 一批寫入只在第一次失敗與重新存好時通知，不讓每個書源重建搜尋頁。
  void Function()? onFailureChanged;

  /// 上次沒寫完時，後面不能再接著寫（可能連第一行都沒有，或只寫了半行）。
  /// 照記憶體裡的結果重存，完整寫好才換掉原本還能接回的檔案。
  Future<void> save(SearchRun search, {bool ended = false}) {
    if (_deleted) return _queue;
    final conditions = search.conditions!;
    // 排隊前只記下當時各書源的結果，之後回來的另排在後面。書到寫時才編碼。
    return _write([
      {
        'version': _version,
        'key': search.key,
        'kind': conditions.kind.name,
        'byKind': conditions.byKind,
        'scope': conditions.scope,
        'precision': conditions.precision,
        'sources': search.sourceUrls,
      },
      for (final MapEntry(:key, :value) in search.searched.entries)
        {'url': key, 'books': value},
      for (final MapEntry(:key, :value) in search.failedNotes.entries)
        {'url': key, 'name': value.name, 'failure': value.message},
      if (ended) _end,
    ], replace: true);
  }

  Future<void> append(
    String url,
    List<SearchBook>? books,
    SearchFailureNote? failure,
  ) => _write([
    {
      'url': url,
      'books': ?books,
      if (failure != null) ...{
        'name': failure.name,
        'failure': failure.message,
      },
    },
  ]);

  static const _end = {'end': true};
  Future<void> finish() => _write([_end]);

  Future<void> _write(List<Map<String, Object>> rows, {bool replace = false}) {
    if (_deleted) return _queue;
    return _queue = _queue.then((_) async {
      if (_deleted || (_failed && !replace)) return;
      final wasFailed = _failed;
      File? temporary;
      try {
        final file = await _file();
        if (_deleted) return;
        // 第一次直接寫：途中被收掉也能讀到前面完整的行。重存才需要暫存檔。
        if (replace) {
          await file.parent.create(recursive: true);
          if (await file.exists()) temporary = File('${file.path}.tmp');
        }
        if (_deleted) return;
        final output = await (temporary ?? file).open(
          mode: replace ? FileMode.write : FileMode.append,
        );
        _opened = file;
        try {
          if (!replace && await output.position() == 0) {
            throw const FileSystemException('找不到搜尋條件');
          }
          for (final bytes in _encode(rows)) {
            if (_deleted) return;
            await output.writeFrom(bytes);
          }
          await output.flush();
        } finally {
          await output.close();
        }
        if (_deleted) return;
        await temporary?.rename(file.path);
        _failed = false;
      } catch (error) {
        _failed = true;
        // 編碼錯誤有時會附原始內容，不把搜尋詞或結果放進日誌。
        AppLog.w('SearchResultsFile: 存不進去（${error.runtimeType}）');
      } finally {
        if (temporary != null) await _remove(temporary);
      }
      if (!_deleted && wasFailed != _failed) onFailureChanged?.call();
    });
  }

  Future<void> flush() => _queue;

  /// 先攔住正在等候和晚到的寫入，再等手上的檔案關好才刪。
  Future<void> delete() {
    if (_deleted) return _queue;
    _deleted = true;
    return _queue = _queue.then((_) async {
      try {
        await _remove(_opened ?? await _file());
      } catch (error) {
        AppLog.w('SearchResultsFile: 找不到結果檔（${error.runtimeType}）');
      }
    });
  }

  static Future<void> _remove(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (error) {
      AppLog.w('SearchResultsFile: 刪不掉（${error.runtimeType}）');
    }
  }

  static Future<RestoredSearch?> read(File file) {
    final path = file.path;
    return Isolate.run(() => _readResults(path));
  }
}

const int _version = 1;
const int _bufferSize = 64 * 1024;

/// 每次只把一本書編成 UTF-8，累積一小段就等寫完再編。保留原來的單行格式，
/// 同一個書源有很多結果時也不用把它們先轉成整份 JSON 字串。
Iterable<List<int>> _encode(List<Map<String, Object>> rows) sync* {
  final encoder = JsonUtf8Encoder(null, null, 4096);
  final bytes = BytesBuilder(copy: false);
  for (final row in rows) {
    if (row case {
      'url': final String url,
      'books': final List<SearchBook> books,
    }) {
      bytes.add(utf8.encode('{"url":${jsonEncode(url)},"books":['));
      for (final (index, book) in books.indexed) {
        if (index > 0) bytes.addByte(0x2c); // ,
        final data = book.toJson();
        if (book is BookListEntry) {
          if (book.suspicious) data['suspicious'] = true;
          if (book.missingLink) data['missingLink'] = true;
          if (book.site != BookSite.unclear) data['site'] = book.site.name;
        }
        bytes.add(encoder.convert(data));
        if (bytes.length >= _bufferSize) yield bytes.takeBytes();
      }
      bytes.add(const [0x5d, 0x7d]); // ]}
    } else {
      bytes.add(encoder.convert(row));
    }
    bytes.addByte(0x0a);
    if (bytes.length >= _bufferSize) yield bytes.takeBytes();
  }
  if (bytes.isNotEmpty) yield bytes.takeBytes();
}

typedef RestoredSearch = ({
  String key,
  SearchConditions conditions,
  List<String> sourceUrls,
  Map<String, List<SearchBook>> searched,
  Map<String, SearchFailureNote> failed,
  bool ended,
  bool needsRepair,
});

/// 在背景 isolate 讀。以換行的位元組分界，中文字可以橫跨兩次讀取。解出一本
/// 就轉成 SearchBook，讀完一行就放回那個書源，不保留整檔或每一行的 JSON。
RestoredSearch? _readResults(String path) {
  final file = File(path);
  final input = file.openSync();
  final buffer = Uint8List(_bufferSize);
  final searched = <String, List<SearchBook>>{};
  final failed = <String, SearchFailureNote>{};
  String? keyword;
  late SearchConditions conditions;
  late List<String> sourceUrls;
  var ended = false;
  var validEnd = 0;
  var offset = 0;

  void apply(Object? row) {
    if (keyword == null) {
      if (row case {
        'version': _version,
        'key': final String key,
        'kind': final String kind,
        'byKind': final bool byKind,
        'scope': final String scope,
        'precision': final bool precision,
        'sources': final List<Object?> sources,
      }) {
        keyword = key;
        conditions = (
          kind: BookSourceKind.values.asNameMap()[kind] ?? BookSourceKind.novel,
          byKind: byKind,
          scope: scope,
          precision: precision,
        );
        sourceUrls = [for (final url in sources) '$url'];
        return;
      }
      throw const FormatException('搜尋條件格式不符');
    }
    switch (row) {
      case {'end': true}:
        ended = true;
      case {'url': final String url, 'books': final List<Object?> books}:
        searched[url] = books.whereType<SearchBook>().toList();
        failed.remove(url);
      case {
        'url': final String url,
        'name': final String name,
        'failure': final String failure,
      }:
        failed[url] = (name: name, message: failure);
        searched.remove(url);
    }
  }

  final decoder = JsonDecoder((key, value) {
    if (key is int && value is Map<String, dynamic>) {
      final book = SearchBook.fromJson(value);
      return BookListEntry.restored(
        book,
        missingLink: value['missingLink'] == true,
        suspicious: value['suspicious'] == true,
        site: BookSite.values.asNameMap()[value['site']] ?? BookSite.unclear,
      );
    }
    return value;
  });
  ByteConversionSink line() => decoder
      .startChunkedConversion(
        ChunkedConversionSink<Object?>.withCallback(
          (rows) => apply(rows.single),
        ),
      )
      .asUtf8Sink(false);

  late int length;
  try {
    length = input.lengthSync();
    var sink = line();
    while (true) {
      final count = input.readIntoSync(buffer);
      if (count == 0) break;
      var start = 0;
      for (var i = 0; i < count; i++) {
        if (buffer[i] != 0x0a) continue;
        sink.addSlice(buffer, start, i, true);
        start = i + 1;
        validEnd = offset + start;
        sink = line();
      }
      if (start < count) sink.addSlice(buffer, start, count, false);
      offset += count;
    }
  } on FormatException {
    // 寫到一半被收掉：保留最後一行完整的結果。
  } on TypeError {
    // 這一行的書籍欄位型別不對，前面已經讀回的仍可用。
  } finally {
    input.closeSync();
  }
  if (keyword == null) return null;
  var needsRepair = false;
  if (validEnd < length) {
    try {
      final output = file.openSync(mode: FileMode.append);
      try {
        output.truncateSync(validEnd);
      } finally {
        output.closeSync();
      }
    } on FileSystemException {
      // 唯讀時也要交回能讀的部分，下次寫入前先重存，不能接在半行後面。
      needsRepair = true;
    }
  }
  return (
    key: keyword!,
    conditions: conditions,
    sourceUrls: sourceUrls,
    searched: searched,
    failed: failed,
    ended: ended,
    needsRepair: needsRepair,
  );
}
