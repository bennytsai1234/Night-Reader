// 換配色時被蓋住的主頁：靜止後一格只換一張書卡、一列書源（ADR 0037 策略一），
// 換到一半露出來的那一格，整頁都已經是新的。

import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/bookshelf/bookshelf_page.dart';
import 'package:night_reader/features/bookshelf/widgets/bookshelf_book_tiles.dart';
import 'package:night_reader/features/explore/explore_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/theme/theme_when_shown.dart';
import 'package:night_reader/shared/widgets/lists/grouped_section.dart';
import 'package:provider/provider.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

const _frame = Duration(milliseconds: 8);

void main() {
  /// 主頁上蓋著整頁的「上層」；傳回換深淺色用的設定。
  Future<SettingsProvider> cover(
    WidgetTester tester, {
    bool grid = true,
    int moreSources = 0,
  }) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp(prefs: {'bookshelf_is_grid': grid, 'themeMode': 'light'});
      await seedLibrary(withContent: false);
      await seedSiteSource();
      await getIt<BookSourceDao>().upsertAll([
        for (var i = 0; i < moreSources; i++)
          BookSource(
            bookSourceUrl: 'https://more$i.example',
            bookSourceName: '範例書源$i',
            exploreUrl: '分類::/list',
          ),
      ]);
    });
    await pumpApp(tester);
    await settle(tester, const Duration(seconds: 3));
    final home = tester.element(find.byType(BookshelfPage));
    final settings = home.read<SettingsProvider>()
      ..setThemeMode(ThemeMode.light);
    await settle(tester, const Duration(seconds: 2));
    unawaited(
      Navigator.of(home).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('上層')),
        ),
      ),
    );
    await settle(tester, const Duration(seconds: 2));
    return settings;
  }

  Finder cards() => find.byType(BookshelfGridTile, skipOffstage: false);
  Finder sources() => find.descendant(
    of: find.byType(ExplorePage, skipOffstage: false),
    matching: find.byType(GroupedSliceItem, skipOffstage: false),
    skipOffstage: false,
  );
  // 不用 [Theme.of]：那會讓量的那一塊自己聽起主題，多重建一次。
  Iterable<Brightness> looks(Finder pieces) => pieces.evaluate().map(
    (piece) => piece
        .findAncestorWidgetOfExactType<Theme>()!
        .data
        .colorScheme
        .brightness,
  );
  int done(Brightness look) => [
    ...looks(cards()),
    ...looks(sources()),
  ].where((each) => each == look).length;

  testWidgets('一格只換一塊，最後全部換好', (tester) async {
    final settings = await cover(tester);
    final all = cards().evaluate().length + sources().evaluate().length;
    expect(cards().evaluate().length, greaterThan(3));
    expect(sources(), findsWidgets);

    settings.setThemeMode(ThemeMode.dark);
    var before = 0;
    for (var i = 0; i < 200; i++) {
      await tester.pump(_frame);
      final now = done(Brightness.dark);
      expect(now - before, inInclusiveRange(0, i == 0 ? 0 : 1));
      before = now;
    }
    expect(before, all);
    expect(looks(cards()), everyElement(Brightness.dark));
    expect(looks(sources()), everyElement(Brightness.dark));
    await _close(tester);
  });

  testWidgets('開始換之後每一格都換到一塊，書卡與書源各自連續換完', (tester) async {
    final settings = await cover(tester, moreSources: 8);
    settings.setThemeMode(ThemeMode.dark);
    // 各在第幾格換到。
    final at = (cards: <int>[], sources: <int>[]);
    int dark(Finder pieces) =>
        looks(pieces).where((look) => look == Brightness.dark).length;
    for (var i = 0; i < 200; i++) {
      await tester.pump(_frame);
      if (dark(cards()) > at.cards.length) at.cards.add(i);
      if (dark(sources()) > at.sources.length) at.sources.add(i);
    }
    for (final (pieces, swapped) in [
      (cards(), at.cards),
      (sources(), at.sources),
    ]) {
      expect(swapped, hasLength(pieces.evaluate().length));
      expect(swapped.length, greaterThan(3));
      expect(
        swapped.last - swapped.first,
        swapped.length - 1,
        reason: '中間停過：$swapped',
      );
    }
    await _close(tester);
  });

  for (final grid in [true, false]) {
    testWidgets('沒換配色（${grid ? "網格" : "列表"}）：蓋住與露出都不重建書卡的外層', (tester) async {
      await cover(tester, grid: grid);
      final top = tester.element(find.text('上層'));
      Navigator.of(top).pop();
      await settle(tester, const Duration(seconds: 2));

      // 頁面最外面那一層跟著換頁動畫每格都重建，不算；只數頁面裡各包一層的。
      var rebuilt = 0;
      final pieces = <String>[];
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      Future<int> most(int frames) async {
        var most = 0;
        for (var i = 0; i < frames; i++) {
          final before = rebuilt;
          await tester.pump(_frame);
          most = max(most, rebuilt - before);
        }
        return most;
      }

      debugOnRebuildDirtyWidget = (element, _) {
        rebuilt++;
        if (element.widget case ThemeWhenShown(:final child)
            when element.findAncestorWidgetOfExactType<BookshelfPage>() !=
                    null ||
                element.findAncestorWidgetOfExactType<ExplorePage>() != null) {
          pieces.add('$child');
        }
      };
      final home = tester.element(find.byType(BookshelfPage));
      unawaited(
        Navigator.of(home).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('上層')),
          ),
        ),
      );
      // 第一格建整個新頁，之後才蓋住。
      await tester.pump(_frame);
      final covering = await most(120);
      expect(covering, greaterThan(0), reason: '量測有接上');
      expect(pieces, isEmpty, reason: '蓋住');
      Navigator.of(tester.element(find.text('上層'))).pop();
      final revealing = await most(1);
      expect(revealing, greaterThan(0));
      expect(pieces, isEmpty, reason: '露出');
      debugOnRebuildDirtyWidget = null;
      await _close(tester);
    });
  }

  /// 這一刻整個畫面的像素。
  Future<Uint8List> pixels(WidgetTester tester) async {
    final view = tester.binding.renderViews.single;
    final layer = view.debugLayer! as OffsetLayer;
    return (await tester.runAsync(() async {
      final image = await layer.toImage(view.paintBounds);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    }))!;
  }

  testWidgets('全部換好後返回：書卡已經先畫好，露出來那一格不重畫，和重畫的一樣', (tester) async {
    final settings = await cover(tester);
    settings.setThemeMode(ThemeMode.dark);
    for (var i = 0; i < 250; i++) {
      await tester.pump(_frame);
    }
    expect(looks(cards()), everyElement(Brightness.dark));
    final inCards = <RenderObject>{};
    void collect(RenderObject node) {
      inCards.add(node);
      node.visitChildren(collect);
    }

    for (final card in cards().evaluate()) {
      collect(card.renderObject!);
    }
    final painted = <RenderObject>[];
    debugOnProfilePaint = (node) {
      if (inCards.contains(node)) painted.add(node);
    };
    addTearDown(() => debugOnProfilePaint = null);
    Navigator.of(tester.element(find.text('上層'))).pop();
    await tester.pump(_frame);
    debugOnProfilePaint = null;
    expect(painted, isEmpty);

    await settle(tester, const Duration(seconds: 2));
    final ahead = await pixels(tester);
    void repaint(RenderObject node) {
      node.markNeedsPaint();
      node.visitChildren(repaint);
    }

    tester.binding.renderViews.single.visitChildren(repaint);
    await tester.pump();
    expect(listEquals(await pixels(tester), ahead), isTrue);
    await _close(tester);
  });

  for (final some in [0, 1, 3]) {
    testWidgets('換到一半（補了 $some 塊）就返回：露出來的每一格都是新的', (tester) async {
      final settings = await cover(tester);
      settings.setThemeMode(ThemeMode.dark);
      await tester.pump(_frame);
      for (var i = 0; done(Brightness.dark) < some && i < 200; i++) {
        await tester.pump(_frame);
      }
      expect(done(Brightness.dark), some);
      expect(looks(cards()), contains(Brightness.light), reason: '還沒換完');
      Navigator.of(tester.element(find.text('上層'))).pop();
      for (var i = 0; i < 80; i++) {
        await tester.pump(_frame);
        expect(looks(cards()), everyElement(Brightness.dark), reason: '第 $i 格');
      }
      await _close(tester);
    });
  }

  testWidgets('換到一半又換回去：最後都是原來的', (tester) async {
    final settings = await cover(tester);
    settings.setThemeMode(ThemeMode.dark);
    for (var i = 0; done(Brightness.dark) < 3 && i < 200; i++) {
      await tester.pump(_frame);
    }
    expect(done(Brightness.dark), 3);
    settings.setThemeMode(ThemeMode.light);
    for (var i = 0; i < 200; i++) {
      await tester.pump(_frame);
    }
    expect(looks(cards()), everyElement(Brightness.light));
    expect(looks(sources()), everyElement(Brightness.light));
    await _close(tester);
  });
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester, const Duration(seconds: 3));
  await tester.pump(const Duration(minutes: 1));
}
