// 書源的手動順序：清單怎麼排、拖動與置頂置底都照資料庫當下的順序換算，順序
// 值相同的照原本的先後。
import 'dart:async';

import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/shared/widgets/lists/drag_reorder.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';
import '../../support/source_manager_fixture.dart';

String _url(int i) => 'https://s$i.example';

BookSource _source(int i, {int? order}) => BookSource(
  bookSourceUrl: _url(i),
  bookSourceName: '書源 $i',
  bookSourceGroup: '分組${i % 3}',
  customOrder: order ?? i,
);

/// 書源的編號，照給的先後。
List<int> _ids(Iterable<BookSource> sources) => [
  for (final source in sources) int.parse(source.bookSourceName.split(' ')[1]),
];

/// 讀完書源順序的那一刻插進 [then]，等它做完或等到確定它得排在後面。
class _AfterOrderRead extends QueryInterceptor {
  Future<void> Function()? then;
  Future<void>? running;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    final next = then;
    if (next != null &&
        statement.contains('SELECT bookSourceUrl, customOrder')) {
      then = null;
      await Future.any<void>([
        running = next(),
        Future<void>.delayed(const Duration(milliseconds: 200)),
      ]);
    }
    return rows;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late BookSourceDao dao;
  late _AfterOrderRead orderRead;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    orderRead = _AfterOrderRead();
    db = AppDatabase.forTesting(
      NativeDatabase.memory().interceptWith(orderRead),
    );
    registerDatabase(db);
    dao = db.bookSourceDao;
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<CheckSourceService>(
        CheckSourceService(sourceDao: dao),
      );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> store(Iterable<BookSource> sources) =>
      dao.upsertAll(sources.toList());

  Future<List<int>> stored() async => _ids(await dao.getAllPart());

  test('書源很多時，清單先算好，讓畫面更新過再發布', () async {
    final provider = SourceManagerProvider(entrance: Future<void>.value());
    addTearDown(provider.dispose);
    await waitUntil(() => !provider.isLoading);
    await store([for (var i = 0; i < 150; i++) _source(i)]);

    var published = false;
    var waiting = false;
    provider.addListener(() => published |= provider.sources.length == 150);
    final loading = provider.loadSources();
    while (!published) {
      await Future<void>.delayed(Duration.zero);
      waiting |= !published && provider.sources.length == 150;
    }
    await loading;
    expect(waiting, isTrue, reason: '算好和換上清單之間，畫面輪不到');
  });

  test('另一台剛改了順序、畫面還沒重讀時拖動，照最新的順序換算', () async {
    await store([for (var i = 0; i < 5; i++) _source(i)]);
    final uncovered = Completer<void>();
    final provider = SourceManagerProvider(
      entrance: Future<void>.value(),
      uncovered: () => uncovered.future,
    );
    addTearDown(provider.dispose);
    await waitUntil(() => !provider.isLoading && provider.sources.length == 5);

    await SourceSync().apply({
      for (final (index, i) in [3, 0, 1, 2, 4].indexed)
        _url(i): SourceSync.recordOf(
          _source(i, order: index)..header = '新標頭$i',
        ),
    });
    expect(await stored(), [3, 0, 1, 2, 4]);
    expect(_ids(provider.sources), [0, 1, 2, 3, 4], reason: '還沒重讀');

    await provider.reorderSource(
      ReorderMove(_url(4), previous: _url(0), next: _url(1)),
    );
    expect(await stored(), [3, 0, 4, 1, 2]);
    expect(_ids(provider.sources), [3, 0, 4, 1, 2]);
    expect((await dao.getByUrl(_url(3)))!.header, '新標頭3');
    uncovered.complete();
  });

  test('拖的途中書源被刪：少一個鄰居照另一個放，目標或兩個鄰居都沒了就不動', () async {
    await store([for (var i = 0; i < 6; i++) _source(i)]);
    final provider = await loadedSourceManager();
    await dao.deleteByUrl(_url(1));
    await store([_source(6)]);
    await provider.reorderSource(
      ReorderMove(_url(4), previous: _url(0), next: _url(1)),
    );
    expect(await stored(), [0, 4, 2, 3, 5, 6]);

    await dao.deleteByUrl(_url(2));
    await dao.deleteByUrl(_url(3));
    final before = {
      for (final source in await dao.getAllPart())
        source.bookSourceUrl: source.customOrder,
    };
    await provider.reorderSource(
      ReorderMove(_url(0), previous: _url(2), next: _url(3)),
    );
    await provider.reorderSource(ReorderMove(_url(3), next: _url(0)));
    expect({
      for (final source in await dao.getAllPart())
        source.bookSourceUrl: source.customOrder,
    }, before);
  });

  test('順序值相同的很多時，拖動不打亂畫面上其他書源的先後', () async {
    await store([
      for (var i = 0; i < 80; i++) _source(i, order: (i % 4) * 7 - 5),
    ]);
    final provider = await loadedSourceManager();
    final shown = _ids(provider.sources);
    expect(shown, await stored(), reason: '畫面與資料庫同一個順序');
    expect(_ids(provider.allSources), shown);

    await provider.reorderSource(ReorderMove(_url(79), next: _url(0)));
    final wanted = [...shown]..remove(79);
    wanted.insert(wanted.indexOf(0), 79);
    expect(_ids(provider.sources), wanted);
    expect(await stored(), wanted);
  });

  test('順序值相同的很多時，置頂置底也不打亂其他書源的先後，已在頭尾的不動', () async {
    await store([
      for (var i = 0; i < 80; i++) _source(i, order: (i % 4) * 7 - 5),
    ]);
    final provider = await loadedSourceManager();
    Future<void> expectOrder(List<int> wanted) async {
      expect(_ids(provider.sources), wanted);
      expect(await stored(), wanted);
    }

    final shown = _ids(provider.sources);
    await provider.moveToTop(_url(shown.first));
    await provider.moveToBottom(_url(shown.last));
    expect(
      [for (final source in await dao.getAllPart()) source.customOrder],
      [for (final i in shown) (i % 4) * 7 - 5],
      reason: '沒有動，順序值照舊',
    );

    var wanted = [79, ...shown.where((i) => i != 79)];
    await provider.moveToTop(_url(79));
    await expectOrder(wanted);
    wanted = [...wanted.where((i) => i != 8), 8];
    await provider.moveToBottom(_url(8));
    await expectOrder(wanted);

    provider.toggleSelect(_url(5));
    provider.toggleSelect(_url(66));
    final selected = wanted.where({5, 66}.contains);
    final rest = wanted.where((i) => i != 5 && i != 66);
    wanted = [...rest, ...selected];
    await provider.moveSelectedToBottom();
    await expectOrder(wanted);
    wanted = [...selected, ...rest];
    await provider.moveSelectedToTop();
    await expectOrder(wanted);
  });

  test('只改位置變了的書源，存到一半失敗整份照舊，還能再拖', () async {
    await store([for (var i = 0; i < 6; i++) _source(i)]);
    await db.customStatement('''
      CREATE TABLE written (url TEXT);
    ''');
    await db.customStatement('''
      CREATE TRIGGER log_order AFTER UPDATE OF customOrder ON book_sources
      BEGIN INSERT INTO written VALUES (NEW.bookSourceUrl); END
    ''');
    final provider = await loadedSourceManager();
    final move = ReorderMove(_url(2), next: _url(1));
    await provider.reorderSource(move);
    expect(await stored(), [0, 2, 1, 3, 4, 5]);
    final written = await db.customSelect('SELECT url FROM written').get();
    expect(
      {for (final row in written) row.read<String>('url')},
      {_url(1), _url(2)},
    );

    await db.customStatement('''
      CREATE TRIGGER reject_order BEFORE UPDATE OF customOrder ON book_sources
      WHEN NEW.bookSourceUrl = '${_url(1)}'
      BEGIN SELECT RAISE(ABORT, 'blocked'); END
    ''');
    final back = ReorderMove(_url(1), next: _url(2));
    await expectLater(provider.reorderSource(back), throwsA(anything));
    expect(await stored(), [0, 2, 1, 3, 4, 5]);
    expect(_ids(provider.sources), [0, 2, 1, 3, 4, 5]);
    await db.customStatement('DROP TRIGGER reject_order');
    await provider.reorderSource(back);
    expect(await stored(), [0, 1, 2, 3, 4, 5]);
  });

  test('一次讀很多個完整書源：照要的先後，已經不在的不列', () async {
    await store([for (var i = 0; i < 1203; i++) _source(i)..header = '標頭$i']);
    await dao.deleteByUrl(_url(600));
    final wanted = [for (var i = 1202; i >= 0; i--) i];
    final found = await dao.getByUrls(wanted.map(_url));
    expect(_ids(found), wanted.where((i) => i != 600));
    expect(found.first.header, '標頭1202');
    expect(await dao.getByUrls(const []), isEmpty);
  });

  for (final importFirst in [true, false]) {
    test('從別處匯入時拖動，${importFirst ? '匯入' : '拖動'}先做，新規則與拖動都留著', () async {
      await store([for (var i = 0; i < 4; i++) _source(i)]);
      final provider = await loadedSourceManager();
      final held = Completer<void>();
      final release = Completer<void>();
      final holding = db.transaction(() async {
        held.complete();
        await release.future;
      });
      await held.future;

      Future<void> import() =>
          SourceImportService(dao: dao)
              .importSources([_source(3)..header = '新標頭', _source(4)]);
      Future<void> drag() => provider.reorderSource(
        ReorderMove(_url(3), previous: _url(0), next: _url(1)),
      );
      final both = importFirst ? [import(), drag()] : [drag(), import()];
      release.complete();
      await holding;
      await Future.wait(both);

      expect(await stored(), [0, 3, 1, 2, 4]);
      expect((await dao.getByUrl(_url(3)))!.header, '新標頭');
    });
  }

  test('開 App 整理順序時另一台剛好同步進來，照同步來的順序', () async {
    await store([for (var i = 0; i < 4; i++) _source(i, order: 10)]);
    // 在整理的交易外面做：另一台的同步是自己的一筆交易。
    orderRead.then = Zone.current.bindCallback(
      () => SourceSync().apply({
        for (final (index, i) in [3, 0, 1, 2].indexed)
          _url(i): SourceSync.recordOf(_source(i, order: index)),
      }),
    );
    await dao.adjustSortNumbers();
    await orderRead.running;
    expect(await stored(), [3, 0, 1, 2]);
  });

  test('開 App 整理順序：重複的照原本先後改成連號，本來就好好的不動', () async {
    Future<List<int>> orders() async => [
      for (final source in await dao.getAllPart()) source.customOrder,
    ];
    await store([for (var i = 0; i < 4; i++) _source(i, order: i * 5 - 3)]);
    await dao.adjustSortNumbers();
    expect(await orders(), [-3, 2, 7, 12]);

    await store([_source(4, order: 7), _source(5, order: 100000)]);
    await dao.adjustSortNumbers();
    expect(await stored(), [0, 1, 2, 4, 3, 5]);
    expect(await orders(), [0, 1, 2, 3, 4, 5]);
  });

  test('發現頁置頂只比發現看得到的，已在最前面、刪掉或停用的都不動', () async {
    BookSource listed(int i, int order) =>
        _source(i, order: order)..exploreUrl = '分類::/list';
    // 0 在發現看不到；1、2、3 順序值一樣，照加入的先後。
    await store([
      _source(0, order: -20),
      for (var i = 1; i < 4; i++) listed(i, 7),
      listed(4, 9)..enabledExplore = false,
    ]);
    Future<Map<int, int>> orders() async => {
      for (final source in await dao.getAllPart())
        _ids([source]).single: source.customOrder,
    };

    final before = await orders();
    expect(await dao.moveToDiscoveryTop(_url(1)), isFalse, reason: '已在最前面');
    expect(await dao.moveToDiscoveryTop(_url(4)), isFalse, reason: '已停用');
    expect(await dao.moveToDiscoveryTop(_url(9)), isFalse, reason: '已刪掉');
    expect(await orders(), before);

    expect(await dao.moveToDiscoveryTop(_url(3)), isTrue);
    expect(await orders(), {...before, 3: 6});
    expect(_ids(await dao.getDiscoveryPart()), [3, 1, 2]);
  });
}
