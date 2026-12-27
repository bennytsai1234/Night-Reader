import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_classification_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/taxonomy/book_metadata_service.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';
import 'package:night_reader/core/transfer/receive_transfer_metadata.dart';
import 'package:night_reader/core/transfer/receive_transfer_protocol.dart';

const _token = 'AbCdEfGhIjKlMnOpQrStUv';
const _sha = '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

BookTaxonomy _taxonomy() => BookTaxonomy.fromJson({
  'version': 7,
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

ReceiveTransferRequest _request({
  String intro = '來自 PC 的簡介',
  String wordCount = '12345',
  String status = 'serializing',
  String category = '玄幻/东方玄幻',
  String tags = '系统',
}) => ReceiveTransferRequest.parse(
  Uri.parse(
    'nightreader://receive'
    '?url=${Uri.encodeComponent('http://192.168.1.2:8765/api/transfer/$_token')}'
    '&name=${Uri.encodeComponent('PC 書名')}'
    '&author=${Uri.encodeComponent('PC 作者')}'
    '&size=1024&sha256=$_sha&intro=${Uri.encodeComponent(intro)}'
    '&wordCount=$wordCount&status=$status'
    '&category=${Uri.encodeComponent(category)}'
    '&tags=${Uri.encodeComponent(tags)}',
  ),
);

Book _localBook() => Book(
  bookUrl: 'local:///tmp/book.epub',
  origin: 'loc_book',
  originName: '本地',
  name: '本地書',
  author: '本地作者',
  type: 0,
  isInBookshelf: true,
  fileFingerprint: 'fp-1',
  wordCountInt: 10,
  metadataEnrichedAt: 1,
);

void main() {
  late AppDatabase db;
  late BookDao bookDao;
  late BookClassificationDao classificationDao;
  late BookTaxonomy taxonomy;
  late BookMetadataService metadata;
  late ReceiveTransferMetadataService service;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    bookDao = BookDao(db);
    classificationDao = BookClassificationDao(db);
    taxonomy = _taxonomy();
    metadata = BookMetadataService(
      classificationDao: classificationDao,
      bookDao: bookDao,
      taxonomyLoader: () async => taxonomy,
      clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
    );
    service = ReceiveTransferMetadataService(
      bookDao: bookDao,
      metadataService: metadata,
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('PC 分類、標籤、簡介、字數與連載狀態寫入書架', () async {
    final book = _localBook();
    await bookDao.upsert(book);

    await service.apply(book, _request());

    final classification = await classificationDao.getByKey(book.bookKey);
    expect(classification, isNotNull);
    expect(classification!.categoryId, '玄幻/东方玄幻');
    expect(classification.tags, ['系统']);
    expect(classification.source, ClassificationSource.pc);
    expect(classification.taxonomyVersion, 7);

    final stored = await bookDao.getByUrl(book.bookUrl);
    expect(stored!.intro, '來自 PC 的簡介');
    expect(stored.wordCountInt, 12345);
    expect(stored.wordCount, '1.2萬字');
    expect(stored.shelfStatusValue, ShelfStatus.ongoing);
    expect(stored.metadataEnrichedAt, isNotNull);
  });

  test('使用者鎖定的分類不被 PC 覆蓋', () async {
    final book = _localBook();
    await bookDao.upsert(book);
    await metadata.saveUserClassification(
      book,
      categoryId: '都市',
      tags: const ['系统'],
    );

    await service.apply(book, _request());

    final classification = await classificationDao.getByKey(book.bookKey);
    expect(classification!.categoryId, '都市');
    expect(classification.source, ClassificationSource.user);
    expect(classification.locked, isTrue);
  });

  test('使用者鎖定的連載狀態不被 PC 覆蓋，其他欄位照寫', () async {
    final book = _localBook().copyWith(
      shelfStatus: ShelfStatus.completed.wireValue,
      shelfStatusLocked: true,
    );
    await bookDao.upsert(book);

    await service.apply(book, _request(status: 'serializing'));

    final stored = await bookDao.getByUrl(book.bookUrl);
    expect(stored!.shelfStatusValue, ShelfStatus.completed);
    expect(stored.shelfStatusLocked, isTrue);
    expect(stored.intro, '來自 PC 的簡介');
    expect(stored.wordCountInt, 12345);
  });

  test('未分类不寫分類；缺字數時保留本地字數', () async {
    final book = _localBook();
    await bookDao.upsert(book);

    await service.apply(
      book,
      _request(
        category: '未分类',
        tags: '',
        wordCount: '',
        status: 'unknown',
        intro: '',
      ),
    );

    expect(await classificationDao.getByKey(book.bookKey), isNull);
    final stored = await bookDao.getByUrl(book.bookUrl);
    expect(stored!.wordCountInt, 10);
    expect(stored.intro, isNull);
    expect(stored.shelfStatusValue, ShelfStatus.unknown);
  });
}
