// 整個 App 的固定一組畫面：改完介面後重拍，跟改之前的圖對照。
//
//   flutter test --run-skipped -t screens test/screens
//   SHOT_MODE=dark flutter test --run-skipped -t screens test/screens
//   SHOT_ONLY=r04,s12 flutter test --run-skipped -t screens test/screens
//   SHOT_STYLE=plain flutter test --run-skipped -t screens test/screens
//   SHOT_PURE_BLACK=off SHOT_MODE=dark flutter test --run-skipped -t screens test/screens
//   SHOT_SIZE=1280x880 flutter test --run-skipped -t screens test/screens
//
// SHOT_SIZE 是畫面的寬x高（邏輯像素），給平板這類其他尺寸用，預設是手機。
//
// SHOT_STYLE 是 `AppStyle` 的名稱（plain、paper、tea、kraft、bamboo、bean），
// 淺色與深色都用它；不給時照 App 的預設（淺色牛皮、深色素色）。SHOT_PURE_BLACK=off 關掉
// 「深色用純黑」（預設開）。
//
// 圖檔寫在 [screenshotDir]，檔名是「情境_深淺.png」。這組測試帶 `screens`
// 標籤，`dart_test.yaml` 讓它平常跳過，pre-push 與 CI 的全套測試不會跑。
// 截圖環境畫不出網頁元件；玻璃是霧面，模糊畫得出哪些見
// `docs/agents/candidates.md`。文字沒有字族（例如自帶 textStyle 蓋掉主題）
// 時會畫成方塊，這在手機上看不出來，但通常表示該沿用主題字型。
@Tags(['screens'])
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/book_type.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';

import '../support/app_harness.dart';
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
            description: '爽文、穿越，我在看《咒術迴戰》和《鏈鋸人》，想要更刺激的',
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
      await t.longPress(find.text('筆趣閣').first);
      await settle(t, const Duration(milliseconds: 900));
    },
  ),
  'm05_sources_batch_more': (
    const {},
    (t) async {
      await openMine(t, '書源管理');
      await t.longPress(find.text('筆趣閣').first);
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
};

const _localBookName = '本地藏書';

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
          ...prefs,
        }),
      );
      await pumpApp(tester);
      await steps(tester);
      if (name.startsWith('r')) await waitForText(tester);
      // 等骨架換成內容再拍：書籍詳情、書源管理等封面（真實時間）再換場。
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await settle(tester, const Duration(milliseconds: 100));
      }
      await shot(tester, '${name}_$suffix');
      // 拆掉整個 App，下一個情境從頭建。
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester, const Duration(milliseconds: 300));
    }
    // 讓 App 留下的計時器（下載排程、重試）跑完，測試才能正常結束。
    await tester.pump(const Duration(minutes: 1));
  });
}
