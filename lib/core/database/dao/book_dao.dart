import 'dart:convert';
import 'dart:math' show max;

import 'package:drift/drift.dart';

import '../../models/book/book.dart';
import '../../models/source/book_source_kind.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';

part 'book_dao.g.dart';

/// 同一網址刪除重加、換源或還原後，舊工作不能再寫。翻頁、更新目錄和
/// 編輯資料仍屬同一本，寫入各自負責的欄位。
typedef BookRevision = ({String url, int revision});

extension BookWrites on BookDao {
  Future<BookRevision> revisionOf(String url) async {
    final row = await customSelect(
      'SELECT revision FROM temp.book_revisions WHERE url = ?',
      variables: [Variable.withString(url)],
    ).getSingleOrNull();
    return (url: url, revision: row?.read<int>('revision') ?? 0);
  }

  /// 背景工作排隊時記住當下的書。整批讀取，避免為每本書各查一次。
  Future<List<BookRevision>> shelfRevisions(bool Function(Book) include) =>
      transaction(() async {
        final changed = await customSelect(
          'SELECT url, revision FROM temp.book_revisions',
        ).get();
        final revisions = {
          for (final row in changed)
            row.read<String>('url'): row.read<int>('revision'),
        };
        return [
          for (final book in await getInBookshelf())
            if (include(book))
              (url: book.bookUrl, revision: revisions[book.bookUrl] ?? 0),
        ];
      });

  /// 在取代或移除書籍的交易內呼叫。
  Future<void> invalidateWrites(String url) => customStatement(
    '''
    INSERT INTO temp.book_revisions (url, revision) VALUES (?, 1)
    ON CONFLICT(url) DO UPDATE SET revision = revision + 1
  ''',
    [url],
  );

  /// 本地書換到新檔案：[from] 那一版的書現在是 [toUrl]。舊的一列刪掉、新的
  /// 一列寫好之後，在同一個交易裡呼叫，換檔退回時一起退回。
  Future<void> recordMove(BookRevision from, String toUrl) async {
    final to = await revisionOf(toUrl);
    await customStatement(
      'INSERT OR REPLACE INTO temp.book_moves '
      '(url, revision, to_url, to_revision) VALUES (?, ?, ?, ?)',
      [from.url, from.revision, to.url, to.revision],
    );
  }

  /// [opened] 那本書現在在哪裡：沒動過就是它自己，換了檔案就是新的位置
  /// （換過幾次都跟得到）。移出、換源或還原成另一本之後是 null。
  Future<BookRevision?> locate(BookRevision opened) async {
    var at = opened;
    while (await revisionOf(at.url) != at) {
      final move = await customSelect(
        'SELECT to_url, to_revision FROM temp.book_moves '
        'WHERE url = ? AND revision = ?',
        variables: [Variable.withString(at.url), Variable.withInt(at.revision)],
      ).getSingleOrNull();
      if (move == null) return null;
      at = (
        url: move.read<String>('to_url'),
        revision: move.read<int>('to_revision'),
      );
    }
    return at;
  }

  /// 只有網址、沒記版本的（畫面手上的書）：[url] 已經沒有書、是換了檔案的，
  /// 傳回現在的網址；其他照原樣。
  Future<String> currentUrlOf(String url) async =>
      url.startsWith('local://') ? transaction(() => _movedUrlOf(url)) : url;

  Future<String> _movedUrlOf(String url) async {
    if (await getByUrl(url) != null) return url;
    final move = await customSelect(
      'SELECT revision FROM temp.book_moves WHERE url = ? '
      'ORDER BY revision DESC LIMIT 1',
      variables: [Variable.withString(url)],
    ).getSingleOrNull();
    if (move == null) return url;
    final at = await locate((url: url, revision: move.read<int>('revision')));
    return at?.url ?? url;
  }

  /// 檢查與寫入是同一個交易，等網路或搬檔都放在外面。
  Future<T?> writeIfCurrent<T>(
    BookRevision revision,
    Future<T> Function() write,
  ) => transaction(() async {
    if (await revisionOf(revision.url) != revision) return null;
    return write();
  });
}

@DriftAccessor(tables: [Books])
class BookDao extends DatabaseAccessor<AppDatabase> with _$BookDaoMixin {
  BookDao(super.db);

  AppDatabase get appDatabase => attachedDatabase;

  Future<List<Book>> getAll() => select(books).get();

  /// 書架上每本書的網址、書源與書名，順序同 [getInBookshelf]：只要知道在不在
  /// 書架時用，不必把進度、簡介、閱讀設定整列讀出來。沒有書源的書存成 NULL，
  /// 照整列讀的樣子回空字串。
  Future<List<({String bookUrl, String origin, String name})>>
  getBookshelfKeys() =>
      customSelect(
            'SELECT bookUrl, origin, name FROM books WHERE isInBookshelf = 1 '
            'ORDER BY durChapterTime DESC',
            readsFrom: {books},
          )
          .map(
            (row) => (
              bookUrl: row.read<String>('bookUrl'),
              origin: row.read<String?>('origin') ?? '',
              name: row.read<String>('name'),
            ),
          )
          .get();

  static const _revision = CustomExpression<int>(
    '(SELECT revision FROM temp.book_revisions WHERE url = books."bookUrl")',
  );

  /// 版本跟書一起讀，避免刪掉同址重加後才查，會把舊書當作新書。
  Selectable<Book> _withRevision(
    SimpleSelectStatement<$BooksTable, Book> query,
  ) {
    if (!appDatabase.hasBookRevisions) return query;
    return query
        .addColumns([_revision])
        .map(
          (row) =>
              row.readTable(books)..shelfRevision = row.read(_revision) ?? 0,
        );
  }

  Future<List<Book>> getInBookshelf() => _withRevision(
    select(books)
      ..where((t) => t.isInBookshelf.equals(true))
      ..orderBy([(t) => OrderingTerm.desc(t.durChapterTime)]),
  ).get();

  /// 放手時僅重讀身分、排序與篩選依據，書的簡介、閱讀設定等不必隨排序搬動。
  Future<List<Book>> getShelfOrder() {
    if (!appDatabase.hasBookRevisions) return getInBookshelf();
    final query = selectOnly(books)
      ..addColumns([
        books.bookUrl,
        _revision,
        books.origin,
        books.type,
        books.group,
        books.order,
        books.name,
        books.author,
        books.durChapterTime,
        books.syncTime,
        books.latestChapterTime,
        books.lastCheckTime,
      ])
      ..where(books.isInBookshelf.equals(true))
      ..orderBy([OrderingTerm.desc(books.durChapterTime)]);
    return query
        .map(
          (row) => Book(
            bookUrl: row.read(books.bookUrl)!,
            origin: row.read(books.origin) ?? '',
            type: row.read(books.type)!,
            group: row.read(books.group)!,
            order: row.read(books.order)!,
            name: row.read(books.name)!,
            author: row.read(books.author) ?? '',
            durChapterTime: row.read(books.durChapterTime)!,
            syncTime: row.read(books.syncTime)!,
            latestChapterTime: row.read(books.latestChapterTime)!,
            lastCheckTime: row.read(books.lastCheckTime)!,
            isInBookshelf: true,
          )..shelfRevision = row.read(_revision) ?? 0,
        )
        .get();
  }

  /// 書的網址；[onShelf] 時只有書架上的。只要知道有哪些書時用，不把簡介與
  /// 書源變數整份讀出來。
  Future<List<String>> bookUrls({bool onShelf = false}) {
    final query = selectOnly(books)..addColumns([books.bookUrl]);
    if (onShelf) query.where(books.isInBookshelf.equals(true));
    return query.map((row) => row.read(books.bookUrl)!).get();
  }

  /// 不在書架上、暫存著的書。
  Future<List<Book>> getOffShelf() =>
      (select(books)..where((t) => t.isInBookshelf.equals(false))).get();

  /// 記錄裡的書名（閱讀統計、書籤、標註的 `bookName`，帶類別前綴，
  /// ADR 0053）對到的書：書名相同、類別也相同。點紀錄時用它找回那本書。
  Future<List<Book>> getByRecordName(String recordName) async =>
      (await getByRecordNames({recordName}))[recordName]!;

  /// 同 [getByRecordName]，一次找很多本（閱讀紀錄的書籤與標註可能分屬幾百
  /// 本書）：記錄裡的書名 → 對到的書，找不到的是空清單。
  Future<Map<String, List<Book>>> getByRecordNames(
    Set<String> recordNames,
  ) async {
    final wanted = {
      for (final recordName in recordNames)
        recordName: BookSourceKind.splitRecordName(recordName),
    };
    final names = {for (final record in wanted.values) record.name};
    final byName = <String, List<Book>>{};
    // 全部塞進同一句的話會超過 SQLite 的參數上限（同 `BookSourceDao.getByUrls`）。
    const size = 500;
    for (var start = 0; start < names.length; start += size) {
      final part = names.skip(start).take(size);
      for (final book in await (select(
        books,
      )..where((t) => t.name.isIn(part))).get()) {
        (byName[book.name] ??= []).add(book);
      }
    }
    return {
      for (final MapEntry(key: recordName, value: (:kind, :name))
          in wanted.entries)
        recordName: [
          for (final book in byName[name] ?? const <Book>[])
            if (book.bookKind == kind) book,
        ],
    };
  }

  Future<Book?> getByUrl(String url) {
    return _withRevision(select(books)..where((t) => t.bookUrl.equals(url)))
        .getSingleOrNull();
  }

  /// 書源是 [origin] 的書（書架上的與還沒加入的都算）。
  Future<List<String>> bookUrlsFromOrigin(String origin) {
    final query = selectOnly(books)
      ..addColumns([books.bookUrl])
      ..where(books.origin.equals(origin));
    return query.map((row) => row.read(books.bookUrl)!).get();
  }

  /// 書源換了網址（[from] → [to]）：這些書改指新網址，書源名稱一起換成
  /// [toName]。
  Future<void> moveOrigin(String from, String to, {required String toName}) {
    return (update(books)..where((t) => t.origin.equals(from))).write(
      BooksCompanion(origin: Value(to), originName: Value(toName)),
    );
  }

  Future<void> upsert(Book book) =>
      into(books).insertOnConflictUpdate(_row(book));

  /// 只寫 [fields] 這幾欄，其他欄位留著資料庫裡現在的：手上的 [book] 可能是
  /// 打開畫面時讀的，之後背景檢查更新、同步、書籍詳情寫進去的不被它蓋掉。
  /// 資料庫還沒有這本書（剛從搜尋打開、還沒存過）時整筆新增 [book]。
  Future<void> writeFields(Book book, BooksCompanion fields) {
    // 一欄都不用寫時只確定這本書在資料庫裡（空的更新 drift 不收）。
    if (fields.toColumns(false).isEmpty) return insertIfMissing(book);
    return transaction(() async {
      final updated = await (update(
        books,
      )..where((t) => t.bookUrl.equals(book.bookUrl))).write(fields);
      if (updated == 0) await upsert(book);
    });
  }

  /// 資料庫還沒有這本書時整筆新增 [book]；已經有的不動。
  Future<void> insertIfMissing(Book book) =>
      into(books).insert(_row(book), mode: InsertMode.insertOrIgnore);

  /// 書籍詳情向書源重抓的資訊（[info]：抓之前的 [before] 填上詳情頁的欄位）
  /// 寫回，只寫這次真的改了的那幾欄（書名作者照書源規則與 `canReName`、分類、
  /// 字數、最新章節、簡介、封面、目錄網址，與規則寫的變數、閱讀設定）：抓
  /// 詳情要幾秒，這段期間背景檢查更新寫的章數與最新章節、同步套用的進度、
  /// 讀者在編輯資訊改的書名，不被抓之前那份的舊值蓋掉。資料庫還沒有這本書
  /// 時整筆新增；抓之前在書架上、現在不在資料庫裡的（抓的期間被移出書架）
  /// 不寫，不把它寫回書架。書名或作者換了時，書籤與標註在同一交易裡跟著改
  /// 身分。
  Future<void> saveFetchedInfo(Book info, {required Book before}) {
    Value<T> changed<T>(T now, T was) =>
        now == was ? const Value.absent() : Value(now);
    String? configOf(Book book) =>
        book.readConfig == null ? null : jsonEncode(book.readConfig!.toJson());
    return transaction(() async {
      if (before.isInBookshelf && await getByUrl(info.bookUrl) == null) return;
      await writeFields(
        info,
        BooksCompanion(
          name: changed(info.name, before.name),
          author: changed(info.author, before.author),
          kind: changed(info.kind, before.kind),
          wordCount: changed(info.wordCount, before.wordCount),
          latestChapterTitle: changed(
            info.latestChapterTitle,
            before.latestChapterTitle,
          ),
          intro: changed(info.intro, before.intro),
          coverUrl: changed(info.coverUrl, before.coverUrl),
          tocUrl: changed(info.tocUrl, before.tocUrl),
          variable: changed(info.variable, before.variable),
          readConfig: configOf(info) == configOf(before)
              ? const Value.absent()
              : Value(info.readConfig),
        ),
      );
      await _moveMarks(before, info);
    });
  }

  /// 存這本書自己的閱讀設定（替換規則、重新分段這類開關）。閱讀器開著時書
  /// 被移出書架了（移出要等下載停下來，這時還能打開它）就不寫。
  Future<void> saveReadConfig(Book book) => transaction(() async {
    final current = await _relocated(book);
    if (await isRemoved(current)) return;
    await writeFields(
      current,
      BooksCompanion(readConfig: Value(book.readConfig)),
    );
  });

  /// 手上的 [book] 換了檔案、換檔的通知還沒送到時，照現在的位置寫。不然
  /// [writeFields] 找不到舊的那一列，會照舊位置把它整筆加回書架。在寫入的
  /// 交易裡呼叫。
  Future<Book> _relocated(Book book) async {
    final url = await currentUrlOf(book.bookUrl);
    return url == book.bookUrl ? book : book.copyWith(bookUrl: url);
  }

  /// 手上的 [book] 記著在書架上，資料庫卻沒有這本：拿到它之後被移出書架了，
  /// [writeFields] 會把它整筆寫回去。從搜尋打開、還沒存過的不算。在寫入的
  /// 交易裡先問。
  Future<bool> isRemoved(Book book) async =>
      book.isInBookshelf && await getByUrl(book.bookUrl) == null;

  /// 封面下載完、存進手機之後補上檔案位置。只改封面檔的兩欄，而且只在這本
  /// 書還在、自訂封面網址還是下載時那一個的時候寫：下載的期間讀者可能換了
  /// 封面，或把書移出書架。
  Future<void> saveStoredCover(Book book) => _saveCoverPaths(
    book,
    BooksCompanion(
      coverLocalPath: Value(book.coverLocalPath),
      customCoverLocalPath: Value(book.customCoverLocalPath),
    ),
  );

  /// 換源只搬自訂封面。搬檔時新書源的封面可能已經存好。
  Future<void> saveMovedCover(
    Book book, {
    required BookRevision revision,
    required String? previousPath,
  }) => writeIfCurrent(revision, () async {
    final stored = await getByUrl(revision.url);
    if (stored == null || stored.customCoverLocalPath != previousPath) return;
    await _saveCoverPaths(
      book,
      BooksCompanion(customCoverLocalPath: Value(book.customCoverLocalPath)),
    );
  });

  Future<void> _saveCoverPaths(Book book, BooksCompanion paths) {
    final custom = book.customCoverUrl;
    return (update(books)..where(
          (t) =>
              t.bookUrl.equals(book.bookUrl) &
              // 沒有書源的書存成 NULL。
              coalesce([t.origin, const Constant('')]).equals(book.origin) &
              (custom == null
                  ? t.customCoverUrl.isNull()
                  : t.customCoverUrl.equals(custom)),
        ))
        .write(paths);
  }

  /// 存封面：自訂封面網址與存在這台的封面檔。封面要先下載，[revision] 記
  /// 開始下載時的這本書：下載的期間書被移出或換掉了就不寫（不把它寫回書架），
  /// 傳回 false。
  Future<bool> saveCover(Book book, {required BookRevision revision}) async =>
      await writeIfCurrent(revision, () async {
        await writeFields(
          book,
          BooksCompanion(
            coverLocalPath: Value(book.coverLocalPath),
            customCoverUrl: Value(book.customCoverUrl),
            customCoverLocalPath: Value(book.customCoverLocalPath),
          ),
        );
        return true;
      }) ??
      false;

  /// 加入書架：加入的記號，與手上的書整理好的章名（[Book.fillChapterTitle]）。
  Future<void> saveJoinedShelf(Book book) => transaction(() async {
    book.syncTime = _joinedTime(await getByUrl(book.bookUrl));
    await writeFields(
      book,
      BooksCompanion(
        isInBookshelf: Value(book.isInBookshelf),
        syncTime: Value(book.syncTime),
        durChapterTitle: Value(book.durChapterTitle),
      ),
    );
  });

  /// 加入書架的時間：已經在書架上的不變，其餘是現在。移出又加回來的也算重新
  /// 加入，不沿用頁面手上那份的舊時間：同步靠它分出雲端的刪除是在加入之前
  /// 還是之後（ADR 0039）。
  static int _joinedTime(Book? stored) =>
      stored != null && stored.isInBookshelf && stored.syncTime != 0
      ? stored.syncTime
      : DateTime.now().millisecondsSinceEpoch;

  /// 從閱讀器加入書架：閱讀位置與加入書架的記號；[withChapterCount] 時連目錄
  /// 章數（這次才存進閱讀器手上的目錄時）。
  Future<Book> saveShelfEntry(Book entry, {required bool withChapterCount}) =>
      transaction(() async {
        // 開書後可能又收到別台的進度。和翻頁一樣，位置移動的時間只往後走。
        final stored = await getByUrl(entry.bookUrl);
        final now = DateTime.now().millisecondsSinceEpoch;
        final book = entry.copyWith(
          progressTime: _later(
            now,
            max(entry.progressTime, stored?.progressTime ?? 0),
          ),
          durChapterTime: now,
          syncTime: _joinedTime(stored),
        );
        await writeFields(
          book,
          BooksCompanion(
            isInBookshelf: Value(book.isInBookshelf),
            chapterIndex: Value(book.chapterIndex),
            charOffset: Value(book.charOffset),
            visualOffsetPx: Value(
              _normalizeVisualOffsetPx(book.visualOffsetPx),
            ),
            durChapterTitle: Value(book.durChapterTitle),
            readerAnchorJson: Value(book.readerAnchorJson),
            durChapterTime: Value(book.durChapterTime),
            progressTime: Value(book.progressTime),
            syncTime: Value(book.syncTime),
            totalChapterNum: withChapterCount
                ? Value(book.totalChapterNum)
                : const Value.absent(),
          ),
        );
        return book;
      });

  /// 只寫還在架上、序號有變的書。呼叫端在同一筆交易內按最新順序算出差異。
  Future<void> updateOrders(Map<String, int> orders) async {
    if (orders.isEmpty) return;
    await batch((batch) {
      for (final MapEntry(key: url, value: order) in orders.entries) {
        batch.update(
          books,
          BooksCompanion(order: Value(order)),
          where: (t) =>
              t.bookUrl.equals(url) &
              t.isInBookshelf.equals(true) &
              t.order.equals(order).not(),
        );
      }
    });
  }

  /// 編輯書名／作者時，書籤與標註跟著同一筆書改身分。
  /// 三者在同一交易內，避免書已改名但標記還留在舊名字。
  /// 只寫編輯資訊改得到的欄位：編輯畫面開著時背景檢查更新寫進去的章節、
  /// 同步來的進度不被編輯前讀到的那份蓋掉。編輯的期間書被移出書架了就都
  /// 不寫，傳回 false；[opened] 是開始編輯時的這本書，移出後又加回同一個
  /// 網址的也不算同一本。
  Future<bool> upsertEditedBookInfo(
    Book previous,
    Book next, {
    BookRevision? opened,
  }) {
    return transaction(() async {
      final Book current;
      if (opened == null) {
        current = await _relocated(next);
      } else {
        final at = await locate(opened);
        if (at == null) return false;
        current = at.url == next.bookUrl
            ? next
            : next.copyWith(bookUrl: at.url);
      }
      if (await isRemoved(current)) return false;
      await writeFields(
        current,
        BooksCompanion(
          name: Value(next.name),
          author: Value(next.author),
          customIntro: Value(next.customIntro),
          kind: Value(next.kind),
          customTag: Value(next.customTag),
          originName: Value(next.originName),
          tocUrl: Value(next.tocUrl),
          customCoverUrl: Value(next.customCoverUrl),
          // 封面沒換就不寫檔案位置：資料庫裡的可能剛跟著換檔搬到新位置。
          customCoverLocalPath: next.customCoverUrl == previous.customCoverUrl
              ? const Value.absent()
              : Value(next.customCoverLocalPath),
        ),
      );
      await _moveMarks(previous, next);
      return true;
    });
  }

  /// 書名（記錄用）或作者換了時，書籤、標註與讀過的地方改掛到新身分；沒換
  /// 就不動。要在寫書的同一個交易裡呼叫。
  Future<void> _moveMarks(Book previous, Book next) async {
    if (previous.recordName == next.recordName &&
        previous.author == next.author) {
      return;
    }
    await appDatabase.bookmarkDao.renameBook(
      fromName: previous.recordName,
      fromAuthor: previous.author,
      toName: next.recordName,
      toAuthor: next.author,
    );
    await appDatabase.highlightDao.renameBook(
      fromName: previous.recordName,
      fromAuthor: previous.author,
      toName: next.recordName,
      toAuthor: next.author,
    );
    await _moveReading(previous, next.name, next.author);
  }

  /// 開頭指紋（ADR 0103）與讀過的地方（ADR 0105）跟著 [book] 換到新的書名
  /// 與作者：不會提醒讀者看過自己，地圖也接得上。只有小說有。
  Future<void> _moveReading(Book book, String name, String author) async {
    if (book.bookKind != BookSourceKind.novel) return;
    await appDatabase.readBookPrintDao.renameBook(
      fromName: book.name,
      fromAuthor: book.author,
      toName: name,
      toAuthor: author,
    );
    await appDatabase.chapterTraceDao.renameBook(
      fromName: book.name,
      fromAuthor: book.author,
      toName: name,
      toAuthor: author,
    );
  }

  Future<void> upsertAll(List<Book> bookList) async {
    await batch(
      (b) => b.insertAllOnConflictUpdate(books, bookList.map(_row).toList()),
    );
  }

  /// 整本寫回時不清掉已經算好的原檔指紋：手上的書可能是背景補算指紋之前
  /// 讀出來的（[updateFileFingerprint]）。
  static Insertable<Book> _row(Book book) {
    final row = BookToInsertable(book).toInsertable();
    return book.fileFingerprint == null ? _KeepFingerprint(row) : row;
  }

  Future<void> deleteByUrl(String url) => transaction(() async {
    await invalidateWrites(url);
    await customStatement('DELETE FROM chapter_file_moves WHERE book_url = ?', [
      url,
    ]);
    await (delete(books)..where((t) => t.bookUrl.equals(url))).go();
  });

  /// 書的分組歸屬換成 [groupId] 位元遮罩（一個位元一組，同 Legado）。
  /// 只寫這一欄，閱讀進度、封面這些不動；一次寫好幾本。
  Future<void> setBookGroups(Iterable<String> bookUrls, int groupId) async {
    if (bookUrls.isEmpty) return;
    await transaction(() async {
      final urls = await _currentUrlsOf(bookUrls);
      await batch((batch) {
        for (final url in urls) {
          batch.update(
            books,
            BooksCompanion(group: Value(groupId)),
            where: (t) => t.bookUrl.equals(url),
          );
        }
      });
    });
  }

  /// 分組的面板開著時本地書可能換了檔案，照現在的網址寫（[currentUrlOf]）。
  Future<Set<String>> _currentUrlsOf(Iterable<String> bookUrls) async => {
    for (final url in bookUrls) await currentUrlOf(url),
  };

  /// 把這幾本書加進 [groupMask] 這幾組，每一本原來的其他分組留著（同 Legado
  /// 多選的「加入分組」）。在一句 SQL 裡加，不先讀再寫：同時改分組時不互相
  /// 蓋掉。
  Future<void> addGroupToBooks(Iterable<String> bookUrls, int groupMask) async {
    if (bookUrls.isEmpty) return;
    final urls = await _currentUrlsOf(bookUrls);
    await (update(books)..where((t) => t.bookUrl.isIn(urls))).write(
      BooksCompanion.custom(
        group: books.group.bitwiseOr(Variable<int>(groupMask)),
      ),
    );
  }

  /// 刪掉一個分組時，把這個位元從每本書上拿掉；書留著。
  Future<void> removeGroupFromBooks(int groupId) =>
      (update(books)..where(
            (t) => t.group.bitwiseAnd(Variable<int>(groupId)).equals(0).not(),
          ))
          .write(
            BooksCompanion.custom(
              group: books.group.bitwiseAnd(Variable<int>(~groupId)),
            ),
          );

  /// 存閱讀器的位置；最近閱讀時間一律更新（書架照它排）。位置真的移動了
  /// （換了章名或字的位置）才更新 [Book.progressTime] 並傳回它，否則傳回
  /// null：開書沒翻頁、目錄重新編號只改了章節序號，都不算移動。章名認不出
  /// 是哪一章時（空的，或目錄裡不只一章同名：兩卷各有「第一章」），換了
  /// 章節序號也算移動，和同步的內容指紋（`ProgressSync.fingerprintOf`）一致。
  ///
  /// [Book.progressTime] 只往後走（[_later]）：接過另一台的進度後它可能是
  /// 那台的時間，這台時鐘比較慢的話，照這台的現在寫會比它早，另一台會把
  /// 這次移動當成舊資料。
  Future<int?> updateProgress(
    String bookUrl,
    int chapterIndex,
    String chapterTitle,
    int pos, {
    double visualOffsetPx = 0.0,
    String? readerAnchorJson,
  }) {
    return transaction(() async {
      final current = await getByUrl(bookUrl);
      final now = DateTime.now().millisecondsSinceEpoch;
      final moved =
          current != null &&
          (current.charOffset != pos ||
              (current.durChapterTitle ?? '') != chapterTitle ||
              (current.chapterIndex != chapterIndex &&
                  await _titleIsAmbiguous(bookUrl, chapterTitle)));
      await (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
        BooksCompanion(
          chapterIndex: Value(chapterIndex),
          durChapterTitle: Value(chapterTitle),
          charOffset: Value(pos),
          visualOffsetPx: Value(_normalizeVisualOffsetPx(visualOffsetPx)),
          readerAnchorJson: Value(readerAnchorJson),
          durChapterTime: Value(now),
          progressTime: moved
              ? Value(_later(now, current.progressTime))
              : const Value.absent(),
        ),
      );
      return moved ? _later(now, current.progressTime) : null;
    });
  }

  /// [title] 認不出是這本書的哪一章：空的，或目錄裡不只一章同名。
  Future<bool> _titleIsAmbiguous(String bookUrl, String title) async =>
      title.trim().isEmpty ||
      await attachedDatabase.chapterDao.titleRepeats(bookUrl, title);

  /// 位置移動的時間：這台的現在，但至少比上一次晚 1 毫秒。
  static int _later(int now, int previous) =>
      now > previous ? now : previous + 1;

  /// 閱讀器接到另一台的進度、跳過去存好之後：位置移動的時間記成這台的
  /// 現在與那一筆的時間（[syncedTime]）較晚的那個，不比原本的早。傳回
  /// 記下的時間；書不在資料庫裡是 null。
  ///
  /// 跳轉走一般存檔（[updateProgress]），時間是這台的；這台時鐘比另一台
  /// 慢時會比那一筆早，上次同步的紀錄會被當成不是這一本的（`ProgressSync
  /// .baseHolds`），之後這台往前讀的也會被另一台當成舊資料。
  Future<int?> markProgressSynced(String bookUrl, {required int syncedTime}) {
    return transaction(() async {
      final current = await (select(
        books,
      )..where((t) => t.bookUrl.equals(bookUrl))).getSingleOrNull();
      if (current == null) return null;
      final now = DateTime.now().millisecondsSinceEpoch;
      final time = [
        now,
        syncedTime,
        current.progressTime,
      ].reduce((a, b) => a > b ? a : b);
      if (time != current.progressTime) {
        await (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
          BooksCompanion(progressTime: Value(time)),
        );
      }
      return time;
    });
  }

  /// 套用另一台同步來的進度（ADR 0039）：位置換成那一台的，畫面上的細微
  /// 位移與錨點是那台螢幕的，清掉；位置移動的時間記成那一台的。最近閱讀
  /// 時間取兩台較晚的，書架排序不會因為同步往後掉。
  Future<void> applySyncedProgress(
    String bookUrl, {
    required int chapterIndex,
    required String chapterTitle,
    required int charOffset,
    required int time,
  }) {
    return transaction(() async {
      final current = await (select(
        books,
      )..where((t) => t.bookUrl.equals(bookUrl))).getSingleOrNull();
      if (current == null) return;
      await (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
        BooksCompanion(
          chapterIndex: Value(chapterIndex),
          durChapterTitle: Value(chapterTitle),
          charOffset: Value(charOffset),
          visualOffsetPx: const Value(0.0),
          readerAnchorJson: const Value(null),
          durChapterTime: Value(
            time > current.durChapterTime ? time : current.durChapterTime,
          ),
          progressTime: Value(time),
        ),
      );
    });
  }

  /// 只改「是否參與書架更新」；其他欄位（閱讀進度等）不跟著被舊資料覆寫。
  /// 同步來的、使用者自己改的欄位（ADR 0039）：只寫這幾欄，同一時間寫的進度、
  /// 換源結果不會被蓋掉。封面網址換了，存在這台的封面檔一起清掉。
  Future<void> updateUserFields(
    String bookUrl, {
    required String? customTag,
    required String? customCoverUrl,
    required String? customIntro,
    required bool canUpdate,
    required ReadConfig? readConfig,
    required bool coverChanged,
  }) {
    return (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
      BooksCompanion(
        customTag: Value(customTag),
        customCoverUrl: Value(customCoverUrl),
        customCoverLocalPath: coverChanged
            ? const Value(null)
            : const Value.absent(),
        customIntro: Value(customIntro),
        canUpdate: Value(canUpdate),
        readConfig: Value(readConfig),
      ),
    );
  }

  /// 只改書名、作者與類別（另一台改了名或換了類別，同步照著改，ADR 0039、
  /// 0053）：書的網址、目錄、正文、閱讀進度都不動。指紋與讀過的地方不同步，在
  /// 這裡一起改。
  Future<void> renameBook(
    String bookUrl, {
    required String name,
    required String author,
    int? type,
  }) => transaction(() async {
    final previous = await getByUrl(bookUrl);
    if (previous == null) return;
    await (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
      BooksCompanion(
        name: Value(name),
        author: Value(author),
        type: type == null ? const Value.absent() : Value(type),
      ),
    );
    await _moveReading(previous, name, author);
  });

  /// 書源的類型改了（校驗、手動、同步或重新匯入），目前用它的書跟著換類別
  /// （ADR 0053）。只改類別不同的；閱讀進度、書籤與閱讀統計留在原本那一類。
  /// 傳回改了幾本。
  Future<int> followSourceKinds(Map<String, BookSourceKind> kinds) async {
    if (kinds.isEmpty) return 0;
    final query = selectOnly(books)
      ..addColumns([books.bookUrl, books.origin, books.type]);
    // 一次存幾千個書源（匯入、同步）時整張書表掃一遍，比把網址全塞進條件快。
    if (kinds.length <= 500) query.where(books.origin.isIn(kinds.keys));
    final rows = await query.get();
    final changed = <String, int>{};
    for (final row in rows) {
      final kind = kinds[row.read(books.origin)];
      final type = row.read(books.type) ?? 0;
      if (kind == null || BookSourceKind.ofBookType(type) == kind) continue;
      changed[row.read(books.bookUrl)!] = kind.bookType;
    }
    if (changed.isEmpty) return 0;
    await batch((b) {
      for (final MapEntry(key: bookUrl, value: type) in changed.entries) {
        b.update(
          books,
          BooksCompanion(type: Value(type)),
          where: (t) => t.bookUrl.equals(bookUrl),
        );
      }
    });
    return changed.length;
  }

  /// 記下本地書原檔的指紋（[Book.fileFingerprint]）。
  Future<void> updateFileFingerprint(String bookUrl, String fingerprint) {
    return (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
      BooksCompanion(fileFingerprint: Value(fingerprint)),
    );
  }

  /// 書架上原檔指紋是 [fingerprint] 的本地書。
  Future<List<Book>> getInBookshelfByFingerprint(String fingerprint) {
    return (select(books)..where(
          (t) =>
              t.isInBookshelf.equals(true) &
              t.fileFingerprint.equals(fingerprint),
        ))
        .get();
  }

  Future<void> updateInBookshelf(String bookUrl, bool inBookshelf) {
    return (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
      BooksCompanion(isInBookshelf: Value(inBookshelf)),
    );
  }

  Future<void> updateCanUpdate(String bookUrl, bool canUpdate) {
    return (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
      BooksCompanion(canUpdate: Value(canUpdate)),
    );
  }

  /// 只記下檢查時間；書已不在資料庫時不會再寫回一筆。
  Future<void> updateLastCheckTime(String bookUrl, int lastCheckTime) {
    return (update(books)..where((t) => t.bookUrl.equals(bookUrl))).write(
      BooksCompanion(lastCheckTime: Value(lastCheckTime)),
    );
  }

  double _normalizeVisualOffsetPx(double value) {
    if (!value.isFinite || value.isNaN) return 0.0;
    return value.clamp(-120.0, 120.0).toDouble();
  }
}

/// 寫入時不帶原檔指紋那一欄：新的一筆留空，已有的一筆保留原值。
class _KeepFingerprint implements Insertable<Book> {
  const _KeepFingerprint(this._row);

  final Insertable<Book> _row;

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) =>
      Map.of(_row.toColumns(nullToAbsent))..remove('fileFingerprint');
}
