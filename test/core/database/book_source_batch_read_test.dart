import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show ApplyInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';

import '../../support/source_read_spy.dart';

String _url(int i) => 'https://s$i.example';

/// 啟用的完整書源分批讀（[BookSourceDao.readEnabled]）。
void main() {
  late AppDatabase db;
  late SourceReadSpy reads;
  BookSourceDao dao() => db.bookSourceDao;

  /// [count] 個書源，加入的先後和順序值相反，每兩個用同一個順序值。
  Future<void> addSources(int count) => dao().upsertAll([
    for (var i = 0; i < count; i++)
      BookSource.fromJson({
        'bookSourceUrl': _url(i),
        'bookSourceName': '書源$i',
        'bookSourceGroup': i.isEven ? '雙' : '單',
        'customOrder': (count - i) ~/ 2,
        'ruleSearch': {'name': 'a@text'},
      }),
  ]);

  setUp(() {
    reads = SourceReadSpy();
    db = AppDatabase.forTesting(NativeDatabase.memory().interceptWith(reads));
  });
  tearDown(() => db.close());

  test('先後和書源管理一樣，一批最多讀這麼多，規則都在', () async {
    await addSources(100);
    await dao().updateEnabledByUrls([_url(3), _url(50)], false);

    final sources = await dao().readEnabled(wanted: (_) => true);

    expect(
      [for (final source in sources) source.bookSourceUrl],
      [
        for (final source in await dao().getAllPart())
          if (source.enabled) source.bookSourceUrl,
      ],
    );
    expect(sources, hasLength(98));
    expect(
      sources.every((source) => source.ruleSearch?.name == 'a@text'),
      isTrue,
    );
    expect(BookSourceDao.fullReadSize, lessThanOrEqualTo(24));
    expect(reads.fullReads, [24, 24, 24, 24, 2]);
  });

  test('不要的書源不讀規則', () async {
    await addSources(100);
    final sources = await dao().readEnabled(
      wanted: (source) => source.bookSourceUrl == _url(7),
    );
    expect(sources.single.bookSourceUrl, _url(7));
    expect(reads.fullReads, [1]);
  });

  test('只要分組與數量的不讀規則，停用的不列', () async {
    await addSources(10);
    await dao().updateEnabledByUrl(_url(0), false);
    final parts = await dao().getEnabledPart();
    expect(parts, hasLength(9));
    expect(parts.map((part) => part.bookSourceGroup).toSet(), {'雙', '單'});
    expect(reads.fullReads, isEmpty);
  });

  test('讀的途中被停用、刪掉、換了分組或改了規則的，以讀到的為準', () async {
    await addSources(60);
    final order = [
      for (final part in await dao().getEnabledPart()) part.bookSourceUrl,
    ];
    final [disabled, deleted, regrouped, edited] = order.sublist(50, 54);
    reads.beforeFullRead = (nth) async {
      if (nth != 2) return;
      reads.beforeFullRead = null;
      await dao().updateEnabledByUrl(disabled, false);
      await dao().deleteByUrl(deleted);
      await dao().upsert(
        (await dao().getByUrl(regrouped))!..bookSourceGroup = '別組',
      );
      await dao().upsert(
        BookSource.fromJson({
          ...(await dao().getByUrl(edited))!.toJson(),
          'ruleSearch': {'name': 'b@text'},
        }),
      );
    };

    final sources = await dao().readEnabled(
      wanted: (source) => source.bookSourceGroup != '別組',
    );

    expect(
      [for (final source in sources) source.bookSourceUrl],
      [
        for (final url in order)
          if (![disabled, deleted, regrouped].contains(url)) url,
      ],
    );
    expect(
      sources.firstWhere((s) => s.bookSourceUrl == edited).ruleSearch?.name,
      'b@text',
    );
  });

  test('不要了就不再讀下一批，交回空的', () async {
    await addSources(100);
    var stopped = false;
    reads.beforeFullRead = (nth) async => stopped = nth == 2;
    expect(
      await dao().readEnabled(wanted: (_) => true, stopped: () => stopped),
      isEmpty,
    );
    expect(reads.fullReads, [24, 24]);
  });

  test('批與批之間畫面插得進去', () async {
    // 和 App 一樣，查詢在另一個 isolate：每一批的回覆各自排進事件佇列。
    final dir = Directory.systemTemp.createTempSync('source-batches');
    final isolate = await spawnDatabaseIsolate('${dir.path}/sources.db');
    final shared = AppDatabase.forTesting(
      (await isolate.connect()).interceptWith(reads),
    );
    addTearDown(() async {
      await shared.close();
      await isolate.shutdownAll();
      dir.deleteSync(recursive: true);
    });
    await shared.bookSourceDao.upsertAll([
      for (var i = 0; i < 100; i++)
        BookSource(bookSourceUrl: _url(i), bookSourceName: '書源$i'),
    ]);

    // 畫面要畫一格，就是排一件事等主執行緒空下來。
    final drawn = <int>[];
    reads.beforeFullRead = (nth) async => Timer.run(() => drawn.add(nth));
    final drawnBefore = <int>[];
    final sources = await shared.bookSourceDao.readEnabled(
      wanted: (_) => true,
      stopped: () {
        drawnBefore.add(drawn.length);
        return false;
      },
    );
    expect(sources, hasLength(100));
    // 讀第幾批之前，前面每一批都已經讓畫面畫過。
    expect(drawnBefore, [0, 1, 2, 3, 4]);
  });
}
