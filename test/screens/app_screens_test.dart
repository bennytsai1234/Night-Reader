// 整個 App 的固定一組畫面：改完介面後重拍，跟改之前的圖對照。
//
//   tool/flutter_test.sh --run-skipped -t screens test/screens
//   SHOT_MODE=dark tool/flutter_test.sh --run-skipped -t screens test/screens
//   SHOT_ONLY=r04,s12 tool/flutter_test.sh --run-skipped -t screens test/screens
//   SHOT_STYLE=plain tool/flutter_test.sh --run-skipped -t screens test/screens
//   SHOT_PURE_BLACK=off SHOT_MODE=dark tool/flutter_test.sh --run-skipped -t screens test/screens
//   SHOT_SIZE=1280x880 tool/flutter_test.sh --run-skipped -t screens test/screens
//   SHOT_GLASS=glass tool/flutter_test.sh --run-skipped -t screens test/screens
//
// SHOT_SIZE 是畫面的寬x高（邏輯像素），給平板這類其他尺寸用，預設是手機。
//
// SHOT_STYLE 是 `AppStyle` 的名稱（plain、paper、tea、kraft、bamboo、bean），
// 淺色與深色都用它；不給時照 App 的預設（淺色牛皮、深色素色）。SHOT_PURE_BLACK=off 關掉
// 「深色用純黑」（預設開）。SHOT_GLASS 是玻璃效果（`GlassStrength` 的名稱：solid、
// frosted、clear、glass），不給時是截圖環境的霧面（`test/support/app_harness.dart`）；
// 要照 App 預設的樣子拍給 solid。
//
// 圖檔寫在 [screenshotDir]，檔名是「情境_深淺.png」。這組測試帶 `screens`
// 標籤，`dart_test.yaml` 讓它平常跳過，pre-push 與 CI 的全套測試不會跑。
// 截圖環境畫不出網頁元件；玻璃是霧面，模糊畫得出哪些見
// `docs/agents/candidates.md`。文字沒有字族（例如自帶 textStyle 蓋掉主題）
// 時會畫成方塊，這在手機上看不出來，但通常表示該沿用主題字型。
@Tags(['screens'])
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_group.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../support/app_harness.dart';
import '../support/layout_dump.dart';
import '../support/media_seeds.dart';
import '../support/screenshot.dart';

typedef Steps = Future<void> Function(WidgetTester tester);

Future<void> tapText(WidgetTester tester, String text) async {
  await tester.tap(find.text(text).first, warnIfMissed: false);
  await settle(tester, const Duration(milliseconds: 900));
}

Future<void> tapIcon(WidgetTester tester, IconData icon) async {
  await tester.tap(find.byIcon(icon).last, warnIfMissed: false);
  await settle(tester, const Duration(milliseconds: 900));
}

Future<void> tapTooltip(WidgetTester tester, String tooltip) async {
  final byTooltip = find.byTooltip(tooltip);
  await tester.tap(
    byTooltip.evaluate().isNotEmpty
        ? byTooltip.last
        : find.bySemanticsLabel(tooltip).last,
    warnIfMissed: false,
  );
  await settle(tester, const Duration(milliseconds: 900));
}

Future<void> openMine(WidgetTester tester, String row) async {
  await tapText(tester, '我的');
  await tapText(tester, row);
  // 設定各頁推入時先是骨架，一格建一列（ADR 0029）；這裡一步推 50ms，比
  // 手機慢得多，等骨架換完再拍。
  for (var i = 0; i < 100; i++) {
    if (find.byType(SkeletonShapes).evaluate().isEmpty) break;
    await settle(tester, const Duration(milliseconds: 100));
  }
}

Future<void> openReaderMenu(WidgetTester tester) async {
  await openReader(tester);
  await showReaderMenu(tester);
}

final scenarios = <String, (Map<String, Object>, Steps)>{
  // 書架與主頁。
  's01_shelf_grid': (const {'bookshelf_is_grid': true}, (t) async {}),
  's02_shelf_list': (const {'bookshelf_is_grid': false}, (t) async {}),
  's03_shelf_organize': (const {}, (t) async => tapTooltip(t, '整理書架')),
  's04_shelf_add': (const {}, (t) async => tapTooltip(t, '加入書籍')),
  's05_shelf_longpress': (
    const {},
    (t) async {
      await t.longPress(find.text('夜雨聽書').first);
      await settle(t, const Duration(milliseconds: 900));
    },
  ),
  's06_explore': (const {}, (t) async => tapText(t, '發現')),
  's07_mine': (const {}, (t) async => tapText(t, '我的')),
  's08_search': (const {}, (t) async => tapTooltip(t, '搜尋')),
  's08b_search_past_finds': (
    const {},
    (t) async {
      await t.runAsync(
        () => getIt<AiFindDao>().upsert(
          AiFindRecord(
            id: 'shot',
            description: '爽文、穿越，我在看《符術迴響》和《鐵鋸人》，想要更刺激的',
            depth: 'normal',
            createdAt: DateTime(2026, 11, 13, 21).millisecondsSinceEpoch,
            outcome: AiFindOutcome.found,
          ),
        ),
      );
      await tapTooltip(t, '搜尋');
    },
  ),
  's08c_search_history': (
    const {},
    (t) async {
      await t.runAsync(() async {
        for (final word in ['夜雨聽書', '山海經', '長安']) {
          await getIt<SearchKeywordDao>().saveKeyword(word);
        }
      });
      await tapTooltip(t, '搜尋');
    },
  ),
  's09_detail': (
    const {},
    (t) async {
      await t.longPress(find.text('夜雨聽書').first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '書籍詳情');
    },
  ),
  // 我的。
  's10_stats': (
    const {},
    (t) async {
      // 打開時就在「統計」。
      await openMine(t, '閱讀紀錄');
    },
  ),
  's11_reading_prefs': (const {}, (t) async => openMine(t, '閱讀偏好')),
  's12_sources': (const {}, (t) async => openMine(t, '書源管理')),
  's13_downloads': (
    const {},
    (t) async {
      await openMine(t, '關於夜讀');
      await t.ensureVisible(find.text('背景下載佇列'));
      await settle(t, const Duration(milliseconds: 300));
      await tapText(t, '背景下載佇列');
      await settle(t);
    },
  ),
  's14_bookmarks': (
    const {},
    (t) async {
      await openMine(t, '閱讀紀錄');
      await tapText(t, '書籤');
      await settle(t);
    },
  ),
  's15_appearance': (const {}, (t) async => openMine(t, '外觀與主題')),
  's16_tts': (const {}, (t) async => openMine(t, '朗讀與語音')),
  's17_backup': (const {}, (t) async => openMine(t, '備份與同步')),
  's18_about': (const {}, (t) async => openMine(t, '關於夜讀')),
  's18b_ai_service': (const {}, (t) async => openMine(t, 'AI 服務')),
  's18c_about_tools': (
    const {},
    (t) async {
      await openMine(t, '關於夜讀');
      await t.ensureVisible(find.text('背景下載佇列'));
      await settle(t, const Duration(milliseconds: 300));
    },
  ),
  's19b_app_log': (
    const {},
    (t) async {
      await openMine(t, '關於夜讀');
      await t.ensureVisible(find.text('App 日誌'));
      await settle(t, const Duration(milliseconds: 300));
      await tapText(t, 'App 日誌');
      await settle(t);
    },
  ),
  's19_release_notes': (
    const {},
    (t) async {
      await openMine(t, '關於夜讀');
      await tapText(t, '更新紀錄');
    },
  ),
  // 閱讀器。
  'r01_reader': (const {}, (t) async => openReader(t)),
  'r02_menu': (const {}, openReaderMenu),
  'r03_toc': (
    const {},
    (t) async {
      await openReaderMenu(t);
      await tapText(t, '目錄');
    },
  ),
  'r04_layout': (
    const {},
    (t) async {
      await openReaderMenu(t);
      await tapText(t, '排版');
    },
  ),
  'r06_advanced': (
    const {},
    (t) async {
      await openReaderMenu(t);
      await tapText(t, '進階');
    },
  ),
  'r07_tts': (
    const {},
    (t) async {
      await openReaderMenu(t);
      await tapText(t, '朗讀');
    },
  ),
  'r08_more': (
    const {},
    (t) async {
      await openReaderMenu(t);
      await tapTooltip(t, '更多');
    },
  ),
  'r09_replace': (
    const {},
    (t) async {
      await openReaderMenu(t);
      await tapIcon(t, Icons.find_replace);
    },
  ),
  'r10_header_hidden_bar': (
    const {
      PreferKey.readerHideStatusBar: true,
      PreferKey.readerHeaderInfo: '1,4',
    },
    (t) async => openReader(t),
  ),
  // 上下邊距各 16：正文與頁首頁尾之間有空隙，跨邊的那一行在空隙裡漸隱。
  'r12_reader_margins': (
    const {
      'reader_padding_top': 16.0,
      'reader_padding_bottom': 16.0,
      'reader_header_info': '1,4',
    },
    (t) async => openReader(t),
  ),
  'r11_menu_hidden_bar': (
    const {
      PreferKey.readerHideStatusBar: true,
      PreferKey.readerHeaderInfo: '1,4',
    },
    openReaderMenu,
  ),
  // 各處的選單（ADR 0059：項目一律畫出，不能用的灰掉）。
  'm01_detail_more': (
    const {},
    (t) async {
      await t.longPress(find.text('夜雨聽書').first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '書籍詳情');
      await tapTooltip(t, '更多');
    },
  ),
  'm02_sources_more': (
    const {},
    (t) async {
      await openMine(t, '書源管理');
      await tapTooltip(t, '更多操作');
    },
  ),
  'm03_sources_filter': (
    const {},
    (t) async {
      await openMine(t, '書源管理');
      await tapTooltip(t, '更多操作');
      await tapText(t, '分組與篩選');
    },
  ),
  'm04_source_longpress': (
    const {},
    (t) async {
      await openMine(t, '書源管理');
      await t.longPress(find.text('範例書閣').first);
      await settle(t, const Duration(milliseconds: 900));
    },
  ),
  'm05_sources_batch_more': (
    const {},
    (t) async {
      await openMine(t, '書源管理');
      await t.longPress(find.text('範例書閣').first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '選取');
      await tapTooltip(t, '更多批次操作');
    },
  ),
  'm06_search_kind': (
    const {},
    (t) async {
      await tapTooltip(t, '搜尋');
      await tapTooltip(t, '搜尋的類別：小說源');
    },
  ),
  'm07_explore_kind': (
    const {},
    (t) async {
      await tapText(t, '發現');
      await tapTooltip(t, '書源類型');
    },
  ),
  'm10_sources_delete': (
    const {},
    (t) async {
      await openMine(t, '書源管理');
      await tapTooltip(t, '更多操作');
      await tapText(t, '按標籤刪除');
      await tapText(t, '常用：1 個');
    },
  ),
  // 插一本本地書：留在資料庫裡，所以放最後，前面的圖才不受影響。
  'm08_local_longpress': (
    const {},
    (t) async {
      await addLocalBook(t);
      await t.longPress(find.text(_localBookName).first);
      await settle(t, const Duration(milliseconds: 900));
    },
  ),
  'm09_local_detail_more': (
    const {},
    (t) async {
      await addLocalBook(t);
      await t.longPress(find.text(_localBookName).first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '書籍詳情');
      await tapTooltip(t, '更多');
    },
  ),
  // 設計語言盤點補的畫面（c 開頭）：放最後，前面的圖不受影響。會改資料庫的
  // 依序排好：先是不動資料的，接著加書的（漫畫、有聲書、讀不到的書），最後
  // 清空書架。
  'c01_shelf_skeleton': (const {}, (t) async {}),
  'c02_shelf_select': (
    const {},
    (t) async {
      await t.longPress(find.text('夜雨聽書').first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '選取');
      await tapText(t, '山海經異聞錄');
    },
  ),
  'c03_confirm_remove': (
    const {},
    (t) async {
      await t.longPress(find.text('夜雨聽書').first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '移出書架');
    },
  ),
  'c04_confirm_delete_group': (
    const {},
    (t) async {
      await t.runAsync(
        () => getIt<BookGroupDao>().upsert(
          BookGroup(groupId: 1, groupName: '睡前讀', order: 0, syncId: 'shot'),
        ),
      );
      await _rebuildApp(t);
      await tapTooltip(t, '整理書架');
      await tapText(t, '分組');
      await tapText(t, '管理分組');
      await tapIcon(t, Icons.more_horiz_rounded);
      await tapText(t, '刪除分組');
    },
  ),
  // 開書時蓋在正文區的紙（骨架已長出、正文還沒排好）：點了書只推畫面的
  // 幀、不讓出真實時間，排版的結果就一直收不到，紙停在蓋著的樣子。
  'c05_reader_veil': (
    const {},
    (t) async {
      await t.tap(find.text('夜雨聽書').first);
      for (var i = 0; i < 40; i++) {
        await t.pump(const Duration(milliseconds: 50));
      }
    },
  ),
  // 長按正文選字：手指一直按著，選字選單才留在畫面上（情境結束時才放開）。
  'c06_selection_toolbar': (
    const {},
    (t) async {
      _mockWordSegmenter();
      await openReader(t);
      _held = await t.startGesture(const Offset(200, 203));
      await settle(t, const Duration(milliseconds: 1400));
    },
  ),
  'c07_highlight_panel': (
    const {},
    (t) async {
      await t.runAsync(_seedHighlight);
      await openReader(t);
      await t.tapAt(_highlightAt);
      await settle(t, const Duration(milliseconds: 1200));
    },
  ),
  'c08_search_no_result': (
    const {},
    (t) async => _searchWith(t, (source, key, {cancelToken, page = 1}) async {
      return const <SearchBook>[];
    }),
  ),
  'c09_search_source_failed': (
    const {},
    (t) async => _searchWith(t, (source, key, {cancelToken, page = 1}) async {
      throw DioException(
        requestOptions: RequestOptions(path: source.bookSourceUrl),
        type: DioExceptionType.connectionError,
      );
    }),
  ),
  // 書的書源已經刪掉、目錄也沒存：讀不到，在閱讀器與書籍詳情各看一次。
  'c10_reader_unavailable': (
    const {},
    (t) async {
      await _addOrphanBook(t);
      await t.tap(find.text(_orphanName).first);
      await settle(t, const Duration(milliseconds: 1500));
      await waitForText(t);
    },
  ),
  'c11_detail_unavailable': (
    const {},
    (t) async {
      await _addOrphanBook(t);
      await t.longPress(find.text(_orphanName).first);
      await settle(t, const Duration(milliseconds: 900));
      await tapText(t, '書籍詳情');
    },
  ),
  'c12_comic': (
    const {},
    (t) async {
      final book = await t.runAsync(seedComic);
      _push(t, BookOpenRoute(book: book!));
      await settle(t, const Duration(milliseconds: 1500));
      await _passRealTime(t, 20, const Duration(milliseconds: 50));
    },
  ),
  'c13_audiobook': (
    const {},
    (t) async {
      final (book, player, engine) = (await t.runAsync(seedAudiobook))!;
      _bubblePlayer = player;
      _push(
        t,
        MaterialPageRoute<void>(
          builder: (_) => AudiobookPage(book: book, player: player),
        ),
      );
      await settle(t, const Duration(milliseconds: 1200));
      await _passRealTime(t, 10, const Duration(milliseconds: 50));
      engine.advance(const Duration(minutes: 8, seconds: 12));
      await settle(t, const Duration(milliseconds: 1500));
    },
  ),
  // 離開播放器還在播時書架上的收聽圓鈕：App 用的播放器換成假引擎的那一個。
  'c14_listen_bubble': (
    const {},
    (t) async {
      final (book, player, engine) = (await t.runAsync(seedAudiobook))!;
      AudiobookPlayer.instance = player;
      _bubblePlayer = player;
      // 在測試的假時鐘裡開：前一個有聲書情境在假時鐘裡開過，播放用到的單例
      // 綁在那裡，換到真實時間裡開會一直等。
      unawaited(player.open(book));
      await settle(t, const Duration(milliseconds: 1500));
      // 圓鈕在 App 建好時就取了播放器單例，換好播放器再重建。
      await _rebuildApp(t);
      engine.advance(const Duration(minutes: 8, seconds: 12));
      await settle(t, const Duration(milliseconds: 2500));
    },
  ),
  'c15_shelf_empty': (
    const {},
    (t) async {
      await t.runAsync(() async {
        final dao = getIt<BookDao>();
        for (final book in await dao.getInBookshelf()) {
          await dao.deleteByUrl(book.bookUrl);
        }
      });
      await _rebuildApp(t);
    },
  ),
};

const _localBookName = '本地藏書';

/// 要從開 App 的第一幀看起、不等進場播完的情境（書架還是骨架時）。
const _startOnly = {'c01_shelf_skeleton'};

/// 不再多等就拍的情境：多等會讓骨架換成內容。
const _noSettle = {'c01_shelf_skeleton', 'c05_reader_veil'};

/// 情境一直按著的手指，拍完才放開。
TestGesture? _held;

/// 情境開著的有聲書播放器，拍完停掉：沒停的話，下一個情境再開有聲書會一直等。
AudiobookPlayer? _bubblePlayer;

void _push(WidgetTester tester, Route<void> route) => unawaited(
  tester.state<NavigatorState>(find.byType(Navigator).first).push(route),
);

/// 讓真的時間過 [count] 次（每次 [gap]）：圖片解碼與背景工作要等真的時間。
Future<void> _passRealTime(WidgetTester tester, int count, Duration gap) async {
  for (var i = 0; i < count; i++) {
    await tester.runAsync(() => Future<void>.delayed(gap));
    await settle(tester, const Duration(milliseconds: 100));
  }
}

/// 搜尋頁換成 [loader] 的回應（不向真的網站搜尋）：打好「夜」、按搜尋。
Future<void> _searchWith(WidgetTester tester, SearchBookLoader loader) async {
  _push(
    tester,
    MaterialPageRoute<void>(
      builder: (_) => ChangeNotifierProvider(
        create: (context) => SearchProvider(
          entrance: TransitionSettled.entered(context),
          searchLoader: loader,
        ),
        child: const SearchView(),
      ),
    ),
  );
  await settle(tester, const Duration(milliseconds: 900));
  final provider = Provider.of<SearchProvider>(
    tester.element(find.byType(SearchView)),
    listen: false,
  );
  await tester.runAsync(() => provider.ready);
  await tester.enterText(find.byType(TextField), '夜');
  await settle(tester, const Duration(milliseconds: 300));
  await tester.testTextInput.receiveAction(TextInputAction.search);
  FocusManager.instance.primaryFocus?.unfocus();
  await settle(tester, const Duration(milliseconds: 1500));
  await _passRealTime(tester, 10, const Duration(milliseconds: 50));
}

const _orphanName = '失落的書';

/// 書架上插一本書源已經刪掉、也沒存目錄的書，再重建 App 讓書架讀到。
Future<void> _addOrphanBook(WidgetTester tester) async {
  await tester.runAsync(
    () => getIt<BookDao>().upsert(
      Book(
        bookUrl: 'https://gone.example.com/book/9',
        origin: 'https://gone.example.com',
        originName: '已刪除的書源',
        name: _orphanName,
        author: '佚名',
        totalChapterNum: 30,
        durChapterTitle: '第 3 章',
        chapterIndex: 2,
        durChapterTime: DateTime(2026, 10, 15, 23).millisecondsSinceEpoch,
        isInBookshelf: true,
      ),
    ),
  );
  await _rebuildApp(tester);
}

/// 資料庫改了之後重建整個 App，書架才讀得到。
Future<void> _rebuildApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester, const Duration(milliseconds: 300));
  await pumpApp(tester);
}

/// 第三章開頭的第一段裡畫一條標註，閱讀器開在第三章開頭。
Future<void> _seedHighlight() async {
  final book = (await getIt<BookDao>().getByUrl(kBookUrl))!.copyWith(
    chapterIndex: 2,
    charOffset: 0,
    visualOffsetPx: 0,
  )..readerAnchorJson = null;
  await getIt<BookDao>().upsertAll([book]);
  const quote = '沈知秋撐著一把舊油紙傘';
  await getIt<HighlightDao>().upsertAll([
    Highlight(
      id: 1,
      bookName: '夜雨聽書',
      bookAuthor: '沈知秋',
      chapterIndex: 2,
      chapterTitle: kChapterTitles[2],
      charOffset: chapterText(2).indexOf(quote) + 3,
      quote: quote,
      note: '傘是舊的，後面還會出現。',
    ),
  ]);
}

/// 長按選字時原生的斷詞：測試裡沒有，換成從按到的字起算選三個字。
void _mockWordSegmenter() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('com.inkpage.reader/word_segmenter'),
        (call) async {
          final args = call.arguments as Map;
          final offset = args['offset'] as int;
          final length = (args['text'] as String).length;
          return [offset, offset + 3 > length ? length : offset + 3];
        },
      );
}

/// 標註在畫面上的位置（第三章開頭、預設排版，看 `c07` 的圖校對）。
const _highlightAt = Offset(300, 203);

/// 書架上插一本本地 TXT（重複呼叫只會覆寫同一本），再重建 App 讓書架讀到。
Future<void> addLocalBook(WidgetTester tester) async {
  await tester.runAsync(
    () => getIt<BookDao>().upsert(
      Book(
        bookUrl: '/storage/emulated/0/Books/本地藏書.txt',
        origin: BookType.localOrigin,
        originName: '本地',
        name: _localBookName,
        author: '佚名',
        totalChapterNum: 12,
        durChapterTime: DateTime(2026, 10, 15, 22).millisecondsSinceEpoch,
        isInBookshelf: true,
      ),
    ),
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester, const Duration(milliseconds: 300));
  await pumpApp(tester);
}

void main() {
  setUpAll(loadScreenshotFonts);
  final mode = Platform.environment['SHOT_MODE'] ?? 'light';
  final only = Platform.environment['SHOT_ONLY']?.split(',');
  final style = Platform.environment['SHOT_STYLE'];
  final pureBlack = Platform.environment['SHOT_PURE_BLACK'];
  final glass = Platform.environment['SHOT_GLASS'];
  final size = switch (Platform.environment['SHOT_SIZE']?.split('x')) {
    [final w, final h] => Size(double.parse(w), double.parse(h)),
    _ => null,
  };
  final suffix = size == null
      ? mode
      : '${size.width.toInt()}x${size.height.toInt()}_$mode';

  // 全部情境在同一個測試裡依序拍：App 的單例服務（下載服務等）第一次用到
  // 時就綁在當下測試的非同步環境，換到下一個測試就不會再回應，開書會一直
  // 停在載入中。每個情境之間只換偏好設定、重建整個 App。
  testWidgets('app screens', (tester) async {
    setUpPhone(tester, size: size);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
    });
    for (final MapEntry(key: name, value: (prefs, steps))
        in scenarios.entries) {
      if (only != null && !only.any(name.startsWith)) continue;
      await tester.runAsync(
        () => resetPrefs({
          'themeMode': mode,
          PreferKey.lightStyle: ?style,
          PreferKey.darkStyle: ?style,
          if (pureBlack != null) PreferKey.pureBlack: pureBlack != 'off',
          PreferKey.glassStrength: ?glass,
          ...prefs,
        }),
      );
      if (_startOnly.contains(name)) {
        await startApp(tester);
        await settle(tester, const Duration(milliseconds: 1000));
      } else {
        await pumpApp(tester);
      }
      await steps(tester);
      if (name.startsWith('r')) await waitForText(tester);
      // 等骨架換成內容再拍：書籍詳情、書源管理等封面（真實時間）再換場。
      for (var i = 0; i < (_noSettle.contains(name) ? 0 : 30); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await settle(tester, const Duration(milliseconds: 100));
      }
      await writeLayoutDump(
        tester,
        '${name}_$suffix',
        meta: {
          'scenario': name,
          'mode': mode,
          'style': style ?? 'default',
          'pureBlack': pureBlack != 'off',
        },
      );
      await shot(tester, '${name}_$suffix');
      // 放開情境按著的手指、停掉它留下的播放，再拆掉整個 App，下一個情境從頭建。
      await _held?.cancel();
      _held = null;
      if (_bubblePlayer case final player?) {
        // 收聽時間的寫入排在測試的假時鐘裡，照假時鐘推進，不等真實時間。
        unawaited(player.stop());
        await settle(tester, const Duration(milliseconds: 500));
        _bubblePlayer = null;
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester, const Duration(milliseconds: 300));
    }
    // 讓 App 留下的計時器（下載排程、重試）跑完，測試才能正常結束。
    await tester.pump(const Duration(minutes: 1));
  });
}
