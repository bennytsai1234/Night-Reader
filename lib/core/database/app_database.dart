import 'dart:async';
import 'dart:io' hide Cookie;

import 'package:drift/drift.dart';
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'tables/app_tables.dart';
import '../models/book/book_help.dart';
// model imports required by app_database.g.dart (part shares this namespace)
import '../models/search/ai_find_record.dart';
import '../models/book/book.dart';
import '../models/book/book_chapter.dart';
import '../models/replace_rule.dart';
import '../models/source/book_source.dart';
import '../models/source/source_cache_keys.dart';
import '../models/book/book_group.dart';
import '../models/reading/bookmark.dart';
import '../models/reading/chapter_trace.dart';
import '../models/reading/highlight.dart';
import '../models/reading/return_place.dart';
import '../models/reading/text_ranges.dart';
import '../models/cookie.dart';
import '../models/reading/read_book_print.dart';
import '../models/reading/read_record.dart';
import '../models/cache.dart';
import '../models/search/search_book.dart';
import '../models/download_task.dart';
import '../models/search/search_keyword.dart';
import 'dao/ai_find_dao.dart';
import 'dao/book_dao.dart';
import 'dao/chapter_dao.dart';
import 'dao/chapter_trace_dao.dart';
import 'dao/book_source_dao.dart';
import 'dao/book_group_dao.dart';
import 'dao/bookmark_dao.dart';
import 'dao/highlight_dao.dart';
import 'dao/replace_rule_dao.dart';
import 'dao/search_history_dao.dart';
import 'dao/cookie_dao.dart';
import 'dao/read_book_print_dao.dart';
import 'dao/read_record_dao.dart';
import 'dao/cache_dao.dart';
import 'dao/search_book_dao.dart';
import 'dao/download_dao.dart';
import 'dao/search_keyword_dao.dart';
import 'dao/reader_chapter_content_dao.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    Books,
    Chapters,
    ReaderChapterContents,
    BookSources,
    BookGroups,
    SearchHistoryTable,
    ReplaceRules,
    Cookies,
    ReadRecords,
    ReadDays,
    CacheTable,
    SearchBooks,
    DownloadTasks,
    SearchKeywords,
    Bookmarks,
    Highlights,
    AiFindRecords,
    ReadBookPrints,
    ChapterTraces,
    ReturnPlaces,
  ],
  daos: [
    BookDao,
    ChapterDao,
    BookSourceDao,
    BookGroupDao,
    ReplaceRuleDao,
    SearchHistoryDao,
    CookieDao,
    ReadRecordDao,
    CacheDao,
    SearchBookDao,
    DownloadDao,
    SearchKeywordDao,
    ReaderChapterContentDao,
    BookmarkDao,
    HighlightDao,
    AiFindDao,
    ReadBookPrintDao,
    ChapterTraceDao,
  ],
)
class AppDatabase extends _$AppDatabase {
  static final AppDatabase _instance = AppDatabase._internal();
  factory AppDatabase() => _instance;
  AppDatabase._internal() : super(_openConnection());

  /// 連上另一個 isolate 開好的資料庫（[sharedIsolate]）：書源 isolate 用它，
  /// 和主 isolate 共用同一個連線，寫入會更新兩邊的 `watch()`。
  AppDatabase.connected(DatabaseConnection super.connection);
  AppDatabase.forTesting(super.executor);

  /// 不經過 drift isolate、直接連到 [path] 的另一條連線。只給網路 isolate
  /// 用（`SourceIo`）：drift isolate 有交易進行時其他查詢都要排隊，它替停住
  /// 的書源 isolate 讀資料庫時不能排在那段交易後面。這條連線的寫入不會更新
  /// 別人的 `watch()`。
  AppDatabase.separateConnection(String path)
    : _separateConnection = true,
      super(DatabaseConnection(_openFile(path)));

  /// [AppDatabase.separateConnection]：打開時不做要寫入的整理
  /// （`PRAGMA optimize`），停住的書源 isolate 手上有交易時那會等到逾時。
  bool _separateConnection = false;

  /// 網路工作另開的連線沒有主連線用來防止寫回舊書的暫存表。
  bool get hasBookRevisions => !_separateConnection;

  /// 執行查詢的 drift isolate。主 isolate 與書源 isolate 都連到它；兩邊各自
  /// 開連線的話，一邊的寫入不會更新另一邊的 `watch()`（drift 文件 Isolates）。
  static Future<DriftIsolate> get sharedIsolate => _sharedIsolate.future;
  static final Completer<DriftIsolate> _sharedIsolate =
      Completer<DriftIsolate>()
        // 開不起來時錯誤由查詢那一端回報；沒有人等這個 isolate 時不另外報錯。
        ..future.ignore();

  /// [sharedIsolate] 開的資料庫檔案。
  static Future<String?> get sharedFile => _sharedFile.future;
  static final Completer<String?> _sharedFile = Completer<String?>();

  @override
  int get schemaVersion => 28;

  // 只屬於這台裝置，和書一起在交易中記下，不能跟著備份去別台手機刪檔。
  Future<void> _createBookMaintenance() async {
    await customStatement('''
    CREATE TABLE IF NOT EXISTS pending_book_removals (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      url TEXT NOT NULL, origin TEXT NOT NULL, original_stamp TEXT,
      UNIQUE (url, origin)
    )
    ''');
    // 書架更新和目錄一起寫入對照，檔名在交易提交後才換，當掉也能接續。
    await customStatement('''
      CREATE TABLE IF NOT EXISTS chapter_file_moves (
        origin TEXT NOT NULL, book_url TEXT NOT NULL,
        old_url TEXT NOT NULL, new_url TEXT NOT NULL,
        PRIMARY KEY(origin, book_url, old_url)
      ) WITHOUT ROWID
    ''');
    await customStatement('''
      CREATE TABLE IF NOT EXISTS download_ranges (
        book_url TEXT NOT NULL, position INTEGER NOT NULL,
        start_url TEXT, end_url TEXT, total INTEGER NOT NULL,
        PRIMARY KEY(book_url, position)
      ) WITHOUT ROWID
    ''');
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createBookMaintenance();
      await _createPerformanceIndexes();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await _createPerformanceIndexes();
      }
      if (from < 3) {
        // 舊的書籤表（照書的網址記）與索引刪掉；現在的書籤表在 schema 10
        // 重新建立。
        await customStatement('DROP INDEX IF EXISTS idx_bookmarks_book');
        await customStatement('DROP TABLE IF EXISTS bookmarks');
      }
      if (from < 4) {
        // 下載佇列的順序改存資料庫；既有任務照加入的先後（rowid）排。
        await m.addColumn(downloadTasks, downloadTasks.sortOrder);
        await customStatement('UPDATE download_tasks SET sortOrder = rowid');
      }
      if (from < 5) {
        // 書源訂閱功能已移除；rule_subs 與更早移除時沒清掉的
        // source_subscriptions 一併刪除，不留無人使用的表。
        await customStatement('DROP INDEX IF EXISTS idx_rule_subs_order');
        await customStatement('DROP TABLE IF EXISTS rule_subs');
        await customStatement(
          'DROP INDEX IF EXISTS idx_source_subscriptions_order',
        );
        await customStatement('DROP TABLE IF EXISTS source_subscriptions');
      }
      if (from < 6) {
        // 下載任務的範圍從章節序號改記章節網址（ADR 0008）。既有任務兩端
        // 都留空，也就是整本：絕大多數本來就是書架自動下載，已下載的章節
        // 開跑時照樣跳過。表照現在的樣子重建，schema 14 的失敗欄位也在這裡
        // 建好、留空。
        await m.alterTable(
          TableMigration(
            downloadTasks,
            newColumns: [
              downloadTasks.startChapterUrl,
              downloadTasks.endChapterUrl,
              downloadTasks.lastErrorReason,
              downloadTasks.lastErrorMessage,
              downloadTasks.lastErrorChapterIndex,
            ],
          ),
        );
      } else if (from < 14) {
        // 下載失敗的類型、訊息與章節存進資料庫，重開 App 後「查看失敗原因」
        // 照樣看得到；升級前失敗的任務沒有記錄，留空。
        await m.addColumn(downloadTasks, downloadTasks.lastErrorReason);
        await m.addColumn(downloadTasks, downloadTasks.lastErrorMessage);
        await m.addColumn(downloadTasks, downloadTasks.lastErrorChapterIndex);
      }
      if (from < 7) {
        // 閱讀統計的「今天／本週」改記每天的秒數；之前只有累計，
        // 所以這兩個數字從升級後開始算。
        await m.createTable(readDays);
      }
      if (from < 8) {
        // 章節的身分從章節網址改成書＋章節網址：不同書的同名分卷補出同一個
        // 網址時，後存的那本會搶走前一本的那一章。舊表網址本來就不重複，
        // 照原樣搬過去；重建表會丟掉章節的索引，重新建立。
        await m.alterTable(TableMigration(chapters));
        await customStatement(_chaptersIndexStatement);
      }
      if (from < 9) {
        // 多台手機同步比進度新舊用的「位置最後移動的時間」（ADR 0039）。
        // 最近閱讀時間開書沒翻頁也會更新，只能當升級時的估計。
        await m.addColumn(books, books.progressTime);
        await customStatement('UPDATE books SET progressTime = durChapterTime');
      }
      if (from < 10) {
        // 書籤：照書名加作者記，跟著書走、不跟書源。
        await m.createTable(bookmarks);
      }
      if (from < 11) {
        // 標註：同書籤，照書名加作者記（ADR 0044）。
        await m.createTable(highlights);
      } else if (from < 12) {
        // 標註的備忘；schema 11 以前的在上面照現在的樣子建表，已經有這欄。
        await m.addColumn(highlights, highlights.note);
      }
      if (from < 13) {
        // 本地書原檔的指紋（ADR 0039）。要讀整個檔才算得出來，升級時先留空，
        // 由背景 isolate 補算（`fillLocalBookFingerprints`）。
        await m.addColumn(books, books.fileFingerprint);
      }
      if (from < 15) {
        await _classifyExistingSources((source) => source.prepareIncoming());
      } else if (from < 17) {
        await _classifyExistingSources(repairSchema15SourceKind);
      }
      if (from < 16) {
        await cleanBookAuthors();
      }
      if (from < 18) {
        // 書源記上次校驗的時間（ADR 0054）。
        await _addColumnIfMissing(m, bookSources, bookSources.lastCheckTime);
      }
      if (from < 19) {
        // 過去的找書（ADR 0060）。
        await m.createTable(aiFindRecords);
      }
      if (from < 20) {
        await dropForeignSourceCheckMarks();
      }
      if (from < 21) {
        // 從 Legado 帶過來、從沒有功能讀寫的表：字典規則、線上朗讀引擎、
        // 伺服器、TXT 目錄規則、鍵盤輔助。
        await customStatement(
          'DROP INDEX IF EXISTS idx_txt_toc_rules_enabled_serial',
        );
        await customStatement(
          'DROP INDEX IF EXISTS idx_keyboard_assists_serial',
        );
        for (final table in const [
          'dict_rules',
          'http_tts_table',
          'servers',
          'txt_toc_rules',
          'keyboard_assists',
        ]) {
          await customStatement('DROP TABLE IF EXISTS $table');
        }
      }
      if (from < 22) {
        // 書籤與標註記下章節序號時目錄的方向（反轉目錄，ADR 0085）；舊的留空，
        // 當成和書現在一樣。
        await _addColumnIfMissing(m, bookmarks, bookmarks.tocReversed);
        await _addColumnIfMissing(m, highlights, highlights.tocReversed);
      }
      if (from < 23) {
        await moveSourceDataOutOfJsCache();
      }
      if (from < 24) {
        // 分組的識別碼（ADR 0039 的多台同步用；分組本身還不同步）：讀者自己
        // 建的分組各發一個，Legado 的固定分組不發。
        await _addColumnIfMissing(m, bookGroups, bookGroups.syncId);
        await _fillBookGroupSyncIds();
      }
      if (from < 26) {
        await _createBookMaintenance();
      }
      if (from < 27) {
        // 讀過的小說的開頭指紋（ADR 0103）。書架上讀過的由背景補算
        // （`recordShelfOpenings`）。
        await m.createTable(readBookPrints);
      }
      if (from < 28) {
        // 看過、聽過的地方與跳走前的位置（ADR 0105）。以前沒有記，從現在
        // 開始累積；不從閱讀進度反推。
        await m.createTable(chapterTraces);
        await m.createTable(returnPlaces);
      }
    },
    beforeOpen: (_) async {
      if (_separateConnection) return;
      // 閱讀器與書源工作共用這條連線。只記這次執行中被換掉的書，交易
      // 失敗時和書籍一起回復，關閉連線時自動清掉。
      await customStatement('''
        CREATE TEMP TABLE IF NOT EXISTS book_revisions (
          url TEXT PRIMARY KEY, revision INTEGER NOT NULL
        ) WITHOUT ROWID
      ''');
      // 本地書換到新檔案時網址跟著換，還是同一本書：記下從哪一版換到哪一版，
      // 手上還拿著舊網址的寫入在交易裡照它找到現在的位置（[BookWrites.locate]）。
      await customStatement('''
        CREATE TEMP TABLE IF NOT EXISTS book_moves (
          url TEXT NOT NULL, revision INTEGER NOT NULL,
          to_url TEXT NOT NULL, to_revision INTEGER NOT NULL,
          PRIMARY KEY (url, revision)
        ) WITHOUT ROWID
      ''');
      await customStatement('PRAGMA optimize');
    },
  );

  /// 加欄位；已經有了就不加（測試會把新建的資料庫標成舊版本重開，欄位
  /// 已經在了）。只建了部分舊表的測試資料庫沒有這張表，也不加。
  Future<void> _addColumnIfMissing(
    Migrator m,
    TableInfo<Table, Object?> table,
    GeneratedColumn<Object> column,
  ) async {
    final columns = await customSelect(
      'PRAGMA table_info(${table.actualTableName})',
    ).get();
    if (columns.isEmpty ||
        columns.any((row) => row.read<String>('name') == column.name)) {
      return;
    }
    await m.addColumn(table, column);
  }

  /// 升級到 schema 24：讀者自己的分組各補一個識別碼（Legado 的固定分組是
  /// 負數編號，最高位那組除外，不補）。舊版程式開過新版資料庫會把版號標回
  /// 23、欄位還在：已經有識別碼的不覆寫，只補沒有的，再跑一次不會出錯。
  Future<void> _fillBookGroupSyncIds() async {
    final table = await customSelect(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'book_groups'",
    ).get();
    if (table.isEmpty) return;
    final columns = await customSelect('PRAGMA table_info(book_groups)').get();
    if (!columns.any((row) => row.read<String>('name') == 'syncId')) return;
    final rows = await customSelect(
      'SELECT groupId FROM book_groups '
      'WHERE (groupId > 0 OR groupId = ?) '
      "AND (syncId IS NULL OR syncId = '')",
      variables: [Variable<int>(BookGroup.idHighestBit)],
    ).get();
    for (final row in rows) {
      await customStatement(
        'UPDATE book_groups SET syncId = ? WHERE groupId = ?',
        [const Uuid().v4(), row.read<int>('groupId')],
      );
    }
  }

  /// 書、書籤與標註的作者拿掉開頭的「作者：」（[BookHelp.stripAuthorLabel]），
  /// 傳回改了幾筆。書名加作者是同步、書籤與標註認書的身分，三張表一起改才
  /// 對得上。以前書籍詳情解析沒拿掉這個字樣，升級時改一次；還原舊備份後
  /// 再改一次，舊備份帶回來的也清掉；別台舊版送來的書籤、標註在同步套用時
  /// 清（`BookmarkSync`、`HighlightSync`）。書架上的書換了鍵，書架同步照
  /// 「改了名」送給別台（`BookRenames`）。
  Future<int> cleanBookAuthors() async {
    var changed = 0;
    for (final (table, key, column) in const [
      ('books', 'bookUrl', 'author'),
      ('bookmarks', 'id', 'bookAuthor'),
      ('highlights', 'id', 'bookAuthor'),
    ]) {
      // 只建了部分舊表的測試資料庫沒有這張表。
      final hasTable = await customSelect(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
        variables: [Variable<String>(table)],
      ).get();
      if (hasTable.isEmpty) continue;
      // 先用 SQL 挑出含「作」「者」的，不必整張表讀出來；開頭是「作者：」的
      // 一定在裡面。
      final rows = await customSelect(
        'SELECT $key AS k, $column AS a FROM $table '
        "WHERE $column LIKE '%作%者%'",
      ).get();
      for (final row in rows) {
        final author = row.read<String?>('a') ?? '';
        final clean = BookHelp.stripAuthorLabel(author);
        if (clean == author) continue;
        await customStatement('UPDATE $table SET $column = ? WHERE $key = ?', [
          clean,
          row.data['k'],
        ]);
        changed++;
      }
    }
    return changed + await _cleanTraceAuthors();
  }

  /// 讀過的地方照書名加作者當鍵，不能只改欄位：乾淨的那個作者已經有紀錄時
  /// 要合起來。升級到有這張表之前的版本時還沒有，不用清。
  Future<int> _cleanTraceAuthors() async {
    final hasTable = await customSelect(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name IN ('chapter_traces', 'return_places')",
    ).get();
    if (hasTable.length != 2) return 0;
    final rows = await customSelect(
      'SELECT bookName, bookAuthor FROM chapter_traces '
      "WHERE bookAuthor LIKE '%作%者%' "
      'UNION SELECT bookName, bookAuthor FROM return_places '
      "WHERE bookAuthor LIKE '%作%者%'",
    ).get();
    var changed = 0;
    for (final row in rows) {
      final name = row.read<String>('bookName');
      final author = row.read<String>('bookAuthor');
      final clean = BookHelp.stripAuthorLabel(author);
      if (clean == author) continue;
      await chapterTraceDao.renameBook(
        fromName: name,
        fromAuthor: author,
        toName: name,
        toAuthor: clean,
      );
      changed++;
    }
    return changed;
  }

  /// 快取裡書源的登入資訊、登入標頭、書源變數、規則變數與 jsLib 搬到規則
  /// JS 的 `cache.*` 碰不到的鍵（[SourceCacheKeys]，ADR 0089），傳回搬了
  /// 幾筆。以前和 `cache.*` 放在一起，一個書源的程式讀得到、改得了別的書源
  /// 的這些資料。書源程式自己存的 `v_token` 這類鍵不搬，照常讀得到。
  Future<int> moveSourceDataOutOfJsCache() async {
    final tables = {
      for (final row in await customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name IN ('cache_table', 'book_sources')",
      ).get())
        row.read<String>('name'),
    };
    // 只建了部分舊表的測試資料庫沒有這張表。
    if (!tables.contains('cache_table')) return 0;
    final sourceKeys = tables.contains('book_sources')
        ? [
            for (final row in await customSelect(
              'SELECT bookSourceUrl FROM book_sources',
            ).get())
              row.read<String>('bookSourceUrl'),
          ]
        : const <String>[];
    // 先用 SQL 挑出可能是的，不必整張表讀出來。
    final rows = await customSelect(
      'SELECT "key" FROM cache_table WHERE '
      "substr(\"key\", 1, 9) = 'userInfo_' OR "
      "substr(\"key\", 1, 12) = 'loginHeader_' OR "
      "substr(\"key\", 1, 15) = 'sourceVariable_' OR "
      "substr(\"key\", 1, 2) = 'v_' OR "
      "substr(\"key\", 1, 6) = 'jsLib_'",
    ).get();
    var moved = 0;
    for (final row in rows) {
      final key = row.read<String>('key');
      if (!SourceCacheKeys.isLegacyProtected(key, sourceKeys: sourceKeys)) {
        continue;
      }
      await customStatement(
        'UPDATE OR REPLACE cache_table SET "key" = ? WHERE "key" = ?',
        [SourceCacheKeys.protect(key), key],
      );
      moved++;
    }
    return moved;
  }

  /// 照現在的分類整理已存的書源：從 schema 14 以前升上來的照匯入的方式
  /// （[BookSourceLogic.prepareIncoming]，ADR 0051），從 15、16 升上來的修正
  /// 15 分錯的（[repairSchema15SourceKind]，ADR 0056）。只寫類型、分組與
  /// 開關；規則一起讀出來，才認得出聚合源。
  Future<void> _classifyExistingSources(
    void Function(BookSource source) classify,
  ) async {
    // 只建了部分舊表的測試資料庫沒有書源表。
    final hasTable = await customSelect(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'book_sources'",
    ).get();
    if (hasTable.isEmpty) return;
    // 欄位照名字列，不用資料表的定義：以後的 schema 加了欄位，升級跑到這步
    // 時那些欄位還沒建。
    final rows = await customSelect(
      'SELECT bookSourceUrl, bookSourceName, bookSourceType, bookSourceGroup, '
      'bookSourceComment, enabled, enabledExplore, searchUrl, jsLib, '
      'ruleSearch, ruleExplore, ruleBookInfo, ruleToc, ruleContent '
      'FROM book_sources',
    ).get();
    final sources = [for (final row in rows) BookSource.fromJson(row.data)];
    for (final source in sources) {
      final before = (
        source.bookSourceType,
        source.bookSourceGroup,
        source.enabled,
        source.enabledExplore,
      );
      classify(source);
      final after = (
        source.bookSourceType,
        source.bookSourceGroup,
        source.enabled,
        source.enabledExplore,
      );
      if (before == after) continue;
      await customStatement(
        'UPDATE book_sources SET bookSourceType = ?, bookSourceGroup = ?, '
        'enabled = ?, enabledExplore = ? WHERE bookSourceUrl = ?',
        [
          source.bookSourceType,
          source.bookSourceGroup,
          source.enabled ? 1 : 0,
          source.enabledExplore ? 1 : 0,
          source.bookSourceUrl,
        ],
      );
    }
    // 用這些書源加的書跟著換類別，同存書源時（ADR 0053）。每個書源都比，
    // 不只這次改了類型的：重跑也補得到上次漏的。
    await BookDao(this).followSourceKinds(BookSourceDao.kindsToFollow(sources));
  }

  /// 已存的書源拿掉別的 App 校驗留下的標記（[BookSourceLogic.dropForeignCheckMarks]），
  /// 傳回改了幾個。以前匯入時沒拿：Legado 舊版的「正文失效」和夜讀的標記同字，
  /// 書源被當成正文壞掉、不參加搜尋，卻因為沒有「異常」篩不出來。
  Future<int> dropForeignSourceCheckMarks() async {
    // 只建了部分舊表的測試資料庫沒有書源表。
    final hasTable = await customSelect(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'book_sources'",
    ).get();
    if (hasTable.isEmpty) return 0;
    // 先用 SQL 挑出可能有的，不必整張表讀出來。
    final rows = await customSelect(
      'SELECT bookSourceUrl, bookSourceName, bookSourceGroup, '
      'bookSourceComment, lastCheckTime FROM book_sources '
      "WHERE bookSourceGroup LIKE '%失效%' "
      "OR bookSourceGroup LIKE '%校验超时%' "
      "OR bookSourceGroup LIKE '%$timeoutSourceGroupTag%' "
      "OR bookSourceComment LIKE '%// Error:%'",
    ).get();
    var changed = 0;
    for (final row in rows) {
      // 書源 JSON 不帶校驗時間，另外讀。
      final source = BookSource.fromJson(row.data)
        ..lastCheckTime = row.read<int>('lastCheckTime');
      if (!source.dropForeignCheckMarks()) continue;
      await customStatement(
        'UPDATE book_sources SET bookSourceGroup = ?, bookSourceComment = ?, '
        'lastCheckTime = ? WHERE bookSourceUrl = ?',
        [
          source.bookSourceGroup,
          source.bookSourceComment,
          source.lastCheckTime,
          source.bookSourceUrl,
        ],
      );
      changed++;
    }
    return changed;
  }

  Future<void> _createPerformanceIndexes() async {
    for (final statement in _performanceIndexStatements) {
      await customStatement(statement);
    }
  }

  static const String _chaptersIndexStatement = '''
    CREATE INDEX IF NOT EXISTS idx_chapters_book_index
    ON chapters (bookUrl, "index")
    ''';

  static const List<String> _performanceIndexStatements = [
    '''
    CREATE INDEX IF NOT EXISTS idx_books_bookshelf_recent
    ON books (isInBookshelf, durChapterTime DESC)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_books_bookshelf_group
    ON books (isInBookshelf, "group")
    ''',
    _chaptersIndexStatement,
    '''
    CREATE INDEX IF NOT EXISTS idx_reader_content_book_status_index
    ON reader_chapter_contents (origin, bookUrl, status, chapterIndex)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_reader_content_book_url
    ON reader_chapter_contents (bookUrl)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_reader_content_status
    ON reader_chapter_contents (status)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_book_sources_order
    ON book_sources (customOrder)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_book_sources_enabled_order
    ON book_sources (enabled, customOrder)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_book_groups_order
    ON book_groups ("order")
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_search_history_time
    ON search_history_table (searchTime DESC)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_replace_rules_enabled_order
    ON replace_rules (isEnabled, "order")
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_read_records_name
    ON read_records (bookName)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_read_records_last_read
    ON read_records (lastRead DESC)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_cache_deadline
    ON cache_table (deadline)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_search_books_name_author_order
    ON search_books (name, author, originOrder)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_search_books_origin
    ON search_books (origin)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_search_books_add_time
    ON search_books (addTime)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_download_tasks_update_time
    ON download_tasks (addTime)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_download_tasks_status
    ON download_tasks (status)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_search_keywords_usage
    ON search_keywords (usage DESC)
    ''',
    '''
    CREATE INDEX IF NOT EXISTS idx_search_keywords_last_use_time
    ON search_keywords (lastUseTime DESC)
    ''',
  ];
}

/// 在背景的 drift isolate 執行查詢，並讓其他 isolate 能連上同一個
/// （[AppDatabase.sharedIsolate]）。多個 isolate 共用時 drift 建議用
/// `DatabaseConnection.delayed`，不用只共用執行器、不同步串流的
/// `LazyDatabase`。
DatabaseConnection _openConnection() {
  return DatabaseConnection.delayed(
    Future(() async {
      try {
        final path = await _databasePath();
        final isolate = await spawnDatabaseIsolate(path);
        AppDatabase._sharedIsolate.complete(isolate);
        AppDatabase._sharedFile.complete(path);
        return await isolate.connect();
      } catch (error, stackTrace) {
        AppDatabase._sharedIsolate.completeError(error, stackTrace);
        if (!AppDatabase._sharedFile.isCompleted) {
          AppDatabase._sharedFile.complete(null);
        }
        rethrow;
      }
    }),
  );
}

Future<String> _databasePath() async {
  final appSupportDir = await getApplicationSupportDirectory();
  final dbDir = Directory(p.join(appSupportDir.path, 'databases'));
  if (!dbDir.existsSync()) {
    dbDir.createSync(recursive: true);
  }
  final file = File(p.join(dbDir.path, 'night_reader.db'));
  // 從 inkpage_reader 品牌改名後的一次性遷移：舊裝置上 DB 仍叫 inkpage_reader.db
  if (!file.existsSync()) {
    final legacy = File(p.join(dbDir.path, 'inkpage_reader.db'));
    if (legacy.existsSync()) {
      legacy.renameSync(file.path);
    }
  }
  return file.path;
}

/// 開一個執行 [path] 查詢的 drift isolate（[AppDatabase.sharedIsolate]）。
/// 開資料庫的函式會送進新的 isolate，所以在這裡建立，只捕捉檔案路徑。
Future<DriftIsolate> spawnDatabaseIsolate(String path) =>
    DriftIsolate.spawn(() => _openFile(path));

/// 資料庫檔案用 WAL：drift isolate 與網路 isolate 各有一條連線
/// （[AppDatabase.separateConnection]），讀和寫可以同時進行，讀的一方不會
/// 讓另一條連線的交易提交失敗（ADR 0034）。兩條連線同時寫才要等，等的上限
/// 遠長於最長的寫入（換掉整本目錄）。
QueryExecutor _openFile(String path) => NativeDatabase(
  File(path),
  setup: (database) {
    database.execute('PRAGMA journal_mode = WAL');
    database.execute('PRAGMA busy_timeout = 5000');
    // 還原備份這種大交易會把 WAL 撐到和資料一樣大，App 又多半是被系統收掉、
    // 沒有正常關檔，不設上限就一直佔著。留 32 MiB 給平常的寫入重複用：太小
    // 的話，每寫幾本書就縮回去又長出來，反覆配置空間。
    database.execute('PRAGMA journal_size_limit = 33554432');
  },
);
