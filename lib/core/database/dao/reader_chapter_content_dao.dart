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

  /// 同 [ReaderChapterContentEntry.isReadable]：單一章「讀不讀得到」都用這個
  /// 條件，參數照 [_readableArgs]。沒有正文（NULL）時是 false，不是 NULL，前面
  /// 可以直接加 NOT。
  static const String _readable =
      "(status = ? AND trim(coalesce(content, ''), ?) != '')";

  /// 一次看很多章「已下載」時用的條件：已下載清單、缺哪幾章、章數與大小都
  /// 照它，參數只有狀態。
  static final String _stored = "(status = ? AND ${hasText('content')})";

  /// [column] 這一欄的正文有沒有字，也給要和別的表一起問的查詢用。長度從標頭
  /// 就讀得到，超過三千位元組的直接算有字，短的才讀出來看是不是空白（和標頭在
  /// 同一頁，不多讀檔）。
  ///
  /// 和 [_readable] 只差在三千位元組以上、整章都是空白的：抓下來、匯入與還原
  /// 都不收只有空白的，那只可能是舊版留下的，打開那一章時照樣重抓。
  static String hasText(String column) =>
      '(octet_length($column) > 0 AND (octet_length($column) > 3000 '
      "OR trim($column, '$_trimmedByDart') != ''))";
  static final List<Object> _readableArgs = [
    ReaderChapterContentStatus.ready.code,
    _trimmedByDart,
  ];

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

  /// 備份、分享與掃描只取書架上同一書源的正文。一批最多 [batchBytes]
  /// （超過的單章自成一批）。每批讀完先放開資料庫，再交給呼叫端壓縮、寫檔。
  Stream<List<ReaderChapterContentEntry>> readyBatches(
    Map<String, String> shelfOrigins, {
    required int batchBytes,
    void Function(int bytes)? checkEntrySize,
  }) async* {
    if (shelfOrigins.isEmpty) return;
    final book = shelfOrigins.length == 1 ? shelfOrigins.entries.single : null;
    String? after;
    var rest = const <String>[];
    do {
      final batch = await transaction(() async {
        final sizes = await _readySizes(book, after, rest);
        if (rest.isEmpty) {
          after = sizes.length < _pageSize
              ? null
              : sizes.last.read<String>('contentKey');
        }
        rest = const [];
        final keys = <String>[];
        var bytes = 0;
        for (var i = 0; i < sizes.length; i++) {
          final row = sizes[i];
          if (book == null &&
              shelfOrigins[row.read<String>('bookUrl')] !=
                  row.read<String>('origin')) {
            continue;
          }
          final size = row.readNullable<int>('bytes') ?? 0;
          if (keys.isNotEmpty && bytes + size > batchBytes) {
            // 單本先用書的索引查再排序，別為這頁剩下的幾章重掃整本。
            // 留下的是固定的正文鍵。狀態與長度留到要取文的那筆交易再核對。
            if (book != null) {
              rest = [
                for (final entry in sizes.skip(i))
                  entry.read<String>('contentKey'),
              ];
            } else {
              after = sizes[i - 1].read<String>('contentKey');
            }
            break;
          }
          checkEntrySize?.call(size);
          keys.add(row.read<String>('contentKey'));
          bytes += size;
        }
        if (keys.isEmpty) return const <ReaderChapterContentEntry>[];
        // 這筆交易已核對同一本書、同一來源與可讀狀態。單本不必每章
        // 再傳一遍兩個網址，保留章節本身的欄位即可。
        if (book != null) {
          final rows = await customSelect(
            'SELECT contentKey, chapterIndex, chapterUrl, content, updatedAt, failureMessage '
            'FROM reader_chapter_contents '
            "WHERE contentKey IN (${List.filled(keys.length, '?').join(',')}) ORDER BY contentKey",
            variables: [for (final key in keys) Variable.withString(key)],
            readsFrom: {readerChapterContents},
          ).get();
          return [
            for (final row in rows)
              ReaderChapterContentEntry(
                bookUrl: book.key,
                origin: book.value,
                status: ReaderChapterContentStatus.ready,
                contentKey: row.read<String>('contentKey'),
                chapterIndex: row.read<int>('chapterIndex'),
                chapterUrl: row.read<String>('chapterUrl'),
                content: row.readNullable<String>('content'),
                updatedAt: row.read<int>('updatedAt'),
                failureMessage: row.readNullable<String>('failureMessage'),
              ),
          ];
        }
        final rows =
            await (select(readerChapterContents)
                  ..where((t) => t.contentKey.isIn(keys))
                  ..orderBy([(t) => OrderingTerm.asc(t.contentKey)]))
                .get();
        return rows.map(_entryOf).toList();
      });
      if (batch.isNotEmpty) yield batch;
    } while (after != null || rest.isNotEmpty);
  }

  static const _pageSize = 256;

  /// 欄位前的 + 不讓 SQLite 拿該欄選索引。剛還原還沒統計時也要讓
  /// 全書架走正文鍵，單本走書的索引，單頁剩下的部分直接比對正文鍵。
  Future<List<QueryRow>> _readySizes(
    MapEntry<String, String>? book,
    String? after,
    List<String> rest,
  ) {
    final ready = Variable.withInt(ReaderChapterContentStatus.ready.code);
    if (book == null) {
      return customSelect(
        '''
        SELECT contentKey, bookUrl, origin, octet_length(content) AS bytes
        FROM reader_chapter_contents
        WHERE +status = ? ${after == null ? '' : 'AND contentKey > ?'}
        ORDER BY contentKey LIMIT $_pageSize
        ''',
        variables: [ready, if (after != null) Variable.withString(after)],
        readsFrom: {readerChapterContents},
      ).get();
    }
    final scope = rest.isEmpty
        ? 'status = ? AND bookUrl = ? AND origin = ?'
              "${after == null ? '' : ' AND +contentKey > ?'} ORDER BY +contentKey LIMIT $_pageSize"
        : '+status = ? AND +bookUrl = ? AND +origin = ?'
              " AND contentKey IN (${List.filled(rest.length, '?').join(',')}) ORDER BY contentKey";
    return customSelect(
      'SELECT contentKey, octet_length(content) AS bytes '
      'FROM reader_chapter_contents WHERE $scope',
      variables: [
        ready,
        Variable.withString(book.key),
        Variable.withString(book.value),
        if (rest.isNotEmpty)
          for (final key in rest) Variable.withString(key)
        else if (after != null)
          Variable.withString(after),
      ],
      readsFrom: {readerChapterContents},
    ).get();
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

  /// 這一章有沒有存好、打開看得到字的正文（[_readable]）：只有空白的不算，
  /// 補抓到的可以換掉它。
  Future<bool> hasReadyContent({required String contentKey}) async {
    final row = await customSelect(
      '''
          SELECT 1
          FROM reader_chapter_contents
          WHERE contentKey = ? AND $_readable
          LIMIT 1
          ''',
      variables: [
        Variable.withString(contentKey),
        for (final arg in _readableArgs) Variable(arg),
      ],
      readsFrom: {readerChapterContents},
    ).getSingleOrNull();
    return row != null;
  }

  /// 清單和缺章統計共用同一份查詢，正文長度與章數也沿用 [_stored]。
  static final String _storedChapters =
      '''
          SELECT chapterUrl
          FROM reader_chapter_contents
          WHERE origin = ? AND bookUrl = ? AND $_stored
          ''';

  static List<Variable> _storedChaptersOf(String origin, String bookUrl) => [
    Variable.withString(origin),
    Variable.withString(bookUrl),
    Variable(ReaderChapterContentStatus.ready.code),
  ];

  /// 已下載好正文的章節網址。用網址而不是章節序號：目錄中間插入章節時
  /// 序號會位移，網址（也是 [contentKey] 的一部分）不會。空的、只有空白的不算
  /// 已下載（[_stored]），書架自動下載才會補抓。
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

  /// 已下載好正文的章節網址與正文的位元組數，全書進度照它算每章多長。算不算
  /// 已下載和 [getStoredChapterUrls] 同一個條件（[_stored]）。
  /// `octet_length` 從資料列的標頭就讀得到長度，不用把正文讀出來：3000 章
  /// 約 10–25ms，`length` 要逐字數、約 200ms（2026-11-02 在電腦上量）。
  Future<Map<String, int>> getStoredContentBytes({
    required String origin,
    required String bookUrl,
  }) async {
    final rows = await customSelect(
      '''
          SELECT chapterUrl, octet_length(content) AS bytes
          FROM reader_chapter_contents
          WHERE origin = ? AND bookUrl = ? AND $_stored
          ''',
      variables: _storedChaptersOf(origin, bookUrl),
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
    await batch((b) {
      for (final move in moved.entries) {
        final old = key(move.key);
        final next = key(move.value.url);
        b.customStatement(
          '''
          DELETE FROM reader_chapter_contents WHERE contentKey = ?
          AND EXISTS (SELECT 1 FROM reader_chapter_contents
            WHERE contentKey = ? AND $_readable)
        ''',
          [old, next, ..._readableArgs],
        );
        b.customStatement(
          '''
          UPDATE OR REPLACE reader_chapter_contents
          SET contentKey = ?, chapterUrl = ?, chapterIndex = ?
          WHERE contentKey = ? AND $_readable
        ''',
          [next, move.value.url, move.value.index, old, ..._readableArgs],
        );
      }
    });
    notifyUpdates({
      TableUpdate.onTable(readerChapterContents, kind: UpdateKind.update),
    });
  }

  /// 書源換了網址（[from] → [to]）：已存的正文改記新網址，鍵（[contentKey]
  /// 含書源網址）跟著重算，已下載的章節照樣讀得到。新鍵已經有一筆時以搬過去
  /// 的這筆為準；例外是新鍵那筆讀得到、搬過去的讀不到（抓取失敗、沒抓完或
  /// 只有空白，[_readable]）：讀得到的留著，搬過去的丟掉。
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
        b.customStatement(
          'DELETE FROM reader_chapter_contents '
          'WHERE contentKey = ? AND NOT $_readable '
          'AND EXISTS (SELECT 1 FROM reader_chapter_contents '
          'WHERE contentKey = ? AND $_readable)',
          [oldKey, ..._readableArgs, newKey, ..._readableArgs],
        );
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
  ///
  /// 每次開 App 都跑，多半一筆都不用刪：先在索引上一本跳一本找出有哪些書，
  /// 只刪不在書架上的，不掃整張表（正文就存在那張表裡）。
  Future<int> deleteNotOnShelf({Set<String> except = const {}}) =>
      transaction(() async {
        // 沒有書源的書存成 NULL，正文存成空字串，是同一本。
        final rows = await customSelect(
          '''
          WITH RECURSIVE
          origins(o) AS (
            SELECT min(origin) FROM reader_chapter_contents
            UNION ALL
            SELECT (SELECT min(c.origin) FROM reader_chapter_contents c
                    WHERE c.origin > origins.o)
            FROM origins WHERE origins.o IS NOT NULL
          ),
          owners(o, u) AS (
            SELECT origins.o, (SELECT min(c.bookUrl)
                               FROM reader_chapter_contents c
                               WHERE c.origin = origins.o)
            FROM origins WHERE origins.o IS NOT NULL
            UNION ALL
            SELECT owners.o, (SELECT min(c.bookUrl)
                              FROM reader_chapter_contents c
                              WHERE c.origin = owners.o
                                AND c.bookUrl > owners.u)
            FROM owners WHERE owners.u IS NOT NULL
          )
          SELECT o, u FROM owners WHERE u IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM books b WHERE b.bookUrl = owners.u
              AND coalesce(b.origin, '') = owners.o AND b.isInBookshelf = 1
          )
          ''',
          readsFrom: {readerChapterContents, attachedDatabase.books},
        ).get();
        var deleted = 0;
        for (final row in rows) {
          final url = row.read<String>('u');
          if (except.contains(url)) continue;
          deleted +=
              await (delete(readerChapterContents)..where(
                    (t) =>
                        t.origin.equals(row.read<String>('o')) &
                        t.bookUrl.equals(url),
                  ))
                  .go();
        }
        return deleted;
      });
}
