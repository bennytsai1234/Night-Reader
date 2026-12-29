import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/bookshelf_state_tracker.dart';

typedef _Keys = List<({String bookUrl, String origin, String name})>;

/// 每次讀書架都等測試放行。
class _GatedBooks extends BookDao {
  _GatedBooks(super.db);

  final List<Completer<_Keys>> reads = [];

  @override
  Future<_Keys> getBookshelfKeys() {
    final read = Completer<_Keys>();
    reads.add(read);
    return read.future;
  }
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> add(
    String url,
    String name, {
    String origin = 'https://a.test',
    int readAt = 0,
    bool onShelf = true,
  }) => BookDao(db).upsert(
    Book(
      bookUrl: url,
      origin: origin,
      name: name,
      author: '作者',
      durChapterTime: readAt,
      isInBookshelf: onShelf,
    ),
  );

  test('一本沒有書源的書不影響其他書，它自己只照網址認', () async {
    await add('https://a.test/1', '甲書', readAt: 3);
    await add('https://a.test/2', '沒有書源', origin: '', readAt: 2);
    await add('https://a.test/3', '沒加書架', onShelf: false);
    final tracker = BookshelfStateTracker(bookDao: BookDao(db));
    addTearDown(tracker.dispose);
    await tracker.refresh();

    bool has(String url, String origin) =>
        tracker.contains(bookUrl: url, origin: origin);
    expect(tracker.bookNames, ['甲書', '沒有書源']);
    expect(has('https://a.test/1', 'https://a.test'), isTrue);
    expect(has(' https://a.test/1 ', ' https://a.test '), isTrue);
    expect(has('https://a.test/1', 'https://b.test'), isFalse);
    expect(has('https://a.test/2', ''), isTrue);
    expect(has('https://a.test/2', 'https://a.test'), isFalse);
    expect(has('https://a.test/3', 'https://a.test'), isFalse);
  });

  test('三欄的查詢和整列讀的順序、內容相同', () async {
    for (final (i, readAt) in [5, 9, 1, 7].indexed) {
      await add(
        'https://a.test/$i',
        '同名',
        origin: i == 2 ? '' : 'https://$i.test',
        readAt: readAt,
      );
    }
    final dao = BookDao(db);
    expect(await dao.getBookshelfKeys(), [
      for (final book in await dao.getInBookshelf())
        (bookUrl: book.bookUrl, origin: book.origin, name: book.name),
    ]);
  });

  test('先開始的那次晚讀完，不蓋掉後來讀到的', () async {
    final dao = _GatedBooks(db);
    final tracker = BookshelfStateTracker(bookDao: dao);
    addTearDown(tracker.dispose);
    final first = tracker.refresh();
    final second = tracker.refresh();
    dao.reads[1].complete([(bookUrl: '1', origin: '', name: '新的')]);
    await second;
    dao.reads[0].complete(const []);
    await first;
    expect(tracker.bookNames, ['新的']);
  });
}
