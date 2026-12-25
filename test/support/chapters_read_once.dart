import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';

/// 第一次讀目錄時先做 [onRead]：搬書會在交易外讀目錄，正好是
/// 「還在準備」的時候。
class ChaptersReadOnce extends ChapterDao {
  ChaptersReadOnce(super.db, this.onRead);

  Future<void> Function()? onRead;

  @override
  Future<List<BookChapter>> getByBook(String bookUrl) async {
    final hook = onRead;
    onRead = null;
    await hook?.call();
    return super.getByBook(bookUrl);
  }
}
