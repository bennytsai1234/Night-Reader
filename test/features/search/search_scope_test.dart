import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';

/// 「在此書源中搜尋」的範圍：照 Legado `SearchScope.getBookSourceParts`，有這
/// 個書源就用它，不看啟用與校驗標記；書源不在了退回全部啟用的書源。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late BookSourceDao dao;
  final writes = <Future<void>>[];

  setUpAll(loadChineseDictionary);
  setUp(() async {
    writes.clear();
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<List<String>> urlsIn(SearchScope scope) async => [
    for (final source in await scope.getBookSources()) source.bookSourceUrl,
  ];

  test(
    'a disabled source is still searched when it is the only one picked',
    () async {
      final off = BookSource(
        bookSourceUrl: 'https://off.example',
        bookSourceName: '停用的',
        enabled: false,
      );
      await dao.upsert(off);

      expect(await urlsIn(SearchScope.fromSource(off)), [off.bookSourceUrl]);
    },
  );

  test(
    'a source marked search-broken by the check is still searched',
    () async {
      final broken = BookSource(
        bookSourceUrl: 'https://broken.example',
        bookSourceName: '搜尋失效的',
      )..addGroup('$abnormalSourceGroupTag,$searchBrokenSourceGroupTag');
      await dao.upsert(broken);
      expect(broken.isSearchEnabledByRuntime, isFalse);

      expect(await urlsIn(SearchScope.fromSource(broken)), [
        broken.bookSourceUrl,
      ]);
    },
  );

  test('a source that is gone falls back to every enabled source', () async {
    final other = BookSource(
      bookSourceUrl: 'https://other.example',
      bookSourceName: '別的',
    );
    await dao.upsert(other);
    final gone = BookSource(
      bookSourceUrl: 'https://gone.example',
      bookSourceName: '刪掉的',
    );
    final scope = SearchScope.fromSource(gone);

    expect(await urlsIn(scope), [other.bookSourceUrl]);
    expect(scope.isAll, isTrue);
  });

  group('順序值相同的書源，先後和書源管理一樣', () {
    /// 80 個書源輪流用四種順序值，加入的先後和網址的先後不同；[fast] 的
    /// 之前量過，其他沒量過。
    List<BookSource> tied({Set<int> fast = const {}}) => [
      for (var i = 0; i < 80; i++)
        BookSource(
          bookSourceUrl: 'https://s${(i * 37) % 80}.example',
          bookSourceName: '$i',
          bookSourceGroup: '組${i % 3}${i % 5 == 0 ? ',共用' : ''}',
          customOrder: const [-5, 2, 9, 16][i % 4],
        )..respondTime = fast.contains(i) ? 200 : [0, 180000][i % 2],
    ];

    /// 書源管理列的先後：順序值，再照加入的先後。
    List<String> managed(bool Function(int i) include) => [
      for (var remainder = 0; remainder < 4; remainder++)
        for (var i = remainder; i < 80; i += 4)
          if (include(i)) '$i',
    ];

    /// 實際送出的先後。
    Future<List<String>> sent(SearchScope scope) async {
      final started = <String>[];
      SharedPreferences.setMockInitialValues({PreferKey.threadCount: 1});
      await SearchModel(
        callback: const _Silent(),
        onResponseWrite: writes.add,
        loader: (source, _, {cancelToken, page = 1}) async {
          started.add(source.bookSourceName);
          return const [];
        },
      ).search(key: '夜雨', scope: scope, precisionSearch: false);
      await Future.wait(writes);
      return started;
    }

    test('全部書源：書源管理、範圍與送出都一樣', () async {
      await dao.upsertAll(tied());
      final expected = managed((_) => true);
      expect([
        for (final source in await dao.getAllPart()) source.bookSourceName,
      ], expected);
      expect([
        for (final source in await dao.getAll()) source.bookSourceName,
      ], expected);
      expect([
        for (final source in await SearchScope().getBookSources())
          source.bookSourceName,
      ], expected);
      expect(await sent(SearchScope()), expected);
    });

    test('選好幾個分組：不照選的先後，同時在兩個分組裡的只搜一次', () async {
      await dao.upsertAll(tied());
      expect(
        await sent(SearchScope('組2,共用,組0')),
        managed((i) => i % 3 != 1 || i % 5 == 0),
      );
    });

    test('回得快的仍然先送，一樣快與沒量過的照書源管理的先後', () async {
      final fast = {for (var i = 3; i < 80; i += 2) i};
      await dao.upsertAll(tied(fast: fast));
      expect(await sent(SearchScope()), [
        ...managed(fast.contains),
        ...managed((i) => !fast.contains(i)),
      ]);
    });

    test('選的分組都沒有可搜的書源時退回全部，先後不變', () async {
      await dao.upsertAll(tied());
      final scope = SearchScope('沒有這組');
      expect(await sent(scope), managed((_) => true));
      expect(scope.isAll, isTrue);
    });
  });
}

class _Silent implements SearchModelCallback {
  const _Silent();

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
