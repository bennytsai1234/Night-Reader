import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/comic/comic_chapter_download.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';
import 'package:night_reader/features/comic_reader/network_comic_page_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'comic_test_pages.dart';
import '../../test_helper.dart';

void main() {
  NetworkTestBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('nr-late-');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await NetworkService().init(ephemeral: true);
  });
  tearDownAll(() async {
    await db.close();
    await getIt.reset();
    await root.delete(recursive: true);
  });
  for (final lateReply in [false, true]) {
    test('延遲漫畫圖片，回應晚於移除書籍 = $lateReply', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final host = 'http://127.0.0.1:${server.port}';
      final source = BookSource(
        bookSourceUrl: host,
        bookSourceName: '本機測試',
        bookSourceType: 2,
      );
      final book = Book(
        bookUrl: '$host/book',
        origin: host,
        name: '測試漫畫',
        type: 2,
        isInBookshelf: true,
      );
      final chapter = BookChapter(
        bookUrl: book.bookUrl,
        url: '$host/1',
        title: '第一話',
        index: 0,
      );
      await db.bookSourceDao.upsert(source);
      await db.bookDao.upsert(book);
      await db.chapterDao.insertChapters([chapter]);
      final arrived = Completer<void>(), respond = Completer<void>();
      final image = stripedPng(420, 840, 0, 0);
      int hits = 0;
      server.listen((request) async {
        hits++;
        if (!arrived.isCompleted) arrived.complete();
        await respond.future;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.add(image);
        await request.response.close();
      });
      final dir = await ComicChapterDownload.partialDirFor(book, chapter);
      await dir.create(recursive: true);
      await File('${dir.path}/${ComicChapterDownload.pageListName}')
          .writeAsString(jsonEncode(['$host/i.png']));
      final reader = NetworkComicPageSource(
        book: book,
        source: source,
        chapters: [chapter],
      );
      final page = (await reader.pagesOf(0)).single;
      final pending = reader.bytesOf(0, page);
      pending.ignore();
      await Future.any([arrived.future, pending])
          .timeout(const Duration(seconds: 7));
      final storage = BookStorageService();
      if (!lateReply) {
        respond.complete();
        expect(await pending, image);
      }
      await storage.removeFromShelf(() => book.bookUrl);
      final bytesAtRemoval = await BookChapterFiles.sizeOf(book);
      if (lateReply) {
        await db.bookDao.upsert(book);
        await db.chapterDao.insertChapters([chapter]);
        respond.complete();
        expect(await pending, image);
      }
      final bytesAfterReply = await BookChapterFiles.sizeOf(book);
      expect(hits, 1);
      expect(bytesAtRemoval, 0);
      expect(bytesAfterReply, 0);
    });
  }
}
