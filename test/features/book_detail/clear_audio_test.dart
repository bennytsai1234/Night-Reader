import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_chapter_files.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/settle_io.dart';
import '../../test_helper.dart';

class _Source extends BookSourceService {
  _Source(this.toc);

  final List<BookChapter> toc;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) async => book;

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) async => toc;
}

void main() {
  NetworkTestBinding.ensureInitialized();
  test('清除已下載的音訊會等舊下載停下，遲來的回應不會把音訊放回去', () async {
    final temp = await Directory.systemTemp.createTemp('nr-queue-');
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    SharedPreferences.setMockInitialValues({});
    await NetworkService().init(ephemeral: true);
    AppStoragePaths.useRoots((
      documents: temp.path,
      support: temp.path,
      temporary: temp.path,
    ));
    final srv = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final base = 'http://127.0.0.1:${srv.port}';
    final hold = Completer<void>();
    final paths = <String>[];
    srv.listen((r) async {
      paths.add(r.uri.path);
      await hold.future;
      final payload = Uint8List(32768)..setAll(0, [0x49, 0x44, 0x33]);
      r.response.headers.contentType = ContentType('audio', 'mpeg');
      r.response.add(payload);
      await r.response.close();
    });
    final book = Book(
      bookUrl: '$base/book',
      origin: base,
      name: '離線測試',
      author: '作者',
      isInBookshelf: true,
      type: 1,
    );
    final chapters = [
      for (var i = 1; i <= 8; i++)
        BookChapter(
          url: '$base/$i.mp3',
          bookUrl: book.bookUrl,
          index: i - 1,
          title: '第$i集',
        ),
    ];
    await db.bookSourceDao.upsert(
      BookSource(bookSourceUrl: base, bookSourceName: '測試站', bookSourceType: 1),
    );
    await db.bookDao.upsert(book);
    await db.chapterDao.insertChapters(chapters);
    final service = DownloadService();
    await service.resumeRestoredDownloads();
    final provider = BookDetailProvider(
      AggregatedSearchBook(book: book, sources: []),
      entrance: Future.value(),
      bookDao: db.bookDao,
      chapterDao: db.chapterDao,
      sourceDao: db.bookSourceDao,
      chapterContentDao: db.readerChapterContentDao,
      service: _Source(chapters),
      downloadService: service,
    );
    try {
      await waitUntil(() => provider.hasReadyWorld);
      await BookChapterFiles.save(book, chapters.first, '.mp3', (f) async {
        await f.writeAsBytes(Uint8List(32768));
      });
      expect(await BookChapterFiles.sizeOf(book), greaterThan(0));
      await service.addDownloadTask(book, chapters);
      await waitUntil(() => paths.length == 5, '送出五個音檔請求');
      await provider.refreshCacheStatus();
      final clearing = provider.clearStoredContent();
      // 伺服器仍可能把已經送出的請求完成。
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 100), () {
          if (!hold.isCompleted) hold.complete();
        }),
      );
      final result = await clearing;
      final after = await BookChapterFiles.sizeOf(book);
      final onAir = service.activeTaskUrls.contains(book.bookUrl);
      if (!hold.isCompleted) hold.complete();
      await waitUntil(
        () => !service.isScheduling && service.activeTaskUrls.isEmpty,
        '完成佇列',
      );
      final stored = await BookChapterFiles.downloaded(book);
      expect(onAir, isFalse);
      expect(stored, isEmpty);
      expect(await db.downloadDao.getAll(), isEmpty);
      expect(service.tasks, isEmpty);
      expect(result.success, true);
      expect(after, 0);
    } finally {
      if (!hold.isCompleted) hold.complete();
      provider.dispose();
      await srv.close(force: true);
      await db.close();
      await getIt.reset();
      await temp.delete(recursive: true);
    }
  });
}
