import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/engine/app_event_bus.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/core/storage/books_in_use.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/held_discard.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => p.join(root, 'docs');

  @override
  Future<String?> getApplicationSupportPath() async => p.join(root, 'support');

  @override
  Future<String?> getTemporaryPath() async => p.join(root, 'temp');
}

/// 第一次讀目錄時先做 [onRead]：搬書會在交易外讀目錄，正好是
/// 「還在準備」的時候。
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

/// 照指紋找到書之後做 [onFound]。
class _BooksFoundOnce extends BookDao {
  _BooksFoundOnce(super.db, this.onFound);

  Future<void> Function()? onFound;

  @override
  Future<List<Book>> getInBookshelfByFingerprint(String fingerprint) async {
    final found = await super.getInBookshelfByFingerprint(fingerprint);
    final hook = onFound;
    onFound = null;
    await hook?.call();
    return found;
  }
}

/// 本地書的檔案還在複製、分章時，書被移出書架或讀了幾頁：移出的不再回來、
/// 不留檔案，還在的照最新的進度換檔。
/// 網路慢的封面：讀 [slowPath] 時先做 [onRead] 才給內容。
base class _SlowCover extends IOOverrides {
  _SlowCover(this.slowPath, this.onRead);

  final String slowPath;
  final Future<void> Function() onRead;

  @override
  File createFile(String path) =>
      path == slowPath ? _SlowFile(onRead) : super.createFile(path);
}

class _SlowFile extends Fake implements File {
  _SlowFile(this.onRead);

  final Future<void> Function() onRead;

  @override
  Future<bool> exists() async => true;

  @override
  Future<Uint8List> readAsBytes() async {
    await onRead();
    return Uint8List.fromList([4, 5, 6]);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const v1 = '第一章 夜航\n船在夜裡出港。\n第二章 霧\n霧從海上來。\n第三章 燈塔\n燈還亮著。\n';
  const v2 = '$v1第四章 歸港\n天亮了。\n';

  late Directory root;
  late AppDatabase db;
  late BookDao books;
  late ChapterDao chapters;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('nr_removed_book');
    db = AppDatabase.forTesting(NativeDatabase.memory());
    books = db.bookDao;
    chapters = db.chapterDao;
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    addTearDown(() async {
      LocalBookService.debugUpdateStep = null;
      await LocalBookService().closeOpenFile();
      PathProviderPlatform.instance = previous;
      await db.close();
      await root.delete(recursive: true);
    });
  });

  Future<String> pick(String name, String content) async {
    final file = File(p.join(root.path, 'picked', name));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    return file.path;
  }

  Future<Book?> add(
    String path, {
    BookDao? bookDao,
    ChapterDao? chapterDao,
    Future<bool> Function(Book)? askUpdate,
  }) => LocalBookService().addToShelf(
    path,
    bookDao: bookDao ?? books,
    chapterDao: chapterDao ?? chapters,
    askUpdate: askUpdate,
  );

  Future<void> discard(String url) async => BookStorageService(
    bookDao: books,
    chapterDao: chapters,
  ).discardBook((await books.getByUrl(url))!);

  Matcher saysRemoved() => throwsA(
    predicate((Object error) => error.toString() == '書已移出書架', '說書已移出書架'),
  );

  /// 本地書資料夾裡的檔名。
  Future<List<String>> library() async {
    final dir = await AppStoragePaths.localBooksDir();
    if (!await dir.exists()) return [];
    return [for (final entity in dir.listSync()) p.basename(entity.path)];
  }

  Future<Directory> assetsOf(Book book) => AppStoragePaths.bookAssetDir(
    BookCoverStorageService.bookStorageKey(book),
  );

  Future<void> expectNothingLeft(Book book) async {
    expect(await books.getAll(), isEmpty, reason: '書不能回來');
    expect(await library(), isEmpty, reason: '新檔、舊檔與紀錄都不留');
    expect(await (await assetsOf(book)).exists(), isFalse, reason: '附件不留');
  }

  /// 還原另一台的備份：書指著這台寫不進去的位置，原檔不在這台。
  Future<Book> lostBook({String name = '夜航'}) async {
    final book = (await add(await pick('夜航.txt', v1)))!;
    final blocked = File(p.join(root.path, 'blocked'));
    await blocked.writeAsString('不是資料夾');
    final url = 'local://${p.join(blocked.path, '$name.txt')}';
    final toc = await chapters.getByBook(book.bookUrl);
    final lost = book.copyWith(bookUrl: url, name: name);
    final from = await assetsOf(book);
    final to = await assetsOf(lost);
    await to.create(recursive: true);
    await for (final file in from.list()) {
      await (file as File).copy(p.join(to.path, p.basename(file.path)));
    }
    await from.delete(recursive: true);
    await db.transaction(() async {
      await books.deleteByUrl(book.bookUrl);
      await books.upsert(lost);
      await chapters.deleteByBook(book.bookUrl);
      await chapters.insertChapters([
        for (final chapter in toc)
          chapter.copyWith(bookUrl: url, url: '$url#${chapter.index}'),
      ]);
    });
    await File(LocalBookService.filePathOf(book)).delete();
    return (await books.getByUrl(url))!;
  }

  /// 一章的 EPUB；[cover] 是封面圖的檔名與內容。
  Future<String> epub(String text, {(String, List<int>)? cover}) async {
    final archive = Archive();
    void put(String path, String content) =>
        archive.addFile(ArchiveFile.bytes(path, utf8.encode(content)));
    put(
      'META-INF/container.xml',
      '<container><rootfiles><rootfile full-path="book.opf"/></rootfiles>'
          '</container>',
    );
    put(
      'book.opf',
      '<package><metadata><title>夜航</title></metadata><manifest>'
          '<item id="a" href="a.xhtml" media-type="application/xhtml+xml"/>'
          '${cover == null ? '' : '<item id="c" href="${cover.$1}" '
                    'media-type="image/png" properties="cover-image"/>'}'
          '</manifest><spine><itemref idref="a"/></spine></package>',
    );
    put(
      'a.xhtml',
      '<html><body>${text.isEmpty ? '' : '<h1>第一章</h1><p>$text</p>'}'
          '</body></html>',
    );
    if (cover != null) {
      archive.addFile(ArchiveFile.bytes(cover.$1, cover.$2));
    }
    final file = File(p.join(root.path, 'picked', '夜航.epub'));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(ZipEncoder().encodeBytes(archive));
    return file.path;
  }

  test('移出的檔案還沒刪完就再加入同一個檔：等刪完才放，書打得開', () async {
    final path = await pick('夜航.txt', v1);
    final old = (await add(path))!;
    final done = LocalBookService.markDiscarding([old]);
    await books.deleteByUrl(old.bookUrl);
    await chapters.deleteByBook(old.bookUrl);
    final again = add(path);
    // 給它時間走到挑檔名，這時舊檔還在。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await File(LocalBookService.filePathOf(old)).delete();
    done();

    final book = (await again)!;
    expect(
      await File(LocalBookService.filePathOf(book)).readAsString(),
      v1,
      reason: '書架上的書要有原檔',
    );
  });

  test('正在移出、還沒從書架拿掉時又加入同一個檔：等移完再加入，書還在', () async {
    final path = await pick('夜航.txt', v1);
    final old = (await add(path))!;

    final book = (await duringDiscard(db, old, () => add(path)))!;

    expect((await books.getAll()).single.bookUrl, book.bookUrl);
    expect(await File(LocalBookService.filePathOf(book)).exists(), isTrue);
  });

  test('原檔已經和選的檔一樣、換上去之前就失敗：原檔不能刪', () async {
    final old = (await add(await pick('夜航.txt', v1)))!;
    final target = File(LocalBookService.filePathOf(old));
    await target.writeAsString(v2);
    LocalBookService.debugUpdateStep = (at) async {
      if (at == 'prepared') throw const FileSystemException('空間不足');
    };

    await expectLater(
      add(await pick('夜航.txt', v2), askUpdate: (_) async => true),
      throwsA(isA<FileSystemException>()),
    );

    expect(await target.readAsString(), v2);
  });

  test('書換到新位置、畫面還沒收到通知就移出：照現在的位置移出', () async {
    final lost = await lostBook();
    final moved = (await add(await pick('夜航.txt', v1)))!;
    expect(moved.bookUrl, isNot(lost.bookUrl));

    await BookStorageService(
      bookDao: books,
      chapterDao: chapters,
    ).removeFromShelf(() => lost.bookUrl);

    await expectNothingLeft(moved);
  });

  test('同一本又移出一次、同一個檔正在加入：剛放進來的檔不能刪', () async {
    final old = (await add(await pick('夜航.txt', v1)))!;
    await discard(old.bookUrl);
    final target = LocalBookService.filePathOf(old);

    final owner = Object();
    await LocalBookService.claimPlace(target, owner);
    await File(target).writeAsString(v1);
    await BookStorageService(
      bookDao: books,
      chapterDao: chapters,
    ).discardBook(old);
    LocalBookService.releasePlaces(owner);

    expect(await File(target).exists(), isTrue);
  });

  for (final (where, lose) in [
    (
      '資料夾還沒建',
      () async {
        final book = (await add(await pick('夜航.txt', v1)))!;
        await (await AppStoragePaths.localBooksDir()).delete(recursive: true);
        return book;
      },
    ),
    ('指著別台裝置的位置', () => lostBook()),
  ]) {
    for (final step in ['copied', 'prepared', 'swapped']) {
      test('原檔不見（$where）時更新，做到 $step 被關掉：不會照舊目錄讀到新檔', () async {
        final lost = await lose();
        final path = await pick('夜航.txt', v2);
        LocalBookService.debugUpdateStep = (at) async {
          if (at == step) throw LocalBookUpdateInterrupted();
        };
        await expectLater(
          add(path, askUpdate: (_) async => true),
          throwsA(isA<LocalBookUpdateInterrupted>()),
        );
        LocalBookService.debugUpdateStep = null;

        await LocalBookService.recoverInterruptedUpdates(books);

        final stored = (await books.getAll()).single;
        expect(stored.fileFingerprint, lost.fileFingerprint);
        expect(await library(), isEmpty, reason: '仍是原檔不見，不留新檔');

        final book = (await add(path, askUpdate: (_) async => true))!;
        expect(
          await File(LocalBookService.filePathOf(book)).readAsString(),
          v2,
        );
        expect(await chapters.getByBook(book.bookUrl), hasLength(4));
      });
    }
  }

  test('還原備份後原檔的資料夾還沒建，加入新版選更新：換成新檔', () async {
    final old = (await add(await pick('夜航.txt', v1)))!;
    await (await AppStoragePaths.localBooksDir()).delete(recursive: true);

    final book = (await add(
      await pick('夜航.txt', v2),
      askUpdate: (_) async => true,
    ))!;

    expect(book.bookUrl, old.bookUrl);
    expect(await File(LocalBookService.filePathOf(book)).readAsString(), v2);
    expect(await chapters.getByBook(book.bookUrl), hasLength(4));
  });

  test('書指著別台裝置的位置，加入新版選更新：換到這台並換成新檔', () async {
    final lost = await lostBook();
    await books.updateProgress(lost.bookUrl, 2, '第三章 燈塔', 3);

    final book = (await add(
      await pick('夜航.txt', v2),
      askUpdate: (_) async => true,
    ))!;

    final stored = (await books.getAll()).single;
    expect(stored.bookUrl, book.bookUrl);
    expect(stored.bookUrl, isNot(lost.bookUrl));
    expect(stored.durChapterTitle, '第三章 燈塔');
    expect(stored.charOffset, 3);
    expect(await File(LocalBookService.filePathOf(stored)).readAsString(), v2);
    expect(await chapters.getByBook(stored.bookUrl), hasLength(4));
  });

  group('書指著這台沒有的原檔，再選一次同一個檔', () {
    test('複製途中移出書架：不把書寫回去，複製的檔清掉', () async {
      final lost = await lostBook();

      await expectLater(
        add(
          await pick('夜航.txt', v1),
          chapterDao: _ChaptersReadOnce(db, () => discard(lost.bookUrl)),
        ),
        saysRemoved(),
      );

      await expectNothingLeft(lost);
      expect(
        await File(p.join(root.path, 'picked', '夜航.txt')).exists(),
        isTrue,
        reason: '使用者選的檔不動',
      );
      final assets = await AppStoragePaths.bookAssetsDir();
      expect(assets.existsSync() ? assets.listSync() : [], isEmpty);
    });

    test('換到新檔案時正開著的書：清理用的網址跟著換，閱讀器不重開', () async {
      final lost = await lostBook();
      final getIt = GetIt.instance..registerSingleton<AppDatabase>(db);
      addTearDown(getIt.reset);
      final open = BooksInUse.hold(lost.bookUrl);
      addTearDown(open.release);
      await open.revision;
      final switches = <String>[];
      final listening = AppEventBus().onName(AppEventBus.bookSwitched).listen((
        event,
      ) {
        final BookSwitchedEvent(:fromBookUrl, :toBookUrl) =
            event.data as BookSwitchedEvent;
        switches.add('$fromBookUrl $toBookUrl');
      });
      addTearDown(listening.cancel);

      final moved = (await add(await pick('夜航.txt', v1)))!;
      await Future<void>.delayed(Duration.zero);

      expect(switches, ['${lost.bookUrl} ${moved.bookUrl}']);
      expect(BooksInUse.bookUrls, {moved.bookUrl});
      expect(await open.replacement(books), isNull);
    });

    test('複製途中讀了幾頁、換了封面：書換到新檔案，照最新的', () async {
      final lost = await lostBook();
      final cover = File(p.join((await assetsOf(lost)).path, 'custom.png'));

      final moved = (await add(
        await pick('夜航.txt', v1),
        chapterDao: _ChaptersReadOnce(db, () async {
          await books.updateProgress(lost.bookUrl, 2, '第三章 燈塔', 3);
          await cover.writeAsBytes([1, 2, 3]);
          await books.writeFields(
            lost,
            BooksCompanion(
              customIntro: const Value('自己寫的簡介'),
              customCoverLocalPath: Value(cover.path),
            ),
          );
        }),
      ))!;

      final stored = (await books.getAll()).single;
      expect(stored.bookUrl, moved.bookUrl);
      expect(stored.bookUrl, isNot(lost.bookUrl));
      expect(stored.chapterIndex, 2);
      expect(stored.charOffset, 3);
      expect(stored.customIntro, '自己寫的簡介');
      expect(await File(stored.customCoverLocalPath!).readAsBytes(), [1, 2, 3]);
      expect(await chapters.getByBook(stored.bookUrl), hasLength(3));
      expect(
        await File(LocalBookService.filePathOf(stored)).readAsString(),
        v1,
      );
    });

    test('原本沒有資料夾、準備好新位置之後封面才存好：封面跟著書走', () async {
      final lost = await lostBook();
      final assets = await assetsOf(lost);
      await assets.delete(recursive: true);
      final cover = File(p.join(assets.path, 'custom.png'));
      await books.writeFields(
        lost,
        BooksCompanion(customCoverLocalPath: Value(cover.path)),
      );
      // 第一次讀目錄是在找新位置，第二次才是準備好之後要寫入。
      late final _ChaptersReadOnce reads;
      reads = _ChaptersReadOnce(db, () async {
        reads.onRead = () async {
          await cover.create(recursive: true);
          await cover.writeAsBytes([1, 2, 3]);
        };
      });

      await add(await pick('夜航.txt', v1), chapterDao: reads);

      final stored = (await books.getAll()).single;
      expect(stored.bookUrl, isNot(lost.bookUrl));
      expect(await assets.exists(), isFalse);
      expect(await File(stored.customCoverLocalPath!).readAsBytes(), [1, 2, 3]);
    });

    test('準備好新位置之後才存好的封面補不過去：書照用舊的封面檔', () async {
      final lost = await lostBook();
      final assets = await assetsOf(lost);
      final cover = File(p.join(assets.path, 'custom.png'));
      await books.writeFields(
        lost,
        BooksCompanion(customCoverLocalPath: Value(cover.path)),
      );
      late final _ChaptersReadOnce reads;
      reads = _ChaptersReadOnce(db, () async {
        // 新位置同名的地方被資料夾佔住，封面複製不過去。
        await Directory(cover.path).create(recursive: true);
        reads.onRead = () async {
          await Directory(cover.path).delete();
          await cover.writeAsBytes([1, 2, 3]);
        };
      });

      final moved = (await add(await pick('夜航.txt', v1), chapterDao: reads))!;

      final stored = (await books.getAll()).single;
      expect(stored.bookUrl, isNot(lost.bookUrl));
      expect(stored.customCoverLocalPath, cover.path);
      expect(moved.customCoverLocalPath, cover.path);
      expect(await cover.readAsBytes(), [1, 2, 3]);
    });

    test('兩本同一個檔、移出其中一本：另一本照換，只留它的檔', () async {
      final first = await lostBook();
      final second = first.copyWith(
        bookUrl: first.bookUrl.replaceFirst('夜航.txt', '夜航（舊）.txt'),
        name: '夜航（舊）',
      );
      await books.upsert(second);

      final kept = (await add(
        await pick('夜航.txt', v1),
        chapterDao: _ChaptersReadOnce(db, () => discard(first.bookUrl)),
      ))!;

      final stored = (await books.getAll()).single;
      expect(stored.name, '夜航（舊）');
      expect(kept.bookUrl, stored.bookUrl);
      expect(await library(), [
        p.basename(LocalBookService.filePathOf(stored)),
      ]);
    });

    test('原檔放回原位的途中移出書架：不說加好了，放回的檔清掉', () async {
      final book = (await add(await pick('夜航.txt', v1)))!;
      await File(LocalBookService.filePathOf(book)).delete();

      await expectLater(
        add(
          await pick('夜航.txt', v1),
          bookDao: _BooksFoundOnce(db, () => discard(book.bookUrl)),
        ),
        saysRemoved(),
      );

      await expectNothingLeft(book);
    });
  });

  group('更新書架上的本地書', () {
    for (final step in ['prepared', 'swapped', 'committed']) {
      test('換檔做到 $step 時移出書架：新檔與舊檔都不留', () async {
        final book = (await add(await pick('夜航.txt', v1)))!;
        LocalBookService.debugUpdateStep = (at) async {
          if (at == step) await discard(book.bookUrl);
        };

        await expectLater(
          add(await pick('夜航.txt', v2), askUpdate: (_) async => true),
          saysRemoved(),
        );

        await expectNothingLeft(book);
      });
    }

    test('EPUB 換檔途中移出書架：轉好的文字也不留', () async {
      final book = (await add(await epub('舊版')))!;
      LocalBookService.debugUpdateStep = (at) async {
        if (at == 'prepared') await discard(book.bookUrl);
      };

      await expectLater(
        add(await epub('新版'), askUpdate: (_) async => true),
        saysRemoved(),
      );

      await expectNothingLeft(book);
    });

    test('問要不要更新的時候書被移出：選更新也不把書寫回去', () async {
      final book = (await add(await pick('夜航.txt', v1)))!;

      await expectLater(
        add(
          await pick('夜航.txt', v2),
          askUpdate: (_) async {
            await discard(book.bookUrl);
            return true;
          },
        ),
        saysRemoved(),
      );

      await expectNothingLeft(book);
    });

    test('換到一半 App 被關掉、書也移出了：下次開 App 收乾淨', () async {
      final book = (await add(await pick('夜航.txt', v1)))!;
      LocalBookService.debugUpdateStep = (at) async {
        if (at != 'swapped') return;
        await discard(book.bookUrl);
        throw LocalBookUpdateInterrupted();
      };
      await expectLater(
        add(await pick('夜航.txt', v2), askUpdate: (_) async => true),
        throwsA(isA<LocalBookUpdateInterrupted>()),
      );

      await LocalBookService.recoverInterruptedUpdates(books);

      await expectNothingLeft(book);
    });
  });

  test('上次更新的舊檔沒刪掉，這次更新到一半被關掉：退回現在這份，不是更早的', () async {
    final book = (await add(await pick('夜航.txt', v1)))!;
    final target = LocalBookService.filePathOf(book);
    await File('$target.old').writeAsString('更早的舊檔');
    LocalBookService.debugUpdateStep = (at) async {
      if (at == 'copied') throw LocalBookUpdateInterrupted();
    };
    await expectLater(
      add(await pick('夜航.txt', v2), askUpdate: (_) async => true),
      throwsA(isA<LocalBookUpdateInterrupted>()),
    );

    await LocalBookService.recoverInterruptedUpdates(books);

    expect(await File(target).readAsString(), v1);
    expect(await library(), [p.basename(target)]);
  });

  test('上次更新換到一半、還沒收就再更新，又失敗：退回原本的檔', () async {
    final book = (await add(await pick('夜航.txt', v1)))!;
    final target = LocalBookService.filePathOf(book);
    LocalBookService.debugUpdateStep = (at) async {
      if (at == 'swapped') throw LocalBookUpdateInterrupted();
    };
    await expectLater(
      add(await pick('夜航.txt', v2), askUpdate: (_) async => true),
      throwsA(isA<LocalBookUpdateInterrupted>()),
    );
    LocalBookService.debugUpdateStep = (at) async {
      if (at == 'prepared') throw const FileSystemException('空間不足');
    };
    await expectLater(
      add(await pick('夜航.txt', '$v2第五章\n完。\n'), askUpdate: (_) async => true),
      throwsA(isA<FileSystemException>()),
    );

    expect(await File(target).readAsString(), v1);
    expect(await library(), [p.basename(target)]);
  });

  for (final (step, kept) in [('prepared', 9), ('committed', 7)]) {
    test('更新 EPUB 做到 $step 被關掉：只留書在用的封面', () async {
      final book = (await add(await epub('舊版', cover: ('a.png', [9]))))!;
      LocalBookService.debugUpdateStep = (at) async {
        if (at == step) throw LocalBookUpdateInterrupted();
      };
      await expectLater(
        add(
          await epub('新版', cover: ('a.png', [7])),
          askUpdate: (_) async => true,
        ),
        throwsA(isA<LocalBookUpdateInterrupted>()),
      );

      await LocalBookService.recoverInterruptedUpdates(books);

      final covers = [
        for (final file in (await assetsOf(book)).listSync())
          if (p.basename(file.path).startsWith('cover')) file.path,
      ];
      expect(await File(covers.single).readAsBytes(), [kept]);
      expect(
        (await books.getByUrl(book.bookUrl))!.coverLocalPath,
        covers.single,
      );
    });
  }

  for (final (name, before, after) in [
    ('舊版沒有封面', null, ('new.png', [1, 2, 3])),
    ('封面換了格式', ('old.jpg', [9, 9]), ('new.png', [1, 2, 3])),
    ('封面換了圖、大小剛好一樣', ('old.png', [9, 9, 9]), ('new.png', [1, 2, 3])),
  ]) {
    test('更新 EPUB，$name：書架換上新檔的封面', () async {
      final book = (await add(await epub('舊版', cover: before)))!;

      final updated = (await add(
        await epub('新版', cover: after),
        askUpdate: (_) async => true,
      ))!;

      expect(updated.bookUrl, book.bookUrl);
      final cover = (await books.getByUrl(book.bookUrl))!.coverLocalPath;
      expect(cover, isNotNull, reason: '新檔的封面要記進書裡');
      expect(await File(cover!).readAsBytes(), after.$2);
      expect(
        [
          for (final file in (await assetsOf(book)).listSync())
            if (p.basename(file.path).startsWith('cover')) file.path,
        ],
        [cover],
        reason: '舊封面不留',
      );
    });
  }

  test('更新 EPUB 中途失敗：封面照舊，新的不留', () async {
    final book = (await add(await epub('舊版', cover: ('old.jpg', [9, 9]))))!;
    LocalBookService.debugUpdateStep = (at) async {
      if (at == 'swapped') throw const FileSystemException('寫不進去');
    };

    await expectLater(
      add(
        await epub('新版', cover: ('new.png', [1, 2, 3])),
        askUpdate: (_) async => true,
      ),
      throwsA(isA<FileSystemException>()),
    );

    final cover = (await books.getByUrl(book.bookUrl))!.coverLocalPath!;
    expect(await File(cover).readAsBytes(), [9, 9]);
    expect(
      [
        for (final file in (await assetsOf(book)).listSync())
          if (p.basename(file.path).startsWith('cover')) file.path,
      ],
      [cover],
    );
  });

  test('EPUB 裡沒有文字、匯入失敗：不留下轉到一半的資料', () async {
    await expectLater(add(await epub('')), throwsA(isA<EpubFormatException>()));

    expect(await books.getAll(), isEmpty);
    expect(await library(), isEmpty);
    final assets = await AppStoragePaths.bookAssetsDir();
    expect(assets.existsSync() ? assets.listSync() : [], isEmpty);
  });

  test('同一個檔同時加入兩次：書架上只有一本', () async {
    // 大一點的檔，第二次開始時第一次還在複製。
    final path = await pick('夜航.txt', v1 + '海面很平靜。\n' * 400000);

    final added = await Future.wait([add(path), add(path)]);

    expect(await books.getInBookshelf(), hasLength(1));
    expect(await library(), ['夜航.txt']);
    expect(added.map((book) => book!.bookUrl).toSet(), hasLength(1));
  });

  test('同名、內容不同的兩個檔同時加入：各是一本，內容不混在一起', () async {
    final first = await pick('夜航.txt', v1);
    final other = File(p.join(root.path, 'other', '夜航.txt'));
    await other.parent.create(recursive: true);
    await other.writeAsString(v2);

    final added = await Future.wait([add(first), add(other.path)]);

    expect(await books.getInBookshelf(), hasLength(2));
    for (final (i, content) in [v1, v2].indexed) {
      final file = File(LocalBookService.filePathOf(added[i]!));
      expect(await file.readAsString(), content);
    }
  });

  group('封面下載的途中書的資料夾被收掉：不再把資料夾建回來', () {
    Future<Book> storeCover(Book book, Future<void> Function() meanwhile) {
      final source = p.join(root.path, 'slow.png');
      final covered = book.copyWith(customCoverUrl: source)
        ..customCoverLocalPath = null;
      return IOOverrides.runWithIOOverrides(() async {
        await BookCoverStorageService().ensureDisplayCoverStored(covered);
        return covered;
      }, _SlowCover(source, meanwhile));
    }

    test('本地書換到新檔案', () async {
      final lost = await lostBook();
      late Book moved;

      final covered = await storeCover(
        lost,
        () async => moved = (await add(await pick('夜航.txt', v1)))!,
      );

      expect(moved.bookUrl, isNot(lost.bookUrl));
      expect(covered.customCoverLocalPath, isNull);
      expect(await (await assetsOf(lost)).exists(), isFalse);
      // 照新位置再存一次就存得進去。
      final again = await storeCover(moved, () async {});
      expect(await File(again.customCoverLocalPath!).readAsBytes(), [4, 5, 6]);
    });

    test('本地書換到新檔案，原本還沒有資料夾', () async {
      final lost = await lostBook();
      await (await assetsOf(lost)).delete(recursive: true);

      final covered = await storeCover(
        lost,
        () async => add(await pick('夜航.txt', v1)),
      );

      expect((await books.getAll()).single.bookUrl, isNot(lost.bookUrl));
      expect(covered.customCoverLocalPath, isNull);
      expect(await (await assetsOf(lost)).exists(), isFalse);
    });

    test('移出書架', () async {
      final book = (await add(await pick('夜航.txt', v1)))!;

      final covered = await storeCover(book, () => discard(book.bookUrl));

      expect(covered.customCoverLocalPath, isNull);
      await expectNothingLeft(book);
    });

    test('換書源', () async {
      final old = Book(
        bookUrl: 'https://a.example/1',
        origin: 'https://a.example',
        name: '夜航',
      );
      final switched = old.copyWith(origin: 'https://b.example');

      await storeCover(
        old,
        () =>
            BookCoverStorageService().handoffSourceSwitchAssets(old, switched),
      );

      expect(await (await assetsOf(old)).exists(), isFalse);
    });
  });

  test('換編碼的途中書被移出書架：不把書寫回去', () async {
    final book = (await add(await pick('夜航.txt', v1)))!;

    final changed = await LocalBookService().changeCharset(
      book,
      'gbk',
      bookDao: books,
      chapterDao: _ChaptersReadOnce(db, () => discard(book.bookUrl)),
    );

    expect(changed, isNull);
    await expectNothingLeft(book);
    expect(await chapters.getByBook(book.bookUrl), isEmpty);
  });
}
