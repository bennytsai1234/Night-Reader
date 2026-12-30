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
  });

  /// 資料表直接讀出的那一筆，書單還沒有人看過。
  AiFindRecord unread(String picksJson) => AiFindRecord.row(
    id: 'x',
    description: '修仙',
    depth: 'normal',
    createdAt: 1,
    outcome: AiFindOutcome.found,
    failure: '',
    summary: '說明',
    picksJson: picksJson,
    rounds: 3,
    tokens: 4,
  );

  test('讀清單時不解析書單，第一次看報告才解析一次', () async {
    await dao.upsert(
      AiFindRecord(
        id: 'a',
        description: '想看的書',
        depth: 'normal',
        createdAt: 1,
        outcome: AiFindOutcome.found,
        picks: [
          (
            book: SearchBook(name: '書', bookUrl: 'u', origin: 'o'),
            reason: '好看',
          ),
        ],
      ),
    );
    final row = (await dao.getNewestFirst()).single;
    expect(row.description, '想看的書');
    expect(row.booksRead, isFalse);

    expect(row.picks.single.book.name, '書');
    expect(row.booksRead, isTrue);
    expect(row.passed, isEmpty);
    expect(identical(row.picks, row.picks), isTrue);
  });

  test('書單壞掉或是舊格式時，看報告只略過讀不懂的，不丟例外', () {
    for (final broken in [
      '',
      '不是 JSON',
      '{"book":1}',
      'null',
      '[1,"a",null]',
    ]) {
      final record = unread(broken);
      expect(record.picks, isEmpty, reason: broken);
      expect(record.passed, isEmpty, reason: broken);
      expect(record.picksJson, '[]', reason: broken);
    }
    final record = unread(
      jsonEncode([
        {
          'book': {'name': '沒有理由', 'bookUrl': 'u', 'origin': 'o'},
        },
        {
          'book': {'name': 7, 'bookUrl': 'u', 'origin': 'o'},
          'reason': '書名不是字',
        },
        {
          'book': {'name': '好的', 'bookUrl': 'u', 'origin': 'o'},
          'reason': '看得懂',
        },
      ]),
    );
    expect(record.picks.single.book.name, '好的');
  });

  test('沒看過的紀錄寫出的內容，和看過的一模一樣', () {
    // 舊版存的書卡欄位較少，寫出時補齊成現在的樣子。
    final stored = jsonEncode([
      {
        'book': {'name': '推薦', 'bookUrl': 'u1', 'origin': 'o', 'coverUrl': 'c'},
        'reason': '好看',
      },
      {
        'passed': {'name': '排除', 'bookUrl': 'u2', 'origin': 'o'},
        'reason': '太慢',
      },
    ]);
    final read = unread(stored);
    expect((read.picks.length, read.passed.length), (1, 1));

    expect(unread(stored).picksJson, read.picksJson);
    expect(jsonEncode(unread(stored).toJson()), jsonEncode(read.toJson()));
    expect(
      jsonEncode(AiFindRecord.fromJson(unread(stored).toJson()).toJson()),
      jsonEncode(read.toJson()),
    );
  });
}
