import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/core/storage/book_cover_storage_service.dart';
import 'package:night_reader/core/taxonomy/ai_book_classification.dart';
import 'package:night_reader/core/taxonomy/ai_book_status_inference.dart';
import 'package:night_reader/core/taxonomy/book_metadata_service.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';

BookTaxonomy _taxonomy() => BookTaxonomy.fromJson({
  'version': 1,
  'categories': [
    {
      'id': 'xuanhuan',
      'parentId': null,
      'name': '玄幻',
      'aliases': const ['玄幻'],
      'mediaType': 'novel',
      'sort': 10,
    },
    {
      'id': 'xuanhuan.dongfang',
      'parentId': 'xuanhuan',
      'name': '东方玄幻',
      'aliases': const ['东方玄幻', '東方玄幻'],
      'mediaType': 'novel',
      'sort': 10,
    },
    {
      'id': 'dushi',
      'parentId': null,
      'name': '都市',
      'aliases': const ['都市'],
      'mediaType': 'novel',
      'sort': 20,
    },
  ],
  'tags': [
    {
      'id': 'tag.xitong',
      'name': '系统',
      'aliases': const ['系统', '系統'],
      'categoryId': null,
      'sort': 10,
    },
  ],
});

Book _book(String url, {bool local = false, String? name, String? kind}) =>
    Book(
      bookUrl: url,
      origin: local ? 'loc_book' : 'https://src.example',
      originName: '测试源',
      name: name ?? '无题',
      author: '作者',
      kind: kind,
      type: 0,
      isInBookshelf: true,
      wordCountInt: local ? 100 : null,
      metadataEnrichedAt: local ? 1 : null,
    );

void main() {
  late AppDatabase db;
  late BookDao bookDao;
  late BookClassificationDao classificationDao;
  late BookTaxonomy taxonomy;
  late BookMetadataService service;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    classificationDao = BookClassificationDao(db);
    taxonomy = _taxonomy();
    service = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
    );
  });

  tearDown(() async {
    await db.close();
  });

  test(
    'rule/metadata classify persists source, confidence and taxonomy version',
    () async {
      final book = _book('https://a.example/1', kind: '玄幻,东方玄幻,系统');
      await bookDao.upsert(book);
      final saved = await service.classifyAndSave(book);
      expect(saved, isNotNull);
      expect(saved!.categoryId, '玄幻/东方玄幻');
      expect(saved.source, ClassificationSource.metadata);
      expect(saved.confidence, greaterThan(0.9));
      expect(saved.taxonomyVersion, 1);
      expect(saved.tags, ['系统']);
      expect(saved.locked, isFalse);
      final stored = await classificationDao.getByKey(book.bookUrl);
      expect(stored!.categoryId, '玄幻/东方玄幻');
    },
  );

  test(
    'manual classification and status lock against later automatic writes',
    () async {
      final book = _book('https://a.example/2', kind: '都市');
      await bookDao.upsert(book);
      final manual = await service.saveUserClassification(
        book,
        categoryId: '玄幻/东方玄幻',
        tags: const ['系统'],
      );
      expect(manual!.source, ClassificationSource.user);
      expect(manual.locked, isTrue);

      // Later metadata/rule classification must not overwrite the user's pick.
      final blocked = await service.classifyAndSave(
        book.copyWith(kind: '都市'),
        force: true,
      );
      expect(blocked!.categoryId, '玄幻/东方玄幻');
      expect(blocked.source, ClassificationSource.user);
      expect(blocked.locked, isTrue);

      // PC metadata is also lower priority than an explicit user lock.
      final pc = await service.savePcClassification(
        bookKey: book.bookUrl,
        categoryId: '都市',
        tags: const ['系统'],
        confidence: 0.99,
      );
      expect(pc!.categoryId, '玄幻/东方玄幻');
      expect(pc.source, ClassificationSource.user);

      expect(await service.setShelfStatus(book, ShelfStatus.completed), isTrue);
      var row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.shelfStatus, 'completed');
      expect(row.shelfStatusValue, ShelfStatus.completed);
      expect(row.shelfStatusLocked, isTrue);

      // Enrichment/AI must not overwrite locked status or classification.
      final result = await service.enrichShelfBooks([row], allowAi: false);
      expect(result.changed, isFalse);
      row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.shelfStatus, 'completed');
      expect(row.shelfStatusLocked, isTrue);
      expect(
        (await classificationDao.getByKey(book.bookUrl))!.categoryId,
        '玄幻/东方玄幻',
      );
    },
  );

  test('PC metadata beats rule when not locked', () async {
    final book = _book('https://a.example/3', kind: '都市');
    await bookDao.upsert(book);
    await service.classifyAndSave(book);
    expect(
      (await classificationDao.getByKey(book.bookUrl))!.source,
      ClassificationSource.metadata,
    );
    final saved = await service.savePcClassification(
      bookKey: book.bookUrl,
      categoryId: '玄幻/东方玄幻',
      tags: const ['系统'],
      confidence: 0.95,
    );
    expect(saved!.source, ClassificationSource.pc);
    expect(saved.categoryId, '玄幻/东方玄幻');
    // Rule classification can no longer downgrade PC metadata.
    final after = await service.classifyAndSave(book, force: true);
    expect(after!.source, ClassificationSource.pc);
    expect(after.categoryId, '玄幻/东方玄幻');
  });

  test('network enrichment fills missing intro/kind/wordCount, classifies and caches', () async {
    await BookSourceDao(db).upsert(
      BookSource(
        bookSourceUrl: 'https://src.example',
        bookSourceName: '测试源',
        enabled: true,
      ),
    );
    final book = _book('https://a.example/4');
    await bookDao.upsert(book);
    final fakeSource = _FakeSourceService(
      (source, input) async => Book(
        bookUrl: input.bookUrl,
        origin: input.origin,
        name: input.name,
        intro: '一个东方玄幻故事',
        kind: '玄幻,东方玄幻',
        wordCount: '1.2万字',
      ),
    );
    final rich = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      sourceDao: BookSourceDao(db),
      sourceService: fakeSource,
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
    );
    final result = await rich.enrichShelfBooks([book], allowAi: false);
    expect(result.metadataFetched, 1);
    expect(result.classified, 1);
    expect(result.changed, isTrue);
    expect(fakeSource.calls, 1);

    final row = await bookDao.getByUrl(book.bookUrl);
    expect(row!.intro, '一个东方玄幻故事');
    expect(row.kind, '玄幻,东方玄幻');
    expect(row.wordCountInt, 12000);
    expect(row.wordCount, '1.2万字');
    expect(row.metadataEnrichedAt, 1000000);
    expect(row.shelfStatusValue, ShelfStatus.unknown);
    final classification = await classificationDao.getByKey(book.bookUrl);
    expect(classification!.categoryId, '玄幻/东方玄幻');
    expect(classification.source, ClassificationSource.metadata);

    // Second run within TTL neither hits the source nor reclassifies.
    final second = await rich.enrichShelfBooks([row], allowAi: false);
    expect(second.changed, isFalse);
    expect(second.metadataFetched, 0);
    expect(fakeSource.calls, 1);
  });

  test('background enrichment respects limit, concurrency cap and timeout', () async {
    final books = [
      for (var i = 0; i < 5; i++) _book('https://a.example/slow-$i'),
    ];
    for (final book in books) {
      await bookDao.upsert(book);
    }
    var active = 0;
    var maxActive = 0;
    var calls = 0;
    final slow = _FakeSourceService((source, input) async {
      calls++;
      active++;
      if (active > maxActive) maxActive = active;
      await Future<void>.delayed(const Duration(milliseconds: 30));
      active--;
      return input.copyWith(intro: '简介', kind: '玄幻');
    });
    final source = BookSource(
      bookSourceUrl: 'https://src.example',
      bookSourceName: '测试源',
      enabled: true,
    );
    await BookSourceDao(db).upsert(source);
    final limited = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      sourceDao: BookSourceDao(db),
      sourceService: slow,
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
    );
    final result = await limited.enrichShelfBooks(
      books,
      limit: 4,
      concurrency: 2,
      allowAi: false,
    );
    expect(calls, 4);
    expect(maxActive, lessThanOrEqualTo(2));
    expect(result.changed, isTrue);

    // Timeout does not throw and marks the attempt so we do not hammer forever.
    final timeoutBook = _book('https://a.example/timeout');
    await bookDao.upsert(timeoutBook);
    final hanging = _FakeSourceService((source, input) async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      return input.copyWith(intro: '太慢', kind: '玄幻');
    });
    final timed = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      sourceDao: BookSourceDao(db),
      sourceService: hanging,
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(2000000),
    );
    final timeoutResult = await timed.enrichShelfBooks(
      [timeoutBook],
      fetchTimeout: const Duration(milliseconds: 20),
      allowAi: false,
    );
    expect(timeoutResult.metadataFetched, 0);
    final row = await bookDao.getByUrl(timeoutBook.bookUrl);
    expect(row!.metadataEnrichedAt, 2000000);
  });

  test(
    'local book with missing classification gets rule classification',
    () async {
      final book = _book(
        'local:///books/demo.txt',
        local: true,
        name: '我在都市当神医',
      );
      await bookDao.upsert(book);
      final result = await service.enrichShelfBooks([book], allowAi: false);
      expect(result.changed, isTrue);
      final classification = await classificationDao.getByKey(book.bookUrl);
      expect(classification, isNotNull);
      expect(classification!.source, ClassificationSource.rule);
    },
  );

  test(
    'AI classification writes ai source with confidence when enabled',
    () async {
      final book = _book('https://a.example/ai');
      await bookDao.upsert(book);
      final fakeAi = DefaultAiBookClassifier(
        settings: _FakeAiSettings(),
        classificationSettings: const _FakeSwitch(true),
        clientFactory: (service) => _FakeAiClient(
          service,
          '[{"bookKey":"https://a.example/ai","categoryId":"玄幻/东方玄幻","tags":["系统"],"confidence":0.86}]',
        ),
      );
      final aiService = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        taxonomyLoader: () async => taxonomy,
        aiClassifier: fakeAi,
        clock: () => DateTime.fromMillisecondsSinceEpoch(3000000),
      );
      final result = await aiService.enrichShelfBooks([book]);
      expect(result.aiClassified, 1);
      final stored = await classificationDao.getByKey(book.bookUrl);
      expect(stored!.source, ClassificationSource.ai);
      expect(stored.categoryId, '玄幻/东方玄幻');
      expect(stored.tags, ['系统']);
      expect(stored.confidence, 0.86);
      expect(stored.taxonomyVersion, 1);
    },
  );

  test(
    'enrichment fetches cover, saves it with retry/backoff and infers status',
    () async {
      await BookSourceDao(db).upsert(
        BookSource(
          bookSourceUrl: 'https://src.example',
          bookSourceName: '测试源',
          enabled: true,
        ),
      );
      final book = _book('https://a.example/cover');
      await bookDao.upsert(book);
      var sourceCalls = 0;
      final fakeSource = _FakeSourceService((source, input) async {
        sourceCalls++;
        return Book(
          bookUrl: input.bookUrl,
          origin: input.origin,
          name: input.name,
          intro: '一个东方玄幻故事',
          kind: '玄幻,东方玄幻,连载中',
          wordCount: '1.2万字',
          latestChapterTitle: '第200章 大结局',
          coverUrl: 'https://cdn.example/cover.jpg',
        );
      });
      var coverCalls = 0;
      final fetched = <String>[];
      final coverStorage = BookCoverStorageService.forTesting(
        fetcher: (url, origin, {book}) async {
          coverCalls++;
          fetched.add(url);
          if (coverCalls < 3) throw StateError('temporary');
          return Uint8List.fromList([1, 2, 3]);
        },
      );
      final rich = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        sourceDao: BookSourceDao(db),
        sourceService: fakeSource,
        coverStorage: coverStorage,
        taxonomyLoader: () async => taxonomy,
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
        retryAttempts: 3,
        retryDelay: const Duration(milliseconds: 1),
      );
      final result = await rich.enrichShelfBooks([book], allowAi: false);
      expect(sourceCalls, 1);
      expect(coverCalls, 3);
      expect(fetched, everyElement('https://cdn.example/cover.jpg'));
      expect(result.metadataFetched, 1);
      expect(result.coversFetched, 1);
      expect(result.statusesInferred, 1);
      expect(result.changed, isTrue);

      final row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.coverUrl, 'https://cdn.example/cover.jpg');
      expect(row.coverLocalPath, isNotNull);
      expect(await File(row.coverLocalPath!).readAsBytes(), [1, 2, 3]);
      // Source detail kind says ongoing and beats the chapter-title keyword.
      expect(row.shelfStatusValue, ShelfStatus.ongoing);
      expect(row.intro, '一个东方玄幻故事');
      expect(row.wordCountInt, 12000);
      expect(row.latestChapterTitle, '第200章 大结局');
    },
  );

  test('cover falls back to detail HTML meta tag', () async {
    await BookSourceDao(db).upsert(
      BookSource(
        bookSourceUrl: 'https://src.example',
        bookSourceName: '测试源',
        enabled: true,
      ),
    );
    final book = _book('https://a.example/meta');
    await bookDao.upsert(book);
    final fakeSource = _FakeSourceService(
      (source, input) async =>
          Book(bookUrl: input.bookUrl, origin: input.origin, name: input.name)
            ..infoHtml =
                '<html><head><meta property="og:image" '
                'content="/images/book.jpg?x=1&amp;y=2"></head></html>',
    );
    final fetched = <String>[];
    final rich = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      sourceDao: BookSourceDao(db),
      sourceService: fakeSource,
      coverStorage: BookCoverStorageService.forTesting(
        fetcher: (url, origin, {book}) async {
          fetched.add(url);
          return Uint8List.fromList([4, 5]);
        },
      ),
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
      retryDelay: Duration.zero,
    );
    final result = await rich.enrichShelfBooks([book], allowAi: false);
    expect(result.coversFetched, 1);
    expect(fetched.single, 'https://a.example/images/book.jpg?x=1&y=2');
    final row = await bookDao.getByUrl(book.bookUrl);
    expect(row!.coverUrl, 'https://a.example/images/book.jpg?x=1&y=2');
    expect(row.coverLocalPath, isNotNull);
  });

  test(
    'detail fetch retries and TOC last chapter title resolves status',
    () async {
      await BookSourceDao(db).upsert(
        BookSource(
          bookSourceUrl: 'https://src.example',
          bookSourceName: '测试源',
          enabled: true,
        ),
      );
      final book = _book('https://a.example/toc');
      await bookDao.upsert(book);
      var detailCalls = 0;
      var tocCalls = 0;
      final fakeSource = _FakeSourceService(
        (source, input) async {
          detailCalls++;
          if (detailCalls == 1) throw StateError('temporary');
          return Book(
            bookUrl: input.bookUrl,
            origin: input.origin,
            name: input.name,
            kind: '玄幻',
            tocUrl: 'https://a.example/toc',
            intro: '简介',
            wordCount: '5000字',
          );
        },
        tocHandler: (source, input) async {
          tocCalls++;
          return [
            BookChapter(url: 'u1', title: '第1章 开始'),
            BookChapter(url: 'u2', title: '第99章 大结局'),
          ];
        },
      );
      final service = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        sourceDao: BookSourceDao(db),
        sourceService: fakeSource,
        taxonomyLoader: () async => taxonomy,
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
        retryAttempts: 3,
        retryDelay: Duration.zero,
      );
      final result = await service.enrichShelfBooks(
        [book],
        allowAi: false,
        onProgress: (_, _) {},
      );
      expect(detailCalls, 2);
      expect(tocCalls, 1);
      expect(result.metadataFetched, 1);
      expect(result.statusesInferred, 1);
      final row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.latestChapterTitle, '第99章 大结局');
      expect(row.shelfStatusValue, ShelfStatus.completed);
    },
  );

  test('backfill ignores recent cache once and reports progress', () async {
    await BookSourceDao(db).upsert(
      BookSource(
        bookSourceUrl: 'https://src.example',
        bookSourceName: '测试源',
        enabled: true,
      ),
    );
    final book = _book('https://a.example/backfill')
        .copyWith(metadataEnrichedAt: 1000000);
    await bookDao.upsert(book);
    final fakeSource = _FakeSourceService(
      (source, input) async => input.copyWith(
        intro: '补全简介',
        kind: '都市,完結',
        coverUrl: 'https://cdn.example/backfill.jpg',
      ),
    );
    final service = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      sourceDao: BookSourceDao(db),
      sourceService: fakeSource,
      coverStorage: BookCoverStorageService.forTesting(
        fetcher: (url, origin, {book}) async => Uint8List.fromList([7]),
      ),
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
      retryDelay: Duration.zero,
    );
    final skipped = await service.enrichShelfBooks([book], allowAi: false);
    expect(skipped.metadataFetched, 0);
    expect(fakeSource.calls, 0);

    final progress = <(int, int)>[];
    final backfilled = await service.enrichShelfBooks(
      [book],
      allowAi: false,
      ignoreRecentCache: true,
      onProgress: (done, total) => progress.add((done, total)),
    );
    expect(fakeSource.calls, 1);
    expect(backfilled.changed, isTrue);
    expect(progress.first, (0, 1));
    expect(progress.last, (1, 1));
    final row = await bookDao.getByUrl(book.bookUrl);
    expect(row!.shelfStatusValue, ShelfStatus.completed);
    expect(row.coverLocalPath, isNotNull);
  });

  test(
    'AI status inference is optional and validates before writing',
    () async {
      final book = _book('https://a.example/ai-status');
      await bookDao.upsert(book);
      final ai = DefaultAiBookStatusInferencer(
        settings: _FakeAiSettings(),
        enabledCheck: () async => true,
        clientFactory: (service) => _FakeAiClient(
          service,
          '[{"bookKey":"https://a.example/ai-status","status":"ongoing"}]',
        ),
        timeout: const Duration(seconds: 1),
      );
      final aiService = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        taxonomyLoader: () async => taxonomy,
        aiStatusInferencer: ai,
        clock: () => DateTime.fromMillisecondsSinceEpoch(3000000),
      );
      final result = await aiService.enrichShelfBooks([book]);
      expect(result.aiStatusesInferred, 1);
      final row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.shelfStatusValue, ShelfStatus.ongoing);
    },
  );

  test(
    'batch category keeps existing tags and locks against automatic writes',
    () async {
      final first = _book('https://a.example/batch-1', kind: '都市');
      final second = _book('https://a.example/batch-2');
      await bookDao.upsertAll([first, second]);
      await service.saveUserClassification(
        first,
        categoryId: '都市',
        tags: const ['系统'],
      );

      final saved = await service.setCategoryForBooks([
        first,
        second,
      ], '玄幻/东方玄幻');
      expect(saved, hasLength(2));
      expect(saved[first.bookKey]!.categoryId, '玄幻/东方玄幻');
      expect(saved[first.bookKey]!.tags, ['系统']);
      expect(saved[first.bookKey]!.source, ClassificationSource.user);
      expect(saved[first.bookKey]!.locked, isTrue);
      expect(saved[second.bookKey]!.categoryId, '玄幻/东方玄幻');
      expect(saved[second.bookKey]!.tags, isEmpty);

      final after = await service.classifyAndSave(
        second.copyWith(kind: '都市'),
        force: true,
      );
      expect(after!.categoryId, '玄幻/东方玄幻');
      expect(after.source, ClassificationSource.user);

      final cleared = await service.setCategoryForBooks([first], null);
      expect(cleared[first.bookKey]!.categoryId, isNull);
      expect(cleared[first.bookKey]!.tags, ['系统']);
      expect(cleared[first.bookKey]!.locked, isTrue);
    },
  );

  test('batch status uses one write and locks selected books only', () async {
    final books = [
      for (var i = 0; i < 60; i++) _book('https://a.example/status-$i'),
    ];
    final untouched = _book('https://a.example/untouched');
    await bookDao.upsertAll([...books, untouched]);

    final updated = await service.setShelfStatusForBooks(
      books,
      ShelfStatus.completed,
    );
    expect(updated, hasLength(60));
    final row = await bookDao.getByUrl('https://a.example/status-30');
    expect(row!.shelfStatusValue, ShelfStatus.completed);
    expect(row.shelfStatusLocked, isTrue);
    final other = await bookDao.getByUrl(untouched.bookUrl);
    expect(other!.shelfStatusValue, ShelfStatus.unknown);
    expect(other.shelfStatusLocked, isFalse);

    // Automatic enrichment must not overwrite a locked batch status.
    final enrich = await service.enrichShelfBooks([row], allowAi: false);
    expect(enrich.changed, isFalse);
    expect(
      (await bookDao.getByUrl(row.bookUrl))!.shelfStatusValue,
      ShelfStatus.completed,
    );
  });

  test('background enrichment skips network when wifi-only disallows it '
      'but still infers local status', () async {
    await BookSourceDao(db).upsert(
      BookSource(
        bookSourceUrl: 'https://src.example',
        bookSourceName: '测试源',
        enabled: true,
      ),
    );
    final remote = _book('https://a.example/no-network');
    final local = _book(
      'local:///books/finished.txt',
      local: true,
      name: '大結局',
    );
    await bookDao.upsertAll([remote, local]);
    final fakeSource = _FakeSourceService(
      (source, input) async => input.copyWith(intro: '简介', kind: '玄幻'),
    );
    final gated = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      sourceDao: BookSourceDao(db),
      sourceService: fakeSource,
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
    );
    final result = await gated.enrichShelfBooks(
      [remote, local],
      allowAi: false,
      networkAllowed: () async => false,
    );
    expect(fakeSource.calls, 0);
    expect(result.metadataFetched, 0);
    final remoteRow = await bookDao.getByUrl(remote.bookUrl);
    expect(remoteRow!.metadataEnrichedAt, isNull);
    expect(remoteRow.intro, isNull);
    final localRow = await bookDao.getByUrl(local.bookUrl);
    expect(localRow!.shelfStatusValue, ShelfStatus.completed);
    expect(localRow.shelfStatusLocked, isFalse);
  });

  test(
    'healthy source still falls back to title keywords for status',
    () async {
      await BookSourceDao(db).upsert(
        BookSource(
          bookSourceUrl: 'https://src.example',
          bookSourceName: '测试源',
          enabled: true,
        ),
      );
      final book = _book('https://a.example/blurb-status', name: '江湖大結局');
      await bookDao.upsert(book);
      final fakeSource = _FakeSourceService(
        (source, input) async => input.copyWith(intro: '一个故事', kind: '武侠'),
      );
      final rich = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        sourceDao: BookSourceDao(db),
        sourceService: fakeSource,
        taxonomyLoader: () async => taxonomy,
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
      );
      final result = await rich.enrichShelfBooks([book], allowAi: false);
      expect(fakeSource.calls, 1);
      expect(result.statusesInferred, 1);
      final row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.shelfStatusValue, ShelfStatus.completed);
    },
  );

  test(
    'stale automatic status does not overwrite a user lock set mid-flight',
    () async {
      await BookSourceDao(db).upsert(
        BookSource(
          bookSourceUrl: 'https://src.example',
          bookSourceName: '测试源',
          enabled: true,
        ),
      );
      final book = _book('https://a.example/race');
      await bookDao.upsert(book);
      final started = Completer<void>();
      final release = Completer<void>();
      final fakeSource = _FakeSourceService((source, input) async {
        started.complete();
        await release.future;
        return input.copyWith(kind: '連載中');
      });
      final rich = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        sourceDao: BookSourceDao(db),
        sourceService: fakeSource,
        taxonomyLoader: () async => taxonomy,
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
      );
      final enrichment = rich.enrichShelfBooks([book], allowAi: false);
      await started.future;
      expect(await rich.setShelfStatus(book, ShelfStatus.hiatus), isTrue);
      release.complete();
      await enrichment;
      final row = await bookDao.getByUrl(book.bookUrl);
      expect(row!.shelfStatusValue, ShelfStatus.hiatus);
      expect(row.shelfStatusLocked, isTrue);
    },
  );

  test('local book computes missing word count and status from file', () async {
    final dir = await Directory.systemTemp.createTemp('night-reader-local-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/大結局.txt');
    await file.writeAsString(
      '第一章 開始\n${'這是一段測試內容。' * 200}\n第二章 結束\n${'更多內容。' * 200}\n',
    );
    final local = Book(
      bookUrl: 'local://${file.path}',
      origin: BookType.localOrigin,
      originName: '大結局.txt',
      name: '大結局',
      type: BookType.local | BookType.text,
      isInBookshelf: true,
    );
    await bookDao.upsert(local);
    final result = await service.enrichShelfBooks(
      [local],
      allowAi: false,
      networkAllowed: () async => false,
    );
    expect(result.statusesInferred, 1);
    final row = await bookDao.getByUrl(local.bookUrl);
    expect(row!.wordCountInt, greaterThan(0));
    expect(row.wordCount, isNotNull);
    expect(row.shelfStatusValue, ShelfStatus.completed);
    expect(row.shelfStatusLocked, isFalse);
  });

  test(
    'recent enriched book without local cover does not retry cover download',
    () async {
      final book = _book('https://a.example/cover-cache')
          .copyWith(coverUrl: 'https://img.example/cover.jpg');
      await bookDao.upsert(book);
      final cached = BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        sourceDao: BookSourceDao(db),
        taxonomyLoader: () async => BookTaxonomy.fromJson({
          'version': 1,
          'categories': const [],
          'tags': const [],
        }),
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
      );
      final row = (await bookDao.getByUrl(book.bookUrl))!
          .copyWith(metadataEnrichedAt: 1000000);
      await bookDao.updateShelfMetadata(
        book.bookUrl,
        metadataEnrichedAt: 1000000,
      );
      final result = await cached.enrichShelfBooks([row], allowAi: false);
      expect(result.attempted, 0);
      expect(result.coversFetched, 0);
    },
  );
}

class _FakeSourceService extends BookSourceService {
  _FakeSourceService(this.handler, {this.tocHandler});

  final Future<Book> Function(BookSource source, Book book) handler;
  final Future<List<BookChapter>> Function(BookSource source, Book book)?
  tocHandler;
  int calls = 0;
  int tocCalls = 0;

  @override
  Future<Book> getBookInfo(
    BookSource source,
    Book book, {
    CancelToken? cancelToken,
  }) {
    calls++;
    return handler(source, book);
  }

  @override
  Future<List<BookChapter>> getChapterList(
    BookSource source,
    Book book, {
    int? chapterLimit,
    int? pageConcurrency,
    CancelToken? cancelToken,
    bool requireComplete = false,
  }) {
    tocCalls++;
    return tocHandler?.call(source, book) ?? Future.value(const []);
  }
}

class _FakeSwitch implements BookClassificationSettingsLike {
  const _FakeSwitch(this.value);

  final bool value;

  @override
  Future<bool> enabled() async => value;
}

class _FakeAiSettings extends AiRepairSettings {
  @override
  Future<AiService> service() async =>
      (baseUrl: 'https://ai.example/v1', apiKey: 'k', model: 'm', effort: '');
}

class _FakeAiClient extends AiChatClient {
  _FakeAiClient(super.service, this.reply);

  final String reply;

  @override
  Future<AiReply> complete(
    List<AiMessage> messages, {
    List<AiTool> tools = const [],
    CancelToken? cancelToken,
    AiCallLimits? limits,
  }) async => AiReply(content: reply);
}
