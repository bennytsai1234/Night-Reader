// 全 App 發現區的動畫儀表板探索（每個使用者操作一步）。
@Tags(['animation_survey'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/explore/explore_show_page.dart';
import 'package:night_reader/features/explore/explore_show_provider.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:provider/provider.dart';

import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';

import '../support/app_harness.dart';
import '../support/navigation_budget.dart';
import '../support/screenshot.dart';
import 'survey_support.dart';

const _area = 'explore';

/// 發現清單要長到捲得動，又要有分組可以篩。20 個額外書源都有發現網址（絕對
/// 網址，假網站回應），前 4 個放進「夜讀」分組；排在「夜讀書庫」之後。
Future<void> _seedExtraSources() => getIt<BookSourceDao>().upsertAll([
  for (var i = 1; i <= 20; i++)
    BookSource.fromJson({
      'bookSourceUrl': 'https://explore.test/src$i',
      'bookSourceName': '夜讀分源 $i',
      'customOrder': 100 + i,
      if (i <= 4) 'bookSourceGroup': '夜讀',
      'exploreUrl':
          '最新::https://explore.test/new\n熱門::https://explore.test/hot',
      'ruleExplore': fakeBookListRule,
    }),
]);

void main() {
  surveyTimeout();
  setUpAll(loadScreenshotFonts);

  testWidgets('survey: explore', (tester) async {
    Finder inExplore(String text) => find.descendant(
      of: find.byType(ExplorePage),
      matching: find.text(text),
    );
    final sourceList = find.descendant(
      of: find.byType(ExplorePage),
      matching: find.byType(ListView),
    );
    final showList = find.descendant(
      of: find.byType(ExploreShowView),
      matching: find.byType(ListView),
    );
    ScrollPosition position(Finder list) => tester
        .state<ScrollableState>(
          find
              .descendant(of: list.first, matching: find.byType(Scrollable))
              .first,
        )
        .position;
    ExploreShowProvider? showProvider() {
      final elements = find.byType(ExploreShowView).evaluate();
      if (elements.isEmpty) return null;
      return Provider.of<ExploreShowProvider>(elements.first, listen: false);
    }

    // 假網站每一頁都回同樣的 30 本，下一頁的書全部重複、被去掉，所以不會變多；
    // 載入回來就是 hasMore 變成 false。
    List<String> checkBooks(String name, String path) {
      final show = showProvider()!;
      expect(show.sourceUrl, kSiteOrigin);
      expect(show.exploreName, name);
      expect(show.exploreUrl, endsWith(path));
      expect(show.errorMessage, isNull);
      expect(show.isLoading, isFalse);
      final urls = show.books.map((b) => b.bookUrl).toList();
      expect(urls, hasLength(30));
      expect(urls.toSet(), hasLength(30));
      return urls;
    }

    await runSurvey(
      tester,
      seed: _seedExtraSources,
      steps: () async {
        await surveyStep(
          tester,
          area: _area,
          key: 'explore01',
          label: '點「發現」分頁',
          action: () => tester.tap(
            find.descendant(
              of: find.byType(FloatingTabBar),
              matching: find.text('發現'),
            ),
          ),
        );
        final provider = tester
            .element(find.byType(ExplorePage))
            .read<ExploreProvider>();
        expect(provider.totalSourceCount, 21);
        expect(provider.groupCounts['夜讀'], 4);
        expect(provider.selectedGroup, isNull);
        Iterable<String> urls() => provider.sources.map((s) => s.bookSourceUrl);
        final all = urls().toList();
        expect(all.toSet(), hasLength(21));
        await surveyStep(
          tester,
          area: _area,
          key: 'explore02',
          label: '點書源「夜讀書庫」，展開分類',
          action: () => tester.tap(find.text(kSiteName)),
        );
        expect(provider.expandedIndex, 0);
        expect(provider.expandedKinds, isNotEmpty);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore03',
          label: '點分類「最新」，進書單',
          action: () => tester.tap(inExplore('最新')),
        );
        final latest = checkBooks('最新', '/new');
        await surveyStep(
          tester,
          area: _area,
          key: 'explore04',
          label: '書單點第一本，進書籍詳情',
          action: () => tester.tap(find.text('夜讀第0卷').first),
        );
        expect(pageSettled(find.byType(BookDetailPage)), isTrue);
        expect(
          find.descendant(
            of: find.byType(BookDetailPage),
            matching: find.text('夜讀第0卷'),
          ),
          findsWidgets,
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'explore05',
          label: '詳情返回書單',
          action: () => goBack(tester),
        );
        expect(pageSettled(find.byType(ExploreShowPage)), isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore06',
          label: '書單往下滑',
          action: () =>
              tester.fling(showList.first, const Offset(0, -600), 2000),
        );
        expect(position(showList).pixels, greaterThan(0));
        expect(position(showList).extentAfter, greaterThan(0));
        expect(showProvider()!.hasMore, isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore07',
          label: '書單一路滑到底，自動載入下一頁',
          action: () =>
              tester.fling(showList.first, const Offset(0, -6000), 6000),
          until: () {
            final p = showProvider();
            return p != null && !p.hasMore && !p.isLoading && surveyQuiet();
          },
        );
        expect(showProvider()!.hasMore, isFalse);
        expect(checkBooks('最新', '/new'), latest);
        expect(position(showList).extentAfter, closeTo(0, 0.5));
        await surveyStep(
          tester,
          area: _area,
          key: 'explore08',
          label: '書單返回發現',
          action: () => goBack(tester),
        );
        expect(pageSettled(find.byType(ExplorePage)), isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore09',
          label: '點分類「熱門」，切到另一個書單',
          action: () => tester.tap(inExplore('熱門')),
        );
        checkBooks('熱門', '/hot');
        await surveyStep(
          tester,
          area: _area,
          key: 'explore10',
          label: '書單返回發現',
          action: () => goBack(tester),
        );
        expect(pageSettled(find.byType(ExplorePage)), isTrue);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore11',
          label: '點「夜讀書庫」收合分類',
          action: () => tester.tap(find.text(kSiteName)),
        );
        expect(provider.expandedIndex, -1);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore12',
          label: '長按書源，打開書源選單',
          action: () => tester.longPress(find.text(kSiteName)),
        );
        expect(find.text('重新整理分類'), findsOneWidget);
        await surveyStep(
          tester,
          area: _area,
          key: 'explore13',
          label: '關閉書源選單',
          action: () => goBack(tester),
        );
        expect(find.text('重新整理分類'), findsNothing);
        final before = position(sourceList).pixels;
        await surveyStep(
          tester,
          area: _area,
          key: 'explore14',
          label: '發現清單往下滑',
          action: () =>
              tester.fling(sourceList.first, const Offset(0, -700), 2000),
        );
        expect(position(sourceList).pixels, greaterThan(before));
        await surveyStep(
          tester,
          area: _area,
          key: 'explore15',
          label: '點頂部「分組」，打開分組選單',
          action: () => tester.tap(find.byTooltip('分組')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'explore16',
          label: '選分組「夜讀」，清單只剩該組',
          action: () => tester.tap(find.text('夜讀').hitTestable()),
        );
        expect(provider.selectedGroup, '夜讀');
        expect(
          urls(),
          unorderedEquals([
            for (var i = 1; i <= 4; i++) 'https://explore.test/src$i',
          ]),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'explore17',
          label: '分組選單改回「全部」',
          action: () => tester.tap(find.byTooltip('分組')),
        );
        await surveyStep(
          tester,
          area: _area,
          key: 'explore18',
          label: '選「全部」，清單還原',
          action: () => tester.tap(find.text('全部・小說源').hitTestable()),
        );
        expect(provider.selectedGroup, isNull);
        expect(urls(), all);
      },
    );
  });
}
