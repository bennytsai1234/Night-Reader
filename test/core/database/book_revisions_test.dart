import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/isolate.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';

/// 舊工作照開工時記下的書籍版本寫（[BookWrites]）：書被移出、換掉之後的寫入
/// 不算數，交易失敗時版本和書一起回復。
void main() {
  // 主 isolate 與書源 isolate 各開一個 AppDatabase 連同一個資料庫 isolate，
  // 和 App 的接法一樣。
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  tearDownAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = false);

  const url = 'https://books.test/book/1';

  Book book({bool inShelf = true}) => Book(
    bookUrl: url,
    origin: 'https://books.test',
    originName: '測試書源',
    name: '測試書',
    author: '作者',
  )..isInBookshelf = inShelf;

  test('主 isolate 與書源 isolate 連同一個資料庫 isolate：一邊作廢，另一邊看得到', () async {
    final isolate = await DriftIsolate.spawn(NativeDatabase.memory);
    final main = AppDatabase.connected(await isolate.connect());
    final source = AppDatabase.connected(await isolate.connect());
    addTearDown(() async {
      await source.close();
      await main.close();
      await isolate.shutdownAll();
    });

    await main.bookDao.upsert(book());
    final queued = await source.bookDao.revisionOf(url);
    await main.bookDao.deleteByUrl(url);

    expect(await source.bookDao.revisionOf(url), isNot(queued));
    expect(
      await source.bookDao.writeIfCurrent(queued, () async => true),
      isNull,
    );
  });

  group('同一個連線', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('交易失敗時版本和書一起回復', () async {
      await db.bookDao.upsert(book());
      final before = await db.bookDao.revisionOf(url);

      await expectLater(
        db.transaction(() async {
          await db.bookDao.deleteByUrl(url);
          throw StateError('寫到一半失敗');
        }),
        throwsStateError,
      );

      expect(await db.bookDao.getByUrl(url), isNotNull);
      expect(await db.bookDao.revisionOf(url), before);
    });

    test('移出又加回：移出前的工作不寫進加回的那一本，加回本身照常寫入', () async {
      await db.bookDao.upsert(book());
      final queued = await db.bookDao.revisionOf(url);

      await db.bookDao.deleteByUrl(url);
      await db.bookDao.saveJoinedShelf(book());
      expect((await db.bookDao.getByUrl(url))?.isInBookshelf, isTrue);

      final stale = book()..customCoverUrl = 'https://img.test/old.jpg';
      expect(await db.bookDao.saveCover(stale, revision: queued), isFalse);
      expect((await db.bookDao.getByUrl(url))!.customCoverUrl, isNull);
    });

    test('存封面時書已移除：不把書寫回去', () async {
      await db.bookDao.upsert(book());
      final opened = await db.bookDao.revisionOf(url);
      await db.bookDao.deleteByUrl(url);

      final cover = book()..customCoverUrl = 'https://img.test/a.jpg';
      expect(await db.bookDao.saveCover(cover, revision: opened), isFalse);
      expect(await db.bookDao.getByUrl(url), isNull);
    });

    test('抓回詳情時書已移出書架：不把書寫回去', () async {
      final before = book();
      await db.bookDao.upsert(before);
      await db.bookDao.deleteByUrl(url);
      // 版本在移除之後才取（詳情頁讀到書、還沒取版本的空檔）。
      final revision = await db.bookDao.revisionOf(url);

      final info = book()..intro = '抓回來的簡介';
      await db.bookDao.writeIfCurrent(
        revision,
        () => db.bookDao.saveFetchedInfo(info, before: before),
      );
      expect(await db.bookDao.getByUrl(url), isNull);
    });

    test('還沒存過、不在書架上的書照常存抓回的詳情', () async {
      final before = book(inShelf: false);
      final revision = await db.bookDao.revisionOf(url);

      final info = book(inShelf: false)..intro = '抓回來的簡介';
      await db.bookDao.writeIfCurrent(
        revision,
        () => db.bookDao.saveFetchedInfo(info, before: before),
      );
      expect((await db.bookDao.getByUrl(url))!.intro, '抓回來的簡介');
    });

    test('開著的書已移出書架：改它的閱讀設定不把書寫回去', () async {
      final opened = book();
      await db.bookDao.upsert(opened);
      await db.bookDao.deleteByUrl(url);

      opened.readConfig = ReadConfig()..reSegment = true;
      await db.bookDao.saveReadConfig(opened);
      expect(await db.bookDao.getByUrl(url), isNull);
    });

    test('還沒存過、不在書架上的書照常存閱讀設定', () async {
      final opened = book(inShelf: false)
        ..readConfig = (ReadConfig()..reSegment = true);
      await db.bookDao.saveReadConfig(opened);

      final saved = (await db.bookDao.getByUrl(url))!;
      expect(saved.readConfig!.reSegment, isTrue);
      expect(saved.isInBookshelf, isFalse);
    });

    test('還沒存過的書照常存封面', () async {
      final cover = book(inShelf: false)
        ..customCoverUrl = 'https://img.test/a.jpg';
      final revision = await db.bookDao.revisionOf(url);

      expect(await db.bookDao.saveCover(cover, revision: revision), isTrue);
      expect(
        (await db.bookDao.getByUrl(url))!.customCoverUrl,
        'https://img.test/a.jpg',
      );
    });
  });
}
