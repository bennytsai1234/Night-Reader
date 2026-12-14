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

  test('search and group filters intersect and preserve each other', () async {
    await dao.upsertAll([
      BookSource(
        bookSourceUrl: 'https://a.example',
        bookSourceName: '常用小說',
        bookSourceGroup: '甲,共用,Common',
        exploreUrl: '/explore',
      ),
      BookSource(
        bookSourceUrl: 'https://b.example',
        bookSourceName: '別的小說',
        bookSourceGroup: '乙,共用',
        exploreUrl: '/explore',
      ),
      BookSource(
        bookSourceUrl: 'https://c.example',
        bookSourceName: '漫畫書源',
        bookSourceGroup: '共用',
        bookSourceType: 2,
        exploreUrl: '/explore',
      ),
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
        BookSource(
          bookSourceUrl: 'https://novel.example',
          bookSourceName: '小說',
          bookSourceGroup: '共用',
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://comic.example',
          bookSourceName: '漫畫',
          bookSourceGroup: '共用',
          bookSourceType: 2,
          exploreUrl: '/explore',
        ),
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
        BookSource(
          bookSourceUrl: 'https://novel-a.example',
          bookSourceName: '小說甲',
          bookSourceGroup: '乙組',
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://novel-b.example',
          bookSourceName: '小說乙',
          bookSourceGroup: '甲組',
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://comic-a.example',
          bookSourceName: '漫畫甲',
          bookSourceGroup: '漫畫乙',
          bookSourceType: 2,
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://comic-b.example',
          bookSourceName: '漫畫乙',
          bookSourceGroup: '漫畫甲',
          bookSourceType: 2,
          exploreUrl: '/explore',
        ),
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
        BookSource(
          bookSourceUrl: 'https://a.example',
          bookSourceName: '書源甲',
          bookSourceGroup: '甲組',
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://b.example',
          bookSourceName: '書源乙',
          bookSourceGroup: '乙組',
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://c.example',
          bookSourceName: '書源丙',
          bookSourceGroup: '丙組',
          exploreUrl: '/explore',
        ),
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
      final first = BookSource(
        bookSourceUrl: 'https://first.example',
        bookSourceName: '第一個',
        bookSourceGroup: '甲組',
        exploreUrl: '/explore',
      );
      final second = BookSource(
        bookSourceUrl: 'https://second.example',
        bookSourceName: '第二個',
        bookSourceGroup: '乙組',
        exploreUrl: '/explore',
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
        BookSource(
          bookSourceUrl: 'https://a.example',
          bookSourceName: 'A',
          bookSourceGroup: 'A',
          exploreUrl: '/explore',
        ),
        BookSource(
          bookSourceUrl: 'https://b.example',
          bookSourceName: 'B',
          bookSourceGroup: 'B',
          exploreUrl: '/explore',
        ),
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
      BookSource(
        bookSourceUrl: 'https://b.example',
        bookSourceName: 'B',
        bookSourceGroup: 'B',
        exploreUrl: '/explore',
      ),
      BookSource(
        bookSourceUrl: 'https://a.example',
        bookSourceName: 'A',
        bookSourceGroup: 'A',
        exploreUrl: '/explore',
      ),
    ]);
    final provider = ExploreProvider(sourceDao: dao);
    addTearDown(provider.dispose);
    await provider.firstSources;
    await idle();

    expect(provider.orderedUserGroups, ['A', 'B']);
    expect(await provider.reorderUserGroups(['B', 'A']), isTrue);
    expect(prefs.getString('explore_group_order_novel'), '["B","A"]');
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
