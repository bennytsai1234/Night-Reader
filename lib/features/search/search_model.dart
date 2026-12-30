import 'dart:async';

import 'package:night_reader/core/exception/user_error.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show mergeSort;
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/engine/js/rule_js_budget.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:pool/pool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hidden_books.dart';
import 'models/search_scope.dart';

import 'package:night_reader/core/constant/source_wait.dart';

/// 合卡時先按類別與正規化書名分，再分作者（ADR 0053）。
typedef SearchCardKey = ({String name, String author});

SearchCardKey searchCardKey(SearchBook book) => (
  name: '${book.bookKind.keyPrefix}${normalizeSearchText(book.name)}',
  author: normalizeSearchText(book.author),
);

String _identity(SearchCardKey key) => '${key.name}\u0000${key.author}';

/// 一張搜尋合併卡的身分。代表書會隨書源陸續回傳而更換，bookUrl 跟著變，
/// 這個值不變。
///
/// 搜尋頁每次重建都會對每張卡問一次；合併卡建立時已把分組鍵記在
/// [SearchBook.groupIdentity]，直接取用。
String searchResultIdentity(SearchBook book) =>
    book.groupIdentity ?? _identity(searchCardKey(book));

/// 一筆原始結果的身分。沒有獨立連結時，沿用隱藏、翻頁認書的方式。
typedef SearchEntryId = ({String origin, String identity});

SearchEntryId searchEntryId(SearchBook book) =>
    (origin: book.origin, identity: BookListEntry.identity(book));

/// 合併卡上的作者、封面都可能由其他結果補上。留下合卡當時實際可見的
/// 成員，讓封面和長按操作認得原始書。後續批次不能改到已經畫出的卡。
final _members = Expando<List<SearchBook>>();

List<SearchBook>? searchResultMembers(SearchBook card) => _members[card];

/// 合併卡可能補上別的作者或遺失沒有連結的記號，長按、開詳情與回報封面時取回同一筆代表書。
SearchBook searchResultOriginal(SearchBook card) {
  // 同書源缺連結的幾筆可能共用書單網址。最新章節、回應時間和順序都是
  // 代表書原值，不會從另一筆補上；三者相同時合卡也取排在前面的那筆。
  for (final book in searchResultMembers(card) ?? const <SearchBook>[]) {
    if (book.origin == card.origin &&
        book.bookUrl == card.bookUrl &&
        book.latestChapterTitle == card.latestChapterTitle &&
        book.respondTime == card.respondTime &&
        book.originOrder == card.originOrder) {
      return book;
    }
  }
  return card;
}

/// 精準搜尋留哪些書：書名或作者含關鍵字（同 Legado `SearchModel`），比之前
/// 先拿掉繁簡與空白的差別。
bool matchesPrecisionSearch(SearchBook book, String key) {
  final keyword = normalizeSearchText(key);
  if (keyword.isEmpty) return false;
  return normalizeSearchText(book.name).contains(keyword) ||
      normalizeSearchText(book.author).contains(keyword);
}

int searchRelevanceRank(SearchBook book, String key) {
  final keyword = normalizeSearchText(key);
  if (keyword.isEmpty) return 2;
  final name = normalizeSearchText(book.name);
  final author = normalizeSearchText(book.author);
  if (name == keyword || author == keyword) return 0;
  if (name.contains(keyword) || author.contains(keyword)) return 1;
  return 2;
}

/// 同一本書的網址：協定與主機不分大小寫，路徑與參數照原樣（`/book/A`、
/// `/book/a` 是兩本不同的書）。
String _normalizeBookUrl(String value) {
  final url = value.trim();
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return url;
  return uri
      .replace(scheme: uri.scheme.toLowerCase(), host: uri.host.toLowerCase())
      .toString();
}

/// 同源去重的索引：同一書源裡網址相同（兩邊都有網址時），或任一邊沒有網址
/// 而書名與作者相同，就算同一本。每個書源回來都要比對，用雜湊查找，不逐本
/// 掃過所有已收到的結果（上千筆時一次合併要幾十毫秒）。
class _SameSourceIndex {
  final Set<String> _urls = {};
  final Set<String> _names = {};
  final _namesWithoutUrl = <String, SearchBook>{};
  final _links = <SearchBook, List<SearchBook>>{};

  /// 同名同作者的書單項目先到，保留原本的呈現與排序。補存時仍找得到
  /// 同一書源後來提供的單本連結，換一輪搜尋也能用它找封面和目錄。
  Iterable<SearchBook> linksFor(SearchBook book) => _links[book] ?? const [];

  void clear() {
    _urls.clear();
    _names.clear();
    _namesWithoutUrl.clear();
    _links.clear();
  }

  /// 不是重複時記下並回傳 true。
  bool add(SearchBook book) {
    final url = BookListEntry.missing(book)
        ? ''
        : _normalizeBookUrl(book.bookUrl);
    final name =
        '${book.origin}\u0000${normalizeSearchText(book.name)}'
        '\u0000${normalizeSearchText(book.author)}';
    if (url.isEmpty) {
      if (_names.contains(name)) return false;
      _namesWithoutUrl[name] = book;
    } else {
      final urlKey = '${book.origin}\u0000$url';
      if (_urls.contains(urlKey)) return false;
      if (_namesWithoutUrl[name] case final earlier?) {
        if (earlier.bookKind == book.bookKind) {
          (_links[earlier] ??= []).add(book);
        }
        return false;
      }
      _urls.add(urlKey);
    }
    _names.add(name);
    return true;
  }
}

/// 搜尋結果依類別與正規化書名分組，產生呈現用的合併卡。
///
/// 每個書名：有作者的書按正規化作者分組；缺作者的書依同名的相異作者數
/// 安置——只有 1 個作者時併入那一組，沒有作者時自成一張「作者不詳」卡，
/// 2 個以上時也自成一張，不硬塞任一作者。每組選代表（[SearchBook.aggregate]）。
///
/// 新結果只重算它所屬的書名：搜尋常見字時結果上千筆，每回來一個書源就從頭
/// 分組會在畫面執行緒上卡住。卡片順序與從頭分組相同——先是有作者的書名
/// （依第一本有作者的書到達的順序），再是只有缺作者書的書名。
class _ResultGroups {
  final Map<String, _NameGroup> _byName = {};
  final Set<String> _namesWithAuthors = {};
  final Set<String> _namesWithoutAuthors = {};
  final Set<String> _dirty = {};

  void clear() {
    _byName.clear();
    _namesWithAuthors.clear();
    _namesWithoutAuthors.clear();
    _dirty.clear();
  }

  void add(SearchBook book) {
    final (name: nameKey, author: authorKey) = searchCardKey(book);
    final group = _byName.putIfAbsent(nameKey, _NameGroup.new);
    if (authorKey.isEmpty) {
      group.authorless.add(book);
      _namesWithoutAuthors.add(nameKey);
    } else {
      group.authored.putIfAbsent(authorKey, () => []).add(book);
      _namesWithAuthors.add(nameKey);
    }
    _dirty.add(nameKey);
  }

  List<SearchBook> cards() {
    for (final nameKey in _dirty) {
      _byName[nameKey]!.rebuildCards(nameKey);
    }
    _dirty.clear();
    return [
      for (final nameKey in _namesWithAuthors) ..._byName[nameKey]!.cards,
      for (final nameKey in _namesWithoutAuthors)
        if (!_namesWithAuthors.contains(nameKey)) ..._byName[nameKey]!.cards,
    ];
  }
}

class _NameGroup {
  final Map<String, List<SearchBook>> authored = {};
  final List<SearchBook> authorless = [];
  List<SearchBook> cards = const [];

  bool get _joinAuthorless => authorless.isNotEmpty && authored.length == 1;

  /// 點開時還沒有作者，之後有了唯一作者，就跟著缺作者的來源併入那張卡。
  /// 出現第二位作者時拆回原來的卡，不把兩位作者的書都算成點開過。
  List<SearchBook> sourcesFor(String author) {
    if (_joinAuthorless && (author.isEmpty || authored.containsKey(author))) {
      return [...authored.values.first, ...authorless];
    }
    return author.isEmpty ? authorless : authored[author] ?? const [];
  }

  void rebuildCards(String nameKey) {
    final result = <SearchBook>[];
    void addCard(String authorKey) {
      final books = sourcesFor(authorKey);
      final card = SearchBook.aggregate(books);
      // 身分就是分組鍵，直接記上，搜尋頁不必再對每張卡重算一次（見
      // [searchResultIdentity]）。
      card.groupIdentity = _identity((name: nameKey, author: authorKey));
      _members[card] = List.unmodifiable(books);
      result.add(card);
    }

    for (final author in authored.keys) {
      addCard(author);
    }
    if (authorless.isNotEmpty && !_joinAuthorless) addCard('');
    cards = result;
  }
}

class SearchFailure {
  final BookSource source;
  final String message;

  const SearchFailure({required this.source, required this.message});
}

/// 向一個書源搜尋一個關鍵字；預設是 [BookSourceService.searchBooks]（在書源
/// isolate 執行），測試換成直接從記憶體回傳。
typedef SearchBookLoader = Future<List<SearchBook>> Function(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
  int page,
});

/// SearchModel - 多書源並行搜尋引擎
/// (對標 Legado model/webBook/SearchModel.kt)
///
/// 純邏輯層，不依賴 Flutter UI。
/// 透過 [SearchModelCallback] 回報搜尋進度與結果。
class SearchModel {
  /// 一次搜尋同時送幾個書源，換封面也用同一個數字。App 沒有地方改它，
  /// 偏好鍵 [PreferKey.threadCount] 只給實跑測試換數字量。照 Legado 的
  /// `AppConfig.threadCount` 預設 16：兩個搜尋一起送時，50 秒內沒回來的書源
  /// 從 8 個時的約 170 個降到約 50 個（2026-11-15 實跑，396 個書源）。
  static Future<int> threadCount() async =>
      (await SharedPreferences.getInstance()).getInt(PreferKey.threadCount) ??
      16;

  final SearchModelCallback callback;

  /// 每源、同源內已去重的原始搜尋結果，依書名分組。合併僅在呈現層；
  /// 分組裡保留逐源回傳的原始書本，合併卡另外複製。
  final _ResultGroups _groups = _ResultGroups();
  final _SameSourceIndex _rawIndex = _SameSourceIndex();
  final SearchBookLoader _searchSource;

  /// 判斷過的書（書源與 [BookListEntry.identity]）。同一筆在下一頁或另一種
  /// 寫法的搜尋裡同頁的書不同，判斷可能相反，照第一次的，不會又列又藏。
  final _judged = <SearchEntryId>{};
  final _hidden = <SearchBook>[];

  /// 這次搜尋收到的書還在這裡，接著搜時能照用（[searchSources]）。
  bool get holdsResults => _judged.isNotEmpty;
  List<SearchBook> get hidden => List.unmodifiable(_hidden);
  String _query = '';

  /// 這張卡現在包含的逐源結果，已經去重並排除隱藏的書，不必重排整份清單。
  Iterable<SearchBook> sourcesFor(SearchCardKey card) =>
      _groups._byName[card.name]?.sourcesFor(card.author) ?? const [];

  Iterable<SearchBook> cacheSourcesFor(SearchCardKey card) sync* {
    for (final book in sourcesFor(card)) {
      if (BookListEntry.missing(book)) {
        yield* _rawIndex.linksFor(book);
      } else {
        yield book;
      }
    }
  }

  /// 書籍詳情回報時，可能已換代表、補上作者或拆成幾張卡。只在同書名、
  /// 同類別裡找，已經隱藏的那筆不會在任何一張卡裡。
  SearchBook? cardOf(SearchBook original) {
    final group = _groups._byName[searchCardKey(original).name];
    if (group == null) return null;
    final id = searchEntryId(original);
    for (final card in group.cards) {
      if (_members[card]!.any((book) => searchEntryId(book) == id)) return card;
    }
    return null;
  }

  /// 重新套用讀者的選擇時從逐源的書開始。先拿掉被藏的來源再合卡，
  /// 才不會把別的書源提供的同名書、封面與章節一起拿掉。
  List<SearchBook> regroup(
    Iterable<SearchBook> raw,
    String key,
    bool precision,
  ) {
    _query = key;
    _groups.clear();
    _rawIndex.clear();
    _judged.clear();
    _hidden.clear();
    _appendRawBooks(raw);
    return _searchBooks = _rebuild(key, precision);
  }

  List<SearchBook> _searchBooks = [];
  CancelToken? _cancelToken;

  /// 還沒回來的請求，每個書源的每種寫法各一個：整次停下時一起取消，回來了就
  /// 拿掉。
  final Set<CancelToken> _requests = {};

  /// 每次搜尋或取消都遞增；工作完成時代號已過期，就丟掉結果、不更新進度、
  /// 不回呼，舊搜尋晚到的結果不會混進新搜尋。
  int _generation = 0;
  int _failedCount = 0;
  int _completedCount = 0;
  int _totalCount = 0;

  /// 已經送出、還沒回來的書源名稱，照送出順序。
  final List<String> _waitingSources = [];

  /// 暫停中時不為 null，[resume] 時完成。
  Completer<void>? _resumed;

  SearchModel({
    required this.callback,
    SearchBookLoader? loader,
    this.onResponseWrite,
  }) : _searchSource = loader ?? BookSourceService().searchBooks;

  /// 讓關閉資料庫的呼叫端能等寫入完成，不拖延搜尋結果。
  final void Function(Future<void> write)? onResponseWrite;

  /// 這次要搜的書源排好順序、開始送之前呼叫（放到背景的搜尋記下要搜哪些）。
  void Function(List<BookSource> sources)? onSourcesChosen;

  /// [search] 實際搜的範圍和給的不同時呼叫：範圍裡的分組沒有可搜尋的書源，
  /// 清掉那些分組、一個都不剩就搜全部（[SearchScope.getBookSources]）。
  void Function(String scope)? onScopeNarrowed;

  /// 一個書源搜完時呼叫，零本也算；[books] 是精準搜尋篩過、要併進結果的那些。
  /// 和併進結果在同一處，記下的與畫面上的不會對不上。
  void Function(BookSource source, List<SearchBook> books)? onSourceSearched;

  /// 一個書源這一頁搜完時呼叫，[books] 是精準搜尋過濾前搜到的書：有沒有
  /// 下一頁照它判斷（第 1 頁全被精準搜尋濾掉，符合的可能在第 2 頁）。
  void Function(BookSource source, List<SearchBook> books)? onSourcePage;

  /// 每個書源送出前等它：放到背景的搜尋先等閱讀時的抓章（ADR 0070）。
  Future<void> Function()? beforeSource;

  /// 執行搜尋。給了 [kind] 就只送給那一類的書源；聚合源每一類都送
  /// （ADR 0056），它搜到的書由搜尋頁照類別篩。
  Future<void> search({
    required String key,
    required SearchScope scope,
    required bool precisionSearch,
    BookSourceKind? kind,
  }) async {
    cancelSearch();
    final generation = _generation;
    final asked = scope.toString();
    final scoped = await scope.getBookSources(
      stopped: () => generation != _generation,
    );
    if (generation == _generation && scope.toString() != asked) {
      onScopeNarrowed?.call(scope.toString());
    }
    final sources = kind == null
        ? scoped
        : [
            for (final source in scoped)
              if (source.isSearchableFor(kind, includeAggregates: true)) source,
          ];
    // 等書源清單時又送出了新的搜尋或被取消，這次就不開始。
    if (generation != _generation) return;
    await searchSources(
      key: key,
      sources: sources,
      precisionSearch: precisionSearch,
    );
  }

  /// 搜 [sources]；[initialResults] 是先放進結果的書：合併卡（重試失敗書源）
  /// 或逐源原始結果（接著搜暫停的搜尋）都可以。
  ///
  /// [pages] 是各書源（網址）這次搜第幾頁，沒列的搜第 1 頁（接著搜下一頁，
  /// 同 Legado `SearchModel.searchPage`）。
  ///
  /// [initialResults] 是 null 時接著同一次搜尋往下搜：分好組的結果還在這裡
  /// （[holdsResults]），照用，不把上萬筆拆掉重新合併一次。
  Future<void> searchSources({
    required String key,
    required List<BookSource> sources,
    required bool precisionSearch,
    List<SearchBook>? initialResults = const [],
    Map<String, int> pages = const {},
  }) async {
    cancelSearch();

    final generation = _generation;
    // 繁簡兩種寫法都要搜、比對時也要轉換；字典還在背景載入時先等它。載入
    // 失敗就照原文搜（轉換會原樣返回），不擋住搜尋。
    if (!ChineseUtils.isInitialized) {
      try {
        await ChineseUtils.initialize();
      } catch (error) {
        AppLog.w('繁簡字典載入失敗，這次搜尋只用原文: $error');
      }
      if (generation != _generation) return;
    }
    final cancelToken = CancelToken();
    _cancelToken = cancelToken;
    if (initialResults == null) {
      _query = key;
    } else {
      clearNormalizedSearchText();
      regroup(_expandInitialResults(initialResults), key, precisionSearch);
    }
    _failedCount = 0;
    _completedCount = 0;
    _waitingSources.clear();

    callback.onSearchStart();
    // 先放進去的結果（重試、接著搜暫停的）先給頁面：剩下的書源都沒回書時
    // 也看得到。
    if (initialResults != null && initialResults.isNotEmpty) {
      callback.onSearchSuccess(List.from(_searchBooks));
    }

    _totalCount = sources.length;

    if (sources.isEmpty) {
      callback.onSearchFinish(isEmpty: true);
      return;
    }

    final threadCount = await SearchModel.threadCount();
    if (generation != _generation) return;
    final searchPool = Pool(threadCount);
    final respondTimes = <String, int>{};
    final ordered = _fastestFirst(sources);
    onSourcesChosen?.call(ordered);

    final tasks = <Future<void>>[
      for (final source in ordered)
        searchPool.withResource(() async {
          while (_resumed != null) {
            await _resumed!.future;
          }
          if (generation != _generation) return;
          if (beforeSource case final wait?) {
            // 按了暫停或結束就不再等。
            await Future.any<Object?>([wait(), cancelToken.whenCancel]);
            if (generation != _generation) return;
          }
          await _searchSingleSource(
            source,
            key,
            pages[source.bookSourceUrl] ?? 1,
            precisionSearch,
            generation,
            respondTimes,
          );
        }),
    ];

    await Future.wait(tasks);

    if (generation == _generation) {
      _flushPublish();
      callback.onSearchFinish(isEmpty: _searchBooks.isEmpty);
    }
    final write = getIt<BookSourceDao>().updateRespondTimes(respondTimes);
    onResponseWrite?.call(write);
    unawaited(
      write.catchError((Object error) {
        AppLog.w('書源回應時間沒存下來: ${loggableError(error)}');
      }),
    );
  }

  /// 上次搜尋回得快的書源先送，結果早點出現；還沒量過的照使用者排的
  /// 書源順序排在後面。一樣快的維持 [sources] 的先後（書源管理的順序）。
  static List<BookSource> _fastestFirst(List<BookSource> sources) {
    // 0 是舊版書源校驗留下的值，180000 是預設值，兩者都代表沒量過。
    int speed(BookSource source) =>
        source.respondTime <= 0 ? _unmeasuredRespondTime : source.respondTime;
    // List.sort 不保證一樣快的維持原本的先後。
    final ordered = [...sources];
    mergeSort(ordered, compare: (a, b) => speed(a).compareTo(speed(b)));
    return ordered;
  }

  static const _unmeasuredRespondTime = 180000;

  /// 這次量到的時間與上次的平均，偶爾一次慢回應不會讓平常快的書源掉到
  /// 最後；沒量過的直接取這次。
  static int _smoothedRespondTime(int previous, int measured) =>
      previous <= 0 || previous >= _unmeasuredRespondTime
      ? measured
      : (previous + measured) ~/ 2;

  Future<void> _searchSingleSource(
    BookSource source,
    String key,
    int page,
    bool precisionSearch,
    int generation,
    Map<String, int> respondTimes,
  ) async {
    bool stale() => generation != _generation;
    if (stale()) return;

    _waitingSources.add(source.bookSourceName);
    _reportProgress();

    try {
      final stopwatch = Stopwatch()..start();
      final books = await _searchKeyVariants(source, key, page);
      final elapsed = stopwatch.elapsedMilliseconds;
      respondTimes[source.bookSourceUrl] = _smoothedRespondTime(
        source.respondTime,
        elapsed,
      );
      // 合併卡挑預設來源時，同樣新的來源取這次回得快的。
      for (final book in books) {
        book.respondTime = elapsed;
      }

      if (stale()) return;

      // 精準搜尋過濾
      final filteredBooks = precisionSearch
          ? books.where((b) => matchesPrecisionSearch(b, key)).toList()
          : books;

      if (filteredBooks.isNotEmpty) {
        // 合併結果：書源常常幾個一起回來，合併與通知頁面集中在一段時間內
        // 做一次（見 [_publishDelay]）。
        _appendRawBooks(filteredBooks);
        _schedulePublish(key, precisionSearch);
      }
      // 補存點開過的書要看這批併入後的分組，不必等畫面重排。
      onSourceSearched?.call(source, filteredBooks);
      onSourcePage?.call(source, books);
    } catch (e) {
      final cancelled = e is DioException && e.type == DioExceptionType.cancel;
      if (cancelled || stale()) return;
      _failedCount++;
      callback.onSearchFailure(
        SearchFailure(source: source, message: userErrorReason(e)),
      );
      AppLog.e('搜尋失敗 [${source.bookSourceName}]: $e', error: e);
    } finally {
      if (!stale()) {
        _completedCount++;
        _waitingSources.remove(source.bookSourceName);
        _reportProgress();
      }
    }
  }

  /// 在同一個書源同時搜關鍵字的每種寫法。有一種成功就算這個書源成功；
  /// 全部失敗才拋出第一個錯誤，照原本的失敗流程處理；有的只是逾時就取另一個，
  /// 要登入、要驗證這類原因不被蓋掉。
  ///
  /// 每種寫法各自計時、各自取消：一種等到時限就停掉它的請求，不再佔著連線，
  /// 也不連累還沒到時限的另一種。
  Future<List<SearchBook>> _searchKeyVariants(
    BookSource source,
    String key,
    int page,
  ) async {
    (Object, StackTrace)? firstError;
    const limit = Duration(seconds: sourceWaitSeconds);
    Future<List<SearchBook>?> searchVariant(String variant) async {
      final cancelToken = CancelToken();
      _requests.add(cancelToken);
      try {
        // 書源程式也只等這麼久（[RuleJsBudget.limitStage]）：這裡不等了，
        // 規則就不再佔著書源 isolate。
        return await RuleJsBudget.limitStage(
          limit,
          () => _searchSource(
            source,
            variant,
            cancelToken: cancelToken,
            page: page,
          ),
        ).timeout(
          limit,
          onTimeout: () {
            cancelToken.cancel('搜尋逾時');
            throw TimeoutException('搜尋逾時', limit);
          },
        );
      } catch (error, stackTrace) {
        if (firstError == null || firstError!.$1 is TimeoutException) {
          firstError = (error, stackTrace);
        }
        return null;
      } finally {
        _requests.remove(cancelToken);
      }
    }

    final found = await Future.wait([
      for (final variant in searchKeyVariants(key)) searchVariant(variant),
    ]);
    final succeeded = found.nonNulls;
    if (succeeded.isEmpty) {
      final (error, stackTrace) = firstError!;
      Error.throwWithStackTrace(error, stackTrace);
    }
    return [for (final books in succeeded) ...books];
  }

  /// 合併單一書源剛回傳的結果：新結果放進 [_groups]（同源去重），再重建
  /// [_searchBooks]。「作者缺失唯一性」反映當下整個結果集（唯一作者時缺
  /// 作者書併入；出現第二作者時缺作者書退出）。
  void _mergeItems(
    List<SearchBook> newBooks,
    String searchKey,
    bool precision,
  ) {
    _query = searchKey;
    _appendRawBooks(newBooks);
    _searchBooks = _rebuild(searchKey, precision);
  }

  void _appendRawBooks(Iterable<SearchBook> newBooks) {
    final choices = HiddenBooks.current;
    for (final book in newBooks) {
      if (!_judged.add(searchEntryId(book))) continue;
      // 同源去重：沿用既有 bookUrl / 同名同作者判定，群組內同源只算一個 origin。
      choices.remember(book, query: _query);
      if (choices.hides(book, query: _query)) {
        _hidden.add(book);
      } else if (_rawIndex.add(book)) {
        _groups.add(book);
      }
    }
  }

  /// 每次重建要把所有結果重新排序，頁面也跟著整份重排；上百個書源陸續
  /// 回來時逐一重建會讓畫面一直掉幀。100ms 內回來的書源合成一次，結果晚
  /// 出現的時間短到看不出來。
  static const Duration _publishDelay = Duration(milliseconds: 100);
  Timer? _publishTimer;
  void Function()? _pendingPublish;

  /// 有沒有人在看結果。沒有人看時（放到背景後離開、被整頁蓋住、AI 找書）收到
  /// 的書照樣分好組，重排與通知等到有人看、搜完或停下才做一次。
  bool get live => _live;
  bool _live = true;
  set live(bool value) {
    if (_live == value) return;
    _live = value;
    if (value) {
      _flushPublish();
    } else {
      _publishTimer?.cancel();
      _publishTimer = null;
    }
  }

  void _schedulePublish(String searchKey, bool precision) {
    _pendingPublish = () {
      _searchBooks = _rebuild(searchKey, precision);
      callback.onSearchSuccess(List.from(_searchBooks));
    };
    if (_live) _publishTimer ??= Timer(_publishDelay, _flushPublish);
  }

  void _flushPublish() {
    _publishTimer?.cancel();
    _publishTimer = null;
    final publish = _pendingPublish;
    _pendingPublish = null;
    publish?.call();
  }

  void _dropPendingPublish() {
    _publishTimer?.cancel();
    _publishTimer = null;
    _pendingPublish = null;
  }

  void _reportProgress() => callback.onSearchProgress(
    waitingSources: List.unmodifiable(_waitingSources),
    completed: _completedCount,
    total: _totalCount,
    failed: _failedCount,
  );

  /// 依 [_groups] 列出呈現用的合併卡並排序。
  ///
  /// 分組與合併卡見 [_ResultGroups]；這裡做三級相關度排序（完全 > 包含 >
  /// 其他）+ 組內 origins.length 降序，精準搜尋丟棄「其他」級。
  List<SearchBook> _rebuild(String searchKey, bool precision) {
    final cards = _groups.cards();

    // 三級相關度排序 + 組內 origins.length 降序。
    final equalData = <SearchBook>[];
    final containsData = <SearchBook>[];
    final otherData = <SearchBook>[];
    for (final card in cards) {
      final rank = searchRelevanceRank(card, searchKey);
      if (rank == 0) {
        equalData.add(card);
      } else if (rank == 1) {
        containsData.add(card);
      } else if (!precision) {
        otherData.add(card);
      }
    }

    int byOrigins(SearchBook a, SearchBook b) =>
        b.origins.length.compareTo(a.origins.length);
    equalData.sort(byOrigins);
    containsData.sort(byOrigins);
    otherData.sort(byOrigins);

    final result = <SearchBook>[];
    result.addAll(equalData);
    result.addAll(containsData);
    if (!precision) {
      result.addAll(otherData);
    }
    return result;
  }

  /// 把（retry 用的）既有合併卡展開回「每源一本」的原始書，
  /// 以便重算式重建時 origins 數正確。代表卡只保有 representative 的中繼資料，
  /// 重試成功的源稍後會以新鮮原始書覆寫，屬可接受的降級路徑。
  List<SearchBook> _expandInitialResults(List<SearchBook> initialResults) {
    final expanded = <SearchBook>[];
    for (final card in initialResults) {
      final labels = card.sourceLabels;
      final origins = card.origins.toList();
      for (var i = 0; i < origins.length; i++) {
        final originUrl = origins[i];
        final label = i < labels.length ? labels[i] : null;
        if (originUrl == card.origin) {
          expanded.add(card);
        } else {
          expanded.add(
            SearchBook(
              bookUrl: card.bookUrl,
              name: card.name,
              author: card.author,
              kind: card.kind,
              // 只帶這個書源自己給的封面，別的書源的不算它的。
              coverUrl: card.covers
                  .where((cover) => cover.origin == originUrl)
                  .firstOrNull
                  ?.url,
              intro: card.intro,
              wordCount: card.wordCount,
              latestChapterTitle: card.latestChapterTitle,
              origin: originUrl,
              originName: label,
              originOrder: card.originOrder,
              type: card.type,
              addTime: card.addTime,
              variable: card.variable,
              tocUrl: card.tocUrl,
              respondTime: card.respondTime,
            ),
          );
        }
      }
    }
    return expanded;
  }

  /// 使用者停止搜尋：已經收到、還在等下一次送出的結果照常送出，再取消。
  void stopSearch() {
    _flushPublish();
    cancelSearch();
  }

  /// 取消搜尋，還沒送出的結果丟掉（開始新搜尋或離開頁面時用）。
  void cancelSearch() {
    _generation++;
    _dropPendingPublish();
    _cancelToken?.cancel('搜尋取消');
    _cancelToken = null;
    for (final request in _requests.toList()) {
      request.cancel('搜尋取消');
    }
    _requests.clear();
  }

  /// 暫停送出還沒開始的書源；已經送出的照常跑完，結果照常併入。搜尋頁被
  /// 書籍詳情、閱讀器這類整頁蓋住時用：搜尋的請求會跟上面那一頁搶網路，
  /// 合併結果也要用畫面執行緒。
  void pause() => _resumed ??= Completer<void>();

  bool get isPaused => _resumed != null;

  /// 接著送出剩下的書源。
  void resume() {
    _resumed?.complete();
    _resumed = null;
  }

  void dispose() {
    cancelSearch();
    // 讓等著繼續的工作醒來，看到搜尋已取消就結束。
    resume();
  }

  // ── 測試接縫（純邏輯層，便於 TDD 直接驅動重算式合併）──

  /// 目前的呈現用合併卡清單（唯讀視圖，測試用）。
  List<SearchBook> get searchBooksForTest => List.unmodifiable(_searchBooks);

  /// 驅動一次「單源回傳 → append + 從頭重建」流程（測試用）。
  void mergeForTest(
    List<SearchBook> newBooks,
    String searchKey,
    bool precision,
  ) {
    _mergeItems(newBooks, searchKey, precision);
  }

  /// 逐源原始結果 [rawBooks] 合成搜尋頁的合併卡，和同一次搜尋邊收邊併的
  /// 結果一樣（同源去重、分組；讀回暫停的搜尋時用）。
  static List<SearchBook> cardsOf(
    List<SearchBook> rawBooks,
    String searchKey,
    bool precision,
  ) {
    return SearchModel(callback: const _SilentCallback())
        .regroup(rawBooks, searchKey, precision);
  }
}

class _SilentCallback implements SearchModelCallback {
  const _SilentCallback();
  @override
  void onSearchStart() {}
  @override
  void onSearchSuccess(List<SearchBook> searchBooks) {}
  @override
  void onSearchFailure(SearchFailure failure) {}
  @override
  void onSearchFinish({required bool isEmpty}) {}
  @override
  void onSearchProgress({
    required List<String> waitingSources,
    required int completed,
    required int total,
    required int failed,
  }) {}
}

/// 搜尋引擎回調介面
abstract class SearchModelCallback {
  void onSearchStart();
  void onSearchSuccess(List<SearchBook> searchBooks);
  void onSearchFailure(SearchFailure failure);
  void onSearchFinish({required bool isEmpty});
  void onSearchProgress({
    required List<String> waitingSources,
    required int completed,
    required int total,
    required int failed,
  });
}
