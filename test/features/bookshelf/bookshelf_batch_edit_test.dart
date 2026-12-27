import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/taxonomy/book_metadata_service.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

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
      'aliases': const ['东方玄幻'],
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
      'aliases': const ['系统'],
      'categoryId': null,
      'sort': 10,
    },
  ],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late BookDao bookDao;
  late BookClassificationDao classificationDao;
  late BookshelfProvider provider;

  Book book(String name) => Book(
    bookUrl: 'https://a.example/$name',
    origin: 'https://a.example',
    originName: '源',
    name: name,
    author: '作者',
    isInBookshelf: true,
  );

  Future<void> setUpShelf(List<Book> books) async {
    await GetIt.instance.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    bookDao = BookDao(db);
    classificationDao = BookClassificationDao(db);
    GetIt.instance
      ..registerSingleton<SharedPreferences>(
        await SharedPreferences.getInstance(),
      )
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookGroupDao>(BookGroupDao(db));
    await bookDao.upsertAll(books);
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
      metadataService: BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        taxonomyLoader: () async => _taxonomy(),
      ),
    );
    addTearDown(provider.dispose);
    await provider.loadBooks();
    await provider.metadataReady;
  }

  Future<void> pumpShelf(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: ChangeNotifierProvider<BookshelfProvider>.value(
          value: provider,
          child: const BookshelfPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('batch edit sets category and status, locks, and keeps existing tags', () async {
    await setUpShelf([book('甲'), book('乙'), book('丙')]);
    await classificationDao.upsert(
      const BookClassification(
        bookKey: 'https://a.example/甲',
        categoryId: '都市',
        tags: ['系统'],
        source: ClassificationSource.rule,
        taxonomyVersion: 1,
        updatedAt: 1,
      ),
    );
    await provider.loadBooks();
    await provider.metadataReady;

    final updated = await provider.batchEditShelfMetadata(
      ['https://a.example/甲', 'https://a.example/乙'],
      status: ShelfStatus.completed,
      updateCategory: true,
      categoryId: '玄幻/东方玄幻',
    );
    expect(updated, 2);

    final first = (await bookDao.getByUrl('https://a.example/甲'))!;
    final second = (await bookDao.getByUrl('https://a.example/乙'))!;
    final untouched = (await bookDao.getByUrl('https://a.example/丙'))!;
    expect(first.shelfStatusValue, ShelfStatus.completed);
    expect(first.shelfStatusLocked, isTrue);
    expect(second.shelfStatusValue, ShelfStatus.completed);
    expect(second.shelfStatusLocked, isTrue);
    expect(untouched.shelfStatusValue, ShelfStatus.unknown);
    expect(untouched.shelfStatusLocked, isFalse);

    final firstClass = (await classificationDao.getByKey(first.bookUrl))!;
    final secondClass = (await classificationDao.getByKey(second.bookUrl))!;
    expect(firstClass.categoryId, '玄幻/东方玄幻');
    expect(firstClass.tags, ['系统']);
    expect(firstClass.source, ClassificationSource.user);
    expect(firstClass.locked, isTrue);
    expect(secondClass.categoryId, '玄幻/东方玄幻');
    expect(secondClass.tags, isEmpty);
    expect(secondClass.locked, isTrue);
    expect(await classificationDao.getByKey(untouched.bookUrl), isNull);

    // In-memory cards reflect the batch result without a full reload.
    expect(
      provider.books.firstWhere((b) => b.name == '甲').shelfStatusLocked,
      isTrue,
    );
    expect(
      provider
          .classificationOf(provider.books.firstWhere((b) => b.name == '乙'))!
          .categoryId,
      '玄幻/东方玄幻',
    );

    // Explicitly choosing unknown also locks the user's choice.
    await provider.batchEditShelfMetadata([
      'https://a.example/甲',
    ], status: ShelfStatus.unknown);
    final unknown = (await bookDao.getByUrl('https://a.example/甲'))!;
    expect(unknown.shelfStatusValue, ShelfStatus.unknown);
    expect(unknown.shelfStatusLocked, isTrue);

    // Automatic classification/enrichment must not overwrite the locked values.
    final row = (await bookDao.getByUrl('https://a.example/甲'))!;
    await provider.metadataService.enrichShelfBooks(
      [row],
      allowAi: false,
      ignoreRecentCache: true,
    );
    final after = (await bookDao.getByUrl('https://a.example/甲'))!;
    expect(after.shelfStatusValue, ShelfStatus.unknown);
    expect(after.shelfStatusLocked, isTrue);
    final afterClass = (await classificationDao.getByKey(row.bookUrl))!;
    expect(afterClass.source, ClassificationSource.user);
    expect(afterClass.categoryId, '玄幻/东方玄幻');
    expect(afterClass.tags, ['系统']);
  });

  test('batch category can be cleared while keeping tags', () async {
    await setUpShelf([book('甲')]);
    await classificationDao.upsert(
      const BookClassification(
        bookKey: 'https://a.example/甲',
        categoryId: '都市',
        tags: ['系统'],
        source: ClassificationSource.user,
        locked: true,
        taxonomyVersion: 1,
        updatedAt: 1,
      ),
    );
    await provider.loadBooks();
    await provider.metadataReady;

    await provider.batchEditShelfMetadata([
      'https://a.example/甲',
    ], updateCategory: true);
    final stored = (await classificationDao.getByKey('https://a.example/甲'))!;
    expect(stored.categoryId, isNull);
    expect(stored.tags, ['系统']);
    expect(stored.locked, isTrue);
    expect(
      provider.classificationOf(provider.books.single)!.categoryId,
      isNull,
    );
  });

  test('batch edit stays efficient on a large shelf', () async {
    final books = [for (var i = 0; i < 200; i++) book('書$i')];
    await setUpShelf(books);
    final urls = [for (final item in books) item.bookUrl];

    final updated = await provider.batchEditShelfMetadata(
      urls,
      status: ShelfStatus.ongoing,
      updateCategory: true,
      categoryId: '玄幻',
    );
    expect(updated, 200);

    final rows = await bookDao.getInBookshelf();
    expect(rows, hasLength(200));
    expect(
      rows.every((row) => row.shelfStatusValue == ShelfStatus.ongoing),
      isTrue,
    );
    expect(rows.every((row) => row.shelfStatusLocked), isTrue);
    final stored = await classificationDao.getAll();
    expect(stored, hasLength(200));
    expect(
      stored.every((item) => item.categoryId == '玄幻' && item.locked),
      isTrue,
    );
    expect(
      provider.classifications.values.every((item) => item.categoryId == '玄幻'),
      isTrue,
    );
  });

  testWidgets('multi-select batch edit sheet writes category and status', (
    tester,
  ) async {
    await setUpShelf([book('甲'), book('乙'), book('丙')]);
    await classificationDao.upsert(
      const BookClassification(
        bookKey: 'https://a.example/甲',
        categoryId: '都市',
        tags: ['系统'],
        source: ClassificationSource.user,
        locked: true,
        taxonomyVersion: 1,
        updatedAt: 1,
      ),
    );
    await provider.loadBooks();
    await provider.metadataReady;
    await pumpShelf(tester);

    await tester.longPress(find.text('甲').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('選取'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('乙').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('分類與狀態'));
    await tester.pumpAndSettle();
    expect(find.text('書架分類'), findsOneWidget);

    await tester.tap(find.text('書架分類'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('东方玄幻'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('已完結'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('儲存'));
    await tester.pumpAndSettle();

    final first = (await bookDao.getByUrl('https://a.example/甲'))!;
    final second = (await bookDao.getByUrl('https://a.example/乙'))!;
    final third = (await bookDao.getByUrl('https://a.example/丙'))!;
    expect(first.shelfStatusValue, ShelfStatus.completed);
    expect(first.shelfStatusLocked, isTrue);
    expect(second.shelfStatusValue, ShelfStatus.completed);
    expect(second.shelfStatusLocked, isTrue);
    expect(third.shelfStatusValue, ShelfStatus.unknown);
    expect(third.shelfStatusLocked, isFalse);
    final firstClass = (await classificationDao.getByKey(first.bookUrl))!;
    expect(firstClass.categoryId, '玄幻/东方玄幻');
    expect(firstClass.tags, ['系统']);
    expect(firstClass.source, ClassificationSource.user);
    expect(
      (await classificationDao.getByKey(second.bookUrl))!.categoryId,
      '玄幻/东方玄幻',
    );
    expect(find.text('已更新 2 本'), findsOneWidget);
  });
}
