import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/search/search_book.dart';

void main() {
  late AppDatabase db;
  late AiFindDao dao;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = AiFindDao(db);
  });

  tearDown(() => db.close());

  AiFindRecord find(String id) => AiFindRecord(
    id: id,
    description: id,
    depth: 'normal',
    createdAt: DateTime(2026, 11, 20).millisecondsSinceEpoch,
    outcome: AiFindOutcome.found,
  );

  /// 寫入提交後資料層在背景重讀，等它讀完。
  Future<List<String>?> latestIds() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return dao.latestNewestFirst?.map((find) => find.id).toList();
  }

  test('沒讀過時寫入不讀，記著的仍是 null', () async {
    await dao.upsert(find('a'));
    expect(await latestIds(), isNull);
  });

  test('讀過之後，寫入、刪除提交後記著的跟著換', () async {
    await dao.getNewestFirst();
    await dao.upsert(find('a'));
    expect(await latestIds(), ['a']);
    await dao.upsertAll([find('b')]);
    expect(await latestIds(), unorderedEquals(['a', 'b']));
    await dao.deleteByIds(['a']);
    expect(await latestIds(), ['b']);
    await dao.deleteById('b');
    expect(await latestIds(), isEmpty);
  });

  test('交易撤銷時記著的不含撤銷的那幾筆', () async {
    await dao.getNewestFirst();
    await expectLater(
      db.transaction(() async {
        await dao.upsert(find('rolled-back'));
        throw StateError('還原到一半失敗');
      }),
      throwsStateError,
    );
    expect(await latestIds(), isEmpty);
    expect(await dao.getAll(), isEmpty);
  });

  test('交易裡寫很多筆，提交後記著的是全部', () async {
    await dao.getNewestFirst();
    await db.transaction(() async {
      for (var i = 0; i < 20; i++) {
        await dao.upsert(find('$i'));
      }
    });
    expect(await latestIds(), hasLength(20));
  });

  test('舊找書紀錄無法核對封面來源，推薦與排除都不用代表書源抓圖，備份照舊', () async {
    final book = SearchBook(
      name: '書名',
      bookUrl: 'https://a.example/book',
      origin: 'https://a.example',
      coverUrl: 'https://b.example/shared.jpg',
    );
    final original = AiFindRecord(
      id: 'old',
      description: '想看的書',
      depth: 'normal',
      createdAt: 1,
      outcome: AiFindOutcome.found,
      picks: [(book: book, reason: '推薦')],
      passed: [(book: book, reason: '略過')],
    );
    final stored = original.picksJson;
    final backup = original.toJson();
    await dao.upsert(original);
    for (final history in [
      (await dao.getById('old'))!,
      AiFindRecord.fromJson(backup),
    ]) {
      for (final pick in [...history.picks, ...history.passed]) {
        expect(pick.book.cover, isNull);
        expect(pick.book.toBook().coverUrl, isNull);
        expect(pick.book.bookUrl, book.bookUrl);
        expect(pick.book.origin, book.origin);
      }
      expect(history.picksJson, stored);
      expect(history.toJson(), backup);
    }
    expect(book.cover, isNotNull, reason: '本次尚未關閉的結果不受舊紀錄影響');
  });

  test('推薦與排除存在同一欄：來回讀得回來，舊版只讀得到推薦', () async {
    SearchBook book(String name) => SearchBook(
      bookUrl: 'https://a.test/$name',
      name: name,
      author: '作者',
      origin: 'https://a.test',
      originName: 'A 站',
    );
    final record = AiFindRecord(
      id: 'x',
      description: '修仙',
      depth: 'normal',
      createdAt: 1,
      outcome: AiFindOutcome.found,
      picks: [(book: book('推薦'), reason: '好看')],
      passed: [(book: book('排除'), reason: '太慢')],
    );
    await dao.upsert(record);

    final back = (await dao.getById('x'))!;
    expect(back.picks.single.book.name, '推薦');
    expect(back.picks.single.reason, '好看');
    expect(back.passed.single.book.name, '排除');
    expect(back.passed.single.reason, '太慢');
    expect(back.picksJson, record.picksJson);

    final raw = jsonDecode(record.picksJson) as List<dynamic>;
    expect((raw[1] as Map).containsKey('book'), isFalse);
    expect((raw[1] as Map)['passed'], isA<Map>());
    expect(AiFindRecord.picksFrom(record.picksJson).map((p) => p.book.name), [
      '推薦',
    ], reason: '舊版的讀法只認 book 鍵，不會把排除的書當成推薦');
    expect(AiFindRecord.passedFrom(record.picksJson).map((p) => p.book.name), [
      '排除',
    ]);
  });
}
