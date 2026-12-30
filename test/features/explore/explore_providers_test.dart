import 'dart:async';

import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/explore/explore_group_order.dart';
import 'package:night_reader/features/explore/explore_show_provider.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FailingGroupOrderPrefs extends Fake implements SharedPreferences {
  final Map<String, Object> values = {};

  @override
  Object? get(String key) => values[key];

  @override
  bool containsKey(String key) => values.containsKey(key);

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    if (key.startsWith('explore_group_order_')) return false;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    values.remove(key);
    return true;
  }
}

BookSource exploreSource(
  String url,
  String name, {
  String? group,
  int type = 0,
}) => BookSource(
  bookSourceUrl: url,
  bookSourceName: name,
  bookSourceGroup: group,
  bookSourceType: type,
  exploreUrl: '/explore',
);

void main() {
  late AppDatabase db;
  late BookSourceDao dao;

  setUp(() async {
    final getIt = GetIt.instance;
    await getIt.reset();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    getIt
      ..registerSingleton<BookSourceDao>(dao)
      ..registerSingleton<BookDao>(BookDao(db));
    await dao.upsert(
      BookSource(
        bookSourceUrl: 'https://s.example',
        bookSourceName: '書源',
        exploreUrl: 'https://s.example/explore',
      ),
    );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> idle() => Future<void>.delayed(const Duration(milliseconds: 20));

  test('a failed kinds load is retried on the next expand', () async {
    var calls = 0;
    final provider = ExploreProvider(
      sourceDao: dao,
      kindsLoader: (_, {source}) async {
        calls++;
        return calls == 1
            ? [const ExploreKind(title: 'ERROR:timeout', url: 'timeout')]
            : [const ExploreKind(title: '玄幻', url: 'https://k.example')];
      },
    );
    addTearDown(provider.dispose);
    await idle();

    await provider.toggleExpand(0);
    expect(provider.expandedKinds.single.title, startsWith('ERROR:'));

    await provider.toggleExpand(0);
    await provider.toggleExpand(0);
    expect(calls, 2);
    expect(provider.expandedKinds.single.title, '玄幻');
  });

  test('只有書源的回應時間變了，發現頁不重建；書源本身改了照樣跟上', () async {
    final provider = ExploreProvider(sourceDao: dao);
    addTearDown(provider.dispose);
    await provider.firstSources;
    await idle();
    var notified = 0;
    provider.addListener(() => notified++);

    // 每搜完一次書就會寫回各書源的回應時間。
    await dao.updateRespondTimes({'https://s.example': 321});
    await idle();
    expect(notified, 0);

    await dao.upsert(
      BookSource(
        bookSourceUrl: 'https://s.example',
        bookSourceName: '改過的書源',
        exploreUrl: 'https://s.example/explore',
      ),
    );
    await idle();
    expect(notified, 1);
    expect(provider.sources.single.bookSourceName, '改過的書源');
  });

  test('書源除了回應時間，哪一欄改了發現頁都跟上', () async {
    final provider = ExploreProvider(sourceDao: dao);
    addTearDown(provider.dispose);
    await provider.firstSources;
    await idle();
    var notified = 0;
    provider.addListener(() => notified++);

    const changes = <String, Object>{
      'bookSourceName': '新名字',
      'bookSourceType': 2,
      'bookSourceGroup': '甲',
      'bookSourceComment': '說明',
      'loginUrl': 'https://s.example/login',
      'bookUrlPattern': 'book',
      'customOrder': 7,
      'weight': 7,
      'enabled': 0,
      'enabledCookieJar': 0,
      'lastUpdateTime': 7,
      'lastCheckTime': 7,
      'concurrentRate': '1/1000',
      'searchUrl': '/search',
      'exploreUrl': '/other',
      'enabledExplore': 0,
    };
    for (final MapEntry(key: column, :value) in changes.entries) {
      notified = 0;
      await db.customUpdate(
        'UPDATE book_sources SET $column = ?',
        variables: [Variable(value)],
        updates: {db.bookSources},
      );
      await idle();
      expect(notified, greaterThan(0), reason: column);
    }
    expect(provider.sources, isEmpty);
  });

  test('search and group filters intersect and preserve each other', () async {
    await dao.upsertAll([
      exploreSource('https://a.example', '常用小說', group: '甲,共用,Common'),
      exploreSource('https://b.example', '別的小說', group: '乙,共用'),
      exploreSource('https://c.example', '漫畫書源', group: '共用', type: 2),
    ]);
    final provider = ExploreProvider(sourceDao: dao);
    addTearDown(provider.dispose);
    await provider.firstSources;

    provider.setSearchQuery('  常用  ');
    expect(provider.searchQuery, '常用');
    expect(provider.sources.map((source) => source.bookSourceName), ['常用小說']);

    provider.setGroupFilter('甲');
    expect(provider.searchQuery, '常用');
    expect(provider.selectedGroup, '甲');
    expect(provider.sources.map((source) => source.bookSourceName), ['常用小說']);

    provider.setGroupFilter('甲');
    expect(provider.selectedGroup, '甲');
    expect(provider.searchQuery, '常用');

    provider.setSearchQuery('  ');
    expect(provider.searchQuery, isEmpty);
    expect(provider.selectedGroup, '甲');
    expect(provider.sources.map((source) => source.bookSourceName), ['常用小說']);

    provider.setSearchQuery('  共用  ');
    provider.setGroupFilter(null);
    expect(provider.searchQuery, '共用');
    expect(provider.selectedGroup, isNull);
    expect(provider.sources.map((source) => source.bookSourceName), [
      '常用小說',
      '別的小說',
    ]);

    provider.setSearchQuery('甲,共用');
    expect(provider.sources, isEmpty);

    provider.setSearchQuery('  cOmMoN  ');
    expect(provider.searchQuery, 'cOmMoN');
    expect(provider.sources.map((source) => source.bookSourceName), ['常用小說']);
  });

  test(
    'switching kind clears search and keeps a group present in that kind',
    () async {
      await dao.upsertAll([
        exploreSource('https://novel.example', '小說', group: '共用'),
        exploreSource('https://comic.example', '漫畫', group: '共用', type: 2),
      ]);
      final provider = ExploreProvider(sourceDao: dao);
      addTearDown(provider.dispose);
      await provider.firstSources;

      provider.setSearchQuery('小說');
      provider.setGroupFilter('共用');
      provider.setSearchQuery('小說');
      provider.setKind(BookSourceKind.comic);
      expect(provider.searchQuery, isEmpty);
      expect(provider.selectedGroup, '共用');
      expect(provider.sources.map((source) => source.bookSourceName), ['漫畫']);

      provider.setKind(BookSourceKind.novel);
      expect(provider.searchQuery, isEmpty);
      expect(provider.selectedGroup, '共用');
      expect(provider.sources.map((source) => source.bookSourceName), ['小說']);
    },
  );

  test(
    'group order is alphabetical initially and persists independently by kind',
    () async {
      await dao.upsertAll([
        exploreSource('https://novel-a.example', '小說甲', group: '乙組'),
        exploreSource('https://novel-b.example', '小說乙', group: '甲組'),
        exploreSource('https://comic-a.example', '漫畫甲', group: '漫畫乙', type: 2),
        exploreSource('https://comic-b.example', '漫畫乙', group: '漫畫甲', type: 2),
      ]);
      final provider = ExploreProvider(sourceDao: dao);
      await provider.firstSources;
      expect(provider.orderedUserGroups, ['乙組', '甲組']);

      expect(await provider.reorderUserGroups(['甲組', '乙組']), isTrue);
      provider.setKind(BookSourceKind.comic);
      expect(provider.orderedUserGroups, ['漫畫乙', '漫畫甲']);
      expect(await provider.reorderUserGroups(['漫畫甲', '漫畫乙']), isTrue);
      provider.dispose();

      final reopened = ExploreProvider(sourceDao: dao);
      addTearDown(reopened.dispose);
      await reopened.firstSources;
      expect(reopened.kind, BookSourceKind.comic);
      expect(reopened.orderedUserGroups, ['漫畫甲', '漫畫乙']);
      reopened.setKind(BookSourceKind.novel);
      expect(reopened.orderedUserGroups, ['甲組', '乙組']);
    },
  );

  test(
    'a new group is sorted by name before dragging and appended afterwards',
    () async {
      await dao.upsertAll([
        BookSource(
          bookSourceUrl: 'https://audio.example',
          bookSourceName: '有聲書源',
          bookSourceType: 1,
          bookSourceGroup: 'B,C',
          exploreUrl: '/audio',
        ),
      ]);
      final provider = ExploreProvider(sourceDao: dao);
      addTearDown(provider.dispose);
      await provider.firstSources;
      provider.setKind(BookSourceKind.audio);
      Future<void> create(String group) => provider.saveGroupMembers(
        kind: BookSourceKind.audio,
        group: group,
        original: {},
        selected: {'https://audio.example'},
      );
      await create('A');
      expect(provider.orderedUserGroups, ['A', 'B', 'C']);
      expect(await provider.reorderUserGroups(['C', 'A', 'B']), isTrue);
      await create('1');
      expect(provider.orderedUserGroups, ['C', 'A', 'B', '1']);
      expect(
        GetIt.instance<SharedPreferences>().getString(
          'explore_group_order_audio',
        ),
        '["C","A","B","1"]',
      );
    },
  );

  test(
    'local group rename keeps its position and newly added groups append',
    () async {
      await dao.upsertAll([
        exploreSource('https://a.example', '書源甲', group: '甲組'),
        exploreSource('https://b.example', '書源乙', group: '乙組'),
        exploreSource('https://c.example', '書源丙', group: '丙組'),
      ]);
      final provider = ExploreProvider(sourceDao: dao);
      addTearDown(provider.dispose);
      await provider.firstSources;
      expect(provider.orderedUserGroups, ['丙組', '乙組', '甲組']);
      expect(await provider.reorderUserGroups(['乙組', '丙組', '甲組']), isTrue);

      await dao.renameGroup('丙組', '中組');
      await ExploreGroupOrder.replace('丙組', '中組');
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(provider.orderedUserGroups, ['乙組', '中組', '甲組']);

      await dao.updateGroupMembershipByUrls(
        addUrls: {'https://a.example'},
        group: '新組',
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(provider.orderedUserGroups, ['乙組', '中組', '甲組', '新組']);
    },
  );

  test(
    'an empty source snapshot keeps the saved group order for reload',
    () async {
      final first = exploreSource('https://first.example', '第一個', group: '甲組');
      final second = exploreSource(
        'https://second.example',
        '第二個',
        group: '乙組',
      );
      await dao.upsertAll([first, second]);
      final provider = ExploreProvider(sourceDao: dao);
      addTearDown(provider.dispose);
      await provider.firstSources;
      expect(await provider.reorderUserGroups(['甲組', '乙組']), isTrue);

      await dao.deleteByUrls([first.bookSourceUrl, second.bookSourceUrl]);
      await idle();
      expect(provider.orderedUserGroups, isEmpty);
      expect(
        GetIt.instance<SharedPreferences>().getString(
          'explore_group_order_novel',
        ),
        '["甲組","乙組"]',
      );

      await dao.upsertAll([first, second]);
      await idle();
      expect(provider.orderedUserGroups, ['甲組', '乙組']);
    },
  );

  test(
    'failed order saves restore the previous order and report a failure',
    () async {
      GetIt.instance.unregister<SharedPreferences>();
      final prefs = _FailingGroupOrderPrefs();
      GetIt.instance.registerSingleton<SharedPreferences>(prefs);
      await dao.upsertAll([
        exploreSource('https://a.example', 'A', group: 'A'),
        exploreSource('https://b.example', 'B', group: 'B'),
      ]);
      final provider = ExploreProvider(sourceDao: dao);
      addTearDown(provider.dispose);
      await provider.firstSources;
      await idle();

      expect(provider.orderedUserGroups, ['A', 'B']);
      expect(provider.groupOrderSaveFailureCount, 0);
      expect(await provider.reorderUserGroups(['B', 'A']), isFalse);
      expect(provider.orderedUserGroups, ['A', 'B']);
      expect(provider.groupOrderSaveFailureCount, 1);
    },
  );

  test('a damaged group order falls back to alphabetical order', () async {
    final prefs = GetIt.instance<SharedPreferences>();
    await prefs.setString('explore_group_order_novel', 'not json');
    await dao.upsertAll([
      exploreSource('https://b.example', 'B', group: 'B'),
      exploreSource('https://a.example', 'A', group: 'A'),
    ]);
    final provider = ExploreProvider(sourceDao: dao);
    addTearDown(provider.dispose);
    await provider.firstSources;
    await idle();

    expect(provider.orderedUserGroups, ['A', 'B']);
    expect(await provider.reorderUserGroups(['B', 'A']), isTrue);
    expect(prefs.getString('explore_group_order_novel'), '["B","A"]');
  });

  test('整頁藏起來仍可翻頁，重複頁會停，放回保留原本順序', () async {
    SearchBook book(int i) => BookListEntry.restored(
      SearchBook(
        origin: 'https://s.example',
        bookUrl: 'https://offer.test/$i',
        name: '夜$i',
      ),
      site: BookSite.outside,
    );
    await HiddenBooks.current.hide(book(1));
    final provider = ExploreShowProvider(
      sourceUrl: 'https://s.example',
      exploreUrl: '/list',
      exploreName: '精選',
      entrance: Future<void>.value(),
      exploreLoader: (source, url, {page, cancelToken}) async => [
        book(page == 1 ? 1 : 2),
      ],
    );
    addTearDown(provider.dispose);
    final done = Completer<void>();
    provider.addListener(() {
      if (!provider.isLoading && !done.isCompleted) done.complete();
    });
    await done.future;
    expect(provider.isEmpty, isFalse);
    expect(provider.books, isEmpty);
    expect(provider.hidden.single.name, '夜1');
    await provider.loadMore();
    expect(provider.hidden, hasLength(2));
    await provider.loadMore();
    expect(provider.hasMore, isFalse);
    await HiddenBooks.current.restore(provider.hidden.last);
    await HiddenBooks.current.restore(provider.hidden.first);
    expect(provider.books.map((b) => b.name), ['夜1', '夜2']);
    await provider.refresh();
    expect(provider.books.single.name, '夜1');
    expect(provider.hidden, isEmpty);
  });

  test('a category without paging stops after the first repeat', () async {
    var requests = 0;
    final provider = ExploreShowProvider(
      sourceUrl: 'https://s.example',
      exploreUrl: 'https://s.example/explore',
      exploreName: '玄幻',
      entrance: Future<void>.value(),
      exploreLoader: (source, url, {page = 1, cancelToken}) async {
        requests++;
        return [
          for (var i = 0; i < 3; i++)
            SearchBook(
              bookUrl: 'https://s.example/book/$i',
              name: '書$i',
              origin: source.bookSourceUrl,
            ),
        ];
      },
    );
    addTearDown(provider.dispose);
    await idle();
    expect(provider.books, hasLength(3));

    await provider.loadMore();
    expect(provider.books, hasLength(3));
    expect(provider.hasMore, isFalse);

    await provider.loadMore();
    expect(requests, 2);
  });
}
