import 'package:drift/drift.dart';

import '../../models/book/book_chapter.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';
import 'book_dao.dart';

part 'chapter_dao.g.dart';

@DriftAccessor(tables: [Chapters])
class ChapterDao extends DatabaseAccessor<AppDatabase> with _$ChapterDaoMixin {
  ChapterDao(super.db);

  // 目錄與抓正文時補上的章名都可能原地改寫，單靠資料列編號看不出變動。
  // 讓每本書的章序有自己的通知，跟著 Drift 的交易提交、回復及跨連線轉送。
  // 這是通知用的名字，沒有實體資料表。
  static const _titleChange = 'chapters:titles:';

  void _notifyTitles(Iterable<String> urls) =>
      notifyUpdates({for (final url in urls) TableUpdate('$_titleChange$url')});

  /// 同一筆交易裡換過目錄或補正過章名的書。
  static Iterable<String> changedTitleBooks(Set<TableUpdate> updates) sync* {
    for (final update in updates) {
      if (update.table.startsWith(_titleChange)) {
        yield update.table.substring(_titleChange.length);
      }
    }
  }

  /// [getByBook] 一批最多讀這麼多章。查詢在背景執行緒，但結果傳回主執行緒
  /// 轉成章節是一口氣做完：五千章在電腦上一次就佔住主執行緒 3–10ms，手機
  /// 上會掉好幾幀；兩百章一批在手機上約 1–2ms（ADR 0018）。
  static const int _readBatch = 200;

  /// 整本目錄，照序號排。分批讀，包在同一個交易裡，讀到的是同一個時間點
  /// 的目錄。
  Future<List<BookChapter>> getByBook(String bookUrl) async {
    final all = <BookChapter>[];
    await readBatches(bookUrl, all.addAll);
    return all;
  }

  /// 開頭 [count] 章，照序號排。
  Future<List<BookChapter>> getFirst(String bookUrl, int count) =>
      (select(chapters)
            ..where((t) => t.bookUrl.equals(bookUrl))
            ..orderBy([
              (t) => OrderingTerm(expression: t.index),
              (t) => OrderingTerm(expression: t.url),
            ])
            ..limit(count))
          .get();

  /// 分享書架時每批直接寫入，避免把全書目錄同時放進記憶體。
  Future<void> readBatches(
    String bookUrl,
    void Function(List<BookChapter>) consume,
  ) => transaction(() async {
    // 照上一批最後一章接著找，不從頭數：一萬章的目錄用 OFFSET 會重讀十幾遍。
    BookChapter? last;
    while (true) {
      final after = last;
      final batch =
          await (select(chapters)
                ..where((t) {
                  final inBook = t.bookUrl.equals(bookUrl);
                  if (after == null) return inBook;
                  return inBook &
                      t.index.isBiggerOrEqualValue(after.index) &
                      (t.index.isBiggerThanValue(after.index) |
                          t.url.isBiggerThanValue(after.url));
                })
                ..orderBy([
                  (t) => OrderingTerm(expression: t.index),
                  (t) => OrderingTerm(expression: t.url),
                ])
                ..limit(_readBatch))
              .get();
      if (batch.isNotEmpty) consume(batch);
      if (batch.length < _readBatch) return;
      last = batch.last;
    }
  });

  /// 背景更新目錄時按章節檔名沿用已存的字數。一次查出需要的欄位，
  /// 讓書源處理資料期間，閱讀器仍可寫入進度。
  Future<Map<String, String>> wordCountsByBook(String bookUrl) async {
    final query = selectOnly(chapters)
      ..addColumns([chapters.index, chapters.title, chapters.wordCount])
      ..where(
        chapters.bookUrl.equals(bookUrl) &
            chapters.wordCount.isNotNull() &
            chapters.wordCount.equals('').not(),
      )
      ..orderBy([
        OrderingTerm(expression: chapters.index),
        OrderingTerm(expression: chapters.url),
      ]);
    return {
      for (final row in await query.get())
        BookChapter.fileNameFor(
          row.read(chapters.index)!,
          row.read(chapters.title)!,
        ): row.read(
          chapters.wordCount,
        )!,
    };
  }

  Stream<List<BookChapter>> watchByBook(String bookUrl) {
    return (select(chapters)
          ..where((t) => t.bookUrl.equals(bookUrl))
          ..orderBy([(t) => OrderingTerm(expression: t.index)]))
        .watch();
  }

  /// 這本書還沒有目錄時才存 [chapterList]，傳回有沒有存：已經有的（例如背景
  /// 檢查更新剛換上的新目錄）不拿畫面手上那份舊的蓋回去。
  Future<bool> insertChaptersIfNone(
    String bookUrl,
    List<BookChapter> chapterList,
  ) => transaction(() async {
    if (chapterList.isEmpty) return false;
    final existing =
        await (selectOnly(chapters)
              ..addColumns([chapters.url])
              ..where(chapters.bookUrl.equals(bookUrl))
              ..limit(1))
            .get();
    if (existing.isNotEmpty) return false;
    await insertChapters(chapterList);
    return true;
  });

  /// 開書時發現缺目錄才抓取。等書源回覆期間已經補上的，以庫內那份為準。
  Future<List<BookChapter>> fillMissingChapters(
    String bookUrl,
    List<BookChapter> fetched, {
    BookRevision? revision,
  }) => transaction(() async {
    if (revision != null &&
        await attachedDatabase.bookDao.revisionOf(bookUrl) != revision) {
      return <BookChapter>[];
    }
    if (await insertChaptersIfNone(bookUrl, fetched)) return fetched;
    return getByBook(bookUrl);
  });

  // Drift 的批次會在呼叫端逐列產生 SQL。完整章節的欄位固定，沿用表定義
  // 產生一次，衝突時取新列的值，包含要清空的 nullable 欄位。
  late final _chapterColumns = chapters.$columns.map((c) => c.$name).toList();
  late final String _chapterUpsert = _buildChapterUpsert();

  String _buildChapterUpsert() {
    final keys = chapters.$primaryKey.map((c) => c.$name).toSet();
    final fields = _chapterColumns.map((name) => '"$name"').join(', ');
    final target = keys.map((name) => '"$name"').join(', ');
    final values = List.filled(_chapterColumns.length, '?').join(', ');
    final updates = [
      for (final name in _chapterColumns)
        if (!keys.contains(name)) '"$name" = excluded."$name"',
    ].join(', ');
    return 'INSERT INTO "${chapters.actualTableName}" ($fields) VALUES ($values) '
        'ON CONFLICT ($target) DO UPDATE SET $updates';
  }

  /// 每批只準備有限筆參數，等資料庫接手後再準備下一批。
  /// 同一本目錄共用一個交易，寫到一半失敗時連同前面的批次一起還原。
  Future<void> insertChapters(List<BookChapter> chapterList) async {
    if (chapterList.isEmpty) return;
    // 呼叫端可能在等待交易時重用清單或修改章節。各批都寫入呼叫當下的值。
    final snapshot = [for (final chapter in chapterList) chapter.copyWith()];
    const writeBatch = 200;
    final context = GenerationContext.fromDb(this);
    final updates = [TableUpdate.onTable(chapters, kind: UpdateKind.insert)];
    await transaction(() async {
      final urls = <String>{};
      for (var start = 0; start < snapshot.length; start += writeBatch) {
        final end = (start + writeBatch).clamp(0, snapshot.length);
        await batch((b) {
          for (var i = start; i < end; i++) {
            urls.add(snapshot[i].bookUrl);
            final row = BookChapterToInsertable(snapshot[i])
                .toInsertable()
                .toColumns(false);
            b.customStatement(_chapterUpsert, [
              for (final name in _chapterColumns)
                (row[name] as Variable).mapToSimpleValue(context),
            ], updates);
          }
        });
      }
      _notifyTitles(urls);
    });
  }

  /// 抓正文時書源規則可能改了章節的欄位（例如 `variable`），寫回目錄裡
  /// 已有的那一列。序號沿用資料庫現在的值：呼叫端手上的章節是開始抓之前
  /// 的快照，這段時間書架檢查可能在目錄中間插了章節，序號已經位移。
  /// 目錄裡已經沒有這一章就不寫，不把舊目錄的章節加回去。付費標記也沿用
  /// 資料庫的：那是目錄規則給的，快照可能是改付費之前的。
  Future<void> updateFetchedChapter(BookChapter chapter) {
    return transaction(() async {
      final current = await getByUrl(chapter.bookUrl, chapter.url);
      if (current == null) return;
      final saved = chapter.copyWith(
        index: current.index,
        isVip: current.isVip,
        isPay: current.isPay,
      );
      await into(
        chapters,
      ).insertOnConflictUpdate(BookChapterToInsertable(saved).toInsertable());
      if (saved.title != current.title) _notifyTitles([saved.bookUrl]);
    });
  }

  /// 這本書目錄裡網址是 [url] 的那一章。
  Future<BookChapter?> getByUrl(String bookUrl, String url) {
    return (select(chapters)
          ..where((t) => t.bookUrl.equals(bookUrl) & t.url.equals(url)))
        .getSingleOrNull();
  }

  Future<BookChapter?> getChapter(String bookUrl, int index) {
    return (select(chapters)
          ..where((t) => t.bookUrl.equals(bookUrl) & t.index.equals(index)))
        .getSingleOrNull();
  }

  Future<List<String>> titlesByBook(String bookUrl) =>
      _orderedColumn(bookUrl, chapters.title);

  Future<List<String>> urlsByBook(String bookUrl) =>
      _orderedColumn(bookUrl, chapters.url);

  /// 這本書的目錄裡不只一章叫 [title]（分卷各有「第一章」、好幾個「番外」）：
  /// 只看章名認不出是哪一章，閱讀進度要連章節序號一起看。
  Future<bool> titleRepeats(String bookUrl, String title) async {
    final count = chapters.url.count();
    final query = selectOnly(chapters)
      ..addColumns([count])
      ..where(chapters.bookUrl.equals(bookUrl) & chapters.title.equals(title));
    final row = await query.getSingle();
    return (row.read(count) ?? 0) > 1;
  }

  /// 同 [titleRepeats]，一次問很多本：[titles] 是書的網址到要問的章名，傳回
  /// 重複的那幾本。章名沒有索引，每本都要翻它的目錄，所以分批問，讓其他查詢
  /// （翻頁存進度）插得進來。
  Future<Set<String>> booksWithRepeatedTitle(Map<String, String> titles) async {
    const batch = 20;
    final asked = titles.entries.toList();
    final repeated = <String>{};
    for (var start = 0; start < asked.length; start += batch) {
      final part = asked.skip(start).take(batch);
      final rows = await customSelect(
        '''
        WITH asked(book, name) AS (VALUES ${part.map((_) => '(?, ?)').join(', ')})
        SELECT book FROM asked WHERE (
          SELECT count(*) FROM (
            SELECT 1 FROM chapters c
            WHERE c.bookUrl = asked.book AND c.title = asked.name LIMIT 2
          )
        ) > 1
        ''',
        variables: [
          for (final MapEntry(:key, :value) in part) ...[
            Variable.withString(key),
            Variable.withString(value),
          ],
        ],
        readsFrom: {chapters},
      ).get();
      repeated.addAll(rows.map((row) => row.read<String>('book')));
    }
    return repeated;
  }

  /// 和完整目錄相同的順序，讓章名和本地漫畫每一話的識別對得上。
  Future<List<String>> _orderedColumn(
    String bookUrl,
    Expression<String> column,
  ) {
    final query = selectOnly(chapters)
      ..addColumns([column])
      ..where(chapters.bookUrl.equals(bookUrl))
      ..orderBy([
        OrderingTerm(expression: chapters.index),
        OrderingTerm(expression: chapters.url),
      ]);
    return query.map((row) => row.read(column)!).get();
  }

  /// 這本書目前的目錄裡這個網址的章節序號；目錄裡沒有這一章時回傳 null。
  Future<int?> indexOfUrl(String bookUrl, String url) async =>
      (await getByUrl(bookUrl, url))?.index;

  /// 整份換掉這本書的目錄，不留舊目錄的章節佔著序號。
  Future<void> replaceByBook(String bookUrl, List<BookChapter> chapterList) {
    return transaction(() async {
      await deleteByBook(bookUrl);
      await insertChapters(chapterList);
    });
  }

  Future<void> deleteByBook(String bookUrl) async {
    final removed = await (delete(
      chapters,
    )..where((t) => t.bookUrl.equals(bookUrl))).go();
    if (removed > 0) _notifyTitles([bookUrl]);
  }

  /// 刪掉不屬於書架上任何一本書的目錄；[except] 裡的書（正開著）不動。同正文
  /// 那邊，先在索引上找出有哪些書，不掃整張目錄表。
  Future<int> deleteNotOnShelf({Set<String> except = const {}}) =>
      transaction(() async {
        // 欄名不能和目錄表的欄位相同，不然子查詢比到的是那一列自己。
        final rows = await customSelect(
          '''
          WITH RECURSIVE owners(owner) AS (
            SELECT min(bookUrl) FROM chapters
            UNION ALL
            SELECT (SELECT min(c.bookUrl) FROM chapters c
                    WHERE c.bookUrl > owners.owner)
            FROM owners WHERE owners.owner IS NOT NULL
          )
          SELECT owner FROM owners WHERE owner IS NOT NULL AND NOT EXISTS (
            SELECT 1 FROM books b
            WHERE b.bookUrl = owners.owner AND b.isInBookshelf = 1
          )
          ''',
          readsFrom: {chapters, attachedDatabase.books},
        ).get();
        var deleted = 0;
        for (final row in rows) {
          final url = row.read<String>('owner');
          if (except.contains(url)) continue;
          deleted += await (delete(
            chapters,
          )..where((t) => t.bookUrl.equals(url))).go();
        }
        return deleted;
      });
}
