import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:night_reader/core/models/book/reader_chapter_content.dart';

import '../app_database.dart';
import '../tables/app_tables.dart';

part 'reader_chapter_content_dao.g.dart';

@DriftAccessor(tables: [ReaderChapterContents])
class ReaderChapterContentDao extends DatabaseAccessor<AppDatabase>
    with _$ReaderChapterContentDaoMixin {
  ReaderChapterContentDao(super.db);

  /// `String.trim` 會拿掉的字；SQLite 的 `trim` 預設只拿掉半形空格。
  static const String _trimmedByDart =
      '\t\n\v\f\r \u0085\u00A0\u1680\u2000\u2001\u2002\u2003\u2004\u2005'
      '\u2006\u2007\u2008\u2009\u200A\u2028\u2029\u202F\u205F\u3000\uFEFF';

  static String contentKey({
    required String origin,
    required String bookUrl,
    required String chapterUrl,
  }) {
    final material = '$origin\n$bookUrl\n$chapterUrl';
    return sha1.convert(utf8.encode(material)).toString();
  }

  Future<String?> getContent({required String contentKey}) async {
    final entry = await getEntry(contentKey: contentKey);
    final content = entry?.content;
    return content == null || content.isEmpty ? null : content;
  }

  /// 只取可讀正文的開頭，未分章的本地書不用把整本傳回來。
  Future<String?> contentPrefix(String key, int limit) async {
    final row = await customSelect(
      'SELECT substr(content, 1, ?) AS content FROM reader_chapter_contents '
      'WHERE contentKey = ? AND status = ?',
      variables: [
        Variable.withInt(limit),
        Variable.withString(key),
        Variable.withInt(ReaderChapterContentStatus.ready.code),
      ],
    ).getSingleOrNull();
    return row?.readNullable<String>('content');
  }

  Future<ReaderChapterContentEntry?> getEntry({
    required String contentKey,
  }) async {
    final query = select(readerChapterContents)
      ..where((t) => t.contentKey.equals(contentKey));
    final row = await query.getSingleOrNull();
    return row == null ? null : _entryOf(row);
  }

  static ReaderChapterContentEntry _entryOf(ReaderChapterContent row) =>
      ReaderChapterContentEntry(
        contentKey: row.contentKey,
        origin: row.origin,
        bookUrl: row.bookUrl,
        chapterUrl: row.chapterUrl,
        chapterIndex: row.chapterIndex,
        status: ReaderChapterContentStatus.fromCode(row.status),
        content: row.content,
        failureMessage: row.failureMessage,
        updatedAt: row.updatedAt,
      );

  Future<List<ReaderChapterContentEntry>> getEntriesByBookUrls(
    Iterable<String> bookUrls,
  ) async {
    final urls = bookUrls.where((url) => url.isNotEmpty).toSet();
    if (urls.isEmpty) return const <ReaderChapterContentEntry>[];
    final rows = await (select(
      readerChapterContents,
    )..where((t) => t.bookUrl.isIn(urls))).get();
    return rows.map(_entryOf).toList();
  }

  /// 備份與分享只讀書架上同一書源的離線正文。先讀長度再分批取文，不把整個
  /// 書架的正文一起搬出資料庫。用鍵往後翻，不受中途移出其他書影響。
  Stream<List<ReaderChapterContentEntry>> readyBatches(
    Map<String, String> shelfOrigins, {
    required int batchBytes,
    void Function(int bytes)? checkEntrySize,
  }) async* {
    if (shelfOrigins.isEmpty) return;
    // 書架分享按書輸出，直接用這本書的索引，避免每本都重掃整個書架。
    final book = shelfOrigins.length == 1 ? shelfOrigins.entries.single : null;
    String? after;
    while (true) {
      final sizes = await customSelect(
        '''
        SELECT contentKey, bookUrl, origin, octet_length(content) AS bytes
        FROM reader_chapter_contents
        WHERE status = ? ${book == null ? '' : 'AND bookUrl = ? AND origin = ?'}
          ${after == null ? '' : 'AND contentKey > ?'}
        ORDER BY contentKey LIMIT 256
        ''',
        variables: [
          Variable.withInt(ReaderChapterContentStatus.ready.code),
          if (book != null) ...[
            Variable.withString(book.key),
            Variable.withString(book.value),
          ],
          if (after != null) Variable.withString(after),
        ],
        readsFrom: {readerChapterContents},
      ).get();
      if (sizes.isEmpty) return;
      after = sizes.last.read<String>('contentKey');
      final keys = <String>[];
      var bytes = 0;
      for (final row in sizes) {
        if (shelfOrigins[row.read<String>('bookUrl')] !=
            row.read<String>('origin')) {
          continue;
        }
        final size = row.readNullable<int>('bytes') ?? 0;
        if (keys.isNotEmpty && bytes + size > batchBytes) {
          yield await _readyEntries(keys, shelfOrigins);
          keys.clear();
          bytes = 0;
        }
        checkEntrySize?.call(size);
        keys.add(row.read<String>('contentKey'));
        bytes += size;
      }
      if (keys.isNotEmpty) yield await _readyEntries(keys, shelfOrigins);
      if (sizes.length < 256) return;
    }
  }

  Future<List<ReaderChapterContentEntry>> _readyEntries(
    List<String> keys,
    Map<String, String> shelfOrigins,
  ) async {
    final rows =
        await (select(readerChapterContents)..where(
              (t) =>
                  t.contentKey.isIn(keys) &
                  t.status.equals(ReaderChapterContentStatus.ready.code),
            ))
            .get();
    return [
      for (final row in rows)
        if (shelfOrigins[row.bookUrl] == row.origin) _entryOf(row),
    ];
  }

  Future<void> upsertEntry(ReaderChapterContentEntry entry) {
    return saveContent(
      contentKey: entry.contentKey,
      origin: entry.origin,
      bookUrl: entry.bookUrl,
      chapterUrl: entry.chapterUrl,
      chapterIndex: entry.chapterIndex,
      content: entry.content ?? '',
      updatedAt: entry.updatedAt,
      status: entry.status,
      failureMessage: entry.failureMessage,
    );
  }

  Future<bool> hasReadyContent({required String contentKey}) async {
    final row = await customSelect(
      '''
          SELECT 1
          FROM reader_chapter_contents
          WHERE contentKey = ?
            AND status = ?
            AND content IS NOT NULL
            AND content != ''
          LIMIT 1
          ''',
      variables: [
        Variable.withString(contentKey),
        Variable.withInt(ReaderChapterContentStatus.ready.code),
      ],
      readsFrom: {readerChapterContents},
    ).getSingleOrNull();
    return row != null;
  }

  /// 一本書「已下載好正文」的章節：[getStoredChapterUrls] 與
  /// [countMissingChapters] 共用，兩邊認定的一定相同。空的、只有空白的不算
  /// 已下載，書架自動下載才會補抓。
  ///
  /// 長度從標頭就讀得到，短的才讀出來看是不是空白（三千位元組以內和標頭在
  /// 同一頁，不多讀檔）。抓下來與匯入時都擋掉只有空白的，更長的空白只可能是
  /// 舊版留下的，打開那一章時照樣重抓。
  static const String _storedChapters = '''
          SELECT chapterUrl
          FROM reader_chapter_contents
          WHERE origin = ?
            AND bookUrl = ?
            AND status = ?
            AND octet_length(content) > 0
            AND (octet_length(content) > 3000 OR trim(content, ?) != '')
          ''';

  static List<Variable> _storedChaptersOf(String origin, String bookUrl) => [
    Variable.withString(origin),
    Variable.withString(bookUrl),
    Variable.withInt(ReaderChapterContentStatus.ready.code),
    Variable.withString(_trimmedByDart),
  ];

  /// 已下載好正文的章節網址。用網址而不是章節序號：目錄中間插入章節時
  /// 序號會位移，網址（也是 [contentKey] 的一部分）不會。
  Future<Set<String>> getStoredChapterUrls({
    required String origin,
    required String bookUrl,
  }) async {
    final rows = await customSelect(
      _storedChapters,
      variables: _storedChaptersOf(origin, bookUrl),
      readsFrom: {readerChapterContents},
    ).get();
    return rows.map((row) => row.read<String>('chapterUrl')).toSet();
  }

  /// 這本書目錄的章數、要下載的章數，與其中還沒有正文的章數。在資料庫裡數完
  /// 只傳回一列：開 App 時書架上每本書都要問一次，不必把整份目錄讀出來。
  ///
  /// 要下載的條件同 `chapterIsDownloadable`，改了其中一邊，
  /// `missing_chapter_count_test.dart` 會失敗。
  Future<({int total, int downloadable, int missing})> countMissingChapters({
    required String origin,
    required String bookUrl,
  }) async {
    final row = await customSelect(
      '''
          SELECT count(*) AS total,
            count(*) FILTER (WHERE downloadable) AS downloadable,
            count(*) FILTER (
              WHERE downloadable AND url NOT IN ($_storedChapters)
            ) AS missing
          FROM (
            SELECT url,
              url != '' AND NOT isVolume AND (NOT isVip OR isPay)
                AS downloadable
            FROM chapters WHERE bookUrl = ?
          )
          ''',
      variables: [
        ..._storedChaptersOf(origin, bookUrl),
        Variable.withString(bookUrl),
      ],
      readsFrom: {readerChapterContents, attachedDatabase.chapters},
    ).getSingle();
    return (
      total: row.read<int>('total'),
      downloadable: row.read<int>('downloadable'),
      missing: row.read<int>('missing'),
    );
  }

  /// 已下載好、正文裡有插圖標記的章節網址與正文（ADR 0050）。只在還原
  /// 備份後要補抓插圖時讀，平常不掃整本正文。
  Future<Map<String, String>> getStoredContentsWithIllustrations({
    required String origin,
    required String bookUrl,
  }) async {
    final rows = await customSelect(
      '''
          SELECT chapterUrl, content
          FROM reader_chapter_contents
          WHERE origin = ?
            AND bookUrl = ?
            AND status = ?
            AND instr(content, '<img') > 0
          ''',
      variables: [
        Variable.withString(origin),
        Variable.withString(bookUrl),
        Variable.withInt(ReaderChapterContentStatus.ready.code),
      ],
      readsFrom: {readerChapterContents},
    ).get();
    return {
      for (final row in rows)
        row.read<String>('chapterUrl'): row.read<String>('content'),
    };
  }

  /// 已下載好正文的章節網址與正文的位元組數，全書進度照它算每章多長。
  /// `octet_length` 從資料列的標頭就讀得到長度，不用把正文讀出來：3000 章
  /// 約 10–25ms，`length` 要逐字數、約 200ms（2026-11-02 在電腦上量）。
  ///
  /// [displayableOnly] 只留有字可顯示的，同
  /// [ReaderChapterContentEntry.hasDisplayContent]：空的、只有空白的不算。
  /// 要讀出正文才知道，但只在資料庫的 isolate 裡讀，不傳回來。
  Future<Map<String, int>> getStoredContentBytes({
    required String origin,
    required String bookUrl,
    bool displayableOnly = false,
  }) async {
    final rows = await customSelect(
      '''
          SELECT chapterUrl, octet_length(content) AS bytes
          FROM reader_chapter_contents
          WHERE origin = ?
            AND bookUrl = ?
            AND status = ?
            AND content IS NOT NULL
            ${displayableOnly ? "AND trim(content, ?) != ''" : ''}
          ''',
      variables: [
        Variable.withString(origin),
        Variable.withString(bookUrl),
        Variable.withInt(ReaderChapterContentStatus.ready.code),
        if (displayableOnly) Variable.withString(_trimmedByDart),
      ],
      readsFrom: {readerChapterContents},
    ).get();
    return {
      for (final row in rows)
        row.read<String>('chapterUrl'): row.read<int>('bytes'),
    };
  }

  Future<void> saveContent({
    required String contentKey,
    required String origin,
    required String bookUrl,
    required String chapterUrl,
    required int chapterIndex,
    required String content,
    required int updatedAt,
    ReaderChapterContentStatus status = ReaderChapterContentStatus.ready,
    String? failureMessage,
  }) {
    return into(readerChapterContents).insertOnConflictUpdate(
      ReaderChapterContentsCompanion.insert(
        contentKey: contentKey,
        origin: origin,
        bookUrl: bookUrl,
        chapterUrl: chapterUrl,
        chapterIndex: chapterIndex,
        content: Value(content),
        status: Value(status.code),
        failureMessage: Value(failureMessage),
        updatedAt: updatedAt,
      ),
    );
  }

  /// 這一章還沒有存好的正文時才存（之前只存了失敗的照蓋），存了是 true。
  /// 閱讀器預載、書架自動下載、匯出補抓這類自動補抓用它：抓的期間使用者
  /// 借來或重新取得的正文，不被晚到的結果蓋掉（ADR 0080）。
  Future<bool> fillContent({
    required String contentKey,
    required String origin,
    required String bookUrl,
    required String chapterUrl,
    required int chapterIndex,
    required String content,
    required int updatedAt,
  }) => transaction(() async {
    if (await hasReadyContent(contentKey: contentKey)) return false;
    await saveContent(
      contentKey: contentKey,
      origin: origin,
      bookUrl: bookUrl,
      chapterUrl: chapterUrl,
      chapterIndex: chapterIndex,
      content: content,
      updatedAt: updatedAt,
    );
    return true;
  });

  Future<void> saveFailure({
    required String contentKey,
    required String origin,
    required String bookUrl,
    required String chapterUrl,
    required int chapterIndex,
    required String message,
    required int updatedAt,
  }) {
    return saveContent(
      contentKey: contentKey,
      origin: origin,
      bookUrl: bookUrl,
      chapterUrl: chapterUrl,
      chapterIndex: chapterIndex,
      content: message,
      updatedAt: updatedAt,
      status: ReaderChapterContentStatus.failed,
      failureMessage: message,
    );
  }

  /// 一對一確認改址的章，和目錄在同一筆交易改鍵。新網址若已有完整正文
  /// 就沿用；空白或下載失敗不能蓋過舊網址的離線內容。不把大段正文讀回來。
  Future<void> moveChapters({
    required String origin,
    required String bookUrl,
    required Map<String, ({String url, int index})> moved,
  }) async {
    if (moved.isEmpty) return;
    String key(String url) =>
        contentKey(origin: origin, bookUrl: bookUrl, chapterUrl: url);
    final ready = ReaderChapterContentStatus.ready.code;
    await batch((b) {
      for (final move in moved.entries) {
        final old = key(move.key);
        final next = key(move.value.url);
        b.customStatement(
          '''
          DELETE FROM reader_chapter_contents WHERE contentKey = ?
          AND EXISTS (SELECT 1 FROM reader_chapter_contents
            WHERE contentKey = ? AND status = ?
            AND length(trim(content, ?)) > 0)
        ''',
          [old, next, ready, _trimmedByDart],
        );
        b.customStatement(
          '''
          UPDATE OR REPLACE reader_chapter_contents
          SET contentKey = ?, chapterUrl = ?, chapterIndex = ?
          WHERE contentKey = ? AND status = ? AND length(trim(content, ?)) > 0
        ''',
          [next, move.value.url, move.value.index, old, ready, _trimmedByDart],
        );
      }
    });
    notifyUpdates({
      TableUpdate.onTable(readerChapterContents, kind: UpdateKind.update),
    });
  }

  /// 書源換了網址（[from] → [to]）：已存的正文改記新網址，鍵（[contentKey]
  /// 含書源網址）跟著重算，已下載的章節照樣讀得到。新鍵已經有一筆時以搬過去
  /// 的這筆為準；例外是搬過去的是抓取失敗的紀錄、新鍵那筆是已存好的正文
  /// （不是失敗紀錄）：好的正文留著，搬過去的失敗紀錄丟掉。
  Future<void> moveOrigin(String from, String to) async {
    await customStatement(
      'UPDATE OR REPLACE chapter_file_moves SET origin = ? WHERE origin = ?',
      [to, from],
    );
    final rows =
        await (selectOnly(readerChapterContents)
              ..addColumns([
                readerChapterContents.contentKey,
                readerChapterContents.bookUrl,
                readerChapterContents.chapterUrl,
                readerChapterContents.status,
              ])
              ..where(readerChapterContents.origin.equals(from)))
            .get();
    if (rows.isEmpty) return;
    await batch((b) {
      for (final row in rows) {
        final oldKey = row.read(readerChapterContents.contentKey)!;
        final newKey = contentKey(
          origin: to,
          bookUrl: row.read(readerChapterContents.bookUrl)!,
          chapterUrl: row.read(readerChapterContents.chapterUrl)!,
        );
        if (row.read(readerChapterContents.status) ==
            ReaderChapterContentStatus.failed.code) {
          b.customStatement(
            'DELETE FROM reader_chapter_contents WHERE contentKey = ? '
            'AND EXISTS (SELECT 1 FROM reader_chapter_contents '
            'WHERE contentKey = ? AND status <> ?)',
            [oldKey, newKey, ReaderChapterContentStatus.failed.code],
          );
        }
        b.customStatement(
          'UPDATE OR REPLACE reader_chapter_contents '
          'SET contentKey = ?, origin = ? WHERE contentKey = ?',
          [newKey, to, oldKey],
        );
      }
    });
    notifyUpdates({
      TableUpdate.onTable(readerChapterContents, kind: UpdateKind.update),
    });
  }

  Future<void> deleteByBook(String origin, String bookUrl) {
    return (delete(
      readerChapterContents,
    )..where((t) => t.origin.equals(origin) & t.bookUrl.equals(bookUrl))).go();
  }

  /// 刪掉不屬於書架上任何一本書的正文：書已經不在資料庫裡，或還在但不在
  /// 書架上、或書換了書源（鍵含書源網址，舊書源的正文再也讀不到）。
  /// [except] 裡的書（正開著）不動。
  Future<int> deleteNotOnShelf({Set<String> except = const {}}) {
    final books = attachedDatabase.books;
    final owner = selectOnly(books)
      ..addColumns([books.bookUrl])
      ..where(
        books.isInBookshelf.equals(true) &
            books.bookUrl.equalsExp(readerChapterContents.bookUrl) &
            books.origin.equalsExp(readerChapterContents.origin),
      );
    return (delete(
      readerChapterContents,
    )..where((t) => notExistsQuery(owner) & t.bookUrl.isNotIn(except))).go();
  }
}
