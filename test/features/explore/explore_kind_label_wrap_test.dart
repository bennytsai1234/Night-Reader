import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/explore/explore_provider.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ExploreSourceDao extends Fake implements BookSourceDao {
  @override
  Stream<List<BookSource>> watchDiscoveryPart() => Stream.value([
    BookSource(
      bookSourceUrl: 'https://source.example',
      bookSourceName: '測試書源',
      exploreUrl: 'https://source.example/explore',
    ),
  ]);
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });

  tearDown(() => getIt.unregister<SharedPreferences>());

  const labels = ['玄幻', '仙俠', '科幻', '歷史', '武俠'];
  final kinds = [
    for (final label in labels)
      ExploreKind(
        title: label,
        url: 'https://source.example/$label',
        style: const FlexChildStyle(layoutFlexBasisPercent: 0.2),
      ),
  ];

  Future<void> pumpExpandedExplore(
    WidgetTester tester, {
    required double textScale,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(384, 844);
    addTearDown(tester.view.reset);
    final provider = ExploreProvider(
      sourceDao: _ExploreSourceDao(),
      kindsLoader: (_, {source}) async => kinds,
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<ExploreProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: buildAppTheme(AppStyle.paper, Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const ExplorePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('測試書源'));
    await tester.pumpAndSettle();
  }

  Finder capsuleFor(String label) => find
      .ancestor(of: find.text(label), matching: find.byType(GlassCapsule))
      .first;

  testWidgets('正常字級保留五顆分類原本同列的排法', (tester) async {
    await pumpExpandedExplore(tester, textScale: 1);

    final capsules = [
      for (final label in labels) tester.getRect(capsuleFor(label)),
    ];
    expect(capsules.map((rect) => rect.top).toSet(), hasLength(1));
    for (var index = 1; index < capsules.length; index++) {
      expect(capsules[index].left, greaterThan(capsules[index - 1].left));
    }
  });

  testWidgets('放大文字時兩字分類不拆字，整顆依序換到下一列', (tester) async {
    await pumpExpandedExplore(tester, textScale: 1.5);

    final capsules = [
      for (final label in labels) tester.getRect(capsuleFor(label)),
    ];
    for (final label in labels) {
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(label), matching: find.byType(RichText)),
      );
      final firstGrapheme = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 1),
          )
          .single;
      final secondGrapheme = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 1, extentOffset: 2),
          )
          .single;

      expect(firstGrapheme.top, secondGrapheme.top, reason: label);
    }
    expect(capsules[0].top, capsules[1].top);
    expect(capsules[1].top, capsules[2].top);
    expect(capsules[2].top, capsules[3].top);
    expect(capsules[4].top, greaterThan(capsules[3].top));
    expect(capsules[4].left, closeTo(capsules[0].left, 0.01));
  });
}
