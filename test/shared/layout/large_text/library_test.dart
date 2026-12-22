import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/download/download_failure.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/download_task.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/bookmarks/bookmarks_page.dart';
import 'package:night_reader/features/bookshelf/local_book_update_prompt.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';

const _longName = '三體之後：一部很長很長很長的書名測試';

/// 書源已經刪掉、目錄也沒存的書：詳情頁讀不到。
final _orphan = Book(
  bookUrl: 'https://gone.example.com/book/9',
  origin: 'https://gone.example.com',
  originName: '已刪除的書源',
  name: '失落的書',
  author: '佚名',
);

Future<void> _seed() async {
  await getIt<BookGroupDao>().upsert(
    BookGroup(groupId: 1, groupName: '睡前慢慢讀的長篇小說', syncId: 'a'),
  );
  await getIt<BookGroupDao>().upsert(
    BookGroup(groupId: 2, groupName: '通勤', order: 1, syncId: 'b'),
  );
  await getIt<BookmarkDao>().upsertAll([
    for (var i = 0; i < 3; i++)
      Bookmark(
        id: i + 1,
        bookName: i == 2 ? _longName : '夜雨聽書',
        bookAuthor: '沈知秋',
        chapterIndex: i,
        chapterTitle: kChapterTitles[i],
        excerpt: kParagraphs[i],
      ),
  ]);
  await getIt<HighlightDao>().upsertAll([
    for (final color in HighlightColor.values)
      Highlight(
        id: color.index + 1,
        bookName: '夜雨聽書',
        bookAuthor: '沈知秋',
        chapterIndex: color.index,
        chapterTitle: kChapterTitles[color.index],
        quote: kParagraphs[color.index],
        color: color,
        note: '傘是舊的，後面還會出現。',
      ),
  ]);
  final now = DateTime.now();
  for (final name in ['夜雨聽書', _longName]) {
    await getIt<ReadRecordDao>().recordReadActivity(
      bookName: name,
      startedAt: now.subtract(const Duration(hours: 13, minutes: 25)),
      stoppedAt: now,
    );
  }
}

DownloadTask _failed(String name) =>
    DownloadTask(
      bookUrl: kBookUrl,
      bookName: name,
      totalCount: 1280,
      successCount: 312,
      errorCount: 15,
      status: DownloadTask.statusFailed,
    )..setFailure(
      reason: DownloadFailure.unreachable.reason,
      message: DownloadFailure.unreachable.message,
      chapterIndex: 26,
    );

void _queue(List<DownloadTask> tasks) {
  // 只看畫面，不真的下載。
  DownloadService()
    ..isDownloading = true
    ..tasks.clear()
    ..tasks.addAll(tasks)
    ..update();
}

OpenScreen _downloads({List<String> then = const []}) => (tester) async {
  _queue([
    DownloadTask(
      bookUrl: 'https://books.example/1',
      bookName: '長安十二時辰之外',
      totalCount: 300,
      successCount: 45,
      status: DownloadTask.statusDownloading,
    ),
    _failed(_longName),
  ]);
  await page(() => const DownloadManagerPage(), then: then)(tester);
};

OpenScreen _detail({List<String> then = const [], bool orphan = false}) =>
    (tester) async {
      final book = orphan
          ? _orphan
          : (await tester.runAsync(() => getIt<BookDao>().getByUrl(kBookUrl)))!;
      await page(() => BookDetailPage(book: book), then: then)(tester);
    };

OpenScreen _holding(String name, List<String> then) => (tester) async {
  await tapOn(tester, name, hold: true);
  for (final label in then) {
    await tapOn(tester, label);
  }
};

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('書架、書籍詳情、閱讀紀錄與下載在最大字級下看得完、按得到', (tester) async {
    await checkLargeText(tester, seed: _seed, {
      'shelf_list': (_) async {},
      'shelf_grid': tapping(['整理書架', '網格']),
      'shelf_menu': tapping(['整理書架']),
      'shelf_sort_menu': tapping(['整理書架', '排序與篩選']),
      'shelf_group_menu': tapping(['整理書架', '分組']),
      'shelf_groups': tapping(['整理書架', '分組', '管理分組']),
      'shelf_groups_new': tapping(['整理書架', '分組', '管理分組', '新增分組']),
      'shelf_add_menu': tapping(['加入書籍']),
      'shelf_add_url': tapping(['加入書籍', '貼上書的網址']),
      'shelf_import_url': tapping(['加入書籍', '從網址匯入書架']),
      'shelf_book_menu': _holding('夜雨聽書', []),
      'shelf_book_groups': _holding('夜雨聽書', ['加入分組']),
      'shelf_book_remove': _holding('夜雨聽書', ['移出書架']),
      'shelf_local_update': popup(
        (context) => askLocalBookUpdate(context, _orphan),
      ),
      'shelf_import_progress': popup(
        (context) => showClosableAppAlert<void>(
          context: context,
          builder: (_, _) => const AppAlert<void>(
            title: '加入本地漫畫',
            content: SyncProgressView(value: 0.4, label: '整理第 120／1280 話'),
            actions: [],
          ),
        ),
      ),
      'detail': _detail(),
      'detail_menu': _detail(then: ['更多']),
      'detail_edit': _detail(then: ['更多', '編輯資訊']),
      'detail_cover': _detail(then: ['更多', '換封面']),
      'detail_change_source': _detail(then: ['換源']),
      'detail_change_source_menu': _detail(then: ['換源', '篩選']),
      'detail_source': _detail(then: ['範例書閣']),
      'detail_search_toc': _detail(then: ['搜尋目錄']),
      'detail_unavailable': _detail(orphan: true),
      'stats': page(() => const BookmarksPage()),
      'bookmarks': page(() => const BookmarksPage(), then: ['書籤']),
      'highlights': page(() => const BookmarksPage(), then: ['標註']),
      'downloads': _downloads(),
      'downloads_menu': _downloads(then: ['更多']),
      'downloads_task': _downloads(then: ['312 / 1280']),
      'downloads_reason': _downloads(then: ['312 / 1280', '查看失敗原因']),
      'downloads_empty': (tester) async {
        _queue([]);
        await page(() => const DownloadManagerPage())(tester);
      },
      'detail_change_source_groups': (tester) async {
        await reopenAppAfter(
          tester,
          () => getIt<BookSourceDao>().upsert(
            BookSource(
              bookSourceUrl: kOrigin,
              bookSourceName: '範例書閣',
              bookSourceGroup: '常用,完結小說精選與長篇連載,搜尋失效',
            ),
          ),
        );
        await _detail(then: ['換源', '全部分組'])(tester);
      },
      // 選取會改書架的頁首與底部，空書架會清掉書，放最後。
      'shelf_select': _holding('夜雨聽書', ['選取', '長安十二時辰之外']),
      'shelf_empty': (tester) async {
        await tapOn(tester, '完成');
        await reopenAppAfter(tester, () async {
          for (final book in await getIt<BookDao>().getInBookshelf()) {
            await getIt<BookDao>().deleteByUrl(book.bookUrl);
          }
        });
      },
      'stats_empty': (tester) async {
        await tester.runAsync(() async {
          await getIt<ReadRecordDao>().clearAll();
          await getIt<BookmarkDao>().deleteByIds([1, 2, 3]);
        });
        await page(() => const BookmarksPage())(tester);
      },
      'bookmarks_empty': page(() => const BookmarksPage(), then: ['書籤']),
    });
  });
}
