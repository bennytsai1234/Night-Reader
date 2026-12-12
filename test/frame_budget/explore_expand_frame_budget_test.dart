@Tags(['frame_budget'])
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/navigation_budget.dart';
import '../support/screenshot.dart';

class _Sources extends Fake implements BookSourceDao {
  final sources = [
    for (var i = 0; i < 32; i++)
      BookSource(
        bookSourceUrl: 'https://s$i.example',
        bookSourceName: '書源$i',
        exploreUrl: 'https://s$i.example/explore',
        customOrder: i,
      ),
  ];

  @override
  Stream<List<BookSource>> watchDiscoveryPart() => Stream.value(sources);

  @override
  Stream<bool> watchHasAny() => Stream.value(true);

  @override
  Future<BookSource?> getByUrl(String url) async =>
      sources.where((source) => source.bookSourceUrl == url).firstOrNull;
}

void main() {
  setUpAll(loadScreenshotFonts);
  testWidgets('書源在畫面下方時點開 23 個分類', (tester) async {
    setUpScreenshot(tester);
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    addTearDown(() => getIt.unregister<SharedPreferences>());
    final source = find.text('書源8');
    for (final label in ['暖機', '首次展開分類與置頂']) {
      final provider = ExploreProvider(
        sourceDao: _Sources(),
        kindsLoader: (_, {source}) async => [
          for (var i = 0; i < 23; i++)
            ExploreKind(
              title: i == 0 ? '最新' : '分類$i',
              url: 'https://k$i.example',
            ),
        ],
      );
      await tester.pumpWidget(
        ChangeNotifierProvider<ExploreProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: buildAppTheme(AppStyle.paper, Brightness.light),
            home: const ExplorePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final top = tester.getTopLeft(source).dy;
      expect(source.hitTestable(), findsOneWidget);
      await measureActivity(
        tester,
        label,
        action: () => tester.tap(source),
        until: () => provider.expandedKinds.length == 23,
      );
      expect(tester.getTopLeft(source).dy, lessThan(top - 100));
      expect(find.text('最新').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      provider.dispose();
    }
  });
}
