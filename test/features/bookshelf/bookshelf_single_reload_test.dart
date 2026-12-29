// 只有一本書變了（下載完成、從閱讀器回來）時只讀那一本；書架要重排、換清單
// 或上次沒讀成時照舊整份重讀，結果與整份重讀相同。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import 'controlled_book_dao.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ControlledBookDao dao;
  late BookshelfProvider shelf;

  Book book(int i) => Book(
    bookUrl: 'b$i',
    origin: 'https://source.example',
    name: '書$i',
    author: '甲',
    isInBookshelf: true,
    group: i.isEven ? 1 : 0,
    totalChapterNum: 14,
    durChapterTime: 100 - i,
    order: i,
  );

  setUp(() async {
    await setUpApp();
    dao = ControlledBookDao(getIt<AppDatabase>());
    await getIt.unregister<BookDao>();
    getIt.registerSingleton<BookDao>(dao);
    await getIt<BookGroupDao>().upsert(BookGroup(groupId: 1, groupName: '偶數'));
    await dao.upsertAll([for (var i = 1; i <= 8; i++) book(i)]);
    shelf = BookshelfProvider(
      keepBookDownloaded: (_, {hasNewChapters = false}) async {},
    );
    await shelf.loaded;
    dao.reset();
  });
  tearDown(() => shelf.dispose());

  /// [url] 這本書變了，等書架讀完。
  Future<void> changed(String url) async {
    AppEventBus().fire(AppEventBus.upBookshelf, data: url);
    await Future<void>.delayed(Duration.zero);
    await shelf.loaded;
  }

  List<String> urls() => [for (final book in shelf.books) book.bookUrl];

  test('原本位置的書變了：只讀那一本，只通知那張書卡，下次的骨架也更新', () async {
    var cards = 0, others = 0, page = 0;
    final card = shelf.bookListenable(shelf.books[0])
      ..addListener(() => cards++);
    shelf.bookListenable(shelf.books[1]).addListener(() => others++);
    shelf.addListener(() => page++);
    await dao.upsert(
      book(1)
        ..name = '改過的長書名'
        ..author = '乙'
        ..totalChapterNum = 25
        ..chapterIndex = 7
        ..lastCheckCount = 11,
    );
    await changed('b1');

    expect((dao.single, dao.full), (1, 0));
    expect((cards, others, page), (1, 0, 0));
    expect(card.value.name, '改過的長書名');
    expect(card.value.lastCheckCount, 11);
    expect(shelf.lastShelfTitles.first, (name: '改過的長書名', author: '乙'));
    await pumpEventQueue();
    final saved = getIt<SharedPreferences>().getString('bookshelf_skeleton');
    expect((jsonDecode(saved!) as Map)['books'][0], ['改過的長書名', '乙']);
  });

  test('連續二十本下載完成，各讀一列', () async {
    for (var i = 0; i < 20; i++) {
      await changed('b${i % 8 + 1}');
    }
    expect((dao.single, dao.full), (20, 0));
  });

  test('排序、分組、類別變了，或移出書架，照舊整份重讀', () async {
    shelf.setGroupFilter(1);
    expect(shelf.shownBooks, hasLength(4));
    await dao.setBookGroups(['b1'], 1);
    await changed('b1');
    expect(shelf.shownBooks, hasLength(5));

    await dao.upsert(book(7)..durChapterTime = 200);
    await changed('b7');
    expect(urls().first, 'b7');

    await dao.upsert(book(4)..type = 2);
    await changed('b4');
    expect(shelf.books.firstWhere((b) => b.bookUrl == 'b4').type, 2);

    await dao.updateInBookshelf('b8', false);
    await changed('b8');
    expect(urls(), isNot(contains('b8')));
    expect(dao.full, 4);
  });

  test('下載完成的同時換了源、改了名：清單是新的那本', () async {
    await dao.deleteByUrl('b3');
    await dao.upsert(book(9)..name = '新來源改的名');
    AppEventBus().fire(
      AppEventBus.bookSwitched,
      data: const BookSwitchedEvent(fromBookUrl: 'b3', toBookUrl: 'b9'),
    );
    await changed('b3');
    expect(urls(), ['b1', 'b2', 'b4', 'b5', 'b6', 'b7', 'b8', 'b9']);
    expect(shelf.books.last.name, '新來源改的名');
  });

  test('被別的頁面蓋著時先記著，露出來才整份讀一次', () async {
    shelf.setCovered(true);
    await dao.upsert(book(1)..name = '蓋著時改的');
    await changed('b1');
    await changed('b2');
    expect((dao.single, dao.full), (0, 0));
    shelf.setCovered(false);
    await shelf.loaded;
    expect((dao.single, dao.full), (0, 1));
    expect(shelf.books.first.name, '蓋著時改的');
  });

  test('讀單本途中整份重讀了新的，晚到的舊資料不蓋回去、也不再多讀', () async {
    final held = dao.hold();
    final done = changed('b1');
    await held.reading;
    await dao.upsert(book(1)..name = '後來的');
    await shelf.loadBooks();
    held.release();
    await done;
    expect(shelf.books.first.name, '後來的');
    expect(dao.full, 1);
  });

  test('兩本幾乎同時變了，兩本都更新', () async {
    final held = dao.hold();
    final first = changed('b1');
    await held.reading;
    await dao.upsert(book(1)..name = '新一');
    await dao.upsert(book(2)..name = '新二');
    final second = changed('b2');
    held.release();
    await Future.wait([first, second]);
    expect([for (final book in shelf.books.take(2)) book.name], ['新一', '新二']);
  });

  for (final fail in [false, true]) {
    test('移出後舊的整份重讀最後才交回，不蓋掉新的書架與骨架（舊讀取失敗：$fail）', () async {
      final held = dao.hold(full: true, fail: fail);
      final old = shelf.loadBooks();
      await held.reading;
      await dao.updateInBookshelf('b3', false);
      AppEventBus().fire(AppEventBus.upBookshelf, data: 'b3');
      await pumpEventQueue();
      expect(urls(), isNot(contains('b3')));
      expect(shelf.isLoading, isFalse);
      var events = 0;
      shelf.addListener(() => events++);
      held.release();
      await old;
      await shelf.loaded;
      expect(urls(), isNot(contains('b3')));
      expect(shelf.lastBookCount, 7);
      expect(shelf.loadErrorMessage, isNull);
      expect(events, 0);
    });
  }

  test('舊的整份成功不清掉較新的讀取錯誤，下一次仍須整讀', () async {
    final held = dao.hold(full: true);
    final old = shelf.loadBooks();
    await held.reading;
    dao.failFull = true;
    await shelf.loadBooks();
    expect(shelf.loadErrorMessage, isNotNull);
    held.release();
    await old;
    expect(shelf.loadErrorMessage, isNotNull);
    await changed('b1');
    expect(dao.single, 0);
    expect(shelf.loadErrorMessage, isNull);
  });

  test('上次整份沒讀成，下一次改成整份讀並清掉錯誤', () async {
    dao.failFull = true;
    await shelf.loadBooks();
    expect(shelf.loadErrorMessage, isNotNull);
    await changed('b1');
    expect(shelf.loadErrorMessage, isNull);
    expect(dao.single, 0);
  });

  test('空書架收到單本通知時整份讀', () async {
    for (final url in urls()) {
      await dao.updateInBookshelf(url, false);
    }
    await shelf.loadBooks();
    expect(shelf.books, isEmpty);
    await dao.updateInBookshelf('b5', true);
    await changed('b5');
    expect(urls(), ['b5']);
  });
}
