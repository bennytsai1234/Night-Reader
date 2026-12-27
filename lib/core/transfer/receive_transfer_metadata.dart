import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_classification.dart';
import 'package:night_reader/core/taxonomy/book_metadata_service.dart';
import 'package:night_reader/core/taxonomy/book_taxonomy.dart';
import 'package:night_reader/core/utils/word_count.dart';

import 'receive_transfer_protocol.dart';

/// 把 PC 傳來的書籍資料寫進書架：分類/標籤走 PC 分類（保留使用者鎖定），
/// 簡介、字數、連載狀態寫到書架欄位。
class ReceiveTransferMetadataService {
  ReceiveTransferMetadataService({
    BookDao? bookDao,
    BookMetadataService? metadataService,
    Future<BookTaxonomy> Function()? taxonomyLoader,
  }) : _bookDao = bookDao ?? getIt<BookDao>(),
       _metadataService =
           metadataService ??
           BookMetadataService(taxonomyLoader: taxonomyLoader);

  final BookDao _bookDao;
  final BookMetadataService _metadataService;

  Future<void> apply(Book book, ReceiveTransferRequest request) async {
    final current = await _bookDao.getByUrl(book.bookUrl) ?? book;

    BookTaxonomy? taxonomy;
    try {
      taxonomy = await _metadataService.taxonomy();
    } catch (_) {
      taxonomy = null;
    }

    final rawCategory = request.category.trim();
    String? categoryId;
    if (rawCategory.isNotEmpty &&
        rawCategory != '未分类' &&
        rawCategory != '未分類') {
      categoryId = taxonomy?.categoryById(rawCategory)?.path ?? rawCategory;
    }

    if (categoryId != null || request.tags.isNotEmpty) {
      await _metadataService.savePcClassification(
        bookKey: current.bookKey,
        categoryId: categoryId,
        tags: request.tags,
        taxonomyVersion: taxonomy?.version,
      );
    }

    final intro = request.intro.trim();
    final wordCount = request.wordCount;
    final formattedWordCount = wordCount != null && wordCount > 0
        ? WordCount.format(wordCount)
        : null;
    final status = request.status == ReceiveTransferStatus.unknown
        ? null
        : ShelfStatus.parse(request.status.wireValue);
    final statusToWrite = status != null && !current.shelfStatusLocked
        ? status
        : null;
    if (intro.isEmpty && formattedWordCount == null && statusToWrite == null) {
      return;
    }

    await _bookDao.updateShelfMetadata(
      current.bookUrl,
      intro: intro.isNotEmpty ? intro : null,
      wordCountInt: wordCount != null && wordCount > 0 ? wordCount : null,
      wordCount: formattedWordCount,
      shelfStatus: statusToWrite?.wireValue,
      metadataEnrichedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }
}
