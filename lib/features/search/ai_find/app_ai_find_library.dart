import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_scope.dart';
import 'package:night_reader/core/ai_repair/ai_repair_secrets.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_model.dart';

/// AI 找書的工具實際去拿東西的地方（ADR 0060）：搜尋照搜尋頁（同一個
/// [SearchModel]、同一份範圍、同一套合併），詳情、目錄、正文照書籍詳情與
/// 閱讀器（[BookSourceService]），發現頁照發現頁。讀到的正文不存進快取、
/// 不動進度與閱讀時間：這本書還不在書架上。
///
/// 書源要使用者操作（網頁驗證、驗證碼）時照 ADR 0038 立刻失敗，訊息照實回。
class AppAiFindLibrary implements AiFindLibrary, AiFindScopeGuard {
  AppAiFindLibrary({
    required SearchScope scope,
    BookSourceService? service,
    this._searchLoader,
    @visibleForTesting this._onSearchSettled,
    this.searchLimit = aiFindSearchLimit,
    Dio? wikipedia,
    @visibleForTesting this._secretsOf = aiRepairSecretsOf,
  }) : _scope = _FindScope(scope),
       _service = service ?? BookSourceService(),
       _wikipedia = wikipedia ?? NetworkService().appDio;

  /// 查作品別名用的連線：夜讀自己對外的那一條（照常驗憑證、不帶書源的 Cookie）。
  final Dio _wikipedia;

  /// 一次搜尋最多等多久：時間到就用已經回來的結果（同搜尋頁按「停止」）。
  final Duration searchLimit;

  /// 開始找書時搜尋頁的範圍；找書中途改範圍不影響這次。
  final _FindScope _scope;

  @override
  Future<bool> acceptsScope(String saved) async =>
      saved == _scope.toString() &&
      (_scope.isAll || (await _scope.getBookSources()).isNotEmpty);

  final BookSourceService _service;
  final SearchBookLoader? _searchLoader;

  /// 實跑關閉資料庫前，等逾時後才結束的搜尋和最後的回應時間寫入。
  final void Function(Future<void> settled)? _onSearchSettled;

  /// 讀過的書源：連它的秘密一起讀好才算（[_source]）。
  final Map<String, Future<BookSource?>> _sources = {};
  final Future<Set<String>> Function(BookSource source) _secretsOf;

  @override
  final Set<String> secrets = {};

  /// 讀章節要用詳情的目錄網址。不同書源、或同一個書址的另一本書，不能借用
  /// 資料（[_bookKey]）。
  final Map<_BookKey, Book> _infos = {};

  /// 同一書源同一本書的目錄，不含分卷標題。
  final Map<_BookKey, List<BookChapter>> _tocs = {};

  /// 每個發現書源的分類（有網址的那幾個，照順序）。
  final Map<String, List<ExploreKind>> _kinds = {};

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async {
    final collector = _SearchCollector();
    // 這次實際收到關鍵字的書源，與輪到時已經不該問的。
    final sent = <String, BookSource>{};
    final skipped = <String>{};
    Future<void>? responseWrite;
    final model = SearchModel(
      onResponseWrite: _onSearchSettled == null
          ? null
          : (write) {
              write.ignore(); // 等搜尋結束後一起交回，先接住可能提前發生的錯誤。
              responseWrite = write;
            },
      callback: collector,
      loader: _askIfStillAllowed(kind, sent, skipped),
    )..live = false;
    cancelToken.whenCancel.then((_) => model.cancelSearch()).ignore();
    final searching = model.search(
      key: keyword,
      scope: _scope,
      precisionSearch: false,
      kind: kind,
    );
    _onSearchSettled?.call(
      searching.whenComplete(() async {
        await responseWrite;
      }),
    );
    var finished = false;
    final ended = searching.whenComplete(() => finished = true);
    // 時限到就照搜尋頁的「停止」拿已經回來的結果回去，不等還在跑的書源：
    // 停止只發出取消，規則 JS 這類收不到取消的工作會拖到書源自己的逾時
    // （程式審查）。搜尋真的結束才放掉 model。
    final limit = Completer<void>();
    final timer = Timer(searchLimit, limit.complete);
    try {
      await Future.any<Object?>([ended, limit.future, cancelToken.whenCancel]);
    } finally {
      timer.cancel();
    }
    var pending = 0;
    if (!finished) {
      pending = collector.total - collector.completed;
      model.stopSearch();
    }
    ended
        .then((_) => model.dispose(), onError: (_) => model.dispose())
        .ignore();
    _throwIfCancelled(cancelToken);
    // 聚合源每一類都搜（ADR 0056），它搜到的書照搜尋頁的篩法只留這一類。
    final books = [
      for (final book in collector.books)
        if (book.bookKind == kind) book,
    ];
    // 搜尋結果的欄位可能帶著書源的登入資料或 Cookie（書源把它們回顯在書名、
    // 簡介裡）：送給 AI 之前，結果裡每個書源的秘密都要先收進遮蔽清單
    // （程式審查：原本只有看詳情、讀章節的書源才收）。
    await Future.wait([
      for (final origin in {for (final book in books) ...book.origins})
        if (sent[origin] case final source?)
          _rememberSent(source)
        else
          learnSecrets([origin]),
    ]);
    await _refreshSecrets();
    return (
      books: books,
      tiers: [for (final book in books) searchRelevanceRank(book, keyword)],
      sources: collector.total - skipped.difference(sent.keys.toSet()).length,
      failed: collector.failed,
      pending: pending,
    );
  }

  /// 搜尋一次取好名單，名額滿時後面的書源要排隊。排隊時讀者可能把書源刪掉、
  /// 停用、移出分組或改了類別，所以每種寫法真的送出前，都照當下的書源再核對
  /// 一次。不該問的當成取消：不送關鍵字，也不算出錯或回應得快。
  SearchBookLoader _askIfStillAllowed(
    BookSourceKind kind,
    Map<String, BookSource> sent,
    Set<String> skipped,
  ) {
    final ask = _searchLoader ?? _service.searchBooks;
    return (source, keyword, {cancelToken, page = 1}) async {
      final url = source.bookSourceUrl;
      final current = await getIt<BookSourceDao>().getByUrl(url);
      if (cancelToken != null) _throwIfCancelled(cancelToken);
      if (current == null ||
          !_scope.includes(current, _Lookup.search) ||
          !current.isSearchableFor(kind, includeAggregates: true)) {
        skipped.add(url);
        throw DioException.requestCancelled(
          requestOptions: RequestOptions(),
          reason: '書源已經不在這次的搜尋範圍',
        );
      }
      sent[url] = current;
      return ask(current, keyword, cancelToken: cancelToken, page: page);
    };
  }

  /// 詳情照卡片的來源抓；簡介或字數是空的、或抓不到時，到有這本的其他書源
  /// （最多再兩個）照書名與作者精確搜一次再抓（換源的做法），缺的那幾欄照
  /// 先抓到的補上，都齊了就停。只問主要來源時，同一本書在別的書源有簡介、
  /// AI 拿到空的就跳過它（2026-11-15 實跑）；小說的字數同樣，推薦的
  /// 書才不會缺字數。漫畫、有聲書的書源多半沒寫字數，不為它多搜。
  @override
  Future<Book> detail(SearchBook book, CancelToken cancelToken) =>
      _describeFailure(cancelToken, () async {
        Object? failure;
        Book? best;
        try {
          best = await _info(book, cancelToken);
          if (_complete(best, book)) return best;
        } on DioException catch (error) {
          if (CancelToken.isCancel(error)) rethrow;
          failure = error;
        } on AiFindUnreadable catch (error) {
          failure = error;
        } on AppException catch (error) {
          failure = error;
        }
        final others = [
          for (final origin in book.origins)
            if (origin != book.origin) origin,
        ].take(2);
        for (final origin in others) {
          try {
            final source = await _forRequest(origin, lookup: _Lookup.search);
            if (cancelToken.isCancelled) break;
            final candidate = (await _service.preciseSearch(
              source,
              book.name,
              book.author ?? '',
              cancelToken: cancelToken,
            )).firstOrNull;
            if (cancelToken.isCancelled) break;
            if (candidate == null) continue;
            final info = await _service.getBookInfo(
              await _forRequest(origin, lookup: _Lookup.search),
              candidate.toBook(),
              cancelToken: cancelToken,
            );
            best = best == null ? info : _fill(best, info);
            if (_complete(best, book)) return best;
          } on DioException catch (error) {
            if (CancelToken.isCancel(error) || cancelToken.isCancelled) rethrow;
          } on AppException {
            // 這個書源也不行，換下一個。
          } on AiFindUnreadable {
            // 書源已經不在了。
          }
        }
        _throwIfCancelled(cancelToken);
        if (best != null) return best;
        throw failure!;
      });

  static bool _hasIntro(Book book) =>
      aiFindPlainText(book.customIntro ?? book.intro ?? '').isNotEmpty;

  static bool _hasWordCount(Book book) =>
      (book.wordCount ?? '').trim().isNotEmpty;

  static bool _complete(Book book, SearchBook card) =>
      _hasIntro(book) &&
      (card.bookKind != BookSourceKind.novel || _hasWordCount(book));

  /// [base] 缺的簡介與字數照 [other] 補，其他照 [base]。
  static Book _fill(Book base, Book other) {
    final intro = _hasIntro(base) || !_hasIntro(other)
        ? null
        : other.customIntro ?? other.intro;
    return base.copyWith(
      intro: intro,
      customIntro: base.customIntro == null ? null : intro,
      wordCount: _hasWordCount(base) ? null : other.wordCount,
    );
  }

  @override
  Future<AiFindChapter> chapter(
    SearchBook book,
    int number,
    CancelToken cancelToken,
  ) => _describeFailure(cancelToken, () async {
    final info = await _info(book, cancelToken);
    final toc = _tocs[_bookKey(book)] ??= [
      for (final chapter in await _service.getChapterList(
        await _forRequest(book.origin, card: book),
        info,
        cancelToken: cancelToken,
      ))
        if (!chapter.isVolume) chapter,
    ];
    if (toc.isEmpty) throw const AiFindUnreadable('目錄是空的');
    final index = number == aiFindLastChapter ? toc.length : number;
    if (index > toc.length) {
      throw AiFindUnreadable('沒有第 $index 章，共 ${toc.length} 章');
    }
    final chapter = toc[index - 1];
    // 付費、還沒買的章節不抓（ADR 0057）。
    if (chapter.isLocked) throw const AiFindUnreadable(lockedChapterNotice);
    final raw = await _service.getContent(
      await _forRequest(book.origin, card: book),
      info,
      chapter,
      nextChapterUrl: index < toc.length ? toc[index].url : null,
      cancelToken: cancelToken,
    );
    final text = aiFindPlainText(raw);
    if (text.isEmpty) throw const AiFindUnreadable('正文是空的');
    return (title: chapter.title, text: text, number: index, total: toc.length);
  });

  /// 查中文維基百科：先照名稱拿條目（轉址的別名會轉到正式條目），沒有就用
  /// 全文搜尋拿第一個條目；再照台灣、中國大陸、香港各拿一次條目名，維基百科
  /// 照地區轉換譯名（兩岸常不同字）。只送作品名，不送使用者的任何資料。
  @override
  Future<AiFindWorkNames?> workNames(
    String name,
    CancelToken cancelToken,
  ) async {
    try {
      // 同名詞搜到的前幾個條目：名稱有歧義時（「巨人」是神話的巨人，不是
      // 進擊的巨人）讓 AI 自己選，再用條目名查一次。
      final hits = await _wikiSearch(name, cancelToken);
      var summary = await _wikiSummary(name, 'zh-tw', cancelToken);
      if (summary == null) {
        if (hits.isEmpty) return null;
        summary = await _wikiSummary(hits.first, 'zh-tw', cancelToken);
        if (summary == null) return null;
      }
      final title = summary.title;
      final names = <String, String>{'台灣': summary.display};
      for (final (label, variant) in [('中國大陸', 'zh-cn'), ('香港', 'zh-hk')]) {
        final other = await _wikiSummary(title, variant, cancelToken);
        if (other != null) names[label] = other.display;
      }
      return (
        title: title,
        names: names,
        aliases: await _wikiRedirects(title, cancelToken),
        intro: summary.extract,
        others: [
          for (final hit in hits)
            if (hit != title) hit,
        ],
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || cancelToken.isCancelled) rethrow;
      throw AiFindUnreadable('連不上中文維基百科：${aiFindNetworkFailure(error)}');
    }
  }

  static const String _wikiBase = 'https://zh.wikipedia.org';

  /// 維基百科要求自動程式帶可辨識的 User-Agent。
  static const Map<String, String> _wikiHeaders = {
    'User-Agent': 'NightReader/1.0 (AI book finder; work name lookup)',
  };

  Future<({String title, String display, String extract})?> _wikiSummary(
    String title,
    String variant,
    CancelToken cancelToken,
  ) async {
    final response = await _wikipedia.get<Map<String, dynamic>>(
      '$_wikiBase/api/rest_v1/page/summary/'
      '${Uri.encodeComponent(title.replaceAll(' ', '_'))}',
      options: Options(
        headers: {..._wikiHeaders, 'Accept-Language': variant},
        validateStatus: (status) => status == 200 || status == 404,
      ),
      cancelToken: cancelToken,
    );
    final data = response.data;
    if (response.statusCode != 200 || data == null) return null;
    final pageTitle = '${data['title'] ?? ''}'.trim();
    if (pageTitle.isEmpty) return null;
    final display = aiFindPlainText('${data['displaytitle'] ?? pageTitle}');
    return (
      title: pageTitle,
      display: display.isEmpty ? pageTitle : display,
      extract: '${data['extract'] ?? ''}'.trim(),
    );
  }

  /// 全文搜尋的前 [_wikiSearchLimit] 個條目名。
  Future<List<String>> _wikiSearch(String name, CancelToken cancelToken) async {
    final response = await _wikipedia.get<Map<String, dynamic>>(
      '$_wikiBase/w/api.php',
      queryParameters: {
        'action': 'query',
        'list': 'search',
        'srsearch': name,
        'srlimit': '$_wikiSearchLimit',
        'format': 'json',
      },
      options: Options(headers: _wikiHeaders),
      cancelToken: cancelToken,
    );
    final hits = (response.data?['query'] as Map?)?['search'];
    if (hits is! List) return const [];
    return [
      for (final hit in hits)
        if ('${(hit as Map)['title'] ?? ''}'.trim() case final title
            when title.isNotEmpty)
          title,
    ];
  }

  static const int _wikiSearchLimit = 5;

  /// 轉到這個條目的名稱（轉址頁）：各地譯名、簡稱、原文名多半都在這裡
  /// （一部作品常有好幾個譯名、簡稱與原文名）。
  Future<List<String>> _wikiRedirects(
    String title,
    CancelToken cancelToken,
  ) async {
    final response = await _wikipedia.get<Map<String, dynamic>>(
      '$_wikiBase/w/api.php',
      queryParameters: {
        'action': 'query',
        'prop': 'redirects',
        'titles': title,
        'rdlimit': '50',
        'rdnamespace': '0',
        'format': 'json',
      },
      options: Options(headers: _wikiHeaders),
      cancelToken: cancelToken,
    );
    final pages = (response.data?['query'] as Map?)?['pages'];
    if (pages is! Map) return const [];
    return [
      for (final page in pages.values)
        for (final redirect
            in ((page as Map)['redirects'] as List?) ?? const [])
          if ('${(redirect as Map)['title'] ?? ''}'.trim() case final name
              when name.isNotEmpty)
            name,
    ];
  }

  @override
  Future<List<AiFindExploreSource>> exploreSources() async {
    final inScope = _scope.isAll
        ? null
        : {
            for (final source in await _scope.getBookSources())
              source.bookSourceUrl,
          };
    final dao = getIt<BookSourceDao>();
    final eligible = [
      for (final source in await dao.getDiscoveryPart())
        if (source.canParticipateInDiscovery &&
            (inScope == null || inScope.contains(source.bookSourceUrl)))
          source.bookSourceUrl,
    ];
    // 列出發現頁時還沒有書卡，名稱也可能含登入值。清單只帶部分欄位，
    // 分批讀完整的書源來收齊要遮的值，不把整份規則留到每次工具呼叫都重讀。
    final sources = <AiFindExploreSource>[];
    Future<AiFindExploreSource?> read(String url) async {
      final source = await dao.getByUrl(url);
      if (source == null || !_scope.includes(source, _Lookup.discovery)) {
        return null;
      }
      secrets.addAll(await _secretsOf(source));
      return (url: url, name: source.bookSourceName, kind: source.sourceKind);
    }

    for (var i = 0; i < eligible.length; i += aiFindMaxParallelTools) {
      final batch = eligible.skip(i).take(aiFindMaxParallelTools);
      sources.addAll((await Future.wait(batch.map(read))).nonNulls);
    }
    return [
      for (final source in sources)
        (
          url: source.url,
          name: redactAiRepairSecrets(source.name, secrets),
          kind: source.kind,
        ),
    ];
  }

  @override
  Future<List<String>> exploreCategories(
    AiFindExploreSource source,
    CancelToken cancelToken,
  ) => _describeFailure(cancelToken, () async {
    final kinds = await _exploreKinds(source, cancelToken);
    return [for (final kind in kinds) kind.title];
  });

  @override
  Future<List<SearchBook>> exploreBooks(
    AiFindExploreSource source,
    int category,
    int page,
    CancelToken cancelToken,
  ) => _describeFailure(cancelToken, () async {
    final kinds = await _exploreKinds(source, cancelToken);
    final full = await _forRequest(source.url, lookup: _Lookup.discovery);
    final books = await _service.exploreBooks(
      full,
      kinds[category].url!,
      page: page,
      cancelToken: cancelToken,
    );
    final choices = HiddenBooks.current;
    return books.where((book) => !choices.hides(book)).toList();
  });

  @override
  Future<List<AiFindShelfEntry>> shelf() async {
    final books = await getIt<BookDao>().getAll();
    final records = await getIt<ReadRecordDao>().getAll();
    // 閱讀紀錄照紀錄名稱（漫畫、有聲書帶類別前綴，`Book.recordName`）各台
    // 加總，同閱讀統計（程式審查：照書名對，漫畫與有聲書的時間對不上）。
    final seconds = <String, int>{};
    for (final record in records) {
      seconds[record.bookName] =
          (seconds[record.bookName] ?? 0) + record.readTime;
    }
    final byRecord = <String, List<Book>>{};
    for (final book in books) {
      (byRecord[book.recordName] ??= []).add(book);
    }
    // 送出前先載入這些書的書源：分類與簡介是書源給的，可能帶著它的登入資料
    // 或 Cookie，秘密要先收進遮蔽清單（程式審查）。書源已經刪掉的書不給
    // 編號，只當口味看：點開推薦會落在不在了的書源上（ADR 0069）。
    final alive = <String>{};
    await Future.wait([
      for (final origin in {
        for (final book in books)
          if (!book.isLocal &&
              book.origin.isNotEmpty &&
              (book.isInBookshelf || (seconds[book.recordName] ?? 0) > 0))
            book.origin,
      })
        _source(origin)
            .then<void>((_) => alive.add(origin), onError: (Object _) {}),
    ]);
    AiFindShelfEntry entry(Book book, int read, {required bool onShelf}) =>
        _entry(
          book,
          read,
          onShelf: onShelf,
          hasSource: alive.contains(book.origin),
        );
    final entries = <AiFindShelfEntry>[];
    for (final book in books) {
      if (!book.isInBookshelf) continue;
      entries.add(entry(book, seconds[book.recordName] ?? 0, onShelf: true));
    }
    // 讀過、已經移出書架的：資料庫還留著這本書時帶上作者與類別，沒有時照
    // 紀錄名稱還原書名與類別。
    for (final MapEntry(key: record, value: read) in seconds.entries) {
      if (read <= 0) continue;
      final sameName = byRecord[record] ?? const [];
      if (sameName.any((book) => book.isInBookshelf)) continue;
      final book = _recordedBook(sameName);
      final split = BookSourceKind.splitRecordName(record);
      entries.add(
        book != null
            ? entry(book, read, onShelf: false)
            : (
                name: split.name,
                author: '',
                kind: split.kind,
                onShelf: false,
                local: false,
                readSeconds: read,
                chapter: null,
                chapterIndex: null,
                chapterTotal: null,
                category: null,
                intro: null,
                book: null,
              ),
      );
    }
    return entries;
  }

  static AiFindShelfEntry _entry(
    Book book,
    int readSeconds, {
    required bool onShelf,
    required bool hasSource,
  }) {
    final total = book.totalChapterNum;
    return (
      name: book.name,
      author: book.author,
      kind: book.bookKind,
      onShelf: onShelf,
      local: book.isLocal,
      readSeconds: readSeconds,
      chapter: (book.durChapterTitle ?? '').trim().isEmpty
          ? null
          : book.durChapterTitle!.trim(),
      chapterIndex: total > 0 ? book.chapterIndex + 1 : null,
      chapterTotal: total > 0 ? total : null,
      category: book.kind,
      // 書源給的簡介，不送使用者自己改寫的（customIntro）。
      intro: book.intro,
      // 網路書照它的書源看詳情、讀章節（同搜尋到的書）；本地書與書源已經
      // 刪掉的沒有。
      book: book.isLocal || !hasSource
          ? null
          : SearchBook(
              bookUrl: book.bookUrl,
              name: book.name,
              author: book.author,
              kind: book.kind,
              coverUrl: book.coverUrl,
              intro: book.intro,
              wordCount: book.wordCount,
              latestChapterTitle: book.latestChapterTitle,
              origin: book.origin,
              originName: book.originName,
              type: book.type,
              variable: book.variable,
              tocUrl: book.tocUrl,
            ),
    );
  }

  Future<Book> _info(SearchBook book, CancelToken cancelToken) async {
    final source = await _forRequest(book.origin, card: book);
    final key = _bookKey(book);
    final cached = _infos[key];
    if (cached != null) return cached;
    final info = await _service.getBookInfo(
      source,
      book.toBook(),
      cancelToken: cancelToken,
    );
    return _infos[key] = info;
  }

  Future<List<ExploreKind>> _exploreKinds(
    AiFindExploreSource source,
    CancelToken cancelToken,
  ) async {
    final full = await _forRequest(source.url, lookup: _Lookup.discovery);
    final cached = _kinds[source.url];
    if (cached != null) return cached;
    final kinds = await _service.exploreKinds(
      full.exploreUrl,
      source: full,
      cancelToken: cancelToken,
    );
    // 沒有網址的是分組標題；ERROR: 開頭的是解析器把失敗寫成的分類。
    final error = kinds
        .where((kind) => kind.title.startsWith('ERROR:'))
        .firstOrNull;
    if (error != null) {
      throw AiFindUnreadable('發現頁的分類讀不出來：${error.title.substring(6).trim()}');
    }
    return _kinds[source.url] = [
      for (final kind in kinds)
        if ((kind.url ?? '').trim().isNotEmpty) kind,
    ];
  }

  /// 閱讀紀錄只記書名與類別。[sameName] 是資料庫裡同名同類的書：有一本在書架
  /// 上時，紀錄算它的，其他同名的不算讀過；都不在時取最後加入的那本。
  static Book? _recordedBook(List<Book> sameName) =>
      sameName.any((book) => book.isInBookshelf) ? null : sameName.lastOrNull;

  /// [card] 是不是讀者自己的書：書架上的，或移出書架但有閱讀紀錄的（同
  /// [shelf] 會給編號的那些）。每次照本機資料核對書址、書源、書名、作者與
  /// 類別，不看書號是怎麼來的，存檔裡的舊書卡也不能只憑同名就算。
  Future<bool> _isReadersBook(SearchBook card) async {
    if (card.bookUrl.isEmpty) return false;
    final dao = getIt<BookDao>();
    final book = await dao.getByUrl(card.bookUrl);
    if (book == null || book.isLocal || book.origin != card.origin) {
      return false;
    }
    // 書架的書有時沒寫作者，找書途中會照同一個書址補上。
    final author = normalizeSearchText(book.author);
    final cardAuthor = normalizeSearchText(card.author);
    if (book.bookKind != card.bookKind ||
        normalizeSearchText(book.name) != normalizeSearchText(card.name) ||
        (author.isNotEmpty && cardAuthor.isNotEmpty && author != cardAuthor)) {
      return false;
    }
    if (book.isInBookshelf) return true;
    final record = book.recordName;
    final recorded = _recordedBook(await dao.getByRecordName(record));
    if (recorded?.bookUrl != book.bookUrl) return false;
    return (await getIt<ReadRecordDao>().getAll()).any(
      (entry) => entry.bookName == record && entry.readTime > 0,
    );
  }

  /// 舊書卡、補充條件和記憶體裡的書源都不能代替目前的查詢權限。
  /// 等遮蔽資料備妥後，在每次搜尋、抓詳情、目錄和正文之前核對這一站。
  ///
  /// 「現在能不能讀」和「在不在搜尋範圍」分開看：不能讀的站一律不連。範圍外的
  /// 站只在 [card] 是讀者自己的書時，讓它看那一本；搜尋開關與分組只管搜尋。
  Future<BookSource> _forRequest(
    String url, {
    _Lookup lookup = _Lookup.read,
    SearchBook? card,
  }) async {
    await _source(url);
    final dao = getIt<BookSourceDao>();
    var current = await dao.getByUrl(url);
    var allowed = current != null && _scope.includes(current, lookup);
    if (!allowed && card != null && card.origin == url) {
      allowed = await _isReadersBook(card);
      // 核對書的這段時間書源可能又變了，照最新的判斷。
      current = await dao.getByUrl(url);
    }
    if (current == null) throw const AiFindUnreadable(_sourceGone);
    if (!current.isReadingEnabledByRuntime) {
      throw const AiFindUnreadable('這個書源目前不能閱讀');
    }
    if (!allowed) throw const AiFindUnreadable(AiFindScope.message);
    // 工具結束時也要收進這一版書源規則裡的秘密。
    _sources[url] = Future.value(current);
    return current;
  }

  static const String _sourceGone = '書源已經不在了';

  /// 書源 [url]，連它的秘密都讀好才交出：同一輪幾個工具一起跑時，後到的
  /// 也等秘密讀好，結果才不會在秘密還沒收進來前就接進對話。
  Future<BookSource> _source(String url) async {
    final pending = _sources[url] ??= () async {
      final loaded = await getIt<BookSourceDao>().getByUrl(url);
      return loaded == null ? null : _withSecrets(loaded);
    }();
    final BookSource? source;
    try {
      source = await pending;
    } catch (_) {
      // 讀不到的不記著：下一次重讀。
      if (identical(_sources[url], pending)) _sources.remove(url)?.ignore();
      rethrow;
    }
    if (source == null) throw const AiFindUnreadable(_sourceGone);
    return source;
  }

  Future<BookSource> _withSecrets(BookSource source) async {
    secrets.addAll(await _secretsOf(source));
    return source;
  }

  /// 搜尋用的是輪到時那一版書源，改記它；它的秘密讀好才交出結果。
  Future<void> _rememberSent(BookSource source) async {
    final url = source.bookSourceUrl;
    final pending = _sources[url] = _withSecrets(source);
    try {
      await pending;
    } catch (_) {
      if (identical(_sources[url], pending)) _sources.remove(url)?.ignore();
    }
  }

  /// 抓取的錯誤換成一句照實回給 AI 的話（[AiFindUnreadable]）；按了停止的
  /// 照樣丟出取消。
  ///
  /// 做完（含出錯）先重讀讀過的書源的秘密（[_refreshSecrets]）。
  Future<T> _describeFailure<T>(
    CancelToken cancelToken,
    Future<T> Function() body,
  ) async {
    try {
      return await body();
    } on AiFindUnreadable {
      rethrow;
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || cancelToken.isCancelled) rethrow;
      throw AiFindUnreadable(aiFindNetworkFailure(error));
    } on SourceInteractionBlockedException {
      throw const AiFindUnreadable('書源要使用者操作（網頁驗證或驗證碼），找書不開網頁');
    } on AppException catch (error) {
      // 付費章節、要登入、真人驗證、正文或目錄是空的：例外本身的話就是原因。
      throw AiFindUnreadable(error.message);
    } finally {
      await _refreshSecrets();
    }
  }

  @override
  Future<void> learnSecrets(Iterable<String> origins) => Future.wait([
    for (final origin in origins)
      _source(origin).then<void>((_) {}, onError: (Object _) {}),
  ]);

  /// 重讀讀過的書源的秘密，併進 [secrets]：書源的規則跑的時候可能寫了新的
  /// 登入資料、Cookie 或變數，工具的結果接著就送給 AI、寫進紀錄。舊的照樣遮。
  Future<void> _refreshSecrets() async {
    for (final pending in [..._sources.values]) {
      try {
        final source = await pending;
        if (source != null) secrets.addAll(await _secretsOf(source));
      } catch (_) {
        // 讀不到書源的那次已經記過；下一次重讀。
      }
    }
  }

  static void _throwIfCancelled(CancelToken cancelToken) {
    if (!cancelToken.isCancelled) return;
    throw DioException.requestCancelled(
      requestOptions: RequestOptions(),
      reason: cancelToken.cancelError?.message ?? '已停止',
    );
  }
}

/// 找書的一次搜尋最多等多久（使用者 2026-11-15：一次搜尋盡量在 60 秒內）。
/// 全部書源要等 80 到 150 秒，多出來的是少數拖到逾時的書源。
const Duration aiFindSearchLimit = Duration(seconds: 50);

/// 網路錯誤回給 AI 的話：網站回了幾號，或連線怎麼斷的。
String aiFindNetworkFailure(DioException error) {
  final code = error.response?.statusCode;
  if (code != null) return '網站回應 $code';
  return switch (error.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.sendTimeout => '連線逾時',
    DioExceptionType.connectionError => '連不上網站',
    DioExceptionType.badCertificate => '網站的憑證有問題',
    _ => '網路錯誤：${error.message ?? error.type.name}',
  };
}

/// 收一次搜尋的結果：最後一份合併卡、送了幾個書源、幾個失敗。
class _SearchCollector implements SearchModelCallback {
  List<SearchBook> books = const [];
  int total = 0;
  int failed = 0;
  int completed = 0;

  @override
  void onSearchStart() {}

  @override
  void onSearchSuccess(List<SearchBook> searchBooks) => books = searchBooks;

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
  }) {
    this.total = total;
    this.failed = failed;
    this.completed = completed;
  }
}

enum _Lookup { read, search, discovery }

typedef _BookKey = (
  String origin,
  String url,
  BookSourceKind kind,
  String name,
  String author,
);

/// 有些書源的書共用同一個書址，只有書名不同；聚合源同一個書址還可能是不同
/// 類別。
_BookKey _bookKey(SearchBook book) =>
    (book.origin, book.bookUrl, book.bookKind, book.name, book.author ?? '');

/// 搜尋頁遇到範圍消失會改成全部。找書會在背景自己接著查，必須保留原選擇，
/// 不改動搜尋頁偏好，也不讓缺少的分組換成其他書源。
class _FindScope extends SearchScope {
  _FindScope(SearchScope selected)
    : super(AiFindScope.save(selected.toString())) {
    final raw = selected.toString();
    if (!AiFindScope.isReference(raw) && selected.isSource) {
      _url = raw.substring(raw.indexOf('::') + 2);
    }
  }

  String? _url;

  /// 單站允許讀者明確指定停用的來源。全部書源時，只有發現的來源也能
  /// 查該站的書。補查書名仍遵守搜尋開關，分組只用現在還在組內的站。
  /// 不論選了什麼範圍，現在不能閱讀的站都不算。
  bool includes(BookSource source, _Lookup lookup) {
    if (!source.isReadingEnabledByRuntime ||
        (lookup == _Lookup.discovery && !source.canParticipateInDiscovery)) {
      return false;
    }
    if (isAll) {
      return source.isSearchEnabledByRuntime ||
          (lookup != _Lookup.search && source.canParticipateInDiscovery);
    }
    final key = toString();
    if (AiFindScope.isSingle(key)) {
      return AiFindScope.source(source.bookSourceUrl) == key;
    }
    if (!source.isSearchEnabledByRuntime) return false;
    final selected = key.split(',').toSet();
    return splitSourceGroups(source.bookSourceGroup)
        .any((name) => selected.contains(AiFindScope.group(name)));
  }

  @override
  Future<List<BookSource>> getBookSources({bool Function()? stopped}) async {
    if (isAll) return super.getBookSources(stopped: stopped);
    final key = toString();
    if (key == AiFindScope.unavailable) return const [];
    final dao = getIt<BookSourceDao>();
    if (AiFindScope.isSingle(key)) {
      _url ??= (await dao.getAllPart())
          .where((s) => AiFindScope.source(s.bookSourceUrl) == key)
          .singleOrNull
          ?.bookSourceUrl;
      final url = _url;
      if (url == null) return const [];
      final source = await dao.getByUrl(url);
      return [if (source != null && source.isOpenableSource) source];
    }
    // 用搜尋頁排好的書源清單，一個分組名稱只核對一次。
    final requested = key.split(',').toSet();
    final remaining = {...requested};
    final groups = <String, String>{};
    final result = <BookSource>[];
    for (final source in await SearchScope().getBookSources(stopped: stopped)) {
      var include = false;
      for (final name in splitSourceGroups(source.bookSourceGroup)) {
        final id = groups[name] ??= AiFindScope.group(name);
        if (requested.contains(id)) {
          remaining.remove(id);
          include = true;
        }
      }
      if (include) result.add(source);
    }
    return remaining.isEmpty ? result : const [];
  }
}
