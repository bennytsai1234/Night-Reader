// 全 App 動畫儀表板探索的「書源管理」區：進頁、捲長清單、開關書源、篩選與排序
// 選單、搜尋框、多選與全選、進出編輯頁及除錯提示框、長按選單。不存、不刪
// 書源（編輯頁只看不改）。書源是 upsert 固定代號的 300 筆假資料，可重跑。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/widgets/source_item_tile.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:provider/provider.dart';

import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import '../support/source_manager_fixture.dart';
import 'survey_support.dart';

const _area = 'sources';

/// 書源管理頁（最上層）裡的清單。
Finder get _page => find.byType(SourceManagerPage);

Finder get _list =>
    find.descendant(of: _page, matching: find.byType(Scrollable)).first;

/// 最上面（還看得到的）那一筆書源列。
Finder get _firstTile =>
    find.descendant(of: _page, matching: find.byType(SourceItemTile)).first;

/// 把 [target] 捲到看得到。
Future<void> _show(WidgetTester tester, Finder target) async {
  if (target.evaluate().isEmpty) {
    await tester.scrollUntilVisible(target, 100, scrollable: _list);
  }
  await showSurveyTarget(tester, target.first);
}

/// 點選單、動作表、確認框裡的一項。浮在最上層，取最後一個。
Future<void> _tapTop(WidgetTester tester, String text) =>
    tester.tap(find.text(text).last);

/// 開書源管理頁的「更多操作」選單。
Future<void> _openMore(WidgetTester tester) =>
    tester.tap(find.byTooltip('更多操作').last);

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: sources', (tester) async {
    Future<void> tapTab(String label) => tester.tap(
      find.descendant(
        of: find.byType(FloatingTabBar),
        matching: find.text(label),
      ),
    );

    await runSurvey(
      tester,
      prefs: const {'source_manager_last_count': sampleSourceCount},
      steps: () async {
        await tester.runAsync(seedManagerSources);

        var i = 0;
        Future<void> step(String label, Future<void> Function() action) {
          i++;
          return surveyStep(
            tester,
            area: _area,
            key: 'sources${i.toString().padLeft(2, '0')}',
            label: label,
            action: action,
          );
        }

        await step('點分頁：書架→我的', () => tapTab('我的'));
        await step('進入書源管理', () async {
          final row = find.descendant(
            of: find.byType(GroupedListView).last,
            matching: find.text('書源管理'),
          );
          await tester.tap(row.first);
        });

        final provider = tester
            .element(_firstTile)
            .read<SourceManagerProvider>();
        final total = provider.totalSourceCount;
        expect(total, greaterThanOrEqualTo(sampleSourceCount));
        final original = provider.sources.toList();
        final first = original.first.bookSourceUrl;
        expect(original.first.enabled, isTrue);
        Iterable<String> urls() => provider.sources.map((s) => s.bookSourceUrl);
        final manual = urls().toList();
        final enabled = [
          for (final s in original)
            if (s.enabled) s.bookSourceUrl,
        ];
        final matches = [
          for (final s in original)
            if (s.bookSourceName.contains('書源 1')) s.bookSourceUrl,
        ];
        double offset() => tester.state<ScrollableState>(_list).position.pixels;
        final top = offset();
        // 清單很長：捲下去、再捲下去、捲回頂部。
        await step(
          '向上捲動書源清單',
          () => tester.fling(_list, const Offset(0, -2500), 3000),
        );
        final middle = offset();
        expect(middle, greaterThan(top));
        await step(
          '再向上捲動書源清單',
          () => tester.fling(_list, const Offset(0, -3000), 4000),
        );
        expect(offset(), greaterThan(middle));
        await step(
          '捲回書源清單頂部',
          () => tester.fling(_list, const Offset(0, 9000), 9000),
        );

        expect(offset(), closeTo(top, 0.01));
        expect(
          tester.widget<SourceItemTile>(_firstTile).source.bookSourceUrl,
          first,
        );
        // 開關：停用、再啟用最上面那一筆。
        Future<void> toggleFirst(String label) async {
          final sw = find.descendant(
            of: _page,
            matching: find.byType(GroupedSwitch),
          );
          await _show(tester, sw.first);
          await step(label, () => tester.tap(sw.first));
        }

        await toggleFirst('書源：停用第一筆');
        expect(
          provider.sources.firstWhere((s) => s.bookSourceUrl == first).enabled,
          isFalse,
        );
        await toggleFirst('書源：重新啟用第一筆');
        expect(
          provider.sources.firstWhere((s) => s.bookSourceUrl == first).enabled,
          isTrue,
        );

        // 更多選單：按域名分組開與關。
        await step('更多操作：開選單', () => _openMore(tester));
        await step('排序方式：開子選單', () => _tapTop(tester, '排序方式'));
        await step('排序方式：按域名分組（開）', () => _tapTop(tester, '按域名分組'));
        expect(provider.groupByDomain, isTrue);
        expect(
          urls().map(provider.getSourceHost),
          manual.map(provider.getSourceHost).toList()..sort(),
        );
        await step('更多操作：開選單', () => _openMore(tester));
        await step('排序方式：開子選單', () => _tapTop(tester, '排序方式'));
        await step('排序方式：按域名分組（關）', () => _tapTop(tester, '按域名分組'));
        expect(provider.groupByDomain, isFalse);
        expect(urls(), manual);

        // 排序方式（第二層）：開、選按名稱、再選回手動排序。
        await step('更多操作：開選單', () => _openMore(tester));
        await step('排序方式：開子選單', () => _tapTop(tester, '排序方式'));
        await step('排序方式：選按名稱', () => _tapTop(tester, '按名稱'));
        expect(
          provider.sources.map((s) => s.bookSourceName),
          original.map((s) => s.bookSourceName).toList()..sort(),
        );
        await step('更多操作：開選單', () => _openMore(tester));
        await step('排序方式：開子選單', () => _tapTop(tester, '排序方式'));
        await step('排序方式：選手動排序', () => _tapTop(tester, '手動排序'));
        expect(urls(), manual);

        // 分組與篩選（第二層）：篩已啟用、再選回全部。
        await step('更多操作：開選單', () => _openMore(tester));
        await step('分組與篩選：開子選單', () => _tapTop(tester, '分組與篩選'));
        await step('分組與篩選：選已啟用', () => _tapTop(tester, '已啟用'));
        expect(provider.filterGroup, '已啟用');
        expect(urls(), enabled);
        await step('更多操作：開選單', () => _openMore(tester));
        await step('分組與篩選：開子選單', () => _tapTop(tester, '分組與篩選'));
        await step('分組與篩選：選全部', () => _tapTop(tester, '全部'));
        expect(provider.filterGroup, '全部');
        expect(urls(), manual);

        // 關選單：開著時點外面關掉。
        await step('更多操作：開選單', () => _openMore(tester));
        await step('點選單外面關掉', () => tester.tapAt(const Offset(30, 40)));

        // 搜尋框：打字篩選，再清空。
        await step('搜尋框：輸入「書源 1」', () async {
          await tester.enterText(
            find.descendant(of: _page, matching: find.byType(TextField)),
            '書源 1',
          );
        });
        expect(matches, isNotEmpty);
        expect(urls(), matches);
        await step('搜尋框：清空', () async {
          await tester.enterText(
            find.descendant(of: _page, matching: find.byType(TextField)),
            '',
          );
        });

        expect(urls(), manual);
        // 多選：進入、勾兩筆、頁首全選、全不選、完成離開。
        await step('長按第一筆書源：開選單', () => tester.longPress(_firstTile));
        await step('進入多選（長按選單的選取，勾第一筆）', () => _tapTop(tester, '選取'));
        expect(provider.selectedUrls, {first});
        await step('多選：勾第二筆', () async {
          await tester.tap(
            find
                .descendant(of: _page, matching: find.byType(SourceItemTile))
                .at(1),
          );
        });
        expect(provider.selectedSourceCount, 2);
        await step('多選：全選', () => tester.tap(find.text('全選')));
        expect(provider.selectedSourceCount, total);
        await step('多選：全不選', () => tester.tap(find.text('全不選')));
        expect(provider.selectedUrls, isEmpty);
        await step('完成多選', () => tester.tap(find.text('完成')));
        expect(find.text('完成'), findsNothing);

        // 點一筆進編輯頁（只看不存），返回。
        await step('點第一筆書源：進編輯頁', () => tester.tap(_firstTile));
        expect(find.byType(SourceEditorPage), findsOneWidget);
        await step('返回書源管理（離開編輯頁）', () => goBack(tester));
        expect(find.byType(SourceEditorPage), findsNothing);

        // 長按一筆：列出單一書源的選單，點除錯先跳出除錯關鍵字的提示框（不按
        // 開始除錯），返回關掉它。
        await step('長按第一筆書源：開選單', () => tester.longPress(_firstTile));
        await step('長按選單：除錯書源（跳出除錯關鍵字提示框）', () => _tapTop(tester, '除錯書源'));
        expect(find.text('開始除錯'), findsOneWidget);
        await step('返回書源管理（關掉除錯關鍵字提示框）', () => goBack(tester));
        expect(find.text('開始除錯'), findsNothing);

        await step('返回我的（離開書源管理）', () => goBack(tester));
        expect(tabSettled(tester, '我的'), isTrue);
      },
    );
  });
}
