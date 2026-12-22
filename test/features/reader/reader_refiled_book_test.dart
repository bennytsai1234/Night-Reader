import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/reader/session/reader_progress_controller.dart';

import '../../support/lost_local_book.dart';

/// 閱讀器開著時本地書換到新檔案：之後讀的進度存到新位置，重開停在最後讀到
/// 的地方；移出書架的書不會被存進度加回來。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LostLocalBook lost;

  setUp(() async => lost = await LostLocalBook.create());

  /// 開一個閱讀器；測試結束時關掉、把排著的寫完。
  Future<
    ({
      Book book,
      BookInUse inUse,
      ReaderChapterRepository repository,
      ReaderProgressController progress,
    })
  >
  open({Future<void> Function()? beforeLayout}) async {
    final held = await lost.held();
    final inUse = BooksInUse.hold(held.bookUrl);
    await inUse.revision;
    await beforeLayout?.call();
    final repository = ReaderChapterRepository(
      book: held,
      inUse: inUse,
      bookDao: lost.db.bookDao,
      chapterDao: lost.db.chapterDao,
      sourceDao: lost.db.bookSourceDao,
      contentDao: lost.db.readerChapterContentDao,
    );
    // 和閱讀器一樣：進度的控制器先建好，才載入目錄。
    final progress = ReaderProgressController(
      book: held,
      repository: repository,
      bookDao: lost.db.bookDao,
    );
    await repository.ensureChapters();
    addTearDown(() async {
      await progress.flush();
      progress.dispose();
      repository.dispose();
      inUse.release();
      await pumpEventQueue();
    });
    return (
      book: held,
      inUse: inUse,
      repository: repository,
      progress: progress,
    );
  }

  ReaderLocation at(int chapter, int offset) =>
      ReaderLocation(chapterIndex: chapter, charOffset: offset);

  Future<void> expectStoredAt(int chapter, int offset) async {
    final stored = await lost.onlyBook();
    expect(stored.bookUrl, isNot(lost.url));
    final resumed = ReaderOpenTarget.resume(stored).location;
    expect((resumed.chapterIndex, resumed.charOffset), (chapter, offset));
  }

  test('換檔後讀的進度存到新位置，重開停在最後讀到的地方', () async {
    final reader = await open();
    await reader.progress.saveImmediately(at(0, 2));

    await lost.refile();
    await reader.progress.saveImmediately(at(1, 5));

    await expectStoredAt(1, 5);
    expect(
      await reader.inUse.replacement(lost.db.bookDao),
      isNull,
      reason: '只是換了位置，閱讀器不重開',
    );
  });

  test('換檔寫好、通知還沒送到時存的進度也存到新位置', () async {
    final reader = await open();
    final saving = <Future<void>>[];
    final listening = AppEventBus()
        .onName(AppEventBus.bookSwitched)
        .listen((_) {});
    addTearDown(listening.cancel);
    final refiling = lost.refile();
    // 換檔從頭到尾一直在翻頁。
    var offset = 0;
    var done = false;
    while (!done) {
      saving.add(
        reader.progress.saveImmediately(at(1, offset = offset % 9 + 1)),
      );
      done = await Future.any([
        refiling.then((_) => true),
        Future<bool>.delayed(Duration.zero, () => false),
      ]);
    }
    await Future.wait(saving);
    await reader.progress.flush();

    await expectStoredAt(1, offset);
  });

  test('換檔的同時關掉閱讀器：最後一筆存到新位置', () async {
    final reader = await open();
    reader.progress.schedule(at(2, 3));
    final refiling = lost.refile();
    reader.progress.dispose();
    reader.inUse.release();
    await refiling;
    await pumpEventQueue();

    await expectStoredAt(2, 3);
  });

  test('關掉後才寫的最後一筆：換檔已經寫好也存到新位置', () async {
    final reader = await open();
    reader.progress.schedule(at(2, 3));
    reader.inUse.release();
    await lost.refile();
    reader.progress.dispose();
    await pumpEventQueue();

    await expectStoredAt(2, 3);
  });

  test('換檔後閱讀器接著讀新位置的檔，之後的章讀得到', () async {
    final reader = await open();
    final moved = await lost.refile();
    await pumpEventQueue();

    expect(reader.book.bookUrl, moved.bookUrl);
    expect(reader.book.customCoverLocalPath, moved.customCoverLocalPath);
    final content = await reader.repository.loadContent(1);
    expect(content.displayText, contains('霧從海上'));
    // 從閱讀器開詳情，照章節網址對得到同一章。
    expect(
      [for (final chapter in reader.repository.chapters) chapter.url],
      [
        for (final chapter in await lost.db.chapterDao.getByBook(moved.bookUrl))
          chapter.url,
      ],
    );
  });

  test('頁面打開、還沒排版時換檔：開出來就是新位置', () async {
    final reader = await open(
      beforeLayout: () async {
        await lost.refile();
        await pumpEventQueue();
      },
    );
    final moved = await lost.onlyBook();

    expect(reader.book.bookUrl, moved.bookUrl);
    await reader.progress.saveImmediately(at(1, 5));
    await expectStoredAt(1, 5);
  });

  test('連著換兩次檔也跟得上', () async {
    final reader = await open();
    final first = await lost.refile();
    // 又搬了一次：第一次換到的那份原檔也不見了。
    await lost.loseAgain(first);
    final second = await lost.refile();
    expect(second.bookUrl, isNot(first.bookUrl));
    await reader.progress.saveImmediately(at(2, 1));

    await expectStoredAt(2, 1);
  });

  test('換檔失敗退回：進度照舊存在原本的位置', () async {
    final reader = await open();
    await expectLater(lost.refile(fails: true), throwsStateError);
    await reader.progress.saveImmediately(at(1, 5));

    final stored = await lost.onlyBook();
    expect(stored.bookUrl, lost.url);
    expect((stored.chapterIndex, stored.charOffset), (1, 5));
  });

  test('換檔後移出書架：關掉閱讀器不把書加回來', () async {
    final reader = await open();
    final moved = await lost.refile();
    await lost.remove(moved);
    reader.progress.schedule(at(2, 3));
    await reader.progress.flush();

    expect(await lost.db.bookDao.getAll(), isEmpty);
  });

  test('換檔後移出、又重新加入：舊閱讀器不蓋掉新那本的進度', () async {
    final reader = await open();
    final moved = await lost.refile();
    await lost.remove(moved);
    await lost.db.bookDao.upsert(moved);
    await reader.progress.saveImmediately(at(2, 3));

    expect((await lost.onlyBook()).chapterIndex, 0);
    expect(
      await reader.inUse.replacement(lost.db.bookDao),
      isNotNull,
      reason: '已經是另一本，回到閱讀器要照它重開',
    );
  });
}
