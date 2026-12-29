import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show listEquals;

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

  Future<List<BookSource>> getAll() => select(bookSources).get();

  Future<List<BookSource>> getAllPart() {
    return _partQuery().map(_readPartSource).get();
  }

  Future<List<BookSource>> getDiscoveryPart() {
    return _partQuery(discoveryOnly: true).map(_readPartSource).get();
  }

  Stream<List<BookSource>> watchDiscoveryPart() {
    return _partQuery(discoveryOnly: true).map(_readPartSource).watch();
  }

  /// 有沒有任何書源；只查一列，不把整份書源讀出來。書架與發現頁的空狀態
  /// 據此決定要帶去搜尋還是匯入書源。
  Stream<bool> watchHasAny() {
    final query = selectOnly(bookSources)
      ..addColumns([bookSources.bookSourceUrl])
      ..limit(1);
    return query.watch().map((rows) => rows.isNotEmpty);
  }

  Future<List<BookSource>> getEnabled() {
    return (select(bookSources)..where((t) => t.enabled.equals(true))).get();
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

  Future<void> upsertAll(List<BookSource> sources) => transaction(() async {
    await batch(
      (b) => b.insertAllOnConflictUpdate(
        bookSources,
        sources.map((e) => BookSourceToInsertable(e).toInsertable()).toList(),
      ),
    );
    await _followKinds(sources);
  });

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

  Future<void> updateCustomOrderByUrl(String url, int customOrder) {
    return (update(bookSources)..where((t) => t.bookSourceUrl.equals(url)))
        .write(BookSourcesCompanion(customOrder: Value(customOrder)));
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
        final stored = await customSelect(
          'SELECT bookSourceUrl, customOrder FROM book_sources $_orderClause',
          readsFrom: {bookSources},
        ).get();
        final before = {
          for (final row in stored)
            row.read<String>('bookSourceUrl'): row.read<int>('customOrder'),
        };
        final urls = before.keys.toList(growable: false);
        final arranged = arrange(urls);
        if (listEquals(arranged, urls)) return false;
        await batch((updates) {
          for (final (index, url) in arranged.indexed) {
            if (before[url] == index) continue;
            updates.update(
              bookSources,
              BookSourcesCompanion(customOrder: Value(index)),
              where: (source) => source.bookSourceUrl.equals(url),
            );
          }
        });
        return true;
      });

  /// 手動順序：順序值相同的照加入的先後，每次讀都一樣。
  static const String _orderClause = 'ORDER BY customOrder ASC, rowid ASC';

  Selectable<QueryRow> _partQuery({bool discoveryOnly = false}) {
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
      ${discoveryOnly ? _discoveryWhereClause : ''}
      $_orderClause
      ''',
      variables: discoveryOnly ? const [Variable<String>('')] : const [],
      readsFrom: {bookSources},
    );
  }

  /// 只先篩開關與發現網址；哪幾類能進發現由
  /// [BookSourceLogic.canParticipateInDiscovery] 判斷。
  static const String _discoveryWhereClause = '''
      WHERE enabledExplore = 1
        AND COALESCE(TRIM(exploreUrl), '') <> ?
      ''';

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

  Future<void> adjustSortNumbers() async {
    final stats = await customSelect(
      '''
          SELECT
            COUNT(*) AS sourceCount,
            COUNT(DISTINCT customOrder) AS distinctOrderCount,
            MIN(customOrder) AS minOrder,
            MAX(customOrder) AS maxOrder
          FROM book_sources
          ''',
      readsFrom: {bookSources},
    ).getSingle();
    final sourceCount = stats.read<int>('sourceCount');
    if (sourceCount == 0) return;

    final distinctOrderCount = stats.read<int>('distinctOrderCount');
    final minOrder = stats.read<int?>('minOrder') ?? 0;
    final maxOrder = stats.read<int?>('maxOrder') ?? 0;
    final needsAdjustment =
        distinctOrderCount != sourceCount ||
        minOrder < -99999 ||
        maxOrder > 99999;
    if (!needsAdjustment) return;

    final rows = await customSelect(
      '''
          SELECT bookSourceUrl, customOrder
          FROM book_sources
          $_orderClause
          ''',
      readsFrom: {bookSources},
    ).get();
    await batch((b) {
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        if (row.read<int>('customOrder') == i) continue;
        b.update(
          bookSources,
          BookSourcesCompanion(customOrder: Value(i)),
          where: (t) =>
              t.bookSourceUrl.equals(row.read<String>('bookSourceUrl')),
        );
      }
    });
  }
}
