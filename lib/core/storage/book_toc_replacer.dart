import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/book/chapter_alignment.dart';

import '../models/source/book_source.dart';
import 'book_chapter_files.dart';
import 'chapter_file_moves.dart';

/// 用書源最新的目錄換掉一本書已存的目錄（檢查更新用）。
class BookTocReplacer {
  BookTocReplacer({required this.chapterDao, this.contentDao});

  final ChapterDao chapterDao;
  final ReaderChapterContentDao? contentDao;

  /// 在交易內呼叫，[book] 要是資料庫裡最新的一筆。寫入新目錄，並把 [book]
  /// 的閱讀進度依章節網址對到新目錄，由呼叫端寫回。
  ///
  /// 書源拿掉的章節移出目錄，但已下載或正在讀的留下來，插回原本的位置：
  /// 網站壞掉時常只回一部分目錄（例如側欄的最新章節），照單全收會讓已下載
  /// 的章節點不到、進度跑掉。新目錄裡的新章照章名對得到它的不留，那是書源
  /// 換了網址（例如整站搬家，見 [mergeFetchedToc]）。`moved` 是這些換了網址
  /// 的章：舊網址 → 新網址；閱讀進度照它搬，開著的閱讀器存進度也照它找
  /// （`MovedChapters`）。書源回傳空目錄時丟 [StateError]，什麼都不寫。
  Future<
    ({
      List<BookChapter> chapters,
      bool progressMoved,
      Map<String, String> moved,
    })
  >
  replace(Book book, List<BookChapter> fetched) async {
    if (fetched.isEmpty) throw StateError('書源回傳的目錄是空的');
    final oldToc = await chapterDao.getByBook(book.bookUrl);
    // 只有書源拿掉了章節，才要知道哪些已下載；一般檢查更新不必查。
    final fetchedUrls = {for (final chapter in fetched) chapter.url};
    final changed = oldToc.any((c) => !fetchedUrls.contains(c.url));
    final media =
        book.bookKind == BookSourceKind.audio ||
        book.bookKind == BookSourceKind.comic;
    final storedUrls = <String>{};
    final onDisk = <String>{};
    if (changed) {
      storedUrls.addAll(
        await contentDao?.getStoredChapterUrls(
              origin: book.origin,
              bookUrl: book.bookUrl,
            ) ??
            const <String>{},
      );
      if (media) {
        final files = await BookChapterFiles.filesOnDisk(book);
        onDisk.addAll(files.keys);
        await ChapterFileMoves(chapterDao.attachedDatabase)
            .resolve(book, files);
        for (final chapter in oldToc) {
          if (files.containsKey(BookChapterFiles.baseNameFor(chapter))) {
            storedUrls.add(chapter.url);
          }
        }
      }
    }
    // 比閱讀進度更保守：搬離線內容需位置與完整章名都相同、兩邊各只有
    // 一章，且新目錄沒有縮短。判斷不了就保留舊下載與目錄入口。
    late final oldNames = _uniqueTitles(oldToc);
    late final newNames = _uniqueTitles(fetched);
    bool canMove(int before, int after) {
      final old = oldToc[before];
      if (!storedUrls.contains(old.url)) return true;
      final next = fetched[after];
      final name = chapterTitleKey(old.title);
      return before == after &&
          fetched.length >= oldToc.length &&
          !old.isSkippedWhenReading &&
          !next.isSkippedWhenReading &&
          name.isNotEmpty &&
          name == chapterTitleKey(next.title) &&
          oldNames.contains(name) &&
          newNames.contains(name);
    }

    final (:chapters, :moved) = mergeFetchedToc(
      oldToc: oldToc,
      fetched: fetched,
      canMove: canMove,
      keep: (chapter) =>
          book.durChapterTime > 0 && chapter.index == book.chapterIndex ||
          storedUrls.contains(chapter.url),
    );
    for (var i = 0; i < chapters.length; i++) {
      chapters[i].index = i;
      chapters[i].bookUrl = book.bookUrl;
    }
    if (changed || media && chapters.length != oldToc.length) {
      final destinations = {for (final c in chapters) c.url: c.index};
      final retained = {
        for (final entry in moved.entries)
          if (storedUrls.contains(entry.key)) entry.key: entry.value,
      };
      if (media) {
        await ChapterFileMoves(chapterDao.attachedDatabase).record(
          book,
          {
            for (final entry in retained.entries)
              if (onDisk.contains(BookChapterFiles.baseNameForUrl(entry.key)))
                entry.key: entry.value,
          },
          destinations.keys.toSet(),
          redirects: retained,
        );
      }
      if (retained.isNotEmpty) {
        await contentDao?.moveChapters(
          origin: book.origin,
          bookUrl: book.bookUrl,
          moved: {
            for (final entry in retained.entries)
              entry.key: (url: entry.value, index: destinations[entry.value]!),
          },
        );
      }
    }
    final progressMoved = book.realignProgress(
      chapters,
      oldToc: oldToc,
      moved: moved,
    );
    // 目錄沒變就不重寫：書架檢查每本書都會走這裡，大多數時候目錄一樣，
    // 整份刪掉再寫回要組上千筆寫入。
    if (!_sameAsStored(oldToc, chapters)) {
      await chapterDao.replaceByBook(book.bookUrl, chapters);
    }
    return (chapters: chapters, progressMoved: progressMoved, moved: moved);
  }
}

Set<String> _uniqueTitles(List<BookChapter> chapters) {
  final unique = <String>{};
  final repeated = <String>{};
  for (final c in chapters) {
    final name = chapterTitleKey(c.title);
    if (!unique.add(name)) repeated.add(name);
  }
  return unique..removeAll(repeated);
}

/// [chapters] 寫進資料庫後會和 [stored] 一模一樣。比對的欄位與章節表寫入的
/// 欄位相同（`BookChapterToInsertable`），章節表加欄位時這裡要一起加。
bool _sameAsStored(List<BookChapter> stored, List<BookChapter> chapters) {
  if (stored.length != chapters.length) return false;
  for (var i = 0; i < stored.length; i++) {
    final a = stored[i];
    final b = chapters[i];
    if (a.url != b.url ||
        a.title != b.title ||
        a.isVolume != b.isVolume ||
        a.baseUrl != b.baseUrl ||
        a.bookUrl != b.bookUrl ||
        a.index != b.index ||
        a.isVip != b.isVip ||
        a.isPay != b.isPay ||
        a.resourceUrl != b.resourceUrl ||
        a.tag != b.tag ||
        a.wordCount != b.wordCount ||
        a.start != b.start ||
        a.end != b.end ||
        a.startFragmentId != b.startFragmentId ||
        a.endFragmentId != b.endFragmentId ||
        a.variable != b.variable) {
      return false;
    }
  }
  return true;
}

/// [fetched] 加上 [oldToc] 裡書源拿掉、但 [keep] 要留的章節，和書源換了網址
/// 的章（`moved`：舊網址 → 新網址）。留下的章節接在舊目錄裡它前面最近一個
/// 還在的章節後面；前面都不在了就放最前面。兩份目錄要是同一個方向（存著
/// 的順序，反轉目錄時都是翻過的）。
///
/// 書源換了網址的不留、記進 `moved`：舊目錄裡網址不在 [fetched] 的章，在
/// [fetched] 裡網址不在舊目錄的新章中，照章名找得到同一章時
/// （[ChapterMatcher.sameChapter] 的完整章名比對：章名一樣、繁簡或全形半形
/// 不同、章號寫法不同，或沒有章名的「第3章」與「第三章」比章號）。這裡會
/// 拿掉舊章，只認完整章名，不走相似度：「大戰（上）」與「大戰（下）」是
/// 不同章，不會被當成換了網址的那一章對掉。位置照兩份完整目錄的序號估。
/// 網址還在舊目錄的章就是它自己，不拿來比：網站只回最新幾章、章名都叫
/// 「正文」時，拿掉的章照樣留著。
({List<BookChapter> chapters, Map<String, String> moved}) mergeFetchedToc({
  required List<BookChapter> oldToc,
  required List<BookChapter> fetched,
  required bool Function(BookChapter chapter) keep,
  bool Function(int before, int after)? canMove,
}) {
  final fetchedUrls = {for (final chapter in fetched) chapter.url};
  // 只有真的遇到書源拿掉的章節才準備比章名：一般檢查更新沒有章節被拿掉，
  // 不必把上千個章名都轉一次。
  late final oldUrls = {for (final chapter in oldToc) chapter.url};
  late final matcher = ChapterMatcher(
    fetched,
    among: (chapter) => !oldUrls.contains(chapter.url),
  );
  final moved = <String, String>{};
  final front = <BookChapter>[];
  final after = <String, List<BookChapter>>{};
  String? lastKeptUrl;
  for (final (position, chapter) in oldToc.indexed) {
    if (fetchedUrls.contains(chapter.url)) {
      lastKeptUrl = chapter.url;
      continue;
    }
    final same = matcher.sameChapter(
      oldIndex: position,
      oldTitle: chapter.title,
      oldTotalCount: oldToc.length,
      approximate: false,
    );
    if (same != null && (canMove?.call(position, same) ?? true)) {
      moved[chapter.url] = fetched[same].url;
      // 換了網址的那一章還在（在新網址），後面的保留章接在它後面。
      lastKeptUrl = fetched[same].url;
      continue;
    }
    if (!keep(chapter)) continue;
    // 複製一份：呼叫端會重編序號，[oldToc] 要留著對進度。
    final anchor = lastKeptUrl;
    (anchor == null ? front : after.putIfAbsent(anchor, () => [])).add(
      chapter.copyWith(),
    );
  }
  if (front.isEmpty && after.isEmpty) return (chapters: fetched, moved: moved);
  return (
    chapters: [
      ...front,
      for (final chapter in fetched) ...[chapter, ...?after[chapter.url]],
    ],
    moved: moved,
  );
}
