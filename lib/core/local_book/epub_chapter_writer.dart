import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';

final _imageMarker = RegExp(r'<img src="[^"]*">');

String _withoutImages(String text) =>
    text.contains('<img') ? text.replaceAll(_imageMarker, '') : text;

/// 先照目錄收一章，去圖、去頭尾空白後確定超過五萬字才開始切（ADR 0032）。
/// 後續每一段接著切，寫完就只留位置。前言可能到最後一檔才知道章名。
class EpubChapterWriter {
  EpubChapterWriter(File temp)
    : _output = temp.openSync(mode: FileMode.write),
      _pending = _PendingText('${temp.path}.prefix.tmp'),
      _blank = _PendingText('${temp.path}.blank.tmp');

  final RandomAccessFile _output;
  final _PendingText _pending;
  final _PendingText _blank;
  final _chapters = <LocalChapterRange>[];
  final _parts = <({String? title, int part, int end})>[];
  int _offset = 0;
  int _length = 0;
  int? _firstWord;
  _LongChapter? _long;

  /// [content] 由完整的非空段落組成，檔案之間和段落之間一樣補一個換行。
  void add(String content) {
    if (_long case final splitter?) {
      splitter.add(content);
      return;
    }
    final words = _withoutImages(content);
    final start = _length;
    _length += words.length + 1;
    final trimmed = words.trimRight();
    if (trimmed.isNotEmpty) {
      _firstWord ??= start + words.length - words.trimLeft().length;
      if (start + trimmed.length - _firstWord! > TxtParser.maxChapterChars) {
        final splitter = _LongChapter(this);
        _long = splitter;
        _pending.drain(splitter.add);
        splitter.add(content);
        return;
      }
    }
    _pending.write(content, separate: true);
  }

  void _write(String text) {
    final bytes = utf8.encode(text);
    _output.writeFromSync(bytes);
    _offset += bytes.length;
  }

  void _writePending() {
    var first = true;
    _pending.drain((text) {
      if (!first) _write('\n');
      _write(text);
      first = false;
    });
  }

  void _endPart([String? title, int part = 0]) {
    _parts.add((title: title, part: part, end: _offset));
    _output.writeByteSync(0x0A);
    _offset++;
  }

  /// 一條目錄或一份無目錄的內文結束。只有圖的章留給下一章（ADR 0050），
  /// 只有卷名的分卷則單獨列出，不拿走後面章節的圖。
  void finishRange(String title, {required bool isVolume}) {
    if (_firstWord == null) {
      if (isVolume) {
        _write(title);
        _endPart();
      }
    } else if (_long case final splitter?) {
      splitter.finish();
    } else {
      _writePending();
      _endPart();
    }
    for (final (i, piece) in _parts.indexed) {
      final name = piece.title ?? title;
      _chapters.add((
        title: piece.part == 0 ? name : '$name (${piece.part})',
        start: (_chapters.lastOrNull?.end ?? -1) + 1,
        end: piece.end,
        isVolume: isVolume && i == 0,
      ));
    }
    _parts.clear();
    _long = null;
    _firstWord = null;
    _length = 0;
  }

  List<LocalChapterRange> finishBook() {
    if (_chapters.isEmpty) throw EpubFormatException('EPUB 裡沒有文字');
    if (_pending.isNotEmpty) {
      // 書末的插圖接在最後一章已寫出的換行之後，範圍連這個換行一起算。
      final last = _chapters.removeLast();
      _writePending();
      _chapters.add((
        title: last.title,
        start: last.start,
        end: _offset,
        isVolume: last.isVolume,
      ));
      _output.writeByteSync(0x0A);
    }
    return _chapters;
  }

  void close() {
    _pending.discard();
    _blank.discard();
    _output.closeSync();
  }
}

/// 一個目錄條目可以跨很多檔。每次收到完整的行，先認章名，再把正文照
/// [TxtParser.splitEpubChapter] 的字數切；硬切後的半行不會當成新章名。
class _LongChapter {
  _LongChapter(this._writer);

  final EpubChapterWriter _writer;
  _PendingText get _blank => _writer._blank;
  final _piece = StringBuffer();
  String? _title;
  String? _nextTitle;
  int _part = 0;
  int _length = 0;
  bool _started = false;

  // EPUB 轉檔版本 2 起，第一個章名之前（或沒有章名）每三萬字切一段。
  int get _limit => _title == null ? 30000 : TxtParser.maxChapterChars;

  // 章名規則在去圖後才認行尾，標記裡的換行不能切斷段落。
  static final _markerOrLineEnd = RegExp(
    '${_imageMarker.pattern}|([\n\r\u2028\u2029])',
  );
  static final _blankLine = RegExp(r'^\s*$');

  void add(String content) {
    if (_started) {
      if (_blank.isNotEmpty) {
        _blank.write('\n');
      } else {
        _appendText('\n');
      }
    }
    _started = true;
    var start = 0;
    for (final end in _markerOrLineEnd.allMatches(content)) {
      if (end[1] == null) continue;
      _line(content.substring(start, end.end));
      start = end.end;
    }
    if (start < content.length) _line(content.substring(start));
  }

  void _line(String line) {
    final plain = _withoutImages(line);
    if (_blankLine.hasMatch(plain)) {
      // 章名規則開頭的空白可以跨行，去圖後的空行等下一行才知道歸哪一章。
      _blank.write(line);
      return;
    }
    // 章名沿用原規則。空的備用標題不會以「第」起頭，即使超長而有分段編號。
    if (plain.trimLeft().startsWith('第') &&
        TxtParser.splitEpubChapter(plain, '').first.title.startsWith('第')) {
      _nextTitle = plain.trim();
    }
    _blank.drain(_append);
    _append(line);
  }

  /// 一次只走標記之間的字，毋須為每個字記一個含圖的位置。
  void _append(String raw) {
    var start = 0;
    for (final marker in _imageMarker.allMatches(raw)) {
      _appendText(raw.substring(start, marker.start));
      _piece.write(marker.group(0));
      if (_piece.length >= TxtParser.maxChapterChars) _writePiece();
      start = marker.end;
    }
    _appendText(raw.substring(start));
  }

  void _appendText(String text) {
    if (text.isEmpty) return;
    // 切點是下一個字之前，緊貼它的圖仍歸上一段；開頭的圖歸第一段。
    if (_nextTitle != null) {
      _flush();
      _title = _nextTitle;
      _nextTitle = null;
      _part = 0;
    }
    var start = 0;
    while (start < text.length) {
      if (_length >= _limit) _flush(more: true);
      var end = math.min(start + _limit - _length, text.length);
      if (end < text.length &&
          text.codeUnitAt(end - 1) & 0xfc00 == 0xd800 &&
          text.codeUnitAt(end) & 0xfc00 == 0xdc00) {
        end++;
      }
      _piece.write(text.substring(start, end));
      _length += end - start;
      start = end;
    }
  }

  void _writePiece() {
    if (_piece.isEmpty) return;
    _writer._write(_piece.toString());
    _piece.clear();
  }

  void _flush({bool more = false}) {
    if (_length == 0) return;
    final numbered = more || _part > 0 || _length > _limit;
    _writePiece();
    _writer._endPart(_title, numbered ? ++_part : 0);
    _length = 0;
  }

  void finish() {
    _blank.drain(_append);
    _flush();
  }
}

/// 連續圖頁不算字，可能讀完整本還沒到切章門檻。一般段落直接留在記憶體，
/// 待定的圖文太多時才分批暫存。每批留在完整的行或標記邊界，依序交回。
class _PendingText {
  _PendingText(this._path);

  final String _path;
  final _buffer = StringBuffer();
  final _sizes = <int>[];
  RandomAccessFile? _file;

  bool get isNotEmpty => _file != null || _buffer.isNotEmpty;

  void write(String text, {bool separate = false}) {
    if (separate && _buffer.isNotEmpty) _buffer.writeln();
    _buffer.write(text);
    // 兩個章節的空間足夠一般短章和少量標記，超過才用磁碟，不影響切點。
    if (_buffer.length < 2 * TxtParser.maxChapterChars) return;
    // 原樣存字串的碼元，讀回來時不會把批次開頭的字當成 BOM。
    final units = Uint16List.fromList(_buffer.toString().codeUnits);
    final file = _file ??= File(_path).openSync(mode: FileMode.write);
    file.writeFromSync(units.buffer.asUint8List());
    _sizes.add(units.lengthInBytes);
    _buffer.clear();
  }

  void drain(void Function(String) consume) {
    if (_file case final file?) {
      file.setPositionSync(0);
      for (final size in _sizes) {
        final bytes = Uint8List(size);
        var filled = 0;
        while (filled < size) {
          final read = file.readIntoSync(bytes, filled);
          if (read == 0) throw FileSystemException('暫存檔在讀的途中變短了', _path);
          filled += read;
        }
        consume(String.fromCharCodes(Uint16List.sublistView(bytes)));
      }
      discard();
    }
    if (_buffer.isNotEmpty) {
      consume(_buffer.toString());
      _buffer.clear();
    }
  }

  void discard() {
    final file = _file;
    if (file == null) return;
    _file = null;
    _sizes.clear();
    try {
      file.closeSync();
      File(_path).deleteSync();
    } on FileSystemException {
      // 清除失敗不蓋掉原本的錯誤。
    }
  }
}
