import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_controller.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../support/tap_reach.dart';

void main() {
  testWidgets('the source capsule on the chapter card is tappable over the '
      "card's whole height and 4 above it", (tester) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final menu = ReaderMenuController();
    addTearDown(menu.dispose);
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ReaderTopMenu(
                controlsVisible: visible,
                bookName: '書名',
                navigation: ReaderChapterNavigationState(
                  chapterCount: 1,
                  current: const AlwaysStoppedAnimation(0),
                  scrub: menu.scrub,
                  titleFor: (_) => '第一章 開始',
                ),
                originName: '示范猫小说 · API',
                showReadTitleAddition: true,
                onBack: () {},
                onMore: () {},
                onOpenOrigin: () => opened++,
              ),
            ],
          ),
        ),
      ),
    );
    final press = find.ancestor(
      of: find.text('示范猫小说 · API'),
      matching: find.byType(PressScale),
    );
    final capsule = tester.getRect(press);
    final card = tester.getRect(
      find.ancestor(
        of: find.text('第一章 開始'),
        matching: find.byType(GlassSurface),
      ),
    );
    expect(capsule.height, lessThan(card.height - 10), reason: '看得到的膠囊比卡片小');

    final far = reach(tester, capsule, press, max: 30);
    expect(capsule.top - far.top, lessThanOrEqualTo(card.top - 3.5));
    expect(capsule.bottom + far.bottom, closeTo(card.bottom, 0.5));

    await tester.tapAt(Offset(capsule.center.dx, card.top - 3));
    await tester.tapAt(Offset(capsule.center.dx, card.bottom - 1));
    expect(opened, 2);
  });
}
