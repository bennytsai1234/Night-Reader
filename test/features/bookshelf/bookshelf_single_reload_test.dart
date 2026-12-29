// 只有一本書變了（下載完成、從閱讀器回來）時只讀那一本；書架要重排、換清單
// 或上次沒讀成時照舊整份重讀，結果與整份重讀相同。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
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

  test('同一自訂序號的書改了最近閱讀時間，單本與整份重讀順序相同', () async {
    await dao.updateOrders({for (final url in urls()) url: 0});
    await shelf.setSortMode(BookshelfSortMode.custom);
    await dao.upsert(
      book(8)
        ..order = 0
        ..durChapterTime = 500,
    );
    await changed('b8');
    final single = urls();
    await shelf.loadBooks();
    expect(urls().first, 'b8');
    expect(single, urls());
  });

  test('讀者改的是書卡拿著的那本，單本通知也要用上次真正排好的順序核對', () async {
    final last = shelf.books.last..durChapterTime = 500;
    await dao.upsert(last);
    await changed('b8');
    expect(urls().first, 'b8');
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

  for (final (full, reorder) in [(false, true), (false, false), (true, true)]) {
    test('背景通知後才蓋住書架，返回前不更新書卡或整頁（整讀：$full，重排：$reorder）', () async {
      final changedBook = book(8)..name = '改名';
      if (reorder) changedBook.durChapterTime = 500;
      await dao.upsert(changedBook);
      var page = 0, card = 0;
      shelf.addListener(() => page++);
      shelf.bookListenable(shelf.books.last).addListener(() => card++);
      final held = dao.hold(full: full);
      AppEventBus().fire(AppEventBus.upBookshelf, data: full ? null : 'b8');
      await held.reading;
      shelf.setCovered(true);
      held.release();
      await shelf.loaded;
      final covered = (dao.full, page, card, urls().first);
      shelf.setCovered(false);
      await shelf.loaded;
      expect(covered, (full ? 1 : 0, 0, 0, 'b1'));
      expect(dao.full, full ? 2 : 1);
      expect(urls().first, reorder ? 'b8' : 'b1');
      expect(shelf.books.singleWhere((b) => b.bookUrl == 'b8').name, '改名');
      expect(card, 1);
    });
  }

  test('查一本失敗時若已被蓋住，也等返回才改成整份重讀', () async {
    final held = dao.hold(fail: true);
    final done = changed('b1');
    await held.reading;
    shelf.setCovered(true);
    held.release();
    await done;
    expect(dao.full, 0);
    shelf.setCovered(false);
    await shelf.loaded;
    expect(dao.full, 1);
  });

  test('較舊的單本讀取失敗，不能再啟動一輪整讀', () async {
    final held = dao.hold(fail: true);
    final done = changed('b1');
    await held.reading;
    await shelf.loadBooks();
    held.release();
    await done;
    expect(dao.full, 1);
  });

  for (final single in [false, true]) {
    for (final add in [false, true]) {
      test('分組存好後才交回舊書單，畫面仍照新歸屬，也收到別本的更新（單本 $single，加入 $add）', () async {
        final target = add ? 'b1' : 'b2';
        shelf.setGroupFilter(1);
        bool visible() => shelf.shownBooks.any((b) => b.bookUrl == target);
        expect(visible(), !add);
        final held = dao.hold(full: !single);
        final reading = single ? changed(target) : shelf.loadBooks();
        await held.reading;
        await dao.upsert(book(5)..name = '新書名');
        if (add) {
          await shelf.addBooksToGroups([target, 'b3'], {1});
        } else {
          await shelf.setBookGroups([target], {});
        }
        expect(visible(), add);
        final events = <bool>[];
        shelf.addListener(() => events.add(visible()));
        held.release();
        await reading;
        await shelf.loaded;
        expect(visible(), add);
        expect(events, everyElement(add));
        expect(shelf.books.firstWhere((b) => b.bookUrl == 'b5').name, '新書名');
        expect((await dao.getByUrl(target))!.group, add ? 1 : 0);
      });
    }
  }

  test('下載完成接手切換排序，讀好才通知一次，其餘背景更新合在後面', () async {
    await dao.updateOrders({'b8': 0});
    final events = <String>[];
    shelf.addListener(() => events.add(urls().first));
    final first = dao.hold(full: true);
    var finished = false;
    final selected = shelf
        .setSortMode(BookshelfSortMode.custom)
        .then((_) => finished = true);
    await first.reading;
    final next = dao.hold(full: true);
    AppEventBus().fire(AppEventBus.upBookshelf, data: 'b2');
    await next.reading;
    first.release();
    await dao.upsert(book(3)..name = '第三本更新了');
    for (var i = 0; i < 10; i++) {
      AppEventBus().fire(AppEventBus.upBookshelf, data: 'b3');
    }
    await pumpEventQueue();
    expect(finished, isFalse);
    expect(events, isEmpty);
    final later = dao.hold(full: true);
    next.release();
    await later.reading;
    await selected;
    expect(events, ['b8']);
    later.release();
    await shelf.loaded;
    expect(events, ['b8']);
    expect(dao.full, 3);
    expect(shelf.books.firstWhere((b) => b.bookUrl == 'b3').name, '第三本更新了');
  });

  test('接手排序後讀取失敗，顯示一次錯誤，能以新排序重試', () async {
    await dao.updateOrders({'b8': 0});
    final errors = <String?>[];
    shelf.addListener(() => errors.add(shelf.loadErrorMessage));
    final first = dao.hold(full: true);
    final selected = shelf.setSortMode(BookshelfSortMode.custom);
    await first.reading;
    final next = dao.hold(full: true, fail: true);
    AppEventBus().fire(AppEventBus.upBookshelf);
    await next.reading;
    first.release();
    await pumpEventQueue();
    expect(errors, isEmpty);
    next.release();
    await selected;
    expect(errors, [isNotNull]);
    await shelf.loadBooks();
    expect(shelf.loadErrorMessage, isNull);
    expect(urls().first, 'b8');
  });

  test('接手的讀取先回來，排序立即交回，不等已失效的舊結果', () async {
    await dao.updateOrders({'b8': 0});
    final events = <String>[];
    shelf.addListener(() => events.add(urls().first));
    final first = dao.hold(full: true);
    var finished = false;
    final selected = shelf
        .setSortMode(BookshelfSortMode.custom)
        .then((_) => finished = true);
    await first.reading;
    AppEventBus().fire(AppEventBus.upBookshelf, data: 'b2');
    await pumpEventQueue();
    final early = finished;
    first.release();
    await selected;
    await shelf.loaded;
    expect(early, isTrue);
    expect(events, ['b8']);
  });

  test('接手的讀取失敗，還在補讀時仍能看到錯誤和原排序，重選就會重試', () async {
    await dao.updateOrders({'b8': 0});
    final prefs = getIt<SharedPreferences>();
    final before = prefs.getInt(PreferKey.bookshelfSort);
    final first = dao.hold(full: true);
    final selected = shelf.setSortMode(BookshelfSortMode.custom);
    await first.reading;
    final second = dao.hold(full: true, fail: true);
    AppEventBus().fire(AppEventBus.upBookshelf, data: 'b2');
    await second.reading;
    AppEventBus().fire(AppEventBus.upBookshelf, data: 'b3');
    first.release();
    await pumpEventQueue();
    final last = dao.hold(full: true);
    second.release();
    await last.reading;
    await selected;
    expect(shelf.sortMode, BookshelfSortMode.recentRead);
    expect(urls().first, 'b1');
    expect(shelf.loadErrorMessage, isNotNull);
    expect(prefs.getInt(PreferKey.bookshelfSort), before);
    await shelf.setSortMode(BookshelfSortMode.custom);
    last.release();
    await shelf.loaded;
    expect(shelf.sortMode, BookshelfSortMode.custom);
    expect(shelf.loadErrorMessage, isNull);
    expect(urls().first, 'b8');
    expect(
      prefs.getInt(PreferKey.bookshelfSort),
      BookshelfSortMode.custom.index,
    );
  });

  for (final fails in [false, true]) {
    test('下拉檢查更新要等另一本下載交回新書卡才掛角標，接手失敗 $fails', () async {
      shelf.dispose();
      shelf = _UpdatingShelf();
      await shelf.firstLoad;
      final card = shelf.bookListenable(
        shelf.books.firstWhere((b) => b.bookUrl == 'b1'),
      );
      int? chaptersAtBadge;
      shelf.updateBadges.addListener(
        () => chaptersAtBadge = card.value.totalChapterNum,
      );
      final first = dao.hold(full: true);
      final refresh = shelf.refreshBookshelf(userInitiated: true);
      await first.reading;
      final pending = dao.hold(full: true);
      first.release();
      await pending.reading;
      final second = dao.hold(full: true, fail: fails);
      AppEventBus().fire(AppEventBus.upBookshelf, data: 'b2');
      await second.reading;
      pending.release();
      await pumpEventQueue();
      expect(shelf.checkingShelf.value, isTrue);
      expect(chaptersAtBadge, isNull);
      second.release();
      final error = await refresh;
      if (fails) {
        expect(error, isNotNull);
        expect(chaptersAtBadge, isNull);
        expect(shelf.updateBadges.value, isEmpty);
      } else {
        expect(error, isNull);
        expect(chaptersAtBadge, 15);
        expect(shelf.updateBadges.value['b1']?.newChapterCount, 1);
      }
    });
  }

  test('蓋住書架時主動要求的安靜重讀仍會讀完，且不通知整頁', () async {
    shelf.setCovered(true);
    await dao.updateInBookshelf('b3', false);
    var events = 0;
    shelf.addListener(() => events++);
    await shelf.loadBooksQuietly();
    expect(urls(), isNot(contains('b3')));
    expect((dao.full, events), (1, 0));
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

/// 只替第一本補一章，讓檢查和下載交錯的時點可控。
class _UpdatingShelf extends BookshelfProvider {
  _UpdatingShelf()
    : super(keepBookDownloaded: (_, {hasNewChapters = false}) async {});

  @override
  Future<BookUpdateCheckResult> checkBookUpdate(Book book) async {
    final update = book.bookUrl == 'b1';
    if (update) {
      book.totalChapterNum++;
      await getIt<BookDao>().upsert(book);
    }
    return BookUpdateCheckResult(
      bookUrl: book.bookUrl,
      newChapterCount: update ? 1 : 0,
    );
  }
}
