import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/features/menu/reader_bottom_menu.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_controller.dart';
import 'package:night_reader/features/reader/features/menu/reader_top_menu.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import '../../support/tap_reach.dart';

void main() {
  const long = '一本書名很長很長很長很長很長很長很長很長的小說';
  late int opened;

  Future<void> pumpMenu(
    WidgetTester tester, {
    double width = 393,
    double scale = 1,
    String name = '書名',
    String chapter = '第一章 開始',
    String origin = '示範小說站',
    bool tappable = true,
  }) async {
    tester.view.physicalSize = Size(width, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final menu = ReaderMenuController();
    addTearDown(menu.dispose);
    opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              ReaderTopMenu(
                controlsVisible: visible,
                bookName: name,
                navigation: ReaderChapterNavigationState(
                  chapterCount: 1,
                  current: const AlwaysStoppedAnimation(0),
                  scrub: menu.scrub,
                  titleFor: (_) => chapter,
                ),
                originName: origin,
                onBack: () {},
                onAction: () {},
                onOpenOrigin: tappable ? () => opened++ : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 中間那顆膠囊（書名所在的玻璃）。
  Rect capsuleOf(WidgetTester tester, String name) => tester.getRect(
    find.ancestor(of: find.text(name), matching: find.byType(GlassSurface)),
  );

  testWidgets('one row: the capsule is as tall as the round buttons and holds '
      'the title above the chapter', (tester) async {
    await pumpMenu(tester);
    final capsule = capsuleOf(tester, '書名');
    final back = tester.getRect(find.byTooltip('返回'));
    final action = tester.getRect(find.byTooltip('更多'));
    expect((capsule.top, capsule.bottom), (back.top, back.bottom));
    expect((capsule.top, capsule.bottom), (action.top, action.bottom));
    expect(capsule.left - back.right, action.left - capsule.right);

    final title = tester.getRect(find.text('書名'));
    final chapter = tester.getRect(find.text('第一章 開始'));
    expect(chapter.left, title.left);
    expect(chapter.top, greaterThanOrEqualTo(title.bottom));
    expect(
      title.top - capsule.top,
      closeTo(capsule.bottom - chapter.bottom, 0.5),
    );
    // 下面沒有第二條。
    expect(find.byType(GlassSurface), findsNWidgets(3));
  });

  testWidgets('the source opens from the whole right end of the capsule', (
    tester,
  ) async {
    await pumpMenu(tester);
    final press = find.ancestor(
      of: find.text('示範小說站'),
      matching: find.byType(PressScale),
    );
    final capsule = capsuleOf(tester, '書名');
    final area = tester.getRect(press);
    expect(area.top, capsule.top);
    expect(area.bottom, capsule.bottom);
    expect(area.right, capsule.right);
    expect(area.width, greaterThanOrEqualTo(44));
    expect(reach(tester, area, press, max: 30).top, lessThanOrEqualTo(0.5));

    await tester.tapAt(Offset(area.center.dx, capsule.top + 2));
    await tester.tapAt(Offset(area.center.dx, capsule.bottom - 2));
    expect(opened, 2);
    // 書名與章名點了不開網頁。
    await tester.tap(find.text('書名'));
    await tester.tap(find.text('第一章 開始'));
    expect(opened, 2);
  });

  testWidgets('a local book shows its source but cannot open it', (
    tester,
  ) async {
    await pumpMenu(tester, origin: '本地', tappable: false);
    expect(find.text('本地'), findsOneWidget);
    expect(
      find.ancestor(of: find.text('本地'), matching: find.byType(PressScale)),
      findsNothing,
    );
  });

  testWidgets('without a chapter title the book title sits in the middle', (
    tester,
  ) async {
    await pumpMenu(tester, chapter: '');
    expect(
      tester.getCenter(find.text('書名')).dy,
      closeTo(capsuleOf(tester, '書名').center.dy, 0.5),
    );
  });

  testWidgets('long names fit on narrow screens and at 200% text', (
    tester,
  ) async {
    for (final (width, scale) in [
      (320.0, 1.0),
      (320.0, 2.0),
      (393.0, 2.0),
      (1024.0, 1.0),
    ]) {
      await pumpMenu(
        tester,
        width: width,
        scale: scale,
        name: long,
        chapter: '第一千兩百三十四章 $long',
        origin: '名字很長很長很長很長的書源',
      );
      expect(tester.takeException(), isNull, reason: '$width x$scale');
      final capsule = capsuleOf(tester, long);
      final chapter = tester.getRect(find.textContaining('第一千兩百三十四章'));
      expect(chapter.bottom, lessThanOrEqualTo(capsule.bottom));
      // 圓鈕留在上緣，和失敗畫面的返回同一個位置。
      expect(tester.getRect(find.byTooltip('返回')).top, capsule.top);
      final source = tester.getRect(
        find.ancestor(
          of: find.textContaining('名字很長'),
          matching: find.byType(PressScale),
        ),
      );
      expect(source.left - capsule.left, greaterThan(capsule.width * 0.4));
    }
  });
}
