import 'dart:convert';

import 'package:drift/drift.dart' show TableUpdateQuery;
import 'package:flutter/foundation.dart';
import 'package:synchronized/synchronized.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/features/reader/features/reader_marks.dart';
import 'package:night_reader/features/reader/text_view/overlay/highlight_marks.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

/// 閱讀器裡這本書的標註：照書名加作者讀出來，資料表一變就跟著更新，
/// 正文上的底色、底線與目錄的標註分頁都看它（同 [ReaderBookmarks]）。
class ReaderHighlights extends ReaderMarks<Highlight> {
  ReaderHighlights({
    required Book book,
    required HighlightDao? dao,
    required this._chapters,
  }) : _book = book,
       _dao = dao {
    if (dao != null) {
      watch(
        dao.attachedDatabase.tableUpdates(
          TableUpdateQuery.onTable(dao.highlights),
        ),
        () => dao.watchByBook(book.recordName, book.author),
      );
    }
  }

  final Book _book;
  final HighlightDao? _dao;
  final List<BookChapter> Function() _chapters;

  /// 正文上要畫的標註，章節序號已經對到這台的目錄。
  late final ValueNotifier<List<ReaderHighlightMark>> marks = ValueNotifier(
    const [],
  );

  @override
  set value(List<Highlight> items) {
    if (_drafts.isNotEmpty) {
      final ids = items.map((item) => item.id).toSet();
      _drafts.removeWhere((id, _) => !ids.contains(id));
    }
    super.value = items;
    refreshMarks();
  }

  /// 目錄讀出來或換過時重算標註落在哪一章。
  void refreshMarks() {
    final indexes = chapterIndexesIn(
      value,
      _chapters(),
      reversed: _book.getReverseToc(),
    );
    marks.value = [
      for (final (i, highlight) in value.indexed)
        if (highlight.quote.isNotEmpty)
          (
            id: highlight.id,
            location: locationOf(highlight, chapterIndex: indexes[i]),
            // 段落分隔不算：分段和畫的時候不同也畫到同一段字的結尾。
            length: highlight.quote.replaceAll('\n', '').length,
            // 沒有錨點的位置照 Legado 的算法記，原文也可能在 Legado 改過：
            // 畫之前照原文核對（`ReaderMarkGeometry.highlightRangeIn`）。
            unanchoredQuote: highlight.anchor == null ? highlight.quote : null,
            color: highlight.color,
            style: highlight.style,
          ),
    ];
  }

  bool get available => _dao != null;

  Highlight? byId(int id) {
    for (final highlight in value) {
      if (highlight.id == id) return highlight;
    }
    return null;
  }

  /// 把 [location]（已綁好那一章正文的錨點）起的 [quote] 畫上標註，顏色與
  /// 樣子沿用最近畫的那一個（第一次是黃色底色）。
  Future<Highlight?> add({
    required ReaderLocation location,
    required String chapterTitle,
    required String quote,
  }) => edit(() async {
    final dao = _dao;
    if (dao == null || quote.isEmpty) return null;
    final latest = await dao.latest();
    return dao.add(
      Highlight(
        id: 0,
        bookName: _book.recordName,
        bookAuthor: _book.author,
        chapterIndex: location.chapterIndex,
        chapterTitle: chapterTitle,
        charOffset: location.charOffset,
        anchor: jsonEncode(location.toJson()),
        quote: quote,
        color: latest?.color ?? HighlightColor.amber,
        style: latest?.style ?? HighlightStyle.fill,
        tocReversed: _book.getReverseToc(),
      ),
    );
  });

  final _edits = Lock();
  final _drafts = <int, Highlight>{};

  /// 儲存失敗仍保留本次編輯，包括清空備忘。切回面板可以繼續修改。
  Highlight? draftOf(int id) => _drafts[id];
  Highlight? get unsaved => _drafts.values.firstOrNull;

  /// 改顏色、樣式與備忘依次寫入。等候期間已改了下一版就只處理最新的。
  Future<bool> update(Highlight next) => edit(() {
    _drafts[next.id] = next;
    return _edits.synchronized(() async {
      if (!identical(_drafts[next.id], next)) return false;
      final saved = await _dao?.updateMark(next) ?? false;
      if (identical(_drafts[next.id], next)) _drafts.remove(next.id);
      return saved;
    });
  });

  /// 明確按復原才照原本的編號存回去。
  Future<void> save(Highlight highlight) =>
      edit(() async => _dao?.upsertAll([highlight]));

  Future<void> remove(Highlight highlight) => edit(
    () => _edits.synchronized(() async {
      await _dao?.deleteByIds([highlight.id]);
      _drafts.remove(highlight.id);
    }),
  );

  /// 標註在這台目錄（[chapters]）裡是第幾章（同書籤）。
  static int chapterIndexIn(
    Highlight highlight,
    List<BookChapter> chapters, {
    required bool reversed,
  }) => chapterIndexByTitle(
    chapterIndex: highlight.chapterIndex,
    chapterTitle: highlight.chapterTitle,
    countedReversed: highlight.tocReversed,
    reversed: reversed,
    chapters: chapters,
  );

  /// 同 [chapterIndexIn]，一次對好幾個，照 [highlights] 的順序：章名索引要讀過整份
  /// 目錄，這次共用一份。算完就丟，抓正文時書源規則改了章名也不會用到舊的。
  static List<int> chapterIndexesIn(
    List<Highlight> highlights,
    List<BookChapter> chapters, {
    required bool reversed,
  }) {
    late final toc = ChapterMatcher(chapters);
    return [
      for (final highlight in highlights)
        toc.recordedIndex(
          chapterIndex: highlight.chapterIndex,
          chapterTitle: highlight.chapterTitle,
          countedReversed: highlight.tocReversed,
          reversed: reversed,
        ),
    ];
  }

  /// 標註開頭的位置：記下的錨點，章節序號換成這台目錄裡的（同書籤）。
  static ReaderLocation locationOf(
    Highlight highlight, {
    required int chapterIndex,
  }) => locationFromAnchor(
    highlight.anchor,
    chapterIndex: chapterIndex,
    charOffset: highlight.charOffset,
  );

  @override
  void dispose() {
    marks.dispose();
    super.dispose();
  }
}
