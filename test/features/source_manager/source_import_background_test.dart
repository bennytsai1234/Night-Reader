import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart'
    show
        ApplyInterceptorConnection,
        QueryExecutor,
        QueryExecutorUser,
        QueryInterceptor,
        TableUpdateQuery,
        TransactionExecutor;
import 'package:drift/isolate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';

/// 記下規則是在哪個 isolate 讀的：靜態欄位每個 isolate 各一份。
class _Watched extends BookSource {
  _Watched(int i)
    : super(bookSourceUrl: 'https://s$i.example', bookSourceName: '新$i');

  static int readHere = 0;

  @override
  ReviewRule? get ruleReview {
    readHere++;
    return super.ruleReview;
  }
}

/// 組到這一個時，背景 isolate 被系統收掉。
class _Dies extends BookSource {
  _Dies() : super(bookSourceUrl: 'https://dies.example', bookSourceName: '收掉');

  @override
  ReviewRule? get ruleReview {
    Isolate.current.kill(priority: Isolate.immediate);
    return null;
  }
}

/// 組到這一個時說一聲：背景 isolate 已經在組了。
class _Reports extends BookSource {
  _Reports(int i, this._reached)
    : super(bookSourceUrl: 'https://s$i.example', bookSourceName: '新$i');

  final SendPort _reached;

  @override
  ReviewRule? get ruleReview {
    _reached.send(null);
    return super.ruleReview;
  }
}

/// 說得出下一筆交易送出去排隊了沒有。
class _Queue extends QueryInterceptor {
  Completer<void>? queued;

  @override
  Future<bool> ensureOpen(QueryExecutor executor, QueryExecutorUser user) {
    final opening = super.ensureOpen(executor, user);
    if (executor is TransactionExecutor) {
      queued?.complete();
      queued = null;
    }
    return opening;
  }
}

/// 匯入很多書源時內容在背景 isolate 組，先後、結果與錯誤都和直接寫一樣。
/// 資料庫和 App 一樣開在自己的 isolate，用真的檔案。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late DriftIsolate isolate;
  late AppDatabase db;
  late BookSourceDao dao;
  late _Queue queue;
  const many = BookSourceDao.composeInBackgroundFrom + 200;
  const few = BookSourceDao.composeInBackgroundFrom - 1;

  String url(int i) => 'https://s$i.example';
  BookSource source(int i, {String name = '新', String comment = ''}) =>
      BookSource.fromJson({
        'bookSourceUrl': url(i),
        'bookSourceName': '$name$i',
        'bookSourceComment': comment,
        'customOrder': i,
        'enabled': i.isEven,
        'header': '{"UA":"夜讀 📖"}',
        'ruleSearch': {'bookList': r'li@$..[*]', 'name': r'h3##\s+'},
        'ruleToc': {'chapterList': '#list dd', 'isVolume': null},
      });
  List<BookSource> sources(int count, {String name = '新'}) => [
    for (var i = 0; i < count; i++) source(i, name: name),
  ];
  Future<SourceImportCount> import(List<BookSource> list) =>
      SourceImportService(dao: dao).importSources(list);
  Future<List<String>> names() async => [
    for (final s in await dao.getAllPart()) s.bookSourceName,
  ];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    folder = Directory.systemTemp.createTempSync('nr_import');
    isolate = await spawnDatabaseIsolate('${folder.path}/a.db');
    queue = _Queue();
    db = AppDatabase.connected((await isolate.connect()).interceptWith(queue));
    registerDatabase(db);
    getIt.registerSingleton(await SharedPreferences.getInstance());
    dao = getIt<BookSourceDao>();
  });
  tearDown(() async {
    await GetIt.instance.reset();
    await db.close();
    await isolate.shutdownAll();
    folder.deleteSync(recursive: true);
  });

  test('規則不在畫面的 isolate 上轉成文字', () async {
    _Watched.readHere = 0;
    await dao.upsertAll([for (var i = 0; i < many; i++) _Watched(i)]);
    expect(_Watched.readHere, 0);
    expect(await names(), hasLength(many));
  });

  test('寫進去的內容、順序與回傳的數量，和一小批一小批直接寫一樣', () async {
    Future<void> before() async {
      await dao.deleteByUrls([...(await dao.storedOrders()).keys]);
      await dao.upsertAll([source(5, name: '舊'), source(9000, name: '別的')]);
    }

    Future<List<Object?>> stored() async => [
      for (final s in await dao.getAll())
        [s.toJson(), s.customOrder, s.lastCheckTime],
    ];

    await before();
    final count = await import(sources(many));
    expect((count.imported, count.merged), (many, 0));
    final inBackground = await stored();

    await before();
    final direct = sources(many);
    for (var i = 0; i < many; i += few) {
      await import(direct.sublist(i, (i + few).clamp(0, many)));
    }
    expect(inBackground, await stored());
  });

  test('沒有書源、同一批重複的、五千個都匯得進去', () async {
    expect((await import([])).imported, 0);
    await import([...sources(many, name: '前'), ...sources(many, name: '後')]);
    expect(await names(), [for (var i = 0; i < many; i++) '後$i']);
    await import(sources(5000));
    expect(await names(), [for (var i = 0; i < 5000; i++) '新$i']);
  });

  test('按下匯入之後停用、刪除、排序、編輯存檔、同步來的，都不會被匯入蓋掉', () async {
    await dao.upsertAll(sources(many, name: '舊'));
    final sync = SourceSync();
    // 同一輪事件裡接著做，全都落在匯入還沒寫完的時候。
    final importing = import(sources(many));
    var imported = false;
    unawaited(importing.whenComplete(() => imported = true));
    final edited = source(4, name: '編輯過');
    await Future.wait([
      dao.updateEnabledByUrl(url(0), false),
      dao.editStored(url(1), (current) {
        current.bookSourceComment = '途中改的';
        return true;
      }),
      dao.deleteByUrl(url(2)),
      dao.reorder((urls) => [url(3), ...urls.where((u) => u != url(3))]),
      dao.saveEdited(edited, editedFrom: url(4)),
      sync.apply({
        url(6): SourceSync.recordOf(source(6, name: '同步')),
        url(7): const SyncRecord(time: 0, data: {}, deleted: true),
      }),
      importing,
    ]).timeout(const Duration(seconds: 20));
    expect(imported, isTrue);

    expect((await dao.getByUrl(url(0)))!.enabled, isFalse);
    final noted = await dao.getByUrl(url(1));
    expect((noted!.bookSourceName, noted.bookSourceComment), ('新1', '途中改的'));
    expect(await dao.getByUrl(url(2)), isNull);
    expect((await dao.storedOrders()).keys.first, url(3));
    expect((await dao.getByUrl(url(4)))!.bookSourceName, '編輯過4');
    expect((await dao.getByUrl(url(6)))!.bookSourceName, '同步6');
    expect(await dao.getByUrl(url(7)), isNull);
    expect((await dao.getByUrl(url(8)))!.bookSourceName, '新8');
  });

  test('組內容的途中才停用、刪除的，也排在匯入後面', () async {
    await dao.upsertAll(sources(many, name: '舊'));
    final composing = ReceivePort();
    var writing = true;
    final importing = import([
      _Reports(0, composing.sendPort),
      ...sources(many).skip(1),
    ]).whenComplete(() => writing = false);
    // 收到時匯入已經在交易裡、正在背景組：組好的內容比這個通知晚到。
    await composing.first.timeout(const Duration(seconds: 20));
    expect(writing, isTrue);
    await Future.wait([
      dao.updateEnabledByUrl(url(0), false),
      dao.deleteByUrl(url(2)),
      importing,
    ]);
    final changed = await dao.getByUrl(url(0));
    expect((changed!.bookSourceName, changed.enabled), ('新0', false));
    expect(await dao.getByUrl(url(2)), isNull);
  });

  test('匯入開始前還沒寫完的交易先寫完，兩邊不會互等', () async {
    await dao.upsertAll(sources(many, name: '舊'));
    final held = Completer<void>();
    final release = Completer<void>();
    // 同步套用、還原這類交易：匯入排在後面時，它自己還要再寫一大批。
    final holding = dao.transaction(() async {
      held.complete();
      await release.future;
      await dao.editStored(url(1), (current) {
        current.customOrder = 999;
        return true;
      });
      await dao.upsertAll([
        for (var i = 1000; i < 1000 + many; i++) source(i, name: '同步'),
      ]);
    });
    await held.future;
    final queued = queue.queued = Completer<void>();
    final importing = import(sources(many));
    await queued.future.timeout(const Duration(seconds: 20));
    release.complete();
    await Future.wait([holding, importing])
        .timeout(const Duration(seconds: 20));

    final moved = await dao.getByUrl(url(1));
    expect((moved!.bookSourceName, moved.customOrder), ('新1', 999));
    expect((await dao.getByUrl(url(1000)))!.bookSourceName, '同步1000');
  });

  for (final (name, action) in [('中止', 'ABORT'), ('整筆收回', 'ROLLBACK')]) {
    test('寫到一半失敗（$name）：一筆都沒改，錯誤和直接寫一樣，之後照樣能匯入', () async {
      await dao.upsertAll([source(1, name: '舊')]);
      await db.customStatement(
        'CREATE TRIGGER full BEFORE INSERT ON book_sources '
        "WHEN NEW.bookSourceName = '新10' "
        "BEGIN SELECT RAISE($action, '寫不進去'); END",
      );
      final errors = <Object>[];
      for (final count in [few, many]) {
        await expectLater(
          import(sources(count)).onError<Object>((error, _) {
            errors.add(error);
            throw error;
          }),
          throwsA(anything),
        );
        expect(await names(), ['舊1']);
      }
      String said(Object error) => '$error'.split('Causing statement').first;
      expect(errors.last.runtimeType, errors.first.runtimeType);
      expect(said(errors.last), said(errors.first));

      await db.customStatement('DROP TRIGGER full');
      expect((await import(sources(many))).imported, many);
    });
  }

  test('空間滿：一筆都沒改，清出空間後照樣能匯入', () async {
    await dao.upsertAll(sources(many, name: '舊'));
    final pages = (await db.customSelect('PRAGMA page_count').getSingle())
        .read<int>('page_count');
    await db.customStatement('PRAGMA max_page_count = ${pages + 20}');
    await expectLater(
      import([
        for (var i = 1000; i < 1000 + many; i++) source(i, comment: 'x' * 4000),
        ...sources(many),
      ]),
      throwsA(anything),
    );
    expect(await names(), [for (var i = 0; i < many; i++) '舊$i']);

    await db.customStatement('PRAGMA max_page_count = 1000000');
    await import(sources(many));
    expect(await names(), [for (var i = 0; i < many; i++) '新$i']);
  });

  test('背景組到一半被收掉：匯入回報失敗、一筆都沒改，排在後面的照常寫', () async {
    await dao.upsertAll(sources(many, name: '舊'));
    final failed = expectLater(
      import([...sources(many), _Dies()]),
      throwsA(anything),
    );
    final after = dao.updateEnabledByUrl(url(0), false);
    await Future.wait([failed, after]).timeout(const Duration(seconds: 20));
    expect(await names(), [for (var i = 0; i < many; i++) '舊$i']);
    expect((await dao.getByUrl(url(0)))!.enabled, isFalse);
    await import(sources(many));
    expect((await names()).first, '新0');
  });

  test('匯入途中離開書源管理，照樣整批寫完', () async {
    final manager = SourceManagerProvider(
      entrance: Future<void>.value(),
      sourceCheckService: CheckSourceService(),
    );
    await waitUntil(() => !manager.isMutationBusy);
    final importing = manager.importSources(sources(many));
    manager.dispose();
    await importing;
    expect(await names(), hasLength(many));
  });

  test('寫完各頁的清單自動更新一次，書也跟著書源換類別', () async {
    await getIt<BookDao>().upsert(
      Book(bookUrl: 'b1', name: '書', author: '人', origin: url(1)),
    );
    var sourcesChanged = 0;
    var shelf = <String, int>{};
    final listening = [
      db
          .tableUpdates(TableUpdateQuery.onTable(db.bookSources))
          .listen((_) => sourcesChanged++),
      db
          .select(db.books)
          .watch()
          .listen(
            (books) => shelf = {for (final b in books) b.bookUrl: b.type},
          ),
    ];
    await waitUntil(() => shelf.isNotEmpty, '書架第一次讀好');
    final before = shelf['b1'];
    await import(sources(many)..[1].bookSourceType = 2);
    await waitUntil(() => shelf['b1'] != before, '書換類別');
    // 更新照寫入的先後通知：後面這本到了，匯入的通知就都到了。
    await getIt<BookDao>().upsert(
      Book(bookUrl: 'b2', name: '後加的', author: '人', origin: 'local'),
    );
    await waitUntil(() => shelf.containsKey('b2'), '後加的書');
    expect(sourcesChanged, 1);
    for (final one in listening) {
      await one.cancel();
    }
  });
}
