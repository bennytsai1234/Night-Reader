import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;

import '../../utils/app_event_bus.dart';
import '../../exception/app_exception.dart';
import '../../models/source/base_source.dart';
import '../../models/source/book_source.dart';
import '../../diagnostics/app_log_service.dart';
import '../tables/app_tables.dart';
import '../app_database.dart';
import 'book_dao.dart';
import 'reader_chapter_content_dao.dart';
import 'search_book_dao.dart';

part 'book_source_dao.g.dart';

/// 存書源之前核對資料庫現在的那一筆（[BookSourceDao.saveEdited]）。
typedef SourceReconcile = Future<void> Function(BookSource current);

@DriftAccessor(tables: [BookSources])
class BookSourceDao extends DatabaseAccessor<AppDatabase>
    with _$BookSourceDaoMixin {
  BookSourceDao(super.db);

  /// 照書源管理的手動順序；順序值相同的照加入的先後，每次讀都一樣。
  Future<List<BookSource>> getAll() =>
      (select(bookSources)..orderBy(_manualOrder)).get();

  static final List<OrderClauseGenerator<$BookSourcesTable>> _manualOrder = [
    (t) => OrderingTerm.asc(t.customOrder),
    (t) => OrderingTerm.asc(t.rowId),
  ];

  Future<List<BookSource>> getAllPart() {
    return _partQuery().map(_readPartSource).get();
  }

  Future<List<BookSource>> getDiscoveryPart() {
    return _discoveryQuery().map(_readPartSource).get();
  }

  Stream<List<BookSource>> watchDiscoveryPart() {
    return _discoveryQuery().map(_readPartSource).watch();
  }

  /// 有沒有任何書源；只查一列，不把整份書源讀出來。書架與發現頁的空狀態
  /// 據此決定要帶去搜尋還是匯入書源。
  Stream<bool> watchHasAny() {
    final query = selectOnly(bookSources)
      ..addColumns([bookSources.bookSourceUrl])
      ..limit(1);
    return query.watch().map((rows) => rows.isNotEmpty);
  }

  /// 啟用的書源，不含規則，先後同 [getAll]。只要分組、數量、名稱、順序或網址
  /// 時用它；要拿去搜尋的用 [readEnabled]。
  Future<List<BookSource>> getEnabledPart() {
    return _partQuery(where: 'WHERE enabled = 1').map(_readPartSource).get();
  }

  /// [readEnabled] 一次讀幾個完整書源。
  @visibleForTesting
  static const int fullReadSize = 24;

  /// 啟用而且 [wanted] 要的完整書源，先後同 [getAll]。
  ///
  /// 完整的書源帶著整份規則，幾百個一次讀回來會讓畫面停住好幾格：先讀不含
  /// 規則的那幾欄（[getEnabledPart]）挑出要哪些，再每 [fullReadSize] 個讀一
  /// 批，批與批之間畫面照樣動。讀的途中被停用、刪掉或改過的以讀到的為準。
  ///
  /// [wanted] 對不含規則的與完整的各問一次，只憑不含規則的那幾欄就要答得
  /// 準；要看規則才知道的（有沒有封面規則、是不是聚合源）讀回來再篩。
  ///
  /// 每讀一批前問 [stopped]：頁面關了、取消了或換了新的一次就不再讀，交回
  /// 空的。呼叫的地方拿到之後照樣要核對自己還算不算數，不能把空的當成沒有
  /// 書源。
  Future<List<BookSource>> readEnabled({
    required bool Function(BookSource source) wanted,
    bool Function()? stopped,
  }) async {
    final urls = [
      for (final part in await getEnabledPart())
        if (wanted(part)) part.bookSourceUrl,
    ];
    final sources = <BookSource>[];
    for (var start = 0; start < urls.length; start += fullReadSize) {
      if (stopped?.call() ?? false) return const [];
      final batch = await getByUrls(urls.skip(start).take(fullReadSize));
      sources.addAll(batch.where((source) => source.enabled && wanted(source)));
    }
    return sources;
  }

  Future<BookSource?> getByUrl(String url) {
    return (select(
      bookSources,
    )..where((t) => t.bookSourceUrl.equals(url))).getSingleOrNull();
  }

  /// [urls] 的完整書源，照給的先後；不在了的不列。
  Future<List<BookSource>> getByUrls(Iterable<String> urls) async {
    final wanted = urls.toList(growable: false);
    final found = <String, BookSource>{};
    // 網址一次最多給這麼多個：全部塞進同一句的話會超過 SQLite 的參數上限。
    const size = 500;
    for (var start = 0; start < wanted.length; start += size) {
      final part = wanted.skip(start).take(size);
      final rows = await (select(
        bookSources,
      )..where((t) => t.bookSourceUrl.isIn(part))).get();
      for (final source in rows) {
        found[source.bookSourceUrl] = source;
      }
    }
    return [for (final url in wanted) ?found[url]];
  }

  /// 存書源。校驗、手動、同步、匯入都經過這裡（和 [upsertAll]），類型改了
  /// 用它的書就跟著換類別（[_followKinds]）。
  Future<void> upsert(BookSource source) => transaction(() async {
    await into(bookSources)
        .insertOnConflictUpdate(BookSourceToInsertable(source).toInsertable());
    await _followKinds([source]);
  });

  /// 這麼多個起，寫入的內容在背景 isolate 組（[upsertAll]）；更少的自己組不到
  /// 一格，開 isolate 反而讓別人多等。
  @visibleForTesting
  static const int composeInBackgroundFrom = 100;

  /// 幾百個書源的規則轉成文字、組成寫入指令要好幾十毫秒，在畫面的執行緒上做
  /// 畫面會停住，所以在背景 isolate 組。交易照舊一開始就開、組好才放：等的
  /// 時候別處改的、刪的書源一樣排在這次寫入後面，不會被蓋回去。
  Future<void> upsertAll(List<BookSource> sources) => transaction(() async {
    if (sources.length < composeInBackgroundFrom) {
      await batch(
        (b) => b.insertAllOnConflictUpdate(
          bookSources,
          sources.map((e) => BookSourceToInsertable(e).toInsertable()),
        ),
      );
    } else {
      final rows = await _composeUpserts(sources);
      await batch((b) {
        for (final (i, (sql, values)) in rows.indexed) {
          b.customStatement(sql, values, [
            if (i == 0)
              TableUpdate.onTable(bookSources, kind: UpdateKind.insert),
          ]);
        }
      });
    }
    await _followKinds(sources);
  });

  /// 每個書源一句寫入指令與它的值，和 [Batch.insertAllOnConflictUpdate] 組出來
  /// 的一樣。只組字、不碰資料庫：裡面那個資料庫物件從頭到尾沒有打開。
  static Future<List<(String, List<Object?>)>> _composeUpserts(
    List<BookSource> sources,
  ) => Isolate.run(() {
    final unopened = AppDatabase.connected(
      DatabaseConnection(NativeDatabase.memory()),
    );
    final insert = unopened.into(unopened.bookSources);
    final rows = <(String, List<Object?>)>[];
    for (final source in sources) {
      final row = BookSourceToInsertable(source).toInsertable();
      final made = insert.createContext(
        row,
        InsertMode.insert,
        onConflict: DoUpdate((_) => row),
      );
      // 每一句的字都一樣，共用同一份，交給資料庫時不必逐份比對。
      final sql = made.sql;
      final last = rows.lastOrNull?.$1;
      rows.add((sql == last ? last! : sql, made.boundVariables));
    }
    return rows;
  }, debugName: 'book-source-upserts');

  /// 每本書跟著它的書源現在的類型：還原備份時書與書源分開寫進來，寫的
  /// 先後照 ZIP 裡的檔案順序，兩邊都寫完再對一次。
  Future<int> followAllKinds() async =>
      BookDao(attachedDatabase)
          .followSourceKinds(kindsToFollow(await getAll()));

  /// 書跟著書源的類型（使用者 2026-11-09 定，ADR 0053）：校驗只在有把握時
  /// 改類型，改了表示用它加進來的書其實是那一類，留在原本那一類也讀不了。
  Future<void> _followKinds(List<BookSource> sources) =>
      BookDao(attachedDatabase).followSourceKinds(kindsToFollow(sources));

  /// 書要跟著的書源類型（[BookDao.followSourceKinds]）。夜讀不支援的類型
  /// 不動書；聚合源的書各自是哪一類由書源的規則寫（ADR 0056），也不動。
  static Map<String, BookSourceKind> kindsToFollow(
    Iterable<BookSource> sources,
  ) => {
    for (final source in sources)
      if (source.sourceKind != BookSourceKind.unsupported &&
          !source.isAggregateSource)
        source.bookSourceUrl: source.sourceKind,
  };

  /// 儲存編輯後的書源。網址改過時是同一個書源換了身分：在同一個交易裡移除
  /// 原網址那筆，記著原網址的書、搜尋結果與已存的正文一起改記新網址，書架
  /// 上的書照樣找得到書源、已下載的章節照樣在。登入資訊與書源變數存在快取
  /// 裡，由 `BookSourceService.saveEditedSource` 搬。
  ///
  /// [editedFrom] 是編輯頁打開的那一筆：它這時已經不在了（編輯時被刪掉或
  /// 併掉）就不存，丟 [SourceGoneException]。[reconcile] 收到它這時的樣子，
  /// 在同一個交易裡、寫入之前核對：要照現在的欄位直接改 [source]，不該存就
  /// 丟出例外。
  Future<void> saveEdited(
    BookSource source, {
    String? previousUrl,
    String? editedFrom,
    SourceReconcile? reconcile,
  }) {
    assert(reconcile == null || editedFrom != null, '核對要知道是哪一筆');
    return transaction(() async {
      if (editedFrom != null) {
        final current = await getByUrl(editedFrom);
        if (current == null) throw SourceGoneException();
        await reconcile?.call(current);
      }
      await upsert(source);
      if (previousUrl == null || previousUrl == source.bookSourceUrl) return;
      final to = source.bookSourceUrl;
      final name = source.bookSourceName;
      await BookDao(attachedDatabase).moveOrigin(previousUrl, to, toName: name);
      await SearchBookDao(attachedDatabase)
          .moveOrigin(previousUrl, to, toName: name);
      await ReaderChapterContentDao(attachedDatabase)
          .moveOrigin(previousUrl, to);
      // 原網址的書搬過來了才跟著新類型：存書源時它們還記著原網址。
      await _followKinds([source]);
      // 舊網址存的登入資訊與變數已經搬到新網址（存檔成功後才刪舊的），這裡
      // 只刪書源那一列。
      await _deleteRows([previousUrl]);
    });
  }

  /// 照資料庫現在的那一筆改 [url] 這個書源；[edit] 傳回要不要寫，已經不在了的
  /// 不寫。讀與寫在同一個交易裡：整列寫回，中間別處（同步、書源編輯）改的不會
  /// 被蓋掉、刪掉的不會被加回來。
  Future<void> editStored(String url, bool Function(BookSource current) edit) =>
      transaction(() async {
        final current = await getByUrl(url);
        if (current != null && edit(current)) await upsert(current);
      });

  /// 幾個書源 [from] 併進 [into]：它們的書、搜尋紀錄與快取的正文搬到
  /// [into]，它們自己的分組併過去（校驗標記與「AI 修不好」不併），它們刪掉，
  /// 連同以它們的身分存的登入資訊與變數（留 [into] 的）。書源與書都在交易
  /// 裡重讀：[into] 這時已經不在了就不併；[from] 裡書源已經刪了、書還記著它
  /// 的也搬。傳回真的併掉的網址。
  Future<List<String>> mergeInto(List<String> from, String into) async {
    final merged = await transaction(() async {
      final target = await getByUrl(into);
      if (target == null) return const <String>[];
      final books = BookDao(attachedDatabase);
      final done = <String>[];
      for (final url in from) {
        if (url == into || done.contains(url)) continue;
        final source = await getByUrl(url);
        if (source == null && (await books.bookUrlsFromOrigin(url)).isEmpty) {
          continue;
        }
        done.add(url);
        if (source != null) {
          target.addGroup(
            (splitSourceGroups(source.bookSourceGroup)..removeAll([
                  ...sourceRuntimeStatusTags,
                  aiUnfixableSourceGroupTag,
                ]))
                .join(','),
          );
        }
        final name = target.bookSourceName;
        await books.moveOrigin(url, into, toName: name);
        await SearchBookDao(attachedDatabase)
            .moveOrigin(url, into, toName: name);
        await ReaderChapterContentDao(attachedDatabase).moveOrigin(url, into);
      }
      if (done.isEmpty) return done;
      await upsert(target);
      await _deleteRows(done);
      return done;
    });
    await _forgetIdentities(merged);
    return merged;
  }

  /// 刪掉書源，連同以它的身分存的登入資訊、登入標頭與變數
  /// （[BaseSource.forgetCachedIdentity]）；刪完通知
  /// [AppEventBus.sourcesDeleted]，用它的書架上的書自動換源（ADR 0069）。
  Future<void> deleteByUrl(String url) => deleteByUrls([url]);

  Future<void> deleteByUrls(List<String> urls) async {
    await _deleteRows(urls);
    await _afterDelete(urls);
  }

  /// 在同一筆交易內重讀書源摘要、核對標籤並刪除。只回傳真正刪掉的網址。
  Future<Set<String>> deleteMatching(
    Set<String> confirmedUrls,
    bool Function(BookSource summary) matches,
  ) async {
    if (confirmedUrls.isEmpty) return {};
    final deleted = await transaction(() async {
      final urls = [
        for (final source in await getAllPart())
          if (confirmedUrls.contains(source.bookSourceUrl) && matches(source))
            source.bookSourceUrl,
      ];
      if (urls.isNotEmpty) await _deleteRows(urls);
      return urls;
    });
    if (deleted.isNotEmpty) await _afterDelete(deleted);
    return deleted.toSet();
  }

  Future<void> _afterDelete(List<String> urls) async {
    await _forgetIdentities(urls);
    if (urls.isNotEmpty) {
      AppEventBus().fire(AppEventBus.sourcesDeleted, data: [...urls]);
    }
  }

  Future<void> _forgetIdentities(List<String> urls) async {
    final remaining = await (selectOnly(
      bookSources,
    )..addColumns([bookSources.bookSourceUrl])).get();
    final otherKeys = [
      for (final row in remaining) row.read(bookSources.bookSourceUrl)!,
    ];
    for (final url in urls) {
      try {
        await BaseSource.forgetCachedIdentity(url, otherKeys: otherKeys);
      } catch (error, stackTrace) {
        AppLog.e(
          '書源刪掉了，它存的登入資訊與變數沒刪乾淨: $url',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<void> _deleteRows(List<String> urls) async {
    await (delete(bookSources)..where((t) => t.bookSourceUrl.isIn(urls))).go();
  }

  Future<void> updateEnabledByUrl(String url, bool enabled) {
    return (update(bookSources)..where((t) => t.bookSourceUrl.equals(url)))
        .write(BookSourcesCompanion(enabled: Value(enabled)));
  }

  Future<void> updateEnabledExploreByUrl(String url, bool enabledExplore) {
    return (update(bookSources)..where((t) => t.bookSourceUrl.equals(url)))
        .write(BookSourcesCompanion(enabledExplore: Value(enabledExplore)));
  }

  Future<void> updateEnabledByUrls(List<String> urls, bool enabled) {
    if (urls.isEmpty) return Future.value();
    return (update(bookSources)..where((t) => t.bookSourceUrl.isIn(urls)))
        .write(BookSourcesCompanion(enabled: Value(enabled)));
  }

  /// 只套用勾選有變動的成員。從最新資料確認類別、發現資格與其他分組，
  /// 寫入時只改分組欄，保留書源規則和同時更新的資料。
  Future<void> updateGroupMembershipByUrls({
    required String group,
    Set<String> addUrls = const {},
    Set<String> removeUrls = const {},
    BookSourceKind? discoveryKind,
    Set<String>? selectedUrls,
  }) async {
    final nameError = sourceGroupNameError(group);
    if (nameError != null) throw ArgumentError.value(group, 'group', nameError);
    if (addUrls.isEmpty && removeUrls.isEmpty) return;
    final name = group.trim();
    await transaction(() async {
      final sources = discoveryKind == null
          ? await getAllPart()
          : await getDiscoveryPart();
      final changes = <(String, String?)>[];
      var hasSelection = selectedUrls == null;
      for (final source in sources) {
        final url = source.bookSourceUrl;
        final add = addUrls.contains(url);
        final remove = removeUrls.contains(url);
        final selected = selectedUrls?.contains(url) ?? false;
        if (!add && !remove && !selected) continue;
        if (discoveryKind != null &&
            (source.sourceKind != discoveryKind ||
                !source.canParticipateInDiscovery)) {
          continue;
        }
        final groups = source.groupTags;
        if ((add && groups.add(name)) || (remove && groups.remove(name))) {
          changes.add((url, groups.isEmpty ? null : groups.join(',')));
        }
        if (selected && groups.contains(name)) hasSelection = true;
      }
      // 編輯途中勾選的書源已經全部不可用，不能只寫入取消勾選的部分。
      if (!hasSelection) throw StateError('可用書源已變更，請重新選擇');
      await _writeGroupChanges(changes);
    });
  }

  Future<void> _writeGroupChanges(List<(String, String?)> changes) async {
    if (changes.isEmpty) return;
    await batch((updates) {
      for (final (url, groupValue) in changes) {
        updates.update(
          bookSources,
          BookSourcesCompanion(bookSourceGroup: Value(groupValue)),
          where: (source) => source.bookSourceUrl.equals(url),
        );
      }
    });
  }

  Future<void> updateEnabledExploreByUrls(
    List<String> urls,
    bool enabledExplore,
  ) {
    if (urls.isEmpty) return Future.value();
    return (update(bookSources)..where((t) => t.bookSourceUrl.isIn(urls)))
        .write(BookSourcesCompanion(enabledExplore: Value(enabledExplore)));
  }

  /// 寫入搜尋量到的回應時間（毫秒），鍵是書源網址。
  Future<void> updateRespondTimes(Map<String, int> respondTimes) async {
    if (respondTimes.isEmpty) return;
    await batch((b) {
      respondTimes.forEach((url, ms) {
        b.update(
          bookSources,
          BookSourcesCompanion(respondTime: Value(ms)),
          where: (t) => t.bookSourceUrl.equals(url),
        );
      });
    });
  }

  /// 照資料庫當下的順序換算新順序：[arrange] 收到全部網址，傳回排好的那一份。
  /// 讀與寫在同一筆交易裡，別處（同步、匯入）剛改的順序不會被畫面上的舊順序
  /// 蓋掉；只改位置變了的，中途失敗一筆都不改。傳回有沒有動。
  Future<bool> reorder(List<String> Function(List<String> urls) arrange) =>
      transaction(() async {
        final before = await storedOrders();
        final urls = before.keys.toList(growable: false);
        final arranged = arrange(urls);
        if (listEquals(arranged, urls)) return false;
        await _numberInOrder(arranged, before);
        return true;
      });

  /// 發現頁的置頂：排到發現頁看得到的書源最前面，其他書源的順序值不動。照
  /// 資料庫當下的清單算（和 [reorder] 同一個手動順序，也在同一筆交易裡）：
  /// 長按選單開著時清單可能還沒跟上同步。已經在最前面、被刪掉或不再列在
  /// 發現頁的不動，傳回有沒有動。
  Future<bool> moveToDiscoveryTop(String url) => transaction(() async {
    final shown = (await getDiscoveryPart())
        .where((source) => source.canParticipateInDiscovery)
        .toList(growable: false);
    if (!shown.any((source) => source.bookSourceUrl == url)) return false;
    final first = shown.first;
    if (first.bookSourceUrl == url) return false;
    await (update(bookSources)..where((t) => t.bookSourceUrl.equals(url)))
        .write(BookSourcesCompanion(customOrder: Value(first.customOrder - 1)));
    return true;
  });

  /// 每個書源現在的順序值，照手動順序列出。
  Future<Map<String, int>> storedOrders() async => {
    for (final row in await customSelect(
      'SELECT bookSourceUrl, customOrder FROM book_sources $_orderClause',
      readsFrom: {bookSources},
    ).get())
      row.read<String>('bookSourceUrl'): row.read<int>('customOrder'),
  };

  /// 照 [urls] 的先後從 0 編號，只寫和 [before] 不同的。
  Future<void> _numberInOrder(Iterable<String> urls, Map<String, int> before) =>
      batch((updates) {
        for (final (index, url) in urls.indexed) {
          if (before[url] == index) continue;
          updates.update(
            bookSources,
            BookSourcesCompanion(customOrder: Value(index)),
            where: (source) => source.bookSourceUrl.equals(url),
          );
        }
      });

  /// 手動順序：順序值相同的照加入的先後，每次讀都一樣。
  static const String _orderClause = 'ORDER BY customOrder ASC, rowid ASC';

  /// 只先篩開關與發現網址；哪幾類能進發現由
  /// [BookSourceLogic.canParticipateInDiscovery] 判斷。
  Selectable<QueryRow> _discoveryQuery() => _partQuery(
    where: '''
      WHERE enabledExplore = 1
        AND COALESCE(TRIM(exploreUrl), '') <> ?
      ''',
    variables: const [Variable<String>('')],
  );

  Selectable<QueryRow> _partQuery({
    String where = '',
    List<Variable> variables = const [],
  }) {
    return customSelect(
      '''
      SELECT
        bookSourceUrl,
        bookSourceName,
        bookSourceType,
        bookSourceGroup,
        bookSourceComment,
        loginUrl,
        bookUrlPattern,
        customOrder,
        weight,
        enabled,
        enabledExplore,
        enabledCookieJar,
        lastUpdateTime,
        lastCheckTime,
        respondTime,
        concurrentRate,
        exploreUrl,
        searchUrl
      FROM book_sources
      $where
      $_orderClause
      ''',
      variables: variables,
      readsFrom: {bookSources},
    );
  }

  BookSource _readPartSource(QueryRow row) {
    return BookSource(
      bookSourceUrl: row.read<String>('bookSourceUrl'),
      bookSourceName: row.read<String>('bookSourceName'),
      bookSourceType: row.read<int>('bookSourceType'),
      bookSourceGroup: row.read<String?>('bookSourceGroup'),
      bookSourceComment: row.read<String?>('bookSourceComment'),
      loginUrl: row.read<String?>('loginUrl'),
      bookUrlPattern: row.read<String?>('bookUrlPattern'),
      customOrder: row.read<int>('customOrder'),
      weight: row.read<int>('weight'),
      enabled: _readBool(row, 'enabled'),
      enabledExplore: _readBool(row, 'enabledExplore'),
      enabledCookieJar: _readBool(row, 'enabledCookieJar'),
      lastUpdateTime: row.read<int>('lastUpdateTime'),
      lastCheckTime: row.read<int>('lastCheckTime'),
      respondTime: row.read<int>('respondTime'),
      concurrentRate: row.read<String?>('concurrentRate'),
      exploreUrl: row.read<String?>('exploreUrl'),
      searchUrl: row.read<String?>('searchUrl'),
    );
  }

  bool _readBool(QueryRow row, String column) {
    final value = row.data[column];
    return value == true || value == 1;
  }

  Future<void> renameGroup(String oldName, String newName) async {
    final nameError = sourceGroupNameError(newName);
    if (nameError != null) {
      throw ArgumentError.value(newName, 'newName', nameError);
    }
    final normalizedName = newName.trim();
    if (oldName == normalizedName) return;
    await transaction(() async {
      final all = await getAllPart();
      final changes = <(String, String?)>[];
      for (final source in all) {
        final groups = splitSourceGroups(source.bookSourceGroup).toList();
        final oldIndex = groups.indexOf(oldName);
        if (oldIndex < 0) continue;
        groups.removeAt(oldIndex);
        if (!groups.contains(normalizedName)) {
          groups.insert(oldIndex, normalizedName);
        }
        changes.add((
          source.bookSourceUrl,
          groups.isEmpty ? null : groups.join(','),
        ));
      }
      await _writeGroupChanges(changes);
    });
  }

  Future<void> removeGroupLabel(String name) => transaction(() async {
    final changes = <(String, String?)>[];
    for (final s in await getAllPart()) {
      final groups = splitSourceGroups(s.bookSourceGroup);
      if (!groups.remove(name)) continue;
      changes.add((s.bookSourceUrl, groups.isEmpty ? null : groups.join(',')));
    }
    await _writeGroupChanges(changes);
  });

  /// 順序值重複或離譜時照目前的先後改成連號。讀與寫在同一筆交易裡：開 App
  /// 時同步也在跑，剛同步進來的順序不會被讀到的舊順序蓋掉。
  Future<void> adjustSortNumbers() => transaction(() async {
    final before = await storedOrders();
    final needsAdjustment =
        before.values.toSet().length != before.length ||
        before.values.any((order) => order < -99999 || order > 99999);
    if (needsAdjustment) await _numberInOrder(before.keys, before);
  });
}
