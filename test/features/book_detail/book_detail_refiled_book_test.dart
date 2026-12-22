import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:path/path.dart' as p;

import '../../support/lost_local_book.dart';

/// 停在書籍詳情時本地書換到新檔案：之後的操作都作用在新位置，書架上不會
/// 又多出舊位置的那一本。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LostLocalBook lost;

  setUp(() async => lost = await LostLocalBook.create());

  BookDetailProvider detailOf(
    Book book, {
    BookCoverStorageService? covers,
    ChapterDao? chapters,
  }) {
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: Future<void>.value(),
      bookDao: lost.db.bookDao,
      chapterDao: chapters ?? lost.db.chapterDao,
      sourceDao: lost.db.bookSourceDao,
      chapterContentDao: lost.db.readerChapterContentDao,
      downloadService: _Downloads(),
      coverStorage: covers ?? _Covers(),
      bookStorageService: BookStorageService(
        bookDao: lost.db.bookDao,
        chapterDao: lost.db.chapterDao,
      ),
    );
    addTearDown(() async {
      provider.dispose();
      await pumpEventQueue();
    });
    return provider;
  }

  Future<void> ready(BookDetailProvider provider) async {
    while (!provider.hasReadyWorld) {
      expect(provider.loadErrorMessage, isNull);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await pumpEventQueue();
  }

  Future<BookDetailProvider> openDetail({
    BookCoverStorageService? covers,
  }) async {
    final provider = detailOf(await lost.held(), covers: covers);
    await ready(provider);
    expect(provider.totalChapterCount, 3);
    return provider;
  }

  /// 詳情頁手上的書、目錄與封面都和資料庫裡唯一的那一本一致；開書、從閱讀器
  /// 選章都照它。
  Future<Book> expectFollows(BookDetailProvider provider) async {
    final stored = await lost.onlyBook();
    expect(stored.bookUrl, isNot(lost.url));
    expect(stored.isInBookshelf, isTrue);
    expect(provider.book.bookUrl, stored.bookUrl);
    expect(provider.isInBookshelf, isTrue);
    expect(provider.book.customCoverLocalPath, stored.customCoverLocalPath);
    final toc = await lost.db.chapterDao.getByBook(stored.bookUrl);
    expect(toc, hasLength(3));
    expect(
      [for (final c in provider.allChapters) (c.bookUrl, c.url)],
      [for (final c in toc) (c.bookUrl, c.url)],
    );
    expect(provider.filteredChapters, provider.allChapters);
    final cover = stored.customCoverLocalPath;
    if (cover != null) expect(File(cover).existsSync(), isTrue);
    return stored;
  }

  test('換檔後不用離開詳情頁，書、目錄與封面就是新位置的', () async {
    final provider = await openDetail();
    await lost.refile();
    await pumpEventQueue();

    await expectFollows(provider);
  });

  test('換檔後改書籍資訊：寫進新位置，自訂封面還在', () async {
    final provider = await openDetail();
    provider.beginInfoEdit();
    await lost.refile();
    final result = await provider.updateBookInfo(
      '夜航船',
      '佚名',
      '改過的簡介',
      provider.book.customCoverUrl!,
    );
    await pumpEventQueue();

    expect(result.success, isTrue);
    final stored = await expectFollows(provider);
    expect((stored.name, stored.customIntro), ('夜航船', '改過的簡介'));
    expect(provider.book.name, '夜航船');
  });

  test('換檔寫好、通知還沒送到時改資訊、存閱讀設定：不會又加回舊位置', () async {
    final before = await lost.held();
    await lost.refile();
    final next = before.copyWith(name: '夜航船');
    await lost.db.bookDao.upsertEditedBookInfo(before, next);
    await lost.db.bookDao.saveReadConfig(
      before.copyWith(readConfig: ReadConfig(useReplaceRule: false)),
    );

    await lost.db.bookDao.setBookGroups([before.bookUrl], 1);
    await lost.db.bookDao.addGroupToBooks([before.bookUrl], 2);

    final stored = await lost.onlyBook();
    expect(stored.bookUrl, isNot(lost.url));
    expect(stored.name, '夜航船');
    expect(stored.group, 3);
    expect(stored.getUseReplaceRule(), isFalse);
    expect(File(stored.customCoverLocalPath!).existsSync(), isTrue);
  });

  test('換檔後被移出書架，再改書籍資訊：新舊位置都不加回來', () async {
    final before = await lost.held();
    final provider = await openDetail();
    provider.beginInfoEdit();
    await lost.refile();
    await pumpEventQueue();
    await BookStorageService(
      bookDao: lost.db.bookDao,
      chapterDao: lost.db.chapterDao,
    ).discardBook(await lost.onlyBook());

    final result = await provider.updateBookInfo('夜航船', '佚名', '', '');
    // 換檔的通知還沒送到的編輯，手上還是舊位置。
    await lost.db.bookDao.upsertEditedBookInfo(
      before,
      before.copyWith(name: '夜航船'),
    );

    expect(result.success, isFalse);
    expect(await lost.db.bookDao.getAll(), isEmpty);
  });

  test('一邊換檔一邊改資訊：兩邊都留著', () async {
    final provider = await openDetail();
    final refiling = lost.refile();
    var done = false;
    var edits = 0;
    while (!done) {
      edits += 1;
      provider.beginInfoEdit();
      final result = await provider.updateBookInfo(
        '夜航 $edits',
        '佚名',
        '',
        provider.book.customCoverUrl!,
      );
      expect(result.success, isTrue);
      done = await Future.any([
        refiling.then((_) => true),
        Future<bool>.delayed(Duration.zero, () => false),
      ]);
    }
    await pumpEventQueue();

    expect((await expectFollows(provider)).name, '夜航 $edits');
  });

  test('換檔後換封面：存在新位置', () async {
    final provider = await openDetail();
    await lost.refile();
    await provider.updateCover('https://covers.example.com/2.png');
    await pumpEventQueue();

    final stored = await expectFollows(provider);
    expect(stored.customCoverUrl, 'https://covers.example.com/2.png');
    expect(
      p.dirname(stored.customCoverLocalPath!),
      (await lost.assetsOf(stored)).path,
    );
  });

  test('封面下載的途中換檔：照新位置再存一次，不是假裝換好', () async {
    final covers = _Covers();
    final provider = await openDetail(covers: covers);
    covers.onStore = lost.refile;
    await provider.updateCover('https://covers.example.com/2.png');
    await pumpEventQueue();

    final stored = await expectFollows(provider);
    expect(stored.customCoverUrl, 'https://covers.example.com/2.png');
    expect(
      p.dirname(stored.customCoverLocalPath!),
      (await lost.assetsOf(stored)).path,
    );
  });

  test('載入的途中換檔：載完是新位置，不把舊位置加回來', () async {
    final provider = detailOf(await lost.held());
    await lost.refile();
    await ready(provider);

    await expectFollows(provider);
  });

  test('載入時讀完書才換檔、目錄讀不到舊位置的：載完目錄不是空的', () async {
    final provider = detailOf(
      await lost.held(),
      chapters: _ChaptersReadOnce(lost.db, lost.refile),
    );
    await ready(provider);

    await expectFollows(provider);
  });

  test('拿著換檔前的書打開詳情：開的是新位置那一本', () async {
    final stale = await lost.held();
    await lost.refile();
    await pumpEventQueue();
    final provider = detailOf(stale);
    await ready(provider);

    await expectFollows(provider);
    // 再換一次也跟得上。
    await lost.loseAgain(await lost.onlyBook());
    await lost.refile();
    await pumpEventQueue();
    await expectFollows(provider);
  });

  test('換檔後移出書架：移出的是新位置那一本', () async {
    final provider = await openDetail();
    await lost.refile();
    final result = await provider.setInBookshelf(false);
    await pumpEventQueue();

    expect(result.success, isTrue);
    expect(await lost.db.bookDao.getAll(), isEmpty);
    expect(provider.isInBookshelf, isFalse);
  });

  test('換檔失敗退回：詳情頁與改資訊都照原本的位置', () async {
    final provider = await openDetail();
    await expectLater(lost.refile(fails: true), throwsStateError);
    await pumpEventQueue();
    await provider.updateBookInfo('夜航船', '', '', '');

    final stored = await lost.onlyBook();
    expect((stored.bookUrl, stored.name), (lost.url, '夜航船'));
    expect(provider.book.bookUrl, lost.url);
  });
}

/// 第一次讀目錄之前先做 [onRead]。
class _ChaptersReadOnce extends ChapterDao {
  _ChaptersReadOnce(super.db, this.onRead);

  Future<void> Function()? onRead;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async {
    final hook = onRead;
    onRead = null;
    await hook?.call();
    return super.getByBook(bookUrl);
  }
}

/// 不連網：封面存成書的資料夾裡的一個檔。
class _Covers implements BookCoverStorageService {
  /// 下一次存封面的途中做這件事，做完才存好。
  Future<void> Function()? onStore;

  @override
  Future<void> ensureDisplayCoverStored(Book book) async {
    final source = book.customCoverUrl ?? '';
    if (source.isEmpty) return;
    final dir = await LostLocalBook.assetsDirOf(book);
    final hook = onStore;
    onStore = null;
    await hook?.call();
    await dir.create(recursive: true);
    final file = File(p.join(dir.path, 'cover-${p.basename(source)}'));
    await file.writeAsBytes([4, 5, 6]);
    book.customCoverLocalPath = file.path;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Downloads implements DownloadService {
  @override
  Future<void> keepShelfBookDownloaded(
    String bookUrl, {
    bool hasNewChapters = false,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
