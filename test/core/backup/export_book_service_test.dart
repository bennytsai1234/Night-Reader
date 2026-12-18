import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/export_book_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/engine/source_isolate/isolate_channel.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/local_book/txt_parser.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/storage/book_illustration_storage.dart';

/// 正文抓得到，裡面的圖連不上（每張都還沒抓到、也還不能確定抓不到）。
class _ImagesDown extends BookSourceService {
  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async => '前文\n<img src="https://i.example/1.png">\n後文';

  @override
  Future<int> fetchIllustrations(
    BookSource source,
    Book book,
    String content, {
    required String dir,
    bool retryMissing = true,
    bool externalContent = false,
    CancelToken? cancelToken,
  }) async => 1;
}

/// 補抓正文一律失敗（書源規則出錯這類不是連不上網站的錯誤）。
class _FetchFails extends BookSourceService {
  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) async => throw StateError('補抓失敗');
}

/// 每一章照 [fetch] 回；記下補抓了哪幾章與各自的下一章網址。
class _Scripted extends BookSourceService {
  _Scripted(this.fetch);

  final Future<String> Function(BookChapter chapter) fetch;
  final requested = <String>[];
  final nextUrls = <String?>[];

  @override
  Future<String> getContent(
    BookSource source,
    Book book,
    BookChapter chapter, {
    String? nextChapterUrl,
    int? pageConcurrency,
    CancelToken? cancelToken,
  }) {
    requested.add(chapter.url);
    nextUrls.add(nextChapterUrl);
    return fetch(chapter);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late Directory root;
  const origin = 'https://export.example';
  const url = '$origin/book/1';
  final shared = <Object?>[];

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ReaderChapterContentDao>(ReaderChapterContentDao(db));
    root = await Directory.systemTemp.createTemp('export_book');
    AppStoragePaths.useRoots((
      documents: root.path,
      support: root.path,
      temporary: root.path,
    ));
    shared.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/share'),
          (call) async {
            shared.add(call.arguments);
            return 'dev.fluttercommunity.plus/share/unavailable';
          },
        );
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
    await root.delete(recursive: true);
  });

  Future<({String title, String text})> present(
    BookChapter chapter,
    String raw,
  ) async => (title: chapter.title, text: raw);

  Future<List<File>> partFilesInExports() async {
    final dir = await AppStoragePaths.shareExportDir();
    if (!await dir.exists()) return const [];
    return [
      await for (final entity in dir.list())
        if (entity is File && entity.path.endsWith('.part')) entity,
    ];
  }

  // 補抓並匯出時，那一章的插圖暫時連不上：留記號給書架自動下載之後補。
  test('pictures that could not be fetched while exporting are left for the '
      'shelf download', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '有圖',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '圖', 'bookSourceUrl': origin}),
    );
    await ChapterDao(db).insertChapters([
      BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
    ]);

    await ExportBookService(sourceService: _ImagesDown())
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(shared, hasLength(1));
    expect(await BookIllustrationStorage.isUnfetched(book), isTrue);
  });

  // 多章含分卷、分卷有卷首的字：整份匯出要和串好再寫的結果一字不差
  // （UTF-8、書名與作者、卷名與章名前後的換行）。
  test('a local book with a volume that has its own text exports exactly the '
      'same text', () async {
    final file = File('${root.path}/卷.txt');
    const volume = '第一卷\n卷首語。\n';
    const first = '第一章\n正文。\n';
    const second = '第二章\n結尾。\n';
    await file.writeAsString('$volume$first$second');
    final book = Book(
      bookUrl: 'local://${file.path}',
      origin: 'local',
      name: '卷',
      author: '夜讀作者',
      isInBookshelf: true,
      charset: 'utf-8',
    );
    final volumeBytes = utf8.encode(volume).length;
    final firstEnd = volumeBytes + utf8.encode(first).length;
    final chapters = [
      BookChapter(
        url: '${book.bookUrl}#0',
        title: '第一卷',
        bookUrl: book.bookUrl,
        index: 0,
        start: 0,
        end: volumeBytes,
        isVolume: true,
      ),
      BookChapter(
        url: '${book.bookUrl}#1',
        title: '第一章',
        bookUrl: book.bookUrl,
        index: 1,
        start: volumeBytes,
        end: firstEnd,
      ),
      BookChapter(
        url: '${book.bookUrl}#2',
        title: '第二章',
        bookUrl: book.bookUrl,
        index: 2,
        start: firstEnd,
        end: await file.length(),
      ),
    ];
    await ChapterDao(db).insertChapters(chapters);
    // 這份目錄記成照現在的分章規則切的，匯出前不重新分章。
    writeChapterRanges(
      await LocalBookService.txtChaptersPath(book),
      TxtParser.tocVersion,
      [
        for (final c in chapters)
          (title: c.title, start: c.start!, end: c.end!, isVolume: c.isVolume),
      ],
    );

    await ExportBookService().exportToTxt(
      book,
      present: (chapter, raw) async => (
        title: chapter.title,
        // 真流程會拿掉正文開頭重複的章名與首尾空白。
        text: raw.split('\n').skip(1).join('\n').trim(),
      ),
    );
    // Windows 上開著的原檔刪不掉。
    await LocalBookService().closeOpenFile();

    final exported = await (await AppStoragePaths.shareExportFile('卷.txt'))
        .readAsString();
    expect(
      exported,
      '卷\n'
      '作者：夜讀作者\n'
      '---\n'
      '\n第一卷\n\n'
      '卷首語。\n'
      '\n第一章\n\n'
      '正文。\n'
      '\n第二章\n\n'
      '結尾。\n',
    );
  });

  /// 先存好第 [index] 章的正文（快取）。
  Future<void> cache(BookChapter chapter, String text) =>
      ReaderChapterContentDao(db).fillContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: origin,
          bookUrl: url,
          chapterUrl: chapter.url,
        ),
        origin: origin,
        bookUrl: url,
        chapterUrl: chapter.url,
        chapterIndex: chapter.index,
        content: text,
        updatedAt: 1,
      );

  test('only readable remote volumes export cached text and count', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '網路分卷',
      author: '作者',
      isInBookshelf: true,
    );
    final chapters = [
      BookChapter(
        url: '$url/0',
        title: '第一卷',
        bookUrl: url,
        index: 0,
        isVolume: true,
      ),
      BookChapter(
        url: '$url/1',
        title: '未購買',
        bookUrl: url,
        index: 1,
        isVolume: true,
        isVip: true,
      ),
      BookChapter(
        url: '第二卷2',
        title: '第二卷',
        bookUrl: url,
        index: 2,
        isVolume: true,
      ),
      BookChapter(url: '$url/3', title: '第一章', bookUrl: url, index: 3),
    ];
    await ChapterDao(db).insertChapters(chapters);
    await cache(chapters[0], '卷首語');
    await cache(chapters[1], '付費內容');
    await cache(chapters[2], '假卷名不應帶出正文');
    await cache(chapters[3], '正文');

    final result = await ExportBookService().exportToTxt(
      book,
      present: present,
    );
    final file = await AppStoragePaths.shareExportFile('網路分卷.txt');
    expect(
      await file.readAsString(),
      '網路分卷\n作者：作者\n---\n'
      '\n第一卷\n\n卷首語\n'
      '\n第二卷\n\n'
      '\n第一章\n\n正文\n',
    );
    expect(result.exportedChapters, 2);
    expect(result.missingChapters, 0);
  });

  // 補抓不到的章略過，抓得到或已快取的照樣匯出，回報缺幾章。
  test(
    'chapters that fail to fetch are skipped and counted as missing',
    () async {
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '缺章',
        isInBookshelf: true,
      );
      await BookSourceDao(db).upsert(
        BookSource.fromJson({'bookSourceName': '缺章', 'bookSourceUrl': origin}),
      );
      final chapters = [
        BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
        BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
        BookChapter(url: '$url/2', title: '三', bookUrl: url, index: 2),
      ];
      await ChapterDao(db).insertChapters(chapters);
      await cache(chapters[0], '甲');
      await cache(chapters[2], '丙');

      final result = await ExportBookService(sourceService: _FetchFails())
          .exportToTxt(book, present: present, fetchMissingRemote: true);

      expect(result.exportedChapters, 2);
      expect(result.missingChapters, 1);
      final file = await AppStoragePaths.shareExportFile('缺章.txt');
      expect(await file.readAsString(), '缺章\n作者：\n---\n\n一\n\n甲\n\n三\n\n丙\n');
      expect(await partFilesInExports(), isEmpty);
      expect(shared, hasLength(1));
    },
  );

  // 中間一章抓不到不停：後面的照樣補抓、存進快取，只缺那一章。
  test('a failed chapter does not stop fetching the later ones', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '續抓',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '續抓', 'bookSourceUrl': origin}),
    );
    final chapters = [
      BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
      BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
      BookChapter(url: '$url/2', title: '三', bookUrl: url, index: 2),
    ];
    await ChapterDao(db).insertChapters(chapters);
    await cache(chapters[0], '甲');
    final service = _Scripted(
      (chapter) async => chapter.index == 1 ? throw StateError('書源規則出錯') : '丙',
    );

    final result = await ExportBookService(sourceService: service)
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(service.requested, ['$url/1', '$url/2']);
    expect(result.exportedChapters, 2);
    expect(result.missingChapters, 1);
    expect(
      await (await AppStoragePaths.shareExportFile('續抓.txt')).readAsString(),
      '續抓\n作者：\n---\n\n一\n\n甲\n\n三\n\n丙\n',
    );
    expect(
      await ReaderChapterContentDao(db).getContent(
        contentKey: ReaderChapterContentDao.contentKey(
          origin: origin,
          bookUrl: url,
          chapterUrl: '$url/2',
        ),
      ),
      '丙',
    );
  });

  // 連續三次補抓失敗（錯誤認不出是連不上網站也一樣，例如背景瀏覽器載入逾
  // 時）：後面沒快取的章不再補抓、直接算缺；已快取的照樣匯出、建檔。
  test('three failed fetches in a row stop fetching the rest', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '連續失敗',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '連續失敗', 'bookSourceUrl': origin}),
    );
    final chapters = [
      for (var i = 0; i < 6; i++)
        BookChapter(url: '$url/$i', title: '第$i章', bookUrl: url, index: i),
    ];
    await ChapterDao(db).insertChapters(chapters);
    // 快取的章夾在失敗之間，不打斷連續失敗的計數。
    await cache(chapters[1], '乙');
    await cache(chapters[5], '己');
    final service = _Scripted((_) async => throw StateError('網頁載入逾時'));

    final result = await ExportBookService(sourceService: service)
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(service.requested, ['$url/0', '$url/2', '$url/3']);
    expect(result.exportedChapters, 2);
    expect(result.missingChapters, 4);
    expect(
      await (await AppStoragePaths.shareExportFile('連續失敗.txt')).readAsString(),
      '連續失敗\n作者：\n---\n\n第1章\n\n乙\n\n第5章\n\n己\n',
    );
    expect(shared, hasLength(1));
  });

  // 抓回空字、只有空白也算失敗；失敗期間書架自動下載存好的那章照樣匯
  // 出，但那次補抓照算失敗。
  test('empty fetches count as failures too', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '空字',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '空字', 'bookSourceUrl': origin}),
    );
    final chapters = [
      for (var i = 0; i < 4; i++)
        BookChapter(url: '$url/$i', title: '第$i章', bookUrl: url, index: i),
    ];
    await ChapterDao(db).insertChapters(chapters);
    final service = _Scripted((chapter) async {
      switch (chapter.index) {
        case 0:
          throw StateError('書源規則出錯');
        case 1:
          return '';
        case 2:
          await cache(chapter, '丙');
          return '  \n';
        default:
          return '丁';
      }
    });

    final result = await ExportBookService(sourceService: service)
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(service.requested, ['$url/0', '$url/1', '$url/2']);
    expect(result.exportedChapters, 1);
    expect(result.missingChapters, 3);
    expect(
      await (await AppStoragePaths.shareExportFile('空字.txt')).readAsString(),
      '空字\n作者：\n---\n\n第2章\n\n丙\n',
    );
  });

  // 失敗與成功交錯：每次抓到就重新算，不提早停。
  test('failures broken up by successful fetches keep fetching', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '交錯',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '交錯', 'bookSourceUrl': origin}),
    );
    final chapters = [
      for (var i = 0; i < 8; i++)
        BookChapter(url: '$url/$i', title: '第$i章', bookUrl: url, index: i),
    ];
    await ChapterDao(db).insertChapters(chapters);
    final service = _Scripted(
      (chapter) async => chapter.index % 3 == 2
          ? '正文${chapter.index}'
          : throw StateError('書源規則出錯'),
    );

    final result = await ExportBookService(sourceService: service)
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(service.requested, [for (var i = 0; i < 8; i++) '$url/$i']);
    expect(result.exportedChapters, 2);
    expect(result.missingChapters, 6);
  });

  // 連不上網站（離線、連線失敗、逾時）：後面沒快取的章不再補抓、直接算缺，
  // 不逐章等逾時；已快取的照樣匯出、建檔。
  for (final (name, offline) in [
    (
      'connection error',
      DioException(
        requestOptions: RequestOptions(path: '$url/0'),
        type: DioExceptionType.connectionError,
        error: const SocketException('Network is unreachable'),
      ),
    ),
    (
      'connection timeout',
      DioException(
        requestOptions: RequestOptions(path: '$url/0'),
        type: DioExceptionType.connectionTimeout,
      ),
    ),
    (
      'socket error of unknown kind',
      DioException(
        requestOptions: RequestOptions(path: '$url/0'),
        error: const SocketException('Connection reset by peer'),
      ),
    ),
    (
      'connection timeout as text from another isolate',
      const IsolateTaskError(
        'DioException [connection timeout]: The request connection took '
        'longer than 0:00:15.000000 and it was aborted.',
      ),
    ),
  ]) {
    test('a $name stops fetching the remaining chapters', () async {
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '連不上',
        isInBookshelf: true,
      );
      await BookSourceDao(db).upsert(
        BookSource.fromJson({'bookSourceName': '連不上', 'bookSourceUrl': origin}),
      );
      final chapters = [
        BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
        BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
        BookChapter(url: '$url/2', title: '三', bookUrl: url, index: 2),
        BookChapter(url: '$url/3', title: '四', bookUrl: url, index: 3),
      ];
      await ChapterDao(db).insertChapters(chapters);
      await cache(chapters[2], '丙');
      final service = _Scripted((_) async => throw offline);

      final result = await ExportBookService(sourceService: service)
          .exportToTxt(book, present: present, fetchMissingRemote: true);

      expect(service.requested, ['$url/0']);
      expect(result.exportedChapters, 1);
      expect(result.missingChapters, 3);
      expect(
        await (await AppStoragePaths.shareExportFile('連不上.txt')).readAsString(),
        '連不上\n作者：\n---\n\n三\n\n丙\n',
      );
      expect(shared, hasLength(1));
    });
  }

  // 一章的規則解析失敗、網址缺主機（網路錯誤包著認不出的原因）都不是連不
  // 上網站：只略過那一章，後面照樣補抓。
  for (final (name, broken) in [
    ('a parsing failure', ParsingException('正文規則解析失敗')),
    (
      'a chapter url without a host',
      DioException(
        requestOptions: RequestOptions(path: 'https:///chapter1'),
        error: const IsolateTaskError(
          'Invalid argument(s): No host specified in URI https:///chapter1',
        ),
      ),
    ),
  ]) {
    test('$name only skips that chapter', () async {
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '解析錯',
        isInBookshelf: true,
      );
      await BookSourceDao(db).upsert(
        BookSource.fromJson({'bookSourceName': '解析錯', 'bookSourceUrl': origin}),
      );
      final chapters = [
        BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
        BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
        BookChapter(url: '$url/2', title: '三', bookUrl: url, index: 2),
      ];
      await ChapterDao(db).insertChapters(chapters);
      final service = _Scripted(
        (chapter) async =>
            chapter.index == 0 ? throw broken : '正文${chapter.index}',
      );

      final result = await ExportBookService(sourceService: service)
          .exportToTxt(book, present: present, fetchMissingRemote: true);

      expect(service.requested, ['$url/0', '$url/1', '$url/2']);
      expect(result.exportedChapters, 2);
      expect(result.missingChapters, 1);
    });
  }

  // 免費、付費、免費：補抓第一章時下一章是付費那章，分頁停在它前面，不把
  // 付費頁接進第一章（ADR 0057）。
  test('fetching stops before an unbought paid chapter', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '夾付費',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '夾', 'bookSourceUrl': origin}),
    );
    await ChapterDao(db).insertChapters([
      BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
      BookChapter(
        url: '$url/1',
        title: '二',
        bookUrl: url,
        index: 1,
        isVip: true,
      ),
      BookChapter(url: '$url/2', title: '三', bookUrl: url, index: 2),
    ]);
    final service = _Scripted((chapter) async => '正文${chapter.index}');

    await ExportBookService(sourceService: service)
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(service.requested, ['$url/0', '$url/2']);
    expect(service.nextUrls, ['$url/1', null]);
  });

  // 快取只有空白：當成沒存，補抓到的字寫進檔案。
  test('a cached chapter with only whitespace is fetched again', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '空白',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '空白', 'bookSourceUrl': origin}),
    );
    final chapter = BookChapter(
      url: '$url/0',
      title: '一',
      bookUrl: url,
      index: 0,
    );
    await ChapterDao(db).insertChapters([chapter]);
    await cache(chapter, ' \u3000\n');

    final result = await ExportBookService(
      sourceService: _Scripted((_) async => '甲'),
    ).exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(result.missingChapters, 0);
    expect(
      await (await AppStoragePaths.shareExportFile('空白.txt')).readAsString(),
      '空白\n作者：\n---\n\n一\n\n甲\n',
    );
  });

  // 抓不到的期間書架自動下載已經存好這一章：匯出用存好的，不算缺。
  test(
    'a chapter stored by another job while fetching fails is exported',
    () async {
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '別人存了',
        isInBookshelf: true,
      );
      await BookSourceDao(db).upsert(
        BookSource.fromJson({'bookSourceName': '存', 'bookSourceUrl': origin}),
      );
      final chapter = BookChapter(
        url: '$url/0',
        title: '一',
        bookUrl: url,
        index: 0,
      );
      await ChapterDao(db).insertChapters([chapter]);

      final result = await ExportBookService(
        sourceService: _Scripted((chapter) async {
          await cache(chapter, '甲');
          throw StateError('書源規則出錯');
        }),
      ).exportToTxt(book, present: present, fetchMissingRemote: true);

      expect(result.exportedChapters, 1);
      expect(result.missingChapters, 0);
    },
  );

  // 整理完沒字的章（只有插圖、只有重複的章名）照樣寫章名、不算缺；整本
  // 都是這樣時沒有正文，不建檔案。
  test(
    'chapters with no text after presenting keep their title, not missing',
    () async {
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '只有圖',
        isInBookshelf: true,
      );
      final chapters = [
        BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
        BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
      ];
      await ChapterDao(db).insertChapters(chapters);
      await cache(chapters[0], '甲');
      await cache(chapters[1], '<img src="https://i.example/1.png">');
      Future<({String title, String text})> dropPictures(
        BookChapter chapter,
        String raw,
      ) async =>
          (title: chapter.title, text: raw.startsWith('<img') ? '' : raw);

      final result = await ExportBookService().exportToTxt(
        book,
        present: dropPictures,
      );

      expect(result.exportedChapters, 1);
      expect(result.missingChapters, 0);
      expect(
        await (await AppStoragePaths.shareExportFile('只有圖.txt')).readAsString(),
        '只有圖\n作者：\n---\n\n一\n\n甲\n\n二\n\n\n',
      );

      await ChapterDao(db).deleteByBook(url);
      await ChapterDao(db).insertChapters([chapters[1]]);
      shared.clear();
      final empty = await ExportBookService().exportToTxt(
        book,
        present: dropPictures,
      );
      expect(empty.created, isFalse);
      expect(empty.missingChapters, 0);
      expect(shared, isEmpty);
    },
  );

  // 書源刪了：已快取的照樣匯出，沒快取的算缺，不整個失敗。
  test('a deleted source still exports the cached chapters', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '源沒了',
      isInBookshelf: true,
    );
    final chapters = [
      BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
      BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
    ];
    await ChapterDao(db).insertChapters(chapters);
    await cache(chapters[0], '甲');

    final result = await ExportBookService(sourceService: _FetchFails())
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(result.exportedChapters, 1);
    expect(result.missingChapters, 1);
    expect(shared, hasLength(1));
  });

  // 一章都抓不到、也沒有快取：不建檔案、不留暫存檔、不分享，同名舊檔不動。
  test('nothing to export leaves no file and keeps the earlier one', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '舊檔',
      isInBookshelf: true,
    );
    await BookSourceDao(db).upsert(
      BookSource.fromJson({'bookSourceName': '舊檔', 'bookSourceUrl': origin}),
    );
    await ChapterDao(db).insertChapters([
      BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
      BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
    ]);
    final old = await AppStoragePaths.shareExportFile('舊檔.txt');
    await old.writeAsString('上次匯出的內容\n');

    final result = await ExportBookService(sourceService: _FetchFails())
        .exportToTxt(book, present: present, fetchMissingRemote: true);

    expect(result.created, isFalse);
    expect(result.missingChapters, 2);
    expect(await old.readAsString(), '上次匯出的內容\n');
    expect(await partFilesInExports(), isEmpty);
    expect(shared, isEmpty);
  });

  // 全是付費還沒買的章：沒有可匯出的，不建檔案，也不算缺。
  test('only unbought paid chapters exports nothing', () async {
    final book = Book(
      bookUrl: url,
      origin: origin,
      name: '全付費',
      isInBookshelf: true,
    );
    await ChapterDao(db).insertChapters([
      BookChapter(
        url: '$url/0',
        title: '一',
        bookUrl: url,
        index: 0,
        isVip: true,
      ),
    ]);

    final result = await ExportBookService().exportToTxt(
      book,
      present: present,
    );

    expect(result.created, isFalse);
    expect(result.missingChapters, 0);
    expect(
      await (await AppStoragePaths.shareExportFile('全付費.txt')).exists(),
      isFalse,
    );
    expect(shared, isEmpty);
  });

  // 整理正文時出錯（真的失敗）：正式檔名不建、暫存檔不留下、不分享，同名
  // 舊檔不動，例外照舊往上丟。
  test(
    'a failed export leaves no part behind and keeps the earlier file',
    () async {
      final book = Book(
        bookUrl: url,
        origin: origin,
        name: '中斷',
        isInBookshelf: true,
      );
      final chapters = [
        BookChapter(url: '$url/0', title: '一', bookUrl: url, index: 0),
        BookChapter(url: '$url/1', title: '二', bookUrl: url, index: 1),
      ];
      await ChapterDao(db).insertChapters(chapters);
      await cache(chapters[0], '甲');
      await cache(chapters[1], '乙');
      final old = await AppStoragePaths.shareExportFile('中斷.txt');
      await old.writeAsString('上次匯出的內容\n');

      await expectLater(
        ExportBookService().exportToTxt(
          book,
          present: (chapter, raw) async {
            if (chapter.index == 1) throw StateError('整理失敗');
            return present(chapter, raw);
          },
        ),
        throwsA(isA<StateError>()),
      );

      expect(await old.readAsString(), '上次匯出的內容\n');
      expect(await partFilesInExports(), isEmpty);
      expect(shared, isEmpty);
    },
  );

  // 本地書的原檔不在這台（例如匯入了別台的書架檔）：匯出要說失敗，不能把
  // 「檔案不存在」當成正文寫進檔案、還說建立好了。
  test('a local book whose original is missing fails to export instead of '
      'writing the error as text', () async {
    final missing = '${root.path}/gone/夜航.txt';
    final book = Book(
      bookUrl: 'local://$missing',
      origin: 'local',
      name: '夜航',
      isInBookshelf: true,
    );
    await ChapterDao(db).insertChapters([
      BookChapter(
        url: '${book.bookUrl}#0',
        title: '一',
        bookUrl: book.bookUrl,
        index: 0,
        start: 0,
        end: 10,
      ),
    ]);

    await expectLater(
      ExportBookService().exportToTxt(book, present: present),
      throwsA(isA<LocalBookContentException>()),
    );
    expect(shared, isEmpty);
    expect(
      await (await AppStoragePaths.shareExportFile('夜航.txt')).exists(),
      isFalse,
    );
    expect(await partFilesInExports(), isEmpty);
  });
}
