import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/toc_finder.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/core/models/reading/text_fingerprint.dart';
import 'package:night_reader/core/models/reading/text_ranges.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';

import 'read_trace_save_exception.dart';

typedef _RowKey = (String url, String textId);

/// 開著的這本書看過、聽過哪些地方（ADR 0105）。
///
/// 記的時候只改記憶體，[flush] 才寫資料庫，由 `ReadTraceRecorder` 挑畫面停住
/// 的時候叫。同一章的正文和上次不同（換源、改替換規則、切換繁簡）時，先把舊
/// 紀錄照每一段的字對過來；對不上的留在舊的那筆，不點亮也不刪。
class ReadTrace extends ChangeNotifier {
  ReadTrace({
    required this._book,
    required this._dao,
    required this._chapters,
    required this._chaptersRevision,
    @visibleForTesting DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  Book _book;
  final ChapterTraceDao? _dao;
  final List<BookChapter> Function() _chapters;

  /// 目錄換過幾次；只有換過才重新對章。
  final int Function() _chaptersRevision;
  final DateTime Function() _now;

  final Map<_RowKey, ChapterTrace> _rows = {};
  final Set<_RowKey> _changed = {};
  final Map<_RowKey, ChapterTrace> _gone = {};

  /// 這次開書對過正文的章：正文的身分與它的紀錄。
  final Map<int, ({String contentHash, _RowKey row})> _matched = {};

  /// 還在對正文時記下的，對好再補上。
  final Map<(String, String), _PendingTrace> _waiting = {};

  TocFinder? _toc;
  int? _tocRevision;

  /// [_rowsToc] 這份目錄的每一章有哪幾筆紀錄。換過源的書要逐筆比章名，記著
  /// 就不必每讀到新的一章都整本重比。
  Map<int, Set<_RowKey>> _rowsAt = const {};
  TocFinder? _rowsToc;

  /// [_current] 要照現在的紀錄與目錄重排。
  bool _unsorted = true;
  Map<int, _RowKey> _current = const {};

  Future<void>? _loading;
  Future<void> _writing = Future.value();
  bool _loaded = false;
  bool _disposed = false;

  bool get available => _dao != null;

  /// 讀出這本書以前的紀錄；成功後沿用，失敗讓下一次存檔重試。
  Future<void> load() => _loading ??= _load();

  Future<void> _load() async {
    final dao = _dao;
    if (dao == null) return;
    try {
      // 段落的指紋先折成簡體：字典還沒載好時算的，下次開書就對不上。
      await ChineseDisplay.loaded;
      for (final row in await dao.getByBook(_book.recordName, _book.author)) {
        _rows[(row.chapterUrl, row.textId)] = row;
      }
    } catch (error, stackTrace) {
      // 沒讀到時先留著這次看過的範圍，不能當成空白寫回去。
      _loading = null;
      AppLog.e('讀取看過的地方失敗', error: error, stackTrace: stackTrace);
      return;
    }
    _loaded = true;
    _rowsChanged();
    if (!_disposed) notifyListeners();
  }

  /// 第 [chapter] 章現在的紀錄；沒讀過、或對不上現在的正文時是 null。
  ChapterTrace? of(int chapter, {ReaderContent? content}) {
    _resolve();
    final row = _rows[_current[chapter]];
    if (row == null || content == null) return row;
    // 已經排好但還沒停滿的章也要核對，不能先照舊的位置畫，等看過再改。
    final fingerprint =
        content.traceFingerprint ?? TextFingerprint.of(content.displayText);
    return row.textId == fingerprint.id ? row : null;
  }

  /// 這一遍看過任何地方。
  bool get hasSeen => _rows.values.any((row) => row.seen.isNotEmpty);

  /// 書源給的 [url]、[title] 這一章在現在的目錄裡是第幾章。
  int? find({required String url, required String title}) {
    _resolve();
    return _toc!.find(url: url, title: title);
  }

  /// 整批換了紀錄。目錄沒換就留著，第一次讀到紀錄時整本只比一次。
  void _rowsChanged() {
    _rowsToc = null;
    _unsorted = true;
  }

  /// 每一章現在該看哪一筆：最後讀到的那份正文。目錄換過才重算。
  void _resolve() {
    final revision = _chaptersRevision();
    if (_toc == null || _tocRevision != revision) {
      if (_tocRevision != revision) _matched.clear();
      _tocRevision = revision;
      _toc = TocFinder(_chapters(), byPosition: _book.isLocal);
      _unsorted = true;
    }
    if (!_unsorted) return;
    _unsorted = false;
    final toc = _toc!;
    final current = <int, _RowKey>{};
    for (final MapEntry(key: chapter, value: keys) in _rowsIn(toc).entries) {
      for (final key in keys) {
        final row = _rows[key]!;
        // 換源、重新分章後，章名只能找出候選。對過段落之前不亮。
        if (toc.chapters[chapter].url != row.chapterUrl) continue;
        final other = _rows[current[chapter]];
        if (other == null || other.updatedAt <= row.updatedAt) {
          current[chapter] = key;
        }
      }
    }
    _current = current;
  }

  /// [toc] 的每一章有哪幾筆紀錄。
  Map<int, Set<_RowKey>> _rowsIn(TocFinder toc) {
    if (identical(_rowsToc, toc)) return _rowsAt;
    final rowsAt = <int, Set<_RowKey>>{};
    for (final MapEntry(:key, value: row) in _rows.entries) {
      final chapter = toc.find(url: row.chapterUrl, title: row.chapterTitle);
      if (chapter != null) (rowsAt[chapter] ??= {}).add(key);
    }
    _rowsToc = toc;
    return _rowsAt = rowsAt;
  }

  /// [content] 的第 [start]～[end] 個字看過了（[heard] 時是朗讀念過）。
  void mark(ReaderContent content, int start, int end, {bool heard = false}) {
    if (!available || _disposed || end <= start) return;
    _resolve();
    final matched = _matched[content.chapterIndex];
    if (matched?.contentHash == content.contentHash) {
      _add(matched!.row, start, end, heard: heard);
      return;
    }
    // 已經有了不同的正文，對好段落前不能沿用舊的亮色。
    _current.remove(content.chapterIndex);
    final toc = _toc!;
    final chapter = toc.chapters.elementAtOrNull(content.chapterIndex);
    if (chapter == null || content.displayText.isEmpty) return;
    final key = (chapter.url, content.contentHash);
    final waiting = _waiting[key];
    if (waiting != null) {
      waiting.add(start, end, heard);
      return;
    }
    final pending = _PendingTrace(toc, content)..add(start, end, heard);
    _waiting[key] = pending;
    // 比對、存檔與重刷依序完成。剛看滿就離開時，最後一次存檔也會等它。
    _writing = _writing.then((_) => _match(pending));
  }

  /// [content] 的 [start]～[end] 這一遍已經看過。
  bool isSeen(ReaderContent content, int start, int end) {
    final matched = _matched[content.chapterIndex];
    return matched?.contentHash == content.contentHash &&
        (_rows[matched!.row]?.seen.covers(start, end) ?? false);
  }

  void _add(_RowKey key, int start, int end, {required bool heard}) {
    final row = _rows[key];
    if (row == null) return;
    final range = TextRanges([(start, end)]);
    final seen = heard ? row.seen : row.seen.union(range);
    final next = row.copyWith(
      seen: seen,
      heard: (heard ? row.heard.union(range) : row.heard).minus(seen),
      updatedAt: _now().millisecondsSinceEpoch,
    );
    if (next.seen == row.seen && next.heard == row.heard) return;
    _rows[key] = next;
    _changed.add(key);
  }

  /// 把這一章以前的紀錄接到現在的正文，再補上等著的範圍。
  Future<void> _match(_PendingTrace pending) async {
    try {
      await load();
      if (!_loaded) {
        pending.retry = true;
        return;
      }
      final toc = pending.toc;
      final index = pending.index;
      final chapter = toc.chapters[index];
      final text = pending.text;
      final key = (chapter.url, text.id);
      final earlier = [
        for (final other in _rowsIn(toc)[index] ?? const <_RowKey>{})
          if (other != key) (other, _rows[other]!),
      ];
      final carried = <(_RowKey, ChapterTrace, bool)>[];
      for (final (other, row) in earlier) {
        // 同一次開書還沒落盤，或剛改過書名時，資料庫可能還沒有這一筆。
        final encoded = row.paragraphs.isNotEmpty
            ? row.paragraphs
            : await _dao!.paragraphsOf(
                row.copyWith(
                  bookName: _book.recordName,
                  bookAuthor: _book.author,
                ),
              );
        final from = TextFingerprint.decode(encoded);
        if (from.id != row.textId) continue;
        final seen = from.carry(row.seen, text);
        final heard = from.carry(row.heard, text);
        final before = from.carry(row.before, text);
        carried.add((
          other,
          row.copyWith(
            seen: seen.ranges,
            heard: heard.ranges,
            before: before.ranges,
          ),
          seen.complete && heard.complete && before.complete,
        ));
      }
      final existing = _rows[key];
      var seen = existing?.seen ?? TextRanges.empty;
      var heard = existing?.heard ?? TextRanges.empty;
      var before = existing?.before ?? TextRanges.empty;
      for (final (_, row, _) in carried) {
        seen = seen.union(row.seen);
        heard = heard.union(row.heard);
        before = before.union(row.before);
      }
      _rows[key] = ChapterTrace(
        bookName: _book.recordName,
        bookAuthor: _book.author,
        chapterUrl: chapter.url,
        textId: text.id,
        chapterTitle: chapter.title,
        chapterIndex: index,
        textLength: pending.length,
        seen: seen,
        heard: heard.minus(seen),
        before: before,
        paragraphs: text.encode(),
        updatedAt: _now().millisecondsSinceEpoch,
      );
      // 有舊紀錄時就算一段都沒接到也要寫：下次打開地圖才知道舊的那筆已經
      // 不是現在的正文。
      if (carried.isNotEmpty) _changed.add(key);
      for (final (other, _, complete) in carried) {
        if (!complete) continue;
        _changed.remove(other);
        if (_rows.remove(other) case final row?) _gone[other] = row;
      }
      _gone.remove(key);
      if (identical(_rowsToc, toc)) {
        _rowsAt[index]?.removeWhere((other) => !_rows.containsKey(other));
        final at = toc.find(url: chapter.url, title: chapter.title);
        if (at != null) (_rowsAt[at] ??= {}).add(key);
      } else {
        // 等候期間換過目錄，記著的是別份目錄的。
        _rowsToc = null;
      }
      // 等候期間目錄可能已換過。照看見時的章存，新的目錄重新對。
      if (!_disposed) {
        _resolve();
        if (_toc!.chapters.elementAtOrNull(index)?.url == chapter.url) {
          _current[index] = key;
          _matched[index] = (contentHash: pending.hash, row: key);
        } else {
          _unsorted = true;
        }
      }
      for (final (start, end) in pending.seen.list) {
        _add(key, start, end, heard: false);
      }
      for (final (start, end) in pending.heard.list) {
        _add(key, start, end, heard: true);
      }
      _waiting.remove((chapter.url, pending.hash));
      if (!_disposed) notifyListeners();
    } catch (error, stackTrace) {
      pending.retry = true;
      AppLog.e('對照看過的地方失敗', error: error, stackTrace: stackTrace);
    }
  }

  /// 等已經排好的比對和寫入都結束。寫不成的仍保留，下一次再寫。
  Future<void> get pendingWrites => _writing;

  /// 把記下的寫進資料庫。寫不成的留著，下一次再寫。
  Future<void> flush() => _writing = _writing.then((_) => _flush());

  Future<void> _flush() async {
    // 只重試前面已失敗的。排在換源後面的比對仍要等新身分確定。
    final retry = _waiting.values.where((item) => item.retry).toList();
    for (final item in retry) {
      await _match(item);
      if (!_loaded) break;
    }
    final dao = _dao;
    if (dao == null || _changed.isEmpty && _gone.isEmpty) return;
    // 書名、作者可能剛被改過，寫在現在的身分底下。
    ChapterTrace own(ChapterTrace row) =>
        row.copyWith(bookName: _book.recordName, bookAuthor: _book.author);
    final changed = {
      for (final key in _changed)
        if (_rows[key] case final row?) key: own(row),
    };
    final gone = Map.of(_gone);
    _changed.clear();
    _gone.clear();
    try {
      await dao.save(changed.values, gone: gone.values.map(own));
    } catch (error, stackTrace) {
      _changed.addAll(changed.keys);
      for (final MapEntry(:key, :value) in gone.entries) {
        if (!_rows.containsKey(key)) _gone[key] = value;
      }
      AppLog.e('寫入看過的地方失敗', error: error, stackTrace: stackTrace);
    }
  }

  /// 換源：[move] 會把這本書的紀錄搬到 [to] 的書名、作者底下。先把手上的寫完，
  /// 搬的途中不寫；搬成之後記的都歸 [to]，沒搬成照舊。手上的寫不進去時丟出
  /// 錯誤、不搬。
  Future<void> moveTo(Book to, Future<void> Function() move) {
    final moved = _writing.then((_) async {
      await load();
      // 從這裡起看到、聽到的先等著，搬完才對到現在的那一筆。
      _matched.clear();
      await _flush();
      if (!_saved) throw ReadTraceSaveException();
      // 重試比對時也可能補回舊身分下的位置。
      _matched.clear();
      await move();
      _book = to;
      // 新身分底下可能本來就有紀錄：用到時重讀。
      _rows.clear();
      _rowsChanged();
      _loaded = false;
      _loading = null;
    });
    _writing = moved.catchError((_) {});
    return moved;
  }

  bool get _saved =>
      !available ||
      (_loaded &&
          _changed.isEmpty &&
          _gone.isEmpty &&
          !_waiting.values.any((item) => item.retry));

  /// 重刷：這一遍看過的併進「以前看過」，從頭開始亮。寫不進去時丟出錯誤，
  /// 畫面照舊。
  Future<void> startOver() async {
    final dao = _dao;
    if (dao == null) return;
    final written = _writing.then((_) async {
      await load();
      await _flush();
      if (!_saved) throw ReadTraceSaveException();
      await dao.startOver(_book.recordName, _book.author);
      _rows.updateAll((_, row) => row.startOver());
      if (!_disposed) notifyListeners();
    });
    _writing = written.catchError((_) {});
    await written;
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flush());
    super.dispose();
  }
}

/// 寫不進去時只留段落指紋、原目錄和合併過的範圍，不把整章正文留在記憶體。
final class _PendingTrace {
  _PendingTrace(this.toc, ReaderContent content)
    : index = content.chapterIndex,
      hash = content.contentHash,
      length = content.displayText.length,
      text =
          content.traceFingerprint ?? TextFingerprint.of(content.displayText);

  final TocFinder toc;
  final int index;
  final String hash;
  final int length;
  final TextFingerprint text;
  var seen = TextRanges.empty;
  var heard = TextRanges.empty;
  bool retry = false;

  void add(int start, int end, bool listening) {
    final range = TextRanges([(start, end)]);
    if (listening) {
      heard = heard.union(range);
    } else {
      seen = seen.union(range);
    }
  }
}
