import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';

/// 照記下的章節網址與章名，在現在的目錄 [chapters] 裡找同一章。
///
/// 只認得準才算：網址相同，或章名（繁簡、空白不計）整份目錄只有一章。書籤
/// 那套（`ChapterMatcher`）認不出時會估一個最近的位置，讀過的地方不能這樣
/// 點亮別章。
class TocFinder {
  TocFinder(this.chapters, {required this._byPosition});

  final List<BookChapter> chapters;

  /// 網址是照第幾章編的（本地書）：重新分章後同一個網址可能是別章，章名也要
  /// 相同才算。
  final bool _byPosition;

  late final Map<String, int> _byUrl = {
    for (final (i, chapter) in chapters.indexed) chapter.url: i,
  };

  /// 章名對到第幾章；同名的有兩章以上時是 null。第一次用到才算，換過源或
  /// 重新分章的書才需要。
  late final Map<String, int?> _byTitle = () {
    final found = <String, int?>{};
    for (final (i, chapter) in chapters.indexed) {
      if (chapter.isVolume) continue;
      final key = chapterTitleKey(chapter.title);
      found[key] = found.containsKey(key) ? null : i;
    }
    return found;
  }();

  int? find({required String url, required String title}) {
    final same = _byUrl[url];
    if (same != null && (!_byPosition || chapters[same].title == title)) {
      return same;
    }
    return title.trim().isEmpty ? null : _byTitle[chapterTitleKey(title)];
  }
}
