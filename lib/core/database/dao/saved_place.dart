import '../../models/book/book_chapter.dart';
import '../../models/book/chapter_alignment.dart';

/// 書籤或標註記著的位置：哪本書、第幾章、記下時目錄是不是反轉的。
typedef SavedPlace = ({
  String bookName,
  String bookAuthor,
  int chapterIndex,
  String chapterTitle,
  bool? tocReversed,
});

/// 一本書換了書源：書籤或標註 [items] 搬到新書源那本，每個對到新目錄
/// [chapters] 裡的同一章。只傳回位置有變的。
List<T> moveSavedPlaces<T>(
  List<T> items, {
  required SavedPlace Function(T item) placeOf,
  required T Function(T item, SavedPlace place) withPlace,
  required String toName,
  required String toAuthor,
  required int oldTotalCount,
  required bool fromReversed,
  required bool toReversed,
  required List<BookChapter> chapters,
}) {
  late final matcher = ChapterMatcher(chapters);
  final moved = <T>[];
  for (final item in items) {
    final old = placeOf(item);
    final counted = old.tocReversed ?? fromReversed;
    var index = old.chapterIndex;
    var title = old.chapterTitle;
    if (chapters.isNotEmpty) {
      // 記下的序號換成舊書目錄（[fromReversed]）裡的序號：記下時的方向不同
      // 就從另一頭數。
      final flipped =
          counted != fromReversed && index >= 0 && index < oldTotalCount;
      index = matcher
          .align(
            oldIndex: flipped ? oldTotalCount - 1 - index : index,
            oldTitle: title,
            oldTotalCount: oldTotalCount,
          )
          .index;
      title = chapters[index].title;
    }
    final place = (
      bookName: toName,
      bookAuthor: toAuthor,
      chapterIndex: index,
      chapterTitle: title,
      tocReversed: chapters.isEmpty ? counted : toReversed,
    );
    if (place != old) moved.add(withPlace(item, place));
  }
  return moved;
}
