// 書源管理：三百個書源進頁（骨架、清單出現）、進出選取時列尾交叉淡換、
// 全選與批次停用、按域名分組切換、搜尋框每打一個字的重建，每一幀的成本
// （ADR 0018、0029）。用法見 `test/support/frame_budget.dart`；帶
// `frame_budget` 標籤，平常的全套測試跳過。
@Tags(['frame_budget'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/select_action_bar.dart';
import 'package:night_reader/features/source_manager/widgets/source_item_tile.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

const _sourceCount = 300;

/// 三百個網站各一個書源（同網站同類的會自動合併，ADR 0062）；分組、發現、
/// 備註與停用的都有一些。
BookSource _source(int i) => BookSource.fromJson({
  'bookSourceUrl': 'https://www$i.site${i % 30}.example/path',
  'bookSourceName': '書源 $i',
  'bookSourceGroup': i % 4 == 0
      ? '常用'
      : i % 7 == 0
      ? '繁體,精選'
      : null,
  'bookSourceComment': i % 11 == 0 ? '備註 $i' : null,
  'customOrder': i,
  'enabled': i % 5 != 0,
  'searchUrl': '/search?q={{key}}',
  'exploreUrl': i % 3 == 0 ? '最新::/new' : null,
  'ruleBookInfo': {'name': 'tag.h1@text'},
  'ruleToc': {'chapterList': 'class.toc@tag.a'},
  'ruleContent': {'content': 'id.content@html'},
});

void main() {
  setUpAll(loadScreenshotFonts);

  testWidgets('source manager with 300 sources', (tester) async {
    setUpScreenshot(tester);
    await tester.runAsync(() async {
      // 上次讀完有三百個書源：骨架照它畫列。
      await setUpApp(
        prefs: {'source_manager_last_count': _sourceCount},
        databaseInIsolate: true,
      );
      await getIt<BookSourceDao>().upsertAll([
        for (var i = 0; i < _sourceCount; i++) _source(i),
      ]);
    });

    for (final round in ['第一輪', '第二輪']) {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const SourceManagerPage(),
                    ),
                  ),
                  child: const Text('打開書源管理'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await measureNavigation(
        tester,
        '$round 進書源管理',
        action: () => tester.tap(find.text('打開書源管理')),
        page: find.byType(SourceManagerPage),
      );
      await rest(tester);
      final provider = Provider.of<SourceManagerProvider>(
        tester.element(find.byType(SourceItemTile).first),
        listen: false,
      );
      expect(provider.totalSourceCount, _sourceCount);
      final firstUrl = provider.sources.first.bookSourceUrl;

      // 每一段都按畫面上的按鈕，跟讀者一樣：點下去那一下算進按鈕本身的處理，
      // 錄影也看得到按在哪裡。叫出選單（長按、「⋯」、子選單）不量，量的是
      // 點選單裡那一項。
      Future<void> openMenus(Finder button, [String? submenu]) async {
        await tester.tap(button);
        await rest(tester);
        if (submenu != null) {
          await tester.tap(find.text(submenu).last);
          await rest(tester);
        }
      }

      await tester.longPress(find.byType(SourceItemTile).first);
      await rest(tester);
      await measureActivity(
        tester,
        '$round 勾第一個進入選取',
        action: () => tester.tap(find.text('選取').last),
        tailFrames: 40,
      );
      expect(provider.selectedUrls, {firstUrl});
      await measureActivity(
        tester,
        '$round 全選',
        action: () => tester.tap(find.text('全選').first),
        tailFrames: 20,
      );
      expect(provider.selectedUrls.length, _sourceCount);
      for (final (label, item, enabled) in [
        ('批次停用', '停用選中', false),
        ('批次啟用', '啟用選中', true),
      ]) {
        await openMenus(
          find.descendant(
            of: find.byType(SelectActionBar),
            matching: find.byIcon(Icons.more_horiz_rounded),
          ),
          '啟用與停用',
        );
        await measureActivity(
          tester,
          '$round $label',
          action: () => tester.tap(find.text(item).last),
          until: () => !provider.isMutationBusy,
          tailFrames: 30,
        );
        expect(
          provider.allSources.every((source) => source.enabled == enabled),
          isTrue,
        );
        await rest(tester);
      }
      await measureActivity(
        tester,
        '$round 取消選取退出',
        action: () => tester.tap(find.text('完成').last),
        tailFrames: 40,
      );
      expect(provider.selectedUrls, isEmpty);
      await rest(tester);

      for (final (label, grouped) in [('按域名分組', true), ('取消按域名分組', false)]) {
        await openMenus(find.byTooltip('更多操作').last, '排序方式');
        await measureActivity(
          tester,
          '$round $label',
          action: () => tester.tap(find.text('按域名分組').last),
          tailFrames: 30,
        );
        expect(provider.groupByDomain, grouped);
        await rest(tester);
      }

      for (final typed in ['書', '書源', '書源 ', '書源 1', '書源 12']) {
        await measureActivity(
          tester,
          '$round 搜尋框打到「$typed」',
          action: () => tester.enterText(find.byType(TextField), typed),
          tailFrames: 15,
        );
        expect(provider.sources, isNotEmpty);
        expect(
          provider.sources.every(
            (source) => source.bookSourceName.contains(typed.trim()),
          ),
          isTrue,
        );
      }
      await measureActivity(
        tester,
        '$round 清空搜尋框',
        action: () => tester.enterText(find.byType(TextField), ''),
        tailFrames: 20,
      );
      expect(provider.sources.length, _sourceCount);

      await measureNavigation(
        tester,
        '$round 書源管理返回',
        action: () => tester.tap(find.byTooltip('返回').last),
        settled: () => find.text('打開書源管理').evaluate().isNotEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }
    await tearDownApp(tester);
  });
}
