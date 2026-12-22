import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/replace_rule.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlight_sheet.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';
import '../../../support/login_wall_seeds.dart';

final _rules = [
  ReplaceRule(
    id: 1,
    name: '移除每一章結尾的作者閒話與活動公告',
    group: '廣告',
    pattern: r'(?m)^【(?:閒話區|作者閒話區)】[^\r\n]*$',
    scope: '夜雨聽書',
    order: 1,
  ),
  ReplaceRule(
    id: 2,
    name: '錯字',
    pattern: '夜語',
    replacement: '夜雨',
    isRegex: false,
    isEnabled: false,
    order: 2,
  ),
];

final _highlight = Highlight(
  id: 1,
  bookName: '夜雨聽書',
  bookAuthor: '沈知秋',
  chapterIndex: 1,
  chapterTitle: kChapterTitles[1],
  quote: kParagraphs[1],
  color: HighlightColor.values.first,
  note: '傘是舊的，後面還會出現。',
);

Future<void> _seed() async {
  // 書源刪掉、目錄也沒存：打開讀不到。
  await getIt<BookDao>().upsertAll([
    Book(
      bookUrl: 'https://gone.example/book/9',
      origin: 'https://gone.example',
      originName: '已刪除的書源',
      name: '失落的書',
      author: '佚名',
      isInBookshelf: true,
      totalChapterNum: 12,
      durChapterTime: DateTime(2026, 12, 1).millisecondsSinceEpoch,
    ),
    lockedBook('上鎖的書'),
    // 檔案已經不在的本地書。
    Book(
      bookUrl: 'local:///gone/搬走的書.txt',
      origin: 'loc_book',
      originName: '搬走的書.txt',
      name: '搬走的書',
      author: '佚名',
      type: 256,
      isInBookshelf: true,
      totalChapterNum: 12,
      durChapterTime: DateTime(2026, 12, 1).millisecondsSinceEpoch,
    ),
  ]);
  await getIt<BookSourceDao>().upsert(lockedSource());
  await getIt<ReplaceRuleDao>().upsertAll(_rules);
  await getIt<BookmarkDao>().upsertAll([
    Bookmark(
      id: 1,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterIndex: 1,
      chapterTitle: kChapterTitles[1],
      excerpt: kParagraphs[1],
    ),
  ]);
  await getIt<HighlightDao>().upsertAll([_highlight]);
}

/// 開《夜雨聽書》叫出閱讀選單，再依序點 [then]。
OpenScreen _menu([List<String> then = const []]) => (tester) async {
  // 上一個情境關掉閱讀器後，等書架又點得到。
  await settleScreen(tester);
  await openReader(tester);
  await showReaderMenu(tester);
  for (final label in then) {
    await tapOn(tester, label);
  }
};

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('閱讀器的選單與面板在最大字級下看得完、按得到', (tester) async {
    await checkLargeText(
      tester,
      seed: _seed,
      prefs: {
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://api.ai.example/v1","apiKey":"k","model":"m"}',
      },
      {
        'reader': (tester) => openReader(tester),
        'reader_menu': _menu(),
        'reader_toc': _menu(['目錄']),
        'reader_toc_bookmarks': _menu(['目錄', '書籤']),
        'reader_toc_highlights': _menu(['目錄', '標註']),
        'reader_toc_highlight': _menu(['目錄', '標註', '傘是舊的，後面還會出現。']),
        'reader_toc_search': _menu(['目錄', '搜尋目錄']),
        'reader_toc_no_match': (tester) async {
          await _menu(['目錄', '搜尋目錄'])(tester);
          await tester.enterText(find.byType(TextField).last, '沒有這一章');
          await tapOn(tester, '搜尋');
        },
        'reader_highlight': popup(
          (context) => AppBottomSheet.showCustom<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => ReaderHighlightSheet(
              highlight: _highlight,
              onChanged: (_) {},
              onDelete: (_) {},
            ),
          ),
        ),
        'reader_tts': _menu(['朗讀']),
        'reader_tts_custom': _menu(['朗讀', '自訂']),
        'reader_layout': _menu(['排版']),
        'reader_advanced': _menu(['進階']),
        'reader_info_item': _menu(['進階', '頁首右側']),
        'reader_more': _menu(['更多']),
        'reader_change_source': _menu(['更多', '換源']),
        'reader_borrow': _menu(['更多', '單章借源']),
        'reader_rules': _menu(['替換規則']),
        'reader_selection': (tester) async {
          await openReader(tester);
          await tester.longPressAt(
            tester.getCenter(find.byType(ReaderTextView)),
          );
          await settleScreen(tester);
        },
        'reader_exit': popup(
          (context) => showAppAlert<bool>(
            context: context,
            title: '把《三體之後：一部很長很長很長的書名測試》加入書架？',
            message: '加入書架才會留下這次的閱讀進度。',
            actions: const [
              AppAlertAction(label: '取消', value: false),
              AppAlertAction(label: '加入書架', value: true),
            ],
          ),
        ),
        'reader_unavailable': tapping(['失落的書']),
        'reader_unavailable_login': (tester) async {
          await tester.runAsync(installLoginWall);
          await tapOn(tester, '上鎖的書');
        },
        'reader_unavailable_local': tapping(['搬走的書']),
        'reader_unavailable_menu': (tester) async {
          await tapOn(tester, '失落的書');
          // 失敗畫面的留白處點一下叫出選單。
          await tester.tapAt(const Offset(300, 110));
          await settleScreen(tester);
        },
        // 會清掉書籤與標註，放最後。
        'reader_toc_bookmarks_empty': (tester) async {
          await reopenAppAfter(tester, () async {
            await getIt<BookmarkDao>().deleteByIds([1]);
            await getIt<HighlightDao>().deleteByIds([1]);
          });
          await _menu(['目錄', '書籤'])(tester);
        },
        'reader_toc_highlights_empty': _menu(['目錄', '標註']),
      },
    );
  });
}
