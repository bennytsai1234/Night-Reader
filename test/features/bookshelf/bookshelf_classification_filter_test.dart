import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/taxonomy/book_metadata_service.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    {
      'id': 'tag.shenyi',
      'name': '神医',
      'aliases': const ['神医'],
      'categoryId': null,
      'sort': 20,
    },
  ],
});

Book _book(String name, String url) => Book(
  bookUrl: url,
  origin: 'https://src.example',
  originName: '源',
  name: name,
  author: '作者',
  isInBookshelf: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late BookDao bookDao;
  late BookClassificationDao classificationDao;
  late BookshelfProvider provider;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    classificationDao = BookClassificationDao(db);
    final prefs = await SharedPreferences.getInstance();
    GetIt.instance
      ..registerSingleton<SharedPreferences>(prefs)
      ..registerSingleton<BookDao>(bookDao)
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookGroupDao>(BookGroupDao(db));
    final taxonomy = _taxonomy();
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
      metadataService: BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        taxonomyLoader: () async => taxonomy,
      ),
    );
    await bookDao.upsert(_book('玄幻甲', 'https://a.example/x'));
    await bookDao.upsert(_book('都市乙', 'https://a.example/d'));
    await bookDao.upsert(_book('未分類丙', 'https://a.example/u'));
    await classificationDao.upsertAll([
      const BookClassification(
        bookKey: 'https://a.example/x',
        categoryId: '玄幻/东方玄幻',
        tags: ['系统'],
        source: ClassificationSource.metadata,
        taxonomyVersion: 1,
        updatedAt: 1,
      ),
      const BookClassification(
        bookKey: 'https://a.example/d',
        categoryId: '都市',
        tags: ['神医'],
        source: ClassificationSource.rule,
        taxonomyVersion: 1,
        updatedAt: 1,
      ),
    ]);
    await provider.loadBooks();
    await provider.metadataReady;
  });

  tearDown(() async {
    provider.dispose();
    await db.close();
    await GetIt.instance.reset();
  });

  test('parent category filter includes descendant categories and tags', () {
    expect(provider.shownBooks.map((b) => b.name), ['玄幻甲', '都市乙', '未分類丙']);
    expect(provider.taxonomy.version, 1);

    provider.setCategoryFilter('xuanhuan');
    expect(provider.shownBooks.map((b) => b.name), ['玄幻甲']);

    provider.setCategoryFilter('玄幻/东方玄幻');
    expect(provider.shownBooks.map((b) => b.name), ['玄幻甲']);

    provider.setTagFilter('神医');
    expect(provider.activeCategoryFilter, isNull);
    expect(provider.shownBooks.map((b) => b.name), ['都市乙']);

    provider.clearClassificationFilters();
    expect(provider.shownBooks, hasLength(3));
  });

  test(
    'classification filter combines with user groups and kind filters',
    () async {
      // Assign 玄幻甲 and 未分類丙 to a user group, 都市乙 outside it.
      await BookGroupDao(db)
          .upsert(BookGroup(groupId: 1, groupName: '精選', syncId: 'g-1'));
      const userGroupId = 1;
      await bookDao.setBookGroups([
        'https://a.example/x',
        'https://a.example/u',
      ], userGroupId);
      await provider.loadBooks();
      provider.setGroupFilter(userGroupId);
      expect(provider.shownBooks.map((b) => b.name), ['玄幻甲', '未分類丙']);
      provider.setCategoryFilter('xuanhuan');
      expect(provider.shownBooks.map((b) => b.name), ['玄幻甲']);
    },
  );

  test(
    'user manual classification persists and locks; reload keeps it',
    () async {
      final service = provider.metadataService;
      final book = (await bookDao.getByUrl('https://a.example/u'))!;
      final manual = await service.saveUserClassification(
        book,
        categoryId: '都市',
        tags: const ['神医'],
      );
      expect(manual!.locked, isTrue);
      expect(manual.source, ClassificationSource.user);
      await provider.loadBooks();
      await provider.metadataReady;
      expect(provider.classificationOf(book)!.categoryId, '都市');
      provider.setCategoryFilter('都市');
      expect(provider.shownBooks.map((b) => b.name), ['都市乙', '未分類丙']);
    },
  );

  test(
    'category and tag filters persist across restarts and reset to all',
    () async {
      final prefs = GetIt.instance<SharedPreferences>();
      expect(SettingsSync.keys, contains(PreferKey.shelfCategoryFilter));
      expect(SettingsSync.keys, contains(PreferKey.shelfTagFilter));

      provider.setCategoryFilter('xuanhuan');
      await Future<void>.delayed(Duration.zero);
      expect(prefs.getString(PreferKey.shelfCategoryFilter), '玄幻');
      expect(provider.shownBooks.map((b) => b.name), ['玄幻甲']);

      BookshelfProvider restart() => BookshelfProvider(
        keepBookDownloaded: (url, {hasNewChapters = false}) async {},
        metadataService: BookMetadataService(
          classificationDao: classificationDao,
          bookDao: bookDao,
          taxonomyLoader: () async => _taxonomy(),
        ),
      );

      provider.dispose();
      provider = restart();
      await provider.loadBooks();
      await provider.metadataReady;
      expect(provider.activeCategoryFilter, '玄幻');
      expect(provider.shownBooks.map((b) => b.name), ['玄幻甲']);

      provider.setTagFilter('神医');
      await Future<void>.delayed(Duration.zero);
      expect(prefs.getString(PreferKey.shelfTagFilter), '神医');
      expect(prefs.getString(PreferKey.shelfCategoryFilter), isNull);

      provider.dispose();
      provider = restart();
      await provider.loadBooks();
      await provider.metadataReady;
      expect(provider.activeCategoryFilter, isNull);
      expect(provider.activeTagFilter, '神医');
      expect(provider.shownBooks.map((b) => b.name), ['都市乙']);

      provider.clearClassificationFilters();
      await Future<void>.delayed(Duration.zero);
      expect(prefs.getString(PreferKey.shelfTagFilter), isNull);
      expect(provider.shownBooks, hasLength(3));
    },
  );

  test('stale persisted category is cleared after taxonomy load', () async {
    final prefs = GetIt.instance<SharedPreferences>();
    provider.setCategoryFilter('xuanhuan');
    await Future<void>.delayed(Duration.zero);
    await prefs.setString(PreferKey.shelfCategoryFilter, '已不存在的分類');

    provider.dispose();
    provider = BookshelfProvider(
      keepBookDownloaded: (url, {hasNewChapters = false}) async {},
      metadataService: BookMetadataService(
        classificationDao: classificationDao,
        bookDao: bookDao,
        taxonomyLoader: () async => _taxonomy(),
      ),
    );
    await provider.loadBooks();
    await provider.metadataReady;
    expect(provider.activeCategoryFilter, isNull);
    expect(prefs.getString(PreferKey.shelfCategoryFilter), isNull);
    expect(provider.shownBooks, hasLength(3));
  });
}
