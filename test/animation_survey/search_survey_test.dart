// 全 App 搜尋區的動畫儀表板探索（每個使用者操作一步）。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/same_book.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/widgets/search_suggestion_view.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:night_reader/features/search/widgets/search_app_bar.dart';
import 'package:night_reader/features/search/widgets/search_history_view.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:provider/provider.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'search';

/// 假網站只回應 explore.test。搜尋要多幾個書源才會陸續回來：這 40 個書源的
/// 搜尋網址寫成同一台的絕對網址，每個都回同樣的 30 本；同時最多 16 個（預設），
/// 分批返回，方便測試搜尋中途按「結束」。
Future<void> _seedExtraSources() => getIt<BookSourceDao>().upsertAll([
  for (var i = 1; i <= 40; i++)
    BookSource.fromJson({
      'bookSourceUrl': 'https://explore.test/src$i',
      'bookSourceName': '夜讀分源 $i',
      'customOrder': 10 + i,
      'searchUrl': 'https://explore.test/search?q={{key}}',
      'ruleSearch': fakeBookListRule,
    }),
]);

/// 搜尋頁的 provider；頁面還沒開或已關掉時是 null。
SearchProvider? _search() {
  final elements = find.byType(SearchView).evaluate();
  if (elements.isEmpty) return null;
  return Provider.of<SearchProvider>(elements.first, listen: false);
}

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: search', (tester) async {
    final field = find.descendant(
      of: find.byType(SearchAppBar),
      matching: find.byType(TextField),
    );
    Finder inSearchBar(String text) => find.descendant(
      of: find.byType(SearchAppBar),
      matching: find.text(text),
    );
    final resultList = find.descendant(
      of: find.byType(SearchView),
      matching: find.byType(ListView),
    );
    final scopeCapsule = find.byWidgetPredicate(
      (w) => w is Tooltip && (w.message ?? '').startsWith('選擇搜尋範圍'),
    );
    Finder inSheetHeader(String text) => find.descendant(
      of: find.byType(SheetHeader),
      matching: find.text(text),
    );

    // 搜尋完、結果在畫面上、停下來。
    bool searchFinished() {
      final p = _search();
      return p != null &&
          !p.isSearching &&
          p.results.isNotEmpty &&
          surveyQuiet();
    }

    // 書架「＋」選單 → 搜尋書籍，兩步。
    Future<void> openSearchFromShelf(String keyMenu, String keyPick) async {
      await surveyStep(
        tester,
        area: _area,
        key: keyMenu,
        label: '書架：打開「加入書籍」選單',
        action: () => tester.tap(find.byTooltip('加入書籍')),
      );
      await surveyStep(
        tester,
        area: _area,
        key: keyPick,
        label: '選「搜尋書籍」，進搜尋頁',
        until: surveySteady(() => pageSettled(find.byType(SearchView))),
        action: () => tester.tap(find.text('搜尋書籍').last),
      );
    }

    await runSurvey(
      tester,
      seed: _seedExtraSources,
      steps: () async {
        // 每次開始都回到預設的網路延遲（第二次進搜尋會改成慢的，見下）。
        await tester.runAsync(() async {
          await installFakeSite();
        });

        // 第一次進搜尋：打字、送出、看結果、排序、篩選、範圍，最後取消離開。
        await openSearchFromShelf('search01', 'search02');
        await surveyStep(
          tester,
          area: _area,
          key: 'search03',
          label: '搜尋框：點一下取得焦點',
          action: () => tester.tap(field),
        );
        expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'search04',
          label: '打字「夜」，跳出建議',
          action: () => tester.enterText(field, '夜'),
        );
        expect(
          find.descendant(
            of: find.byType(SearchSuggestionView),
            matching: find.text('夜雨聽書'),
          ),
          findsOneWidget,
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'search05',
          label: '鍵盤搜尋鍵送出，結果陸續進來',
          action: () async =>
              tester.testTextInput.receiveAction(TextInputAction.search),
          until: searchFinished,
        );
        final provider = _search()!;
        expect(provider.lastSearchKey, '夜');
        expect(provider.isSearching, isFalse);
        final names = provider.results
            .map((b) => normalizeSearchText(b.name))
            .toList();
        expect(provider.searchedSourceCount, greaterThanOrEqualTo(41));
        expect(
          names,
          unorderedEquals([
            for (var i = 0; i < 30; i++) normalizeSearchText('夜讀第$i卷'),
          ]),
        );
        expect(
          find.text(provider.results.first.name).hitTestable(),
          findsWidgets,
        );
        ScrollPosition position() => tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: resultList.first,
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        await surveyStep(
          tester,
          area: _area,
          key: 'search06',
          label: '結果往下滑',
          action: () =>
              tester.fling(resultList.first, const Offset(0, -600), 2000),
        );
        expect(position().pixels, greaterThan(position().minScrollExtent));
        await surveyStep(
          tester,
          area: _area,
          key: 'search07',
          label: '結果滑回頂端',
          action: () =>
              tester.fling(resultList.first, const Offset(0, 6000), 6000),
        );
        expect(position().pixels, closeTo(position().minScrollExtent, 0.5));
        await surveyStep(
          tester,
          area: _area,
          key: 'search08',
          label: '點「排序」選單',
          action: () => tester.tap(find.textContaining('排序：')),
        );
        expect(find.text('書名').hitTestable(), findsOneWidget);
        await surveyStep(
          tester,
          area: _area,
          key: 'search09',
          label: '選排序「書名」',
          action: () => tester.tap(find.text('書名').last),
        );
        expect(provider.sortMode, SearchResultSortMode.name);
        expect(
          provider.results.map((b) => normalizeSearchText(b.name)),
          names..sort(),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'search10',
          label: '點「篩選」，打開篩選面板',
          action: () => tester.tap(
            find.descendant(
              of: find.byType(SearchView),
              matching: find.text('篩選'),
            ),
          ),
        );
        void checkFilter(bool enabled) {
          expect(provider.onlyInBookshelf, enabled);
          final row = find.byWidgetPredicate(
            (w) => w is GroupedSwitchRow && w.title == '只看已加入書架',
          );
          expect(tester.widget<GroupedSwitchRow>(row).value, enabled);
          expect(provider.unfilteredResultCount, names.length);
          expect(provider.resultCount, enabled ? 0 : names.length);
        }

        checkFilter(false);
        await surveyStep(
          tester,
          area: _area,
          key: 'search11',
          label: '篩選：開「只看已加入書架」',
          action: () => tester.tap(find.text('只看已加入書架')),
        );
        checkFilter(true);
        await surveyStep(
          tester,
          area: _area,
          key: 'search12',
          label: '篩選面板：清除',
          action: () => tester.tap(inSheetHeader('清除')),
        );
        checkFilter(false);
        await surveyStep(
          tester,
          area: _area,
          key: 'search13',
          label: '關閉篩選面板',
          action: () => goBack(tester),
        );
        expect(find.text('只看已加入書架'), findsNothing);
        await surveyStep(
          tester,
          area: _area,
          key: 'search14',
          label: '點搜尋範圍，打開範圍面板',
          action: () => tester.tap(scopeCapsule),
        );
        expect(find.text('全部書源').hitTestable(), findsOneWidget);
        var restarted = false;
        void watchSearch() {
          restarted |= provider.isSearching;
        }

        provider.addListener(watchSearch);
        await surveyStep(
          tester,
          area: _area,
          key: 'search15',
          label: '範圍：重選「全部書源」並關閉',
          until: searchFinished,
          action: () => tester.tap(find.text('全部書源').hitTestable()),
        );
        provider.removeListener(watchSearch);
        expect(restarted, isTrue);
        expect(searchFinished(), isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'search16',
          label: '點左上「‹」，離開搜尋',
          action: () => tester.tap(
            find.descendant(
              of: find.byType(SearchAppBar),
              matching: find.byTooltip('返回'),
            ),
          ),
        );
        expect(find.byType(SearchView), findsNothing);
        expect(tabSettled(tester, '書架'), isTrue);

        // 第二次進搜尋：歷史關鍵字在，點一個進去，搜尋途中按結束。假網站的回應
        // 預設 0.3 秒，搜完前就錄完了、按不到結束，這裡把回應延到 2 秒。
        await tester.runAsync(
          () => installFakeSite(latency: const Duration(seconds: 2)),
        );
        await openSearchFromShelf('search17', 'search18');
        await surveyStep(
          tester,
          area: _area,
          key: 'search19',
          label: '點歷史關鍵字「夜」，開始搜尋',
          action: () => tester.tap(
            find.descendant(
              of: find.byType(SearchHistoryView),
              matching: find.text('夜'),
            ),
          ),
          until: () => _search()?.isSearching ?? false,
        );
        final pending = _search()!;
        expect(pending.lastSearchKey, '夜');
        expect(pending.isSearching, isTrue);
        var stoppedOnTap = false;
        await surveyStep(
          tester,
          area: _area,
          key: 'search20',
          label: '搜尋途中按「結束」',
          action: () async {
            await tester.tap(inSearchBar('結束'));
            stoppedOnTap = !pending.isSearching;
          },
          until: () {
            final p = _search();
            return p != null && !p.isSearching && surveyQuiet();
          },
        );
        expect(stoppedOnTap, isTrue, reason: '按下結束應立即停止搜尋');
        await surveyStep(
          tester,
          area: _area,
          key: 'search21',
          label: '點左上「‹」，離開搜尋',
          action: () => tester.tap(
            find.descendant(
              of: find.byType(SearchAppBar),
              matching: find.byTooltip('返回'),
            ),
          ),
        );
        expect(find.byType(SearchView), findsNothing);
        expect(tabSettled(tester, '書架'), isTrue);
      },
    );
  });
}
